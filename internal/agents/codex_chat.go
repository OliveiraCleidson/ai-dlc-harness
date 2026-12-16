package agents

import (
	"bytes"
	"context"
	"crypto/rand"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"time"

	"aidlc/internal/workflow"
)

const codexResumePrefix = "codex-app-server:"

func startCodex(ctx context.Context, env []string, executable string) (*acpConnection, error) {
	directory := os.TempDir()
	if project, ok := ctx.Value(turnScopeKey{}).(*coordinatorSession); ok {
		directory = project.store.Root()
	}
	connection, err := startAgentRPC(ctx, env, directory, executable, []string{"app-server", "--listen", "stdio://"}, true)
	if err != nil {
		return nil, err
	}
	startup, cancel := context.WithTimeout(ctx, 4*time.Second)
	defer cancel()
	if err := connection.call(startup, "initialize", map[string]any{
		"clientInfo":   map[string]string{"name": "aidlc-interface", "title": "AI DLC", "version": "0.1.0"},
		"capabilities": map[string]any{"optOutNotificationMethods": []string{"item/reasoning/textDelta"}},
	}, nil, nil); err != nil {
		connection.close()
		return nil, err
	}
	if err := connection.send(rpcMessage{Method: "initialized"}); err != nil {
		connection.close()
		return nil, err
	}
	return connection, nil
}

type codexModel struct {
	ID            string `json:"id"`
	Model         string `json:"model"`
	DisplayName   string `json:"displayName"`
	DefaultEffort string `json:"defaultReasoningEffort"`
	Efforts       []struct {
		Value string `json:"reasoningEffort"`
	} `json:"supportedReasoningEfforts"`
}

func runCodex(ctx context.Context, connection *acpConnection, workspace, resumeID string, input io.Reader, output io.Writer, profile *workflow.Profile) error {
	startup, cancel := context.WithTimeout(ctx, 25*time.Second)
	defer cancel()
	var thread struct {
		Thread struct {
			ID  string `json:"id"`
			CWD string `json:"cwd"`
		} `json:"thread"`
		CWD    string `json:"cwd"`
		Model  string `json:"model"`
		Effort string `json:"reasoningEffort"`
	}
	method := "thread/start"
	params := map[string]any{"approvalPolicy": "on-request", "sandbox": "workspace-write"}
	readOnly, _ := ctx.Value(readOnlyKey{}).(bool)
	project, _ := ctx.Value(turnScopeKey{}).(*coordinatorSession)
	externalSandbox := project != nil && len(project.protected) != 0
	if readOnly || externalSandbox {
		params["approvalPolicy"], params["sandbox"] = "never", "read-only"
	}
	if resumeID != "" {
		method = "thread/resume"
		params["threadId"] = resumeID
		params["excludeTurns"] = true
	} else {
		params["cwd"] = workspace
	}
	if err := connection.call(startup, method, params, &thread, nil); err != nil {
		if resumeID != "" {
			err = resumeError(err)
		}
		return fmt.Errorf("abrir conversa do Codex: %w", err)
	}
	if resumeID != "" && thread.Thread.ID != resumeID {
		return fmt.Errorf("%w: o Codex não confirmou a conversa solicitada", ErrResumeUnavailable)
	}
	if thread.Thread.ID == "" {
		return errors.New("o Codex não confirmou a conversa solicitada")
	}
	if workspace != "" && (resumeID != "" || project != nil) {
		directory := thread.CWD
		if !filepath.IsAbs(directory) {
			directory = thread.Thread.CWD
		}
		if directory != "" || resumeID != "" {
			resolved, err := filepath.EvalSymlinks(directory)
			if err != nil || resolved != workspace {
				return fmt.Errorf("%w: a conversa do Codex pertence a outra pasta", ErrResumeUnavailable)
			}
		}
	}
	for _, directory := range []string{thread.CWD, thread.Thread.CWD, workspace} {
		if filepath.IsAbs(directory) {
			connection.artifactWorkspace = directory
			break
		}
	}
	var available struct {
		Data []codexModel `json:"data"`
	}
	if err := connection.call(startup, "model/list", map[string]any{"limit": 100}, &available, nil); err != nil {
		var refused *rpcError
		if !errors.As(err, &refused) {
			return fmt.Errorf("obter modelos do Codex: %w", err)
		}
	}
	cancel()
	encoder := json.NewEncoder(output)
	settings := codexChatSettings(available.Data, thread.Model, thread.Effort)
	ready := settings.event("ready", "Sessão Codex aberta")
	ready.Provider = "codex"
	ready.Transport = "codex-app-server"
	ready.ResumeID = codexResumePrefix + thread.Thread.ID
	if profile != nil {
		ready.ProfileRevision = profile.Revision
	}
	if err := encoder.Encode(ready); err != nil {
		return err
	}
	inputContext, stop := context.WithCancel(ctx)
	defer stop()
	commands := chatCommands{input: readChatCommands(inputContext, input)}
	for {
		command, ok := commands.next(ctx, connection, connection.replyUnhandled)
		if !ok {
			return ctx.Err()
		}
		if command.err != nil {
			return command.err
		}
		if command.Model != "" || command.Control != "" {
			label := ""
			if slices.ContainsFunc(settings.model.Choices, func(option modelChoice) bool { return option.Value == command.Model }) {
				settings = codexChatSettings(available.Data, command.Model, "")
			} else if command.Control == "effort" && len(settings.controls) != 0 &&
				slices.ContainsFunc(settings.controls[0].Choices, func(option modelChoice) bool { return option.Value == command.Value }) {
				settings.controls[0].Current = command.Value
			} else {
				label = "Esta opção não está disponível no Codex."
			}
			if err := encoder.Encode(settings.event("modelResult", label)); err != nil {
				return err
			}
		} else if strings.TrimSpace(command.Text) != "" {
			if err := beginCoordinatorTurn(ctx, command); err != nil {
				if err := encoder.Encode(ChatEvent{Kind: "done", Text: "failed", Detail: err.Error()}); err != nil {
					return err
				}
				continue
			}
			text := command.Text
			if profile != nil {
				text = profile.TurnPrompt(text)
			}
			turn := codexTurn{connection: connection, output: encoder, threadID: thread.Thread.ID,
				phases: make(map[string]string), permissions: make(map[string]codexPermission),
				readOnly: readOnly || externalSandbox, externallySandboxed: externalSandbox}
			if err := turn.run(ctx, settings, text, &commands); err != nil {
				return fmt.Errorf("turno do Codex: %w", err)
			}
		}
	}
}

func codexChatSettings(models []codexModel, current, effort string) chatSettings {
	settings := chatSettings{model: chatSelect{ID: "model", Category: "model", Name: "Modelo", Current: current}}
	for _, item := range models {
		value := item.Model
		if value == "" {
			value = item.ID
		}
		if value == "" {
			continue
		}
		label := item.DisplayName
		if label == "" {
			label = value
		}
		settings.model.Choices = append(settings.model.Choices, modelChoice{Value: value, Name: label})
		if value != current || len(item.Efforts) == 0 {
			continue
		}
		selected := chatSelect{ID: "effort", Category: "thought_level", Name: "Esforço", Current: effort}
		if selected.Current == "" {
			selected.Current = item.DefaultEffort
		}
		for _, option := range item.Efforts {
			selected.Choices = append(selected.Choices, modelChoice{Value: option.Value, Name: option.Value})
		}
		settings.controls = []chatSelect{selected}
	}
	return settings
}

type codexPermission struct {
	id      json.RawMessage
	choices []permissionOption
}

type codexTurn struct {
	readOnly            bool
	externallySandboxed bool
	connection          *acpConnection
	output              *json.Encoder
	threadID            string
	turnID              string
	phases              map[string]string
	permissions         map[string]codexPermission
	commandBytes        map[string]int
	cancelled           bool
}

func (turn *codexTurn) run(ctx context.Context, settings chatSettings, text string, commands *chatCommands) error {
	ctx, cancel := context.WithTimeout(ctx, 5*time.Minute)
	defer cancel()
	cancelWrite := context.AfterFunc(ctx, func() { _ = turn.connection.stdin.Close() })
	defer cancelWrite()
	params := map[string]any{"threadId": turn.threadID, "input": []map[string]any{
		{"type": "text", "text": text, "text_elements": []any{}},
	}}
	if turn.externallySandboxed {
		// The App Server and its children already inherit the host's write restrictions.
		// A second Seatbelt sandbox cannot be applied inside the first on macOS.
		params["sandboxPolicy"] = map[string]string{"type": "externalSandbox", "networkAccess": "enabled"}
	}
	if settings.model.Current != "" {
		params["model"] = settings.model.Current
	}
	if len(settings.controls) != 0 && settings.controls[0].Current != "" {
		params["effort"] = settings.controls[0].Current
	}
	id, err := turn.connection.request("turn/start", params)
	if err != nil {
		return err
	}
	var interruptDeadline <-chan time.Time
	canAsk := true
	for {
		if turn.cancelled && turn.turnID != "" && interruptDeadline == nil {
			if _, err := turn.connection.request("turn/interrupt", map[string]string{"threadId": turn.threadID, "turnId": turn.turnID}); err != nil {
				return err
			}
			interruptDeadline = time.After(12 * time.Second)
		}
		select {
		case <-ctx.Done():
			if errors.Is(ctx.Err(), context.DeadlineExceeded) {
				return ErrTurnTimeout
			}
			return ctx.Err()
		case <-interruptDeadline:
			return ErrStopUnconfirmed
		case msg, ok := <-turn.connection.inbox:
			if !ok {
				return turn.connection.disconnected()
			}
			if msg.Method == "" {
				if string(msg.ID) == string(id) {
					if msg.Error != nil {
						detail := fmt.Sprintf("O Codex recusou o início do turno (código %d).", msg.Error.Code)
						return turn.output.Encode(ChatEvent{Kind: "done", Text: "failed", Detail: detail})
					}
					var started struct {
						Turn struct {
							ID string `json:"id"`
						} `json:"turn"`
					}
					if err := json.Unmarshal(msg.Result, &started); err != nil {
						return err
					}
					turn.setID(started.Turn.ID)
					if started.Turn.ID != "" {
						if err := turn.output.Encode(ChatEvent{Kind: "accepted"}); err != nil {
							return err
						}
					}
				}
			} else if len(msg.ID) != 0 {
				if err := turn.request(msg, canAsk); err != nil {
					return err
				}
			} else if done, err := turn.notification(msg); err != nil || done {
				return err
			}
		case command, ok := <-commands.input:
			if !ok {
				commands.input = nil
				canAsk = false
				for token := range turn.permissions {
					if err := turn.answer(token, "cancel"); err != nil {
						return err
					}
				}
				continue
			}
			if command.err != nil {
				return command.err
			}
			switch {
			case command.Cancel:
				turn.cancelled = true
				for token := range turn.permissions {
					if err := turn.answer(token, "cancel"); err != nil {
						return err
					}
				}
			case command.Permission != "":
				if err := turn.answer(command.Permission, command.Option); err != nil {
					return err
				}
			default:
				if err := commands.enqueue(command); err != nil {
					return err
				}
			}
		}
	}
}

func (turn *codexTurn) setID(id string) {
	if turn.turnID == "" && id != "" {
		turn.turnID = id
	}
}

func (turn *codexTurn) request(msg rpcMessage, canAsk bool) error {
	if msg.Method != "item/commandExecution/requestApproval" && msg.Method != "item/fileChange/requestApproval" {
		return turn.connection.replyUnhandled(msg)
	}
	var request struct {
		ThreadID string `json:"threadId"`
		TurnID   string `json:"turnId"`
		ItemID   string `json:"itemId"`
		Command  string `json:"command"`
		Reason   string `json:"reason"`
		Network  *struct {
			Host string `json:"host"`
		} `json:"networkApprovalContext"`
		AvailableDecisions []json.RawMessage `json:"availableDecisions"`
	}
	if json.Unmarshal(msg.Params, &request) != nil || !canAsk || turn.readOnly || turn.cancelled || request.ThreadID != turn.threadID ||
		request.ItemID == "" || request.TurnID == "" || turn.turnID != "" && turn.turnID != request.TurnID {
		return turn.connection.send(rpcMessage{ID: msg.ID, Result: json.RawMessage(`{"decision":"cancel"}`)})
	}
	turn.setID(request.TurnID)
	choices := []permissionOption{
		{ID: "accept", Name: "Permitir uma vez", Kind: "allow_once"},
		{ID: "acceptForSession", Name: "Permitir na sessão", Kind: "allow_always"},
		{ID: "decline", Name: "Recusar", Kind: "reject_once"},
	}
	if request.AvailableDecisions != nil {
		choices = slices.DeleteFunc(choices, func(option permissionOption) bool {
			return !slices.ContainsFunc(request.AvailableDecisions, func(decision json.RawMessage) bool {
				var value string
				return json.Unmarshal(decision, &value) == nil && value == option.ID
			})
		})
	}
	if len(choices) == 0 {
		return turn.connection.send(rpcMessage{ID: msg.ID, Result: json.RawMessage(`{"decision":"cancel"}`)})
	}
	title, details := "Autorizar alterações de arquivos", request.Reason
	if msg.Method == "item/commandExecution/requestApproval" {
		title = "Autorizar execução de comando"
		details = strings.TrimSpace(request.Command + "\n" + request.Reason)
	}
	if request.Network != nil {
		title, details = "Autorizar acesso à rede", request.Network.Host
	}
	token := rand.Text()
	turn.permissions[token] = codexPermission{id: msg.ID, choices: choices}
	return turn.output.Encode(ChatEvent{Kind: "permission", Permission: &chatPermission{
		Request: token, Tool: chatTool{ID: request.ItemID, Title: title, Status: "pending"},
		Options: choices, Details: details,
	}})
}

func (turn *codexTurn) answer(token, selection string) error {
	pending, exists := turn.permissions[token]
	if !exists {
		return nil
	}
	if !slices.ContainsFunc(pending.choices, func(option permissionOption) bool { return option.ID == selection }) {
		selection = "cancel"
	}
	delete(turn.permissions, token)
	result, err := json.Marshal(map[string]string{"decision": selection})
	if err != nil {
		return err
	}
	if err := turn.connection.send(rpcMessage{ID: pending.id, Result: result}); err != nil {
		return err
	}
	return turn.output.Encode(ChatEvent{Kind: "permissionResolved", Request: token})
}

func (turn *codexTurn) notification(msg rpcMessage) (bool, error) {
	var event struct {
		ThreadID  string          `json:"threadId"`
		TurnID    string          `json:"turnId"`
		ItemID    string          `json:"itemId"`
		Delta     string          `json:"delta"`
		RequestID json.RawMessage `json:"requestId"`
		Turn      struct {
			ID     string `json:"id"`
			Status string `json:"status"`
		} `json:"turn"`
		Item struct {
			ID               string  `json:"id"`
			Type             string  `json:"type"`
			Phase            string  `json:"phase"`
			Text             string  `json:"text"`
			SavedPath        string  `json:"savedPath"`
			Result           string  `json:"result"`
			Status           string  `json:"status"`
			Command          string  `json:"command"`
			AggregatedOutput *string `json:"aggregatedOutput"`
			ExitCode         *int    `json:"exitCode"`
			Failure          *struct {
				Type string `json:"type"`
			} `json:"failure"`
		} `json:"item"`
	}
	if json.Unmarshal(msg.Params, &event) != nil || event.ThreadID != turn.threadID {
		return false, nil
	}
	if msg.Method == "serverRequest/resolved" {
		for token, pending := range turn.permissions {
			if bytes.Equal(pending.id, event.RequestID) {
				delete(turn.permissions, token)
				return false, turn.output.Encode(ChatEvent{Kind: "permissionResolved", Request: token})
			}
		}
		return false, nil
	}
	eventID := event.TurnID
	if eventID == "" {
		eventID = event.Turn.ID
	}
	if eventID == "" || turn.turnID != "" && turn.turnID != eventID {
		return false, nil
	}
	turn.setID(eventID)
	switch msg.Method {
	case "turn/completed":
		status := "end_turn"
		detail := ""
		switch event.Turn.Status {
		case "interrupted":
			status = "cancelled"
		case "completed":
		default:
			status, detail = "failed", "O Codex terminou o turno com erro."
		}
		return true, turn.output.Encode(ChatEvent{Kind: "done", Text: status, Detail: detail})
	case "item/agentMessage/delta":
		if phase, ok := turn.phases[event.ItemID]; ok {
			return false, turn.text(event.ItemID, phase, event.Delta, false)
		}
	case "item/commandExecution/outputDelta":
		if used, ok := turn.commandBytes[event.ItemID]; ok && used <= codexCommandOutputLimit && event.Delta != "" {
			remaining := codexCommandOutputLimit - used
			turn.commandBytes[event.ItemID] = used + min(len(event.Delta), remaining+1)
			text := boundedCodexOutput(event.Delta, remaining)
			return false, turn.output.Encode(ChatEvent{Kind: "toolOutput", ItemID: event.ItemID, Text: text})
		}
	case "item/started", "item/completed":
		item := event.Item
		if item.ID == "" {
			return false, nil
		}
		completed := msg.Method == "item/completed"
		if item.Type == "agentMessage" {
			if completed {
				if item.Phase == "" {
					item.Phase = turn.phases[item.ID]
				}
				return false, turn.text(item.ID, item.Phase, item.Text, true)
			}
			turn.phases[item.ID] = item.Phase
			return false, nil
		}
		title := codexItemTitle(item.Type)
		if title == "" {
			return false, nil
		}
		status := "in_progress"
		if completed {
			status = "completed"
			if item.Status == "failed" || item.Status == "declined" {
				status = "failed"
			}
		}
		tool := chatTool{ID: item.ID, Title: title, Status: status}
		if item.Command != "" {
			tool.Content = []toolContent{{Type: "content", Content: &agentText{Type: "text", Text: item.Command}}}
		}
		if item.Type == "commandExecution" {
			if !completed {
				if turn.commandBytes == nil {
					turn.commandBytes = make(map[string]int)
				}
				turn.commandBytes[item.ID] = 0
			} else {
				delete(turn.commandBytes, item.ID)
				if item.AggregatedOutput != nil {
					output := boundedCodexOutput(*item.AggregatedOutput, codexCommandOutputLimit)
					tool.Output = &output
				}
				if item.ExitCode != nil && *item.ExitCode != 0 {
					tool.Status = "failed"
					tool.Content = append(tool.Content, toolText(fmt.Sprintf("Código de saída: %d", *item.ExitCode))...)
				}
			}
		}
		if item.Type == "imageGeneration" && completed {
			if item.Status == "failed" || item.Failure != nil {
				tool.Status = "failed"
				label := "O Codex não concluiu a geração da imagem."
				if item.Failure != nil && item.Failure.Type == "usageLimitExceeded" {
					label = "O Codex atingiu o limite de geração de imagens."
				}
				tool.Content = toolText(label)
			} else if item.Status == "completed" {
				artifact, err := turn.connection.storeImage(imageContent{URI: item.SavedPath, Data: item.Result})
				if err != nil {
					tool.Status = "preview_unavailable"
					tool.Content = toolText(err.Error())
				} else {
					if err := turn.output.Encode(ChatEvent{Kind: "tool", Tool: &tool}); err != nil {
						return false, err
					}
					return false, turn.output.Encode(ChatEvent{Kind: "artifact", ItemID: item.ID, Artifact: &artifact})
				}
			} else {
				tool.Status = "preview_unavailable"
				tool.Content = toolText("O Codex terminou a operação sem disponibilizar uma prévia.")
			}
		}
		if err := turn.output.Encode(ChatEvent{Kind: "tool", Tool: &tool}); err != nil {
			return false, err
		}
	}
	return false, nil
}

const codexCommandOutputLimit = 8 * 1024

func boundedCodexOutput(text string, limit int) string {
	if len(text) <= limit {
		return text
	}
	return strings.ToValidUTF8(text[:limit], "") + "\n… Saída limitada a 8 KiB."
}

func toolText(text string) []toolContent {
	return []toolContent{{Type: "content", Content: &agentText{Type: "text", Text: text}}}
}

func (turn *codexTurn) text(id, phase, text string, replace bool) error {
	if text == "" && !replace {
		return nil
	}
	kind := "text"
	if phase == "commentary" {
		kind = "progress"
	}
	return turn.output.Encode(ChatEvent{Kind: kind, Text: text, ItemID: id, Replace: replace})
}

func codexItemTitle(kind string) string {
	switch kind {
	case "commandExecution":
		return "Executar comando"
	case "fileChange":
		return "Alterar arquivos"
	case "imageGeneration":
		return "Gerar imagem"
	case "imageView":
		return "Visualizar imagem"
	case "webSearch":
		return "Pesquisar na web"
	case "plan":
		return "Atualizar plano"
	case "mcpToolCall", "dynamicToolCall", "collabToolCall", "collabAgentToolCall":
		return "Usar ferramenta"
	default:
		return ""
	}
}
