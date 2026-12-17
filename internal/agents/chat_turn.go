package agents

import (
	"bytes"
	"context"
	"crypto/rand"
	"encoding/json"
	"errors"
	"path/filepath"
	"slices"
	"strings"
	"time"
)

type chatTool struct {
	ID      string        `json:"toolCallId"`
	Title   string        `json:"title,omitempty"`
	Kind    string        `json:"kind,omitempty"`
	Status  string        `json:"status,omitempty"`
	Content []toolContent `json:"content"`
	Output  *string       `json:"output,omitempty"`
}

type toolContent struct {
	Type    string     `json:"type"`
	Content *agentText `json:"content,omitempty"`
	Path    string     `json:"path,omitempty"`
	OldText *string    `json:"oldText,omitempty"`
	NewText *string    `json:"newText,omitempty"`
}

type agentText struct {
	Type     string `json:"type"`
	Text     string `json:"text"`
	Data     string `json:"data,omitempty"`
	URI      string `json:"uri,omitempty"`
	MimeType string `json:"mimeType,omitempty"`
}

func (block agentText) isImage() bool {
	return block.Type == "image" || block.Type == "resource_link" &&
		(strings.HasPrefix(block.MimeType, "image/") || slices.Contains([]string{".png", ".gif", ".jpg", ".jpeg"}, strings.ToLower(filepath.Ext(block.URI))))
}

type permissionOption struct {
	ID   string `json:"optionId"`
	Name string `json:"name"`
	Kind string `json:"kind"`
}

type chatPermission struct {
	Request string             `json:"request"`
	Tool    chatTool           `json:"toolCall"`
	Options []permissionOption `json:"options"`
	Details string             `json:"details,omitempty"`
}

type pendingPermission struct {
	chatPermission
	rpcID json.RawMessage
}

var (
	ErrTurnTimeout     = errors.New("o agente não concluiu a resposta em 5 minutos")
	ErrStopUnconfirmed = errors.New("o agente não confirmou a interrupção")
)

type promptTurn struct {
	connection *acpConnection
	output     *json.Encoder
	settings   *chatSettings
	sessionID  string
	pending    map[string]pendingPermission
	cancelled  bool
	readOnly   bool
	provider   string
	promptID   string
	form       *pendingNativeQuestion
	formIDs    map[string]struct{}
}

func sendPrompt(ctx context.Context, connection *acpConnection, output *json.Encoder, settings *chatSettings,
	sessionID, text string, commands *chatCommands, images ...map[string]string) (failure error) {
	defer func() { failure = diagnosticPhase(failure, "session/prompt", connection) }()
	ctx, cancel := context.WithTimeout(ctx, chatTurnLimit)
	defer cancel()
	stopTimeout := context.AfterFunc(ctx, func() { _ = connection.stdin.Close() })
	defer stopTimeout()
	blocks := append([]map[string]string{{"type": "text", "text": text}}, images...)
	id, err := connection.request("session/prompt", map[string]any{"sessionId": sessionID, "prompt": blocks})
	if err != nil {
		return err
	}
	if err := output.Encode(ChatEvent{Kind: "diagnostic", Detail: "agent_request_written",
		Diagnostic: &ChatDiagnostic{Phase: "session/prompt"}}); err != nil {
		return err
	}

	turn := promptTurn{connection: connection, output: output, settings: settings, sessionID: sessionID,
		pending: make(map[string]pendingPermission), promptID: rand.Text()}
	defer turn.takeForm()
	if connection.nativeForms {
		if err := output.Encode(ChatEvent{Kind: "accepted", TurnID: turn.promptID}); err != nil {
			return err
		}
	}
	session, _ := ctx.Value(turnScopeKey{}).(*coordinatorSession)
	if session != nil {
		turn.readOnly = session.role == consultation
		turn.provider = session.provider
	}
	var cancelTimer *time.Timer
	var cancelDeadline <-chan time.Time
	defer func() {
		if cancelTimer != nil {
			cancelTimer.Stop()
		}
	}()
	for {
		var formDeadline <-chan time.Time
		if turn.form != nil {
			formDeadline = turn.form.timer.C
		}
		select {
		case <-formDeadline:
			if err := turn.closeForm("expired", true); err != nil {
				return err
			}
		case <-ctx.Done():
			if errors.Is(ctx.Err(), context.DeadlineExceeded) {
				return ErrTurnTimeout
			}
			return ctx.Err()
		case <-cancelDeadline:
			return ErrStopUnconfirmed
		case command, ok := <-commands.input:
			switch {
			case !ok:
				commands.input = nil
				if err := turn.closeForm("withdrawn", true); err != nil {
					return err
				}
				if err := turn.dismissPermissions(); err != nil {
					return err
				}
			case command.err != nil:
				return command.err
			case command.QuestionResponse != nil:
				if err := turn.answerForm(*command.QuestionResponse); err != nil {
					return err
				}
			case command.Cancel:
				if !turn.cancelled {
					if err := turn.stop(); err != nil {
						return err
					}
					cancelTimer = time.NewTimer(12 * time.Second)
					cancelDeadline = cancelTimer.C
				}
			case command.Permission != "":
				if err := turn.answer(command.Permission, command.Option); err != nil {
					return err
				}
			case command.SteerTurn != "":
				if err := output.Encode(ChatEvent{Kind: "steerResult", Request: command.DeliveryRequest, Text: "Este agente não aceita orientação durante um turno."}); err != nil {
					return err
				}
			default:
				if err := commands.enqueue(command); err != nil {
					return err
				}
			}
		case message, ok := <-connection.inbox:
			if !ok {
				return connection.disconnected()
			}
			if message.Method != "" {
				if err := turn.update(message, commands.input != nil); err != nil {
					return err
				}
				continue
			}
			if string(message.ID) != string(id) {
				continue
			}
			if err := turn.dismissPermissions(); err != nil {
				return err
			}
			if err := turn.closeForm("withdrawn", false); err != nil {
				return err
			}
			if message.Error != nil {
				return message.Error
			}
			var result struct {
				StopReason string `json:"stopReason"`
			}
			if err := json.Unmarshal(message.Result, &result); err != nil {
				return err
			}
			return output.Encode(ChatEvent{Kind: "done", Text: result.StopReason})
		}
	}
}

func (turn *promptTurn) stop() error {
	turn.cancelled = true
	if err := turn.closeForm("withdrawn", true); err != nil {
		return err
	}
	params, err := json.Marshal(map[string]string{"sessionId": turn.sessionID})
	if err != nil {
		return err
	}
	if err := turn.connection.send(rpcMessage{Method: "session/cancel", Params: params}); err != nil {
		return err
	}
	return turn.dismissPermissions()
}

func (turn *promptTurn) dismissPermissions() error {
	for id := range turn.pending {
		if err := turn.answer(id, ""); err != nil {
			return err
		}
	}
	return nil
}

func (turn *promptTurn) answer(id, option string) error {
	request, ok := turn.pending[id]
	if !ok {
		return nil
	}
	outcome := map[string]string{"outcome": "cancelled"}
	if option != "" {
		if !slices.ContainsFunc(request.Options, func(choice permissionOption) bool { return choice.ID == option }) {
			return nil
		}
		outcome = map[string]string{"outcome": "selected", "optionId": option}
	}
	result, err := json.Marshal(map[string]any{"outcome": outcome})
	if err != nil {
		return err
	}
	if err := turn.connection.send(rpcMessage{ID: request.rpcID, Result: result}); err != nil {
		return err
	}
	delete(turn.pending, id)
	return turn.output.Encode(ChatEvent{Kind: "permissionResolved", Request: id})
}

type slashCommand struct {
	Name        string `json:"name"`
	Description string `json:"description"`
}

func availableCommands(message rpcMessage, sessionID string) (ChatEvent, bool) {
	if message.Method != "session/update" {
		return ChatEvent{}, false
	}
	var update struct {
		SessionID string `json:"sessionId"`
		Update    struct {
			Kind     string         `json:"sessionUpdate"`
			Commands []slashCommand `json:"availableCommands"`
		} `json:"update"`
	}
	if json.Unmarshal(message.Params, &update) != nil || update.SessionID == "" ||
		(sessionID != "" && update.SessionID != sessionID) || update.Update.Kind != "available_commands_update" {
		return ChatEvent{}, false
	}
	return ChatEvent{Kind: "commands", Commands: update.Update.Commands}, true
}

func (turn *promptTurn) update(message rpcMessage, interactive bool) error {
	if message.Method == "elicitation/create" {
		return turn.openForm(message, interactive)
	}
	if message.Method == "$/cancel_request" && turn.form != nil {
		var cancel struct {
			ID json.RawMessage `json:"requestId"`
		}
		if json.Unmarshal(message.Params, &cancel) == nil && bytes.Equal(cancel.ID, turn.form.rpcID) {
			return turn.closeForm("withdrawn", false)
		}
	}
	if message.Method == "session/request_permission" {
		var request struct {
			SessionID string `json:"sessionId"`
			chatPermission
			Meta struct {
				Kiro struct {
					Consent struct {
						Capability string `json:"capability"`
					} `json:"consent"`
				} `json:"kiro"`
			} `json:"_meta"`
		}
		if err := json.Unmarshal(message.Params, &request); err != nil {
			return turn.connection.replyUnhandled(message)
		}
		if turn.readOnly {
			request.Tool.Kind = consultationToolKind(turn.provider, request.Tool.Kind, request.Meta.Kiro.Consent.Capability)
			if request.Tool.Kind == "read" || request.Tool.Kind == "search" {
				request.Options = slices.DeleteFunc(request.Options, func(option permissionOption) bool {
					return option.Kind != "allow_once" && option.Kind != "reject_once"
				})
			} else {
				request.Options = nil
			}
		}
		if !interactive || turn.cancelled ||
			request.SessionID != turn.sessionID || request.Tool.ID == "" || len(request.Options) == 0 {
			if err := turn.connection.replyUnhandled(message); err != nil {
				return err
			}
			return turn.output.Encode(ChatEvent{Kind: "notice", Text: "Pedido de permissão cancelado nesta conversa."})
		}
		if len(message.ID) == 0 {
			return nil
		}
		var details struct {
			ToolCall struct {
				Input json.RawMessage `json:"rawInput"`
			} `json:"toolCall"`
		}
		if json.Unmarshal(message.Params, &details) == nil && len(details.ToolCall.Input) > 0 &&
			!bytes.Equal(details.ToolCall.Input, []byte("null")) {
			var formatted bytes.Buffer
			if json.Indent(&formatted, details.ToolCall.Input, "", "  ") == nil {
				info := []rune(formatted.String())
				if len(info) > 8_000 {
					info = append(info[:8_000], '…')
				}
				request.Details = strings.TrimSpace(string(info))
			}
		}
		for _, pending := range turn.pending {
			if bytes.Equal(pending.rpcID, message.ID) {
				return nil
			}
		}
		request.Request = rand.Text()
		turn.pending[request.Request] = pendingPermission{chatPermission: request.chatPermission, rpcID: message.ID}
		return turn.output.Encode(ChatEvent{Kind: "permission", Permission: &request.chatPermission})
	}
	if message.Method != "session/update" || len(message.ID) != 0 {
		return turn.connection.replyUnhandled(message)
	}
	var update struct {
		SessionID string          `json:"sessionId"`
		Raw       json.RawMessage `json:"update"`
	}
	if json.Unmarshal(message.Params, &update) != nil || update.SessionID != turn.sessionID {
		return nil
	}
	// Tool updates use an array for content, while message chunks use an object.
	var kind struct {
		Value string `json:"sessionUpdate"`
	}
	if json.Unmarshal(update.Raw, &kind) != nil {
		return nil
	}
	switch kind.Value {
	case "available_commands_update":
		if event, ok := availableCommands(message, turn.sessionID); ok && !turn.settings.fixedMode {
			return turn.output.Encode(event)
		}
	case "tool_call", "tool_call_update":
		var updateTool struct {
			chatTool
			RawOutput json.RawMessage `json:"rawOutput"`
		}
		if json.Unmarshal(update.Raw, &updateTool) == nil && updateTool.ID != "" {
			tool := updateTool.chatTool
			var images []imageContent
			tool.Content = slices.DeleteFunc(tool.Content, func(output toolContent) bool {
				if output.Content == nil {
					return false
				}
				if output.Content.isImage() {
					images = append(images, imageContent{Data: output.Content.Data, URI: output.Content.URI})
					return true
				}
				output.Content.Data = ""
				return false
			})
			if len(images) == 0 && tool.Status == "completed" {
				var result struct {
					SavedPath string `json:"savedPath"`
				}
				// Providers can also send text or arrays here. Only an object with a path is relevant to image previews.
				if json.Unmarshal(updateTool.RawOutput, &result) == nil && result.SavedPath != "" {
					images = append(images, imageContent{URI: result.SavedPath})
				}
			}
			if err := turn.output.Encode(ChatEvent{Kind: "tool", Tool: &tool}); err != nil {
				return err
			}
			for _, image := range images {
				if err := publishChatImage(turn.connection, turn.output, image); err != nil {
					return err
				}
			}
		}
	case "agent_message_chunk":
		var chunk struct {
			Content   agentText `json:"content"`
			MessageID string    `json:"messageId"`
			Meta      struct {
				JetBrains struct {
					Air struct {
						Phase string `json:"phase"`
					} `json:"air"`
				} `json:"jetbrains"`
			} `json:"_meta"`
		}
		if json.Unmarshal(update.Raw, &chunk) == nil {
			if chunk.Content.Type == "text" {
				kind := "text"
				if chunk.Meta.JetBrains.Air.Phase == "commentary" {
					kind = "progress"
				}
				return turn.output.Encode(ChatEvent{Kind: kind, Text: chunk.Content.Text, ItemID: chunk.MessageID})
			}
			if chunk.Content.isImage() {
				return publishChatImage(turn.connection, turn.output, imageContent{Data: chunk.Content.Data, URI: chunk.Content.URI})
			}
		}
	case "config_option_update":
		var options struct {
			Values []json.RawMessage `json:"configOptions"`
		}
		if json.Unmarshal(update.Raw, &options) == nil && options.Values != nil {
			oldModel := turn.settings.model.Current
			turn.settings.update(options.Values)
			if err := turn.output.Encode(turn.settings.event("models", "")); err != nil {
				return err
			}
			if oldModel != turn.settings.model.Current && turn.settings.context != nil {
				return turn.settings.context.clear(turn.settings.model.Current)
			}
		}
	case "usage_update":
		if turn.settings.context != nil {
			return turn.settings.context.acp(update.Raw, turn.settings.model.Current)
		}
	}
	return nil
}

func consultationToolKind(provider, kind, kiroCapability string) string {
	// Kiro reports file reads in the consent extension and omits ACP's kind.
	if provider == "kiro" && kind == "" && kiroCapability == "fs_read" {
		return "read"
	}
	return kind
}

func publishChatImage(connection *acpConnection, output *json.Encoder, source imageContent) error {
	artifact, err := connection.storeImage(source)
	if err != nil {
		return output.Encode(ChatEvent{Kind: "notice", Text: err.Error()})
	}
	return output.Encode(ChatEvent{Kind: "artifact", Artifact: &artifact})
}
