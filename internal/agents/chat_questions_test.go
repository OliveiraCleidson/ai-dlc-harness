package agents

import (
	"bytes"
	"encoding/json"
	"io"
	"os"
	"strings"
	"testing"
	"time"
)

func TestNativeQuestionContract(t *testing.T) {
	data, err := os.ReadFile("../../apps/macos/tests/Presentation/Contracts/question-v1.json")
	if err != nil {
		t.Fatal(err)
	}
	var fixture struct {
		Request  questionRequest
		Response questionResponse
		Cases    []struct {
			Name   string
			Values map[string]string
		}
	}
	if err := json.Unmarshal(data, &fixture); err != nil || !fixture.Request.valid() {
		t.Fatalf("invalid fixture: %v", err)
	}
	payload, err := fixture.Request.answer(fixture.Response)
	if err != nil || string(payload) != `{"answers":{"format":{"answers":["Curto"]},"notes":{"answers":["Resumo"]}}}` {
		t.Fatalf("unexpected provider response: %s %v", payload, err)
	}
	for _, invalid := range fixture.Cases {
		response := fixture.Response
		response.Values = invalid.Values
		if _, err := fixture.Request.answer(response); err == nil {
			t.Fatalf("accepted invalid case %s", invalid.Name)
		}
	}
	stale := fixture.Response
	stale.Turn = "other"
	if _, err := fixture.Request.answer(stale); err == nil {
		t.Fatal("accepted a different turn")
	}
	older := fixture.Request
	older.Version = 0
	if older.valid() {
		t.Fatal("accepted an unknown contract version")
	}
	for _, suffix := range []string{`,"text":"prompt"`, `,"permission":"allow"`, `,"cancel":true`, `,"intent":{}`} {
		response, err := json.Marshal(fixture.Response)
		if err != nil {
			t.Fatal(err)
		}
		base := `{"questionResponse":` + string(response)
		commands := readChatCommands(t.Context(), strings.NewReader(base+suffix+"}\n"+base+"}\n"))
		command, ok := <-commands
		if !ok || command.QuestionResponse == nil || command.mixesQuestionResponse() {
			t.Fatalf("the standalone response was not delivered after rejecting mixed command %s", suffix)
		}
		if _, ok := <-commands; ok {
			t.Fatalf("extraneous command after mixed frame %s", suffix)
		}
	}
}

func TestNativeCodexFixtureContract(t *testing.T) {
	data, err := os.ReadFile("../../apps/macos/tests/Presentation/Contracts/codex-question-v1.json")
	if err != nil {
		t.Fatal(err)
	}
	var fixture struct {
		Request  questionRequest
		Response questionResponse
	}
	if err := json.Unmarshal(data, &fixture); err != nil || !fixture.Request.valid() {
		t.Fatalf("invalid Codex fixture: %v", err)
	}
	payload, err := fixture.Request.answer(fixture.Response)
	if err != nil || string(payload) != `{"answers":{"format":{"answers":["Resumo em tópicos"]},"notes":{"answers":["Inclua o resumo"]}}}` {
		t.Fatalf("unexpected reply to shared Codex fixture: %s %v", payload, err)
	}
	delete(fixture.Response.Values, "notes")
	if _, err := fixture.Request.answer(fixture.Response); err == nil {
		t.Fatal("Codex accepted a response without a required question")
	}
}

func TestNativeCodexQuestionRPC(t *testing.T) {
	for _, scenario := range []string{"written", "secret", "withdrawn", "expired", "write-error"} {
		t.Run(scenario, func(t *testing.T) {
			var output, sent bytes.Buffer
			connection := &acpConnection{native: true, stdin: discardWriteCloser{&sent}}
			turn := codexTurn{connection: connection, output: json.NewEncoder(&output), threadID: "thread",
				confirmedTurn: "turn", nativeQuestions: true}
			defer turn.takeQuestion()
			secret := "false"
			if scenario == "secret" {
				secret = "true"
			}
			call := rpcMessage{ID: json.RawMessage(`"provider-42"`), Method: "item/tool/requestUserInput",
				Params: json.RawMessage(`{"threadId":"thread","turnId":"turn","itemId":"item","isBlocking":true,"questions":[{"id":"format","header":"Formato","question":"Qual formato?","isSecret":` + secret + `,"options":[{"label":"Curto","description":"Duas seções"}]}]}`)}
			if err := turn.request(call, true); err != nil {
				t.Fatal(err)
			}
			if scenario == "secret" {
				if output.Len() != 0 || !strings.Contains(sent.String(), `"code":-32602`) {
					t.Fatalf("secret reached UI or was not rejected: %s %s", output.String(), sent.String())
				}
				return
			}
			var event ChatEvent
			if err := json.Unmarshal(output.Bytes(), &event); err != nil || event.Question == nil {
				t.Fatalf("expected a question event: %s %v", output.String(), err)
			}
			answer := questionResponse{Version: 1, ID: event.Question.ID, Turn: "turn", Values: map[string]string{"format": "Curto"}}
			if err := turn.request(call, true); err != nil || sent.Len() != 0 {
				t.Fatal("duplicate request produced a response")
			}
			switch scenario {
			case "withdrawn":
				_, err := turn.notification(rpcMessage{Method: "serverRequest/resolved",
					Params: json.RawMessage(`{"threadId":"thread","requestId":"provider-42"}`)})
				if err != nil {
					t.Fatal(err)
				}
			case "expired":
				turn.pendingQuestion.expires = time.Now().Add(-time.Second)
			case "write-error":
				reader, writer := io.Pipe()
				_ = reader.Close()
				defer writer.Close()
				connection.stdin = writer
				if err := turn.answerQuestion(answer); err == nil || turn.pendingQuestion != nil {
					t.Fatal("failed write did not consume the local reservation")
				}
				connection.stdin = discardWriteCloser{&sent}
			}
			for range 2 {
				if err := turn.answerQuestion(answer); err != nil {
					t.Fatal(err)
				}
			}
			switch scenario {
			case "written":
				if strings.Count(sent.String(), "\n") != 1 || !strings.Contains(sent.String(), `"id":"provider-42","result":{"answers":{"format":{"answers":["Curto"]}}}`) ||
					!strings.Contains(output.String(), `"text":"written"`) {
					t.Fatalf("expected exactly one native reply: %s %s", sent.String(), output.String())
				}
			case "expired", "withdrawn":
				if strings.Contains(sent.String(), `"answers"`) || !strings.Contains(output.String(), `"text":"`+scenario+`"`) {
					t.Fatalf("terminal question accepted an answer: %s %s", sent.String(), output.String())
				}
			case "write-error":
				if sent.Len() != 0 || strings.Contains(output.String(), `"text":"written"`) {
					t.Fatalf("failed write was retried or confirmed: %s %s", sent.String(), output.String())
				}
			}
		})
	}
}
