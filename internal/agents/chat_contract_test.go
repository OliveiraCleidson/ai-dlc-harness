package agents

import (
	"bytes"
	"encoding/json"
	"os"
	"path/filepath"
	"testing"
	"time"
)

// These subtests run on opposite sides of the Swift executable, using a fresh handoff directory.
func TestChatContractExchange(t *testing.T) {
	root := os.Getenv("AIDLC_CONTRACT_DIR")
	if root == "" {
		t.Skip("run scripts/verify_contracts.py for the cross-language exchange")
	}
	data, err := os.ReadFile("../../apps/macos/tests/Presentation/Contracts/question-v1.json")
	if err != nil {
		t.Fatal(err)
	}
	var fixture struct{ Request questionRequest }
	if err := json.Unmarshal(data, &fixture); err != nil || !fixture.Request.valid() {
		t.Fatalf("FA34 chat.question.v1 $.question: invalid source fixture: %v", err)
	}

	writeEvents := func(name string, events ...ChatEvent) {
		t.Helper()
		var wire bytes.Buffer
		encoder := json.NewEncoder(&wire)
		for _, event := range events {
			if err := encoder.Encode(event); err != nil {
				t.Fatal(err)
			}
		}
		if err := os.WriteFile(filepath.Join(root, name), wire.Bytes(), 0600); err != nil {
			t.Fatal(err)
		}
	}
	t.Run("produce", func(t *testing.T) {
		ready := ChatEvent{Kind: "ready", Provider: "codex", Transport: "codex-app-server", NativeQuestions: true}
		accepted := ChatEvent{Kind: "accepted", TurnID: fixture.Request.Turn}
		question := ChatEvent{Kind: "question", Question: &fixture.Request}
		writeEvents("events.jsonl", ready, accepted, question)
		ready.NativeQuestions = false
		writeEvents("no-capability.jsonl", ready, accepted, question)
	})
	t.Run("consume", func(t *testing.T) {
		wire, err := os.ReadFile(filepath.Join(root, "command.jsonl"))
		if err != nil {
			t.Fatal(err)
		}
		commands := readChatCommands(t.Context(), bytes.NewReader(wire))
		command, ok := <-commands
		if !ok || command.err != nil || command.QuestionResponse == nil {
			t.Fatal("FA34 chat.question.v1 Swift → Go $.questionResponse: expected exactly one response, received no valid command")
		}
		if _, extra := <-commands; extra {
			t.Fatal("FA34 chat.question.v1 Swift → Go: extra command")
		}
		var rpc, events bytes.Buffer
		connection := &acpConnection{native: true, stdin: discardWriteCloser{&rpc}}
		turn := codexTurn{connection: connection, output: json.NewEncoder(&events), threadID: "thread",
			confirmedTurn: fixture.Request.Turn, nativeQuestions: true}
		defer turn.takeQuestion()
		turn.pendingQuestion = &pendingNativeQuestion{questionRequest: fixture.Request,
			rpcID: json.RawMessage(`"isolated-rpc"`), timer: time.NewTimer(time.Minute),
			expires: time.Now().Add(time.Minute)}
		if err := turn.answerQuestion(*command.QuestionResponse); err != nil || rpc.Len() == 0 {
			t.Fatalf("FA34 chat.question.v1 Swift → Go: expected provider response: %v", err)
		}
		var providerResponse rpcMessage
		if err := json.Unmarshal(rpc.Bytes(), &providerResponse); err != nil {
			t.Fatalf("FA34 chat.question.v1 Go → provider: expected exactly one RPC response: %v", err)
		}
		if providerResponse.Error != nil || len(providerResponse.Result) == 0 {
			t.Fatalf("FA34 chat.question.v1 Swift → Go $.questionResponse.turn: expected turn %q, received %q, 0 accepted provider responses",
				fixture.Request.Turn, command.QuestionResponse.Turn)
		}
		if err := json.NewEncoder(&events).Encode(ChatEvent{Kind: "done", Text: "end_turn"}); err != nil {
			t.Fatal(err)
		}
		for name, data := range map[string][]byte{"rpc.jsonl": rpc.Bytes(), "result.jsonl": events.Bytes()} {
			if err := os.WriteFile(filepath.Join(root, name), data, 0600); err != nil {
				t.Fatal(err)
			}
		}
	})
}
