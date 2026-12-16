package agents

import (
	"bytes"
	"crypto/rand"
	"encoding/json"
	"errors"
	"maps"
	"os"
	"regexp"
	"slices"
	"strings"
	"time"
)

func nativeACPForms() bool { return os.Getenv("AIDLC_NATIVE_FORMS") == "1" }

var secretField = regexp.MustCompile(`(?i)password|passphrase|credential|private[_ -]?key|api[_ -]?key|access[_ -]?token|recovery[_ -]?code|senha|credencial`)

type acpFormSchema struct {
	Type       string                     `json:"type"`
	Properties map[string]json.RawMessage `json:"properties"`
	Required   []string                   `json:"required"`
}

func decodeACPForm(params json.RawMessage, session, turn string) (questionRequest, bool) {
	var input struct {
		Mode      string          `json:"mode"`
		Session   string          `json:"sessionId"`
		RequestID json.RawMessage `json:"requestId"`
		Message   string          `json:"message"`
		Schema    json.RawMessage `json:"requestedSchema"`
	}
	if len(params) > 32_768 || json.Unmarshal(params, &input) != nil || input.Mode != "form" ||
		input.Session != session || len(input.RequestID) > 0 || !boundedQuestionText(input.Message, 2000) ||
		secretField.MatchString(input.Message) {
		return questionRequest{}, false
	}
	var schema acpFormSchema
	if !strictQuestionJSON(input.Schema, &schema) || schema.Type != "object" ||
		len(schema.Properties) == 0 || len(schema.Properties) > 5 {
		return questionRequest{}, false
	}
	required := make(map[string]bool)
	for _, id := range schema.Required {
		if _, exists := schema.Properties[id]; !exists || required[id] {
			return questionRequest{}, false
		}
		required[id] = true
	}
	request := questionRequest{Version: 1, ID: rand.Text(), Turn: turn, Timeout: 120, Form: true, Message: input.Message}
	for _, id := range slices.Sorted(maps.Keys(schema.Properties)) {
		var field struct {
			Type        string   `json:"type"`
			Title       string   `json:"title"`
			Description string   `json:"description"`
			Enum        []string `json:"enum"`
		}
		if !strictQuestionJSON(schema.Properties[id], &field) ||
			secretField.MatchString(strings.Join([]string{id, field.Title, field.Description}, " ")) {
			return questionRequest{}, false
		}
		mapped := questionField{ID: id, Header: id, Prompt: id, Optional: !required[id], Options: []questionOption{}}
		if field.Title != "" {
			mapped.Header = field.Title
		}
		if field.Description != "" {
			mapped.Prompt = field.Description
		}
		switch field.Type {
		case "string":
			if field.Enum == nil {
				mapped.Custom = true
			}
			for _, label := range field.Enum {
				mapped.Options = append(mapped.Options, questionOption{Label: label})
			}
		case "boolean":
			if field.Enum != nil {
				return questionRequest{}, false
			}
			mapped.Boolean = true
		default:
			return questionRequest{}, false
		}
		request.Fields = append(request.Fields, mapped)
	}
	return request, request.valid()
}

func strictQuestionJSON(data json.RawMessage, result any) bool {
	reader := json.NewDecoder(bytes.NewReader(data))
	reader.DisallowUnknownFields()
	return reader.Decode(result) == nil
}

func (request questionRequest) acpAnswer(response questionResponse) (json.RawMessage, string, error) {
	fail := errors.New("invalid or stale form response")
	if !request.Form || response.Version != 1 || response.ID != request.ID || response.Turn != request.Turn {
		return nil, "", fail
	}
	switch response.Action {
	case "decline", "cancel":
		if len(response.Values) != 0 {
			return nil, "", fail
		}
		result, err := json.Marshal(map[string]string{"action": response.Action})
		return result, response.Action, err
	case "", "accept":
	default:
		return nil, "", fail
	}
	values := make(map[string]any, len(response.Values))
	for _, field := range request.Fields {
		value, found := response.Values[field.ID]
		if !found && field.Optional {
			continue
		}
		if !found || !boundedQuestionText(value, 2000) {
			return nil, "", fail
		}
		switch {
		case field.Boolean:
			if value != "true" && value != "false" {
				return nil, "", fail
			}
			values[field.ID] = value == "true"
		case field.Custom || slices.ContainsFunc(field.Options, func(option questionOption) bool { return option.Label == value }):
			values[field.ID] = value
		default:
			return nil, "", fail
		}
	}
	if len(values) != len(response.Values) {
		return nil, "", fail
	}
	result, err := json.Marshal(map[string]any{"action": "accept", "content": values})
	return result, "written", err
}

func (turn *promptTurn) openForm(message rpcMessage, interactive bool) error {
	if !turn.connection.nativeForms || len(message.ID) == 0 {
		return turn.connection.replyUnhandled(message)
	}
	if _, seen := turn.formIDs[string(message.ID)]; seen {
		return nil
	}
	request, valid := decodeACPForm(message.Params, turn.sessionID, turn.promptID)
	if !valid || !interactive || turn.cancelled || turn.form != nil || len(turn.pending) != 0 || len(turn.formIDs) >= 8 {
		return turn.connection.send(rpcMessage{ID: message.ID, Error: &rpcError{Code: -32602, Message: "Form unavailable"}})
	}
	if turn.formIDs == nil {
		turn.formIDs = make(map[string]struct{})
	}
	turn.formIDs[string(message.ID)] = struct{}{}
	duration := time.Duration(request.Timeout) * time.Second
	turn.form = &pendingNativeQuestion{questionRequest: request, rpcID: message.ID, expires: time.Now().Add(duration), timer: time.NewTimer(duration)}
	return turn.output.Encode(ChatEvent{Kind: "question", Question: &request})
}

func (turn *promptTurn) takeForm() *pendingNativeQuestion {
	form := turn.form
	turn.form = nil
	if form != nil {
		form.timer.Stop()
	}
	return form
}

func (turn *promptTurn) closeForm(status string, notifyProvider bool) error {
	form := turn.takeForm()
	if form == nil {
		return nil
	}
	if notifyProvider {
		if err := turn.connection.send(rpcMessage{ID: form.rpcID, Result: json.RawMessage(`{"action":"cancel"}`)}); err != nil {
			return err
		}
	}
	return turn.output.Encode(ChatEvent{Kind: "questionResult", Request: form.ID, Text: status})
}

func (turn *promptTurn) answerForm(response questionResponse) error {
	form := turn.form
	if form == nil || form.ID != response.ID {
		return nil
	}
	if !time.Now().Before(form.expires) {
		return turn.closeForm("expired", true)
	}
	body, status, err := form.acpAnswer(response)
	if err != nil || turn.cancelled || len(turn.pending) != 0 {
		return turn.closeForm("withdrawn", true)
	}
	turn.takeForm()
	if err := turn.connection.send(rpcMessage{ID: form.rpcID, Result: body}); err != nil {
		return err
	}
	return turn.output.Encode(ChatEvent{Kind: "questionResult", Request: form.ID, Text: status})
}
