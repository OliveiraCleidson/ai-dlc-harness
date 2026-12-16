package agents

import (
	"bytes"
	"encoding/json"
	"strings"
	"testing"
)

const sampleForm = `{"sessionId":"session","mode":"form","message":"Preferências do relatório","requestedSchema":{"type":"object","properties":{"format":{"type":"string","enum":["Curto","Completo"]},"include":{"type":"boolean"},"notes":{"type":"string"}},"required":["format","include"]}}`

func TestNativeACPFormValues(t *testing.T) {
	form, valid := decodeACPForm(json.RawMessage(sampleForm), "session", "turn")
	if !valid || !form.Form || len(form.Fields) != 3 || !form.Fields[2].Optional {
		t.Fatalf("unexpected form: %+v", form)
	}
	response := questionResponse{Version: 1, ID: form.ID, Turn: "turn",
		Values: map[string]string{"format": "Curto", "include": "false"}}
	got, status, err := form.acpAnswer(response)
	if err != nil || status != "written" || string(got) != `{"action":"accept","content":{"format":"Curto","include":false}}` {
		t.Fatalf("wrong ACP value types: %s %s %v", got, status, err)
	}
	response.Values["include"] = "no"
	if _, _, err := form.acpAnswer(response); err == nil {
		t.Fatal("accepted an invalid boolean")
	}
	for _, malformed := range []string{
		strings.Replace(sampleForm, `"form"`, `"url"`, 1),
		strings.Replace(sampleForm, `"boolean"`, `"integer"`, 1),
		strings.Replace(sampleForm, `"notes"`, `"api_key"`, 1),
		strings.Replace(sampleForm, `"session"`, `"outside"`, 1),
		strings.Replace(sampleForm, `"type":"boolean"`, `"type":"boolean","default":true`, 1),
	} {
		if _, valid := decodeACPForm(json.RawMessage(malformed), "session", "turn"); valid {
			t.Fatalf("accepted an unsupported schema: %s", malformed)
		}
	}
}

func TestNativeACPFormDeclineAndCancel(t *testing.T) {
	for _, action := range []string{"decline", "cancel", "withdrawn"} {
		t.Run(action, func(t *testing.T) {
			var event, wire bytes.Buffer
			turn := promptTurn{connection: &acpConnection{nativeForms: true, stdin: discardWriteCloser{&wire}},
				sessionID: "session", promptID: "turn", output: json.NewEncoder(&event)}
			defer turn.takeForm()
			request := rpcMessage{Method: "elicitation/create", ID: json.RawMessage("43"), Params: json.RawMessage(sampleForm)}
			if err := turn.update(request, true); err != nil || turn.form == nil {
				t.Fatalf("form unavailable: %v", err)
			}
			revoke := rpcMessage{Method: "$/cancel_request", Params: json.RawMessage(`{"requestId":43}`)}
			answer := questionResponse{Version: 1, ID: turn.form.ID, Turn: "turn", Action: action}
			if action == "withdrawn" {
				if err := turn.update(revoke, true); err != nil {
					t.Fatal(err)
				}
			}
			for range 2 {
				if err := turn.answerForm(answer); err != nil {
					t.Fatal(err)
				}
			}
			if action == "withdrawn" && wire.Len() != 0 ||
				action != "withdrawn" && (strings.Count(wire.String(), "\n") != 1 ||
					!strings.Contains(wire.String(), `"id":43,"result":{"action":"`+action+`"}`)) ||
				!strings.Contains(event.String(), `"text":"`+action+`"`) {
				t.Fatalf("unexpected result: %s %s", wire.String(), event.String())
			}
		})
	}
}
