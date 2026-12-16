package agents

import (
	"bytes"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestACPContractExchange(t *testing.T) {
	root := os.Getenv("AIDLC_CONTRACT_DIR")
	if root == "" {
		t.Skip("run scripts/verify_contracts.py for the cross-language exchange")
	}
	for _, action := range []string{"accept", "decline", "cancel", "disabled"} {
		t.Run(action, func(t *testing.T) {
			var wire, provider bytes.Buffer
			encoder := json.NewEncoder(&wire)
			turn := promptTurn{connection: &acpConnection{nativeForms: action != "disabled", stdin: discardWriteCloser{&provider}},
				sessionID: "session", promptID: "turn", output: encoder}
			defer turn.takeForm()
			for _, event := range []ChatEvent{
				{Kind: "ready", Provider: "claude", Transport: "acp", NativeQuestions: action != "disabled"},
				{Kind: "accepted", TurnID: "turn"},
			} {
				if err := encoder.Encode(event); err != nil {
					t.Fatal(err)
				}
			}
			request := rpcMessage{Method: "elicitation/create", ID: json.RawMessage("43"), Params: json.RawMessage(sampleForm)}
			if err := turn.update(request, true); err != nil {
				t.Fatal(err)
			}
			if action == "disabled" {
				if turn.form != nil || !strings.Contains(provider.String(), `"error"`) {
					t.Fatal("disabled forms must be rejected before reaching the interface")
				}
			} else if turn.form == nil {
				t.Fatal("production adapter did not open the ACP form")
			}
			t.Run("produce", func(t *testing.T) {
				if err := os.WriteFile(filepath.Join(root, "form-"+action+".jsonl"), wire.Bytes(), 0600); err != nil {
					t.Fatal(err)
				}
			})
			if action == "disabled" {
				return
			}
			t.Run("consume", func(t *testing.T) {
				commandBytes, err := os.ReadFile(filepath.Join(root, "form-command-"+action+".jsonl"))
				if err != nil {
					t.Fatal(err)
				}
				commands := readChatCommands(t.Context(), bytes.NewReader(commandBytes))
				command, ok := <-commands
				if !ok || command.err != nil || command.QuestionResponse == nil {
					t.Fatal("expected one Swift ACP response")
				}
				if _, extra := <-commands; extra {
					t.Fatal("unexpected duplicate ACP command")
				}
				// Each Go invocation opens a new provider request. Check the actual Swift
				// identity against the emitted bytes before binding that equivalent request.
				emitted, err := os.ReadFile(filepath.Join(root, "form-"+action+".jsonl"))
				if err != nil {
					t.Fatal(err)
				}
				var event ChatEvent
				lines := bytes.Split(bytes.TrimSuffix(emitted, []byte("\n")), []byte("\n"))
				if len(lines) != 3 || json.Unmarshal(lines[2], &event) != nil || event.Question == nil ||
					command.QuestionResponse.ID != event.Question.ID || command.QuestionResponse.Turn != event.Question.Turn {
					t.Fatal("Swift response has a mismatched form or turn ID")
				}
				turn.form.ID = event.Question.ID
				wire.Reset()
				if err := turn.answerForm(*command.QuestionResponse); err != nil {
					t.Fatal(err)
				}
				if err := os.WriteFile(filepath.Join(root, "form-rpc-"+action+".jsonl"), provider.Bytes(), 0600); err != nil {
					t.Fatal(err)
				}
				if err := os.WriteFile(filepath.Join(root, "form-result-"+action+".jsonl"), wire.Bytes(), 0600); err != nil {
					t.Fatal(err)
				}
			})
		})
	}
}

func TestChatCommandWireLimits(t *testing.T) {
	const limit = 256 * 1024
	for _, newline := range []string{"", "\n"} {
		for size := limit - 2; size <= limit+1; size++ {
			prefix, suffix := `{"text":"`, `"}`
			record := prefix + strings.Repeat("a", size-len(prefix)-len(suffix)) + suffix
			commands := readChatCommands(t.Context(), strings.NewReader(record+newline))
			command, ok := <-commands
			wantAccepted := size < limit
			if !ok || (command.err == nil) != wantAccepted {
				t.Errorf("bytes=%d LF=%t: expected accepted=%t, got err=%v", size, newline != "", wantAccepted, command.err)
			}
			if _, extra := <-commands; extra {
				t.Fatal("oversized frame yielded an extra command")
			}
		}
	}
	for _, frame := range []string{"\n", "{\"text\":\n"} {
		commands := readChatCommands(t.Context(), strings.NewReader(frame+"{\"text\":\"ignored\"}\n"))
		if command := <-commands; command.err == nil {
			t.Fatal("invalid wire frame did not return an error")
		}
		if _, extra := <-commands; extra {
			t.Fatal("invalid input must stop the reader")
		}
	}
	commands := readChatCommands(t.Context(), strings.NewReader("{\"future\":true,\"text\":\"Olá\"}"))
	if command := <-commands; command.err != nil || command.Text != "Olá" {
		t.Fatal("unexpected rejection of an additive command field")
	}
}
