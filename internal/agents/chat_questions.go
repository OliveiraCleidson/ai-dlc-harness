package agents

import (
	"bytes"
	"crypto/rand"
	"encoding/json"
	"errors"
	"slices"
	"strings"
	"time"

	"golang.org/x/text/unicode/norm"
)

type questionOption struct {
	Label       string `json:"label"`
	Description string `json:"description"`
}

type questionField struct {
	ID       string           `json:"id"`
	Header   string           `json:"header"`
	Prompt   string           `json:"prompt"`
	Options  []questionOption `json:"options"`
	Custom   bool             `json:"custom"`
	Optional bool             `json:"optional,omitempty"`
	Boolean  bool             `json:"boolean,omitempty"`
}

type questionRequest struct {
	Version int             `json:"version"`
	ID      string          `json:"id"`
	Turn    string          `json:"turn"`
	Fields  []questionField `json:"fields"`
	Timeout int             `json:"timeout"`
	Form    bool            `json:"form,omitempty"`
	Message string          `json:"message,omitempty"`
}

type questionResponse struct {
	Version int               `json:"version"`
	ID      string            `json:"id"`
	Turn    string            `json:"turn"`
	Values  map[string]string `json:"values"`
	Action  string            `json:"action,omitempty"`
}

func (request questionRequest) valid() bool {
	if request.Version != 1 || !boundedQuestionText(request.ID, 128) || strings.ContainsRune(request.ID, 0) ||
		!boundedQuestionText(request.Turn, 128) ||
		request.Timeout < 1 || request.Timeout > 120 || len(request.Fields) == 0 || len(request.Fields) > 5 {
		return false
	}
	ids := make(map[string]bool)
	for _, field := range request.Fields {
		// Swift compares strings by canonical equivalence. Use NFC for uniqueness
		// while preserving the provider's identifiers and option values on the wire.
		id := norm.NFC.String(field.ID)
		if !boundedQuestionText(field.ID, 128) || strings.ContainsRune(field.ID, 0) || ids[id] ||
			!boundedQuestionText(field.Header, 160) || !boundedQuestionText(field.Prompt, 2000) ||
			len(field.Options) > 8 || len(field.Options) == 0 && !field.Custom && !field.Boolean {
			return false
		}
		ids[id] = true
		labels := make(map[string]bool)
		for _, option := range field.Options {
			label := norm.NFC.String(option.Label)
			if !boundedQuestionText(option.Label, 160) || len(option.Description) > 800 || labels[label] {
				return false
			}
			labels[label] = true
		}
	}
	return true
}

func boundedQuestionText(value string, maxBytes int) bool {
	return len(value) <= maxBytes && strings.TrimSpace(value) != ""
}

func (request questionRequest) answer(response questionResponse) (json.RawMessage, error) {
	fail := errors.New("invalid or stale question response")
	if response.Action != "" || response.Version != 1 || response.ID != request.ID || response.Turn != request.Turn || len(response.Values) != len(request.Fields) {
		return nil, fail
	}
	type answer struct {
		Answers []string `json:"answers"`
	}
	answers := make(map[string]answer, len(request.Fields))
	for _, field := range request.Fields {
		value := response.Values[field.ID]
		if !boundedQuestionText(value, 2000) || !field.Custom && !slices.ContainsFunc(field.Options, func(option questionOption) bool {
			return option.Label == value
		}) {
			return nil, fail
		}
		answers[field.ID] = answer{Answers: []string{value}}
	}
	return json.Marshal(map[string]any{"answers": answers})
}

type pendingNativeQuestion struct {
	questionRequest
	rpcID   json.RawMessage
	expires time.Time
	timer   *time.Timer
}

func (turn *codexTurn) openQuestion(msg rpcMessage, canAsk bool) error {
	if !turn.nativeQuestions {
		return turn.connection.replyUnhandled(msg)
	}
	reject := func() error {
		return turn.connection.send(rpcMessage{ID: msg.ID, Error: &rpcError{Code: -32602, Message: "Question unavailable"}})
	}
	var provider struct {
		Thread   string `json:"threadId"`
		Turn     string `json:"turnId"`
		Item     string `json:"itemId"`
		Blocking *bool  `json:"isBlocking"`
		Fields   []struct {
			ID      string           `json:"id"`
			Header  string           `json:"header"`
			Prompt  string           `json:"question"`
			Other   bool             `json:"isOther"`
			Secret  bool             `json:"isSecret"`
			Options []questionOption `json:"options"`
		} `json:"questions"`
	}
	if len(turn.questionRPCs) >= 8 || !canAsk || turn.cancelled || turn.pendingQuestion != nil || turn.confirmedTurn == "" ||
		len(turn.permissions) != 0 || len(msg.Params) > 32_768 || json.Unmarshal(msg.Params, &provider) != nil ||
		provider.Thread != turn.threadID || provider.Turn != turn.confirmedTurn || provider.Item == "" ||
		provider.Blocking == nil || !*provider.Blocking {
		return reject()
	}
	request := questionRequest{Version: 1, ID: rand.Text(), Turn: provider.Turn, Timeout: 120}
	for _, field := range provider.Fields {
		if field.Secret {
			return reject()
		}
		options := field.Options
		if options == nil {
			options = []questionOption{}
		}
		request.Fields = append(request.Fields, questionField{ID: field.ID, Header: field.Header, Prompt: field.Prompt,
			Options: options, Custom: field.Other || len(options) == 0})
	}
	if !request.valid() {
		return reject()
	}
	if turn.questionRPCs == nil {
		turn.questionRPCs = make(map[string]struct{})
	}
	turn.questionRPCs[string(msg.ID)] = struct{}{}
	duration := time.Duration(request.Timeout) * time.Second
	turn.pendingQuestion = &pendingNativeQuestion{questionRequest: request, rpcID: msg.ID, timer: time.NewTimer(duration),
		expires: time.Now().Add(duration)}
	return turn.output.Encode(ChatEvent{Kind: "question", Question: &request})
}

func (turn *codexTurn) takeQuestion() *pendingNativeQuestion {
	pending := turn.pendingQuestion
	turn.pendingQuestion = nil
	if pending != nil {
		pending.timer.Stop()
	}
	return pending
}

func (turn *codexTurn) closeQuestion(status string, notifyProvider bool) error {
	pending := turn.takeQuestion()
	if pending == nil {
		return nil
	}
	if notifyProvider {
		if err := turn.connection.send(rpcMessage{ID: pending.rpcID, Error: &rpcError{Code: -32800, Message: "Question cancelled"}}); err != nil {
			return err
		}
	}
	return turn.output.Encode(ChatEvent{Kind: "questionResult", Request: pending.ID, Text: status})
}

func (turn *codexTurn) answerQuestion(response questionResponse) error {
	pending := turn.pendingQuestion
	if pending == nil || response.ID != pending.ID {
		return nil
	}
	if !time.Now().Before(pending.expires) {
		return turn.closeQuestion("expired", true)
	}
	payload, err := pending.answer(response)
	if err != nil || turn.cancelled || len(turn.permissions) != 0 {
		return turn.closeQuestion("withdrawn", true)
	}
	turn.takeQuestion()
	if err := turn.connection.send(rpcMessage{ID: pending.rpcID, Result: payload}); err != nil {
		return err
	}
	return turn.output.Encode(ChatEvent{Kind: "questionResult", Request: pending.ID, Text: "written"})
}

func (turn *codexTurn) questionResolved(msg rpcMessage) error {
	if turn.pendingQuestion == nil {
		return nil
	}
	var resolved struct {
		Thread string          `json:"threadId"`
		ID     json.RawMessage `json:"requestId"`
	}
	if json.Unmarshal(msg.Params, &resolved) != nil || resolved.Thread != turn.threadID ||
		!bytes.Equal(resolved.ID, turn.pendingQuestion.rpcID) {
		return nil
	}
	return turn.closeQuestion("withdrawn", false)
}
