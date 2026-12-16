package agents

import (
	"bytes"
	"encoding/json"
	"fmt"
	"image"
	"image/png"
	"io"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestCodexImageAndPublicActivity(t *testing.T) {
	workspace := t.TempDir()
	generated := filepath.Join(workspace, "result.png")
	file, err := os.Create(generated)
	if err != nil {
		t.Fatal(err)
	}
	if err := png.Encode(file, image.NewRGBA(image.Rect(0, 0, 8, 8))); err != nil {
		t.Fatal(err)
	}
	if err := file.Close(); err != nil {
		t.Fatal(err)
	}
	var output bytes.Buffer
	connection := &acpConnection{native: true, artifactWorkspace: workspace, artifactDir: t.TempDir()}
	turn := codexTurn{connection: connection, output: json.NewEncoder(&output), threadID: "thread", turnID: "turn",
		phases: make(map[string]string)}
	notify := func(method, body string) {
		t.Helper()
		_, err := turn.notification(rpcMessage{Method: method, Params: json.RawMessage(body)})
		if err != nil {
			t.Fatal(err)
		}
	}
	notify("item/started", `{"threadId":"thread","turnId":"other","item":{"id":"wrong","type":"agentMessage","phase":"commentary"}}`)
	notify("item/started", `{"threadId":"thread","turnId":"turn","item":{"id":"progress","type":"agentMessage","phase":"commentary"}}`)
	notify("item/agentMessage/delta", `{"threadId":"thread","turnId":"turn","itemId":"progress","delta":"Generating"}`)
	notify("item/completed", `{"threadId":"thread","turnId":"turn","item":{"id":"progress","type":"agentMessage","text":"Generating image."}}`)
	notify("item/started", `{"threadId":"thread","turnId":"turn","item":{"id":"image","type":"imageGeneration","status":"in_progress"}}`)
	notify("item/completed", fmt.Sprintf(`{"threadId":"thread","turnId":"turn","item":{"id":"image","type":"imageGeneration","status":"completed","savedPath":%q}}`, generated))
	notify("item/completed", `{"threadId":"thread","turnId":"turn","item":{"id":"bad-image","type":"imageGeneration","status":"completed","savedPath":"missing.png"}}`)
	notify("item/started", `{"threadId":"thread","turnId":"turn","item":{"id":"answer","type":"agentMessage"}}`)
	notify("item/agentMessage/delta", `{"threadId":"thread","turnId":"turn","itemId":"answer","delta":"One"}`)
	notify("item/completed", `{"threadId":"thread","turnId":"turn","item":{"id":"answer","type":"agentMessage","text":"One image."}}`)
	notify("turn/completed", `{"threadId":"thread","turn":{"id":"turn","status":"completed"}}`)
	if err := os.Remove(generated); err != nil {
		t.Fatal(err)
	}
	input := json.NewDecoder(&output)
	var events []ChatEvent
	var kinds []string
	for input.More() {
		var event ChatEvent
		if err := input.Decode(&event); err != nil {
			t.Fatal(err)
		}
		events = append(events, event)
		kinds = append(kinds, event.Kind)
	}
	if got := strings.Join(kinds, " "); got != "progress progress tool tool artifact tool text text done" {
		t.Fatalf("unexpected activity: %s", got)
	}
	if events[0].ItemID != events[1].ItemID || !events[1].Replace || events[2].Tool.ID != events[3].Tool.ID ||
		events[4].ItemID != events[3].Tool.ID ||
		events[5].Tool.Status != "preview_unavailable" || events[6].ItemID != events[7].ItemID || !events[7].Replace ||
		events[8].Text != "end_turn" {
		t.Fatalf("events lost identity, settlement, or failure status: %+v", events)
	}
	cached, err := os.Open(events[4].Artifact.Path)
	if err != nil {
		t.Fatal(err)
	}
	defer cached.Close()
	if _, err := png.Decode(cached); err != nil {
		t.Fatal(err)
	}
	outside := filepath.Join(t.TempDir(), "outside.png")
	if err := os.WriteFile(outside, []byte("outside"), 0o600); err != nil {
		t.Fatal(err)
	}
	if _, err := connection.readImageFile(outside); err == nil {
		t.Fatal("accepted file outside workspace")
	}
	if _, err := connection.storeImage(imageContent{Data: "aW52YWxpZA=="}); err == nil {
		t.Fatal("accepted corrupt inline image")
	}
}

func TestCodexCommandOutputIsBoundedAndReconciled(t *testing.T) {
	var output bytes.Buffer
	turn := codexTurn{output: json.NewEncoder(&output), threadID: "thread", turnID: "turn"}
	notify := func(method, body string) {
		t.Helper()
		if _, err := turn.notification(rpcMessage{Method: method, Params: json.RawMessage(body)}); err != nil {
			t.Fatal(err)
		}
	}
	notify("item/started", `{"threadId":"thread","turnId":"turn","item":{"id":"cmd","type":"commandExecution","command":"printf test"}}`)
	notify("item/commandExecution/outputDelta", `{"threadId":"thread","turnId":"turn","itemId":"other","delta":"ignore"}`)
	notify("item/commandExecution/outputDelta", `{"threadId":"thread","turnId":"turn","itemId":"cmd","delta":"live"}`)
	notify("item/commandExecution/outputDelta", fmt.Sprintf(`{"threadId":"thread","turnId":"turn","itemId":"cmd","delta":%q}`, strings.Repeat("x", codexCommandOutputLimit)))
	notify("item/commandExecution/outputDelta", `{"threadId":"thread","turnId":"turn","itemId":"cmd","delta":"ignore"}`)
	notify("item/completed", `{"threadId":"thread","turnId":"turn","item":{"id":"cmd","type":"commandExecution","status":"completed","aggregatedOutput":"final","exitCode":1}}`)
	notify("item/commandExecution/outputDelta", `{"threadId":"thread","turnId":"turn","itemId":"cmd","delta":"ignore"}`)
	decoder := json.NewDecoder(&output)
	events := make([]ChatEvent, 4)
	for i := range events {
		if err := decoder.Decode(&events[i]); err != nil {
			t.Fatal(err)
		}
	}
	if decoder.More() || events[1].Kind != "toolOutput" || events[1].ItemID != "cmd" || events[1].Text != "live" ||
		strings.Count(events[2].Text, "x") != codexCommandOutputLimit-len("live") || !strings.HasSuffix(events[2].Text, "8 KiB.") ||
		events[3].Tool == nil || events[3].Tool.Status != "failed" || events[3].Tool.Output == nil || *events[3].Tool.Output != "final" {
		t.Fatal("incorrect stream limit, command identity, final snapshot or exit status")
	}
}

func TestCodexPermissionDenial(t *testing.T) {
	var output, replies bytes.Buffer
	connection := &acpConnection{native: true, stdin: discardWriteCloser{&replies}}
	turn := codexTurn{connection: connection, output: json.NewEncoder(&output), threadID: "thread", turnID: "turn",
		permissions: make(map[string]codexPermission)}
	msg := rpcMessage{ID: json.RawMessage(`"request-1"`), Method: "item/commandExecution/requestApproval",
		Params: json.RawMessage(`{"threadId":"thread","turnId":"turn","itemId":"command","command":"printf test","availableDecisions":["accept","decline"]}`)}
	if err := turn.request(msg, true); err != nil {
		t.Fatal(err)
	}
	var event ChatEvent
	if err := json.Unmarshal(output.Bytes(), &event); err != nil || event.Permission == nil || event.Permission.Tool.ID != "command" || len(event.Permission.Options) != 2 {
		t.Fatalf("approval was not shown for the corresponding command: %v %s", err, output.String())
	}
	if err := turn.answer(event.Permission.Request, "decline"); err != nil {
		t.Fatal(err)
	}
	if len(turn.permissions) != 0 || !strings.Contains(replies.String(), `"decision":"decline"`) || !strings.Contains(output.String(), `"kind":"permissionResolved"`) {
		t.Fatalf("denial was not forwarded and cleared: %s %s", replies.String(), output.String())
	}
}

func TestCodexInterrupt(t *testing.T) {
	in, out := io.Pipe()
	defer in.Close()
	defer out.Close()
	connection := &acpConnection{native: true, stdin: out, inbox: make(chan rpcMessage, 5)}
	var output bytes.Buffer
	turn := codexTurn{connection: connection, output: json.NewEncoder(&output), threadID: "thread",
		phases: make(map[string]string), permissions: make(map[string]codexPermission)}
	commandInput := make(chan chatCommand)
	defer close(commandInput)
	commands := chatCommands{input: commandInput}
	finished := make(chan error, 1)
	settings := chatSettings{model: chatSelect{Current: "reasoning-model"}, controls: []chatSelect{
		{ID: "effort", Current: "high"}, {ID: "serviceTier", Current: "priority"},
	}}
	go func() { finished <- turn.run(t.Context(), settings, "cancel this", &commands) }()
	requests := make(chan rpcMessage, 4)
	go func() {
		decoder := json.NewDecoder(in)
		for {
			var msg rpcMessage
			if decoder.Decode(&msg) != nil {
				return
			}
			requests <- msg
		}
	}()
	nextRequest := func() rpcMessage {
		t.Helper()
		select {
		case message := <-requests:
			return message
		case <-time.After(3 * time.Second):
			t.Fatal("timed out waiting for native RPC")
			return rpcMessage{}
		}
	}
	start := nextRequest()
	if start.Method != "turn/start" || start.JSONRPC != "" {
		t.Fatalf("not a native request: %+v", start)
	}
	var options map[string]any
	if err := json.Unmarshal(start.Params, &options); err != nil || options["model"] != "reasoning-model" ||
		options["effort"] != "high" || options["serviceTierForTurn"] != "priority" {
		t.Fatalf("turn did not receive the selected model, effort and service tier: %s", start.Params)
	}
	connection.inbox <- rpcMessage{ID: start.ID, Result: json.RawMessage(`{"turn":{"id":"turn"}}`)}
	// A late request from another thread is cancelled before it reaches the UI.
	connection.inbox <- rpcMessage{ID: json.RawMessage("42"), Method: "item/fileChange/requestApproval",
		Params: json.RawMessage(`{"threadId":"other","turnId":"turn","itemId":"file"}`)}
	declined := nextRequest()
	if string(declined.ID) != "42" || string(declined.Result) != `{"decision":"cancel"}` {
		t.Fatalf("foreign request was not rejected: %+v", declined)
	}
	commandInput <- chatCommand{Cancel: true}
	interrupt := nextRequest()
	if interrupt.Method != "turn/interrupt" || !strings.Contains(string(interrupt.Params), `"turnId":"turn"`) {
		t.Fatalf("incorrect interrupt: %+v", interrupt)
	}
	connection.inbox <- rpcMessage{Method: "turn/completed",
		Params: json.RawMessage(`{"threadId":"thread","turn":{"id":"turn","status":"interrupted"}}`)}
	if err := <-finished; err != nil || !strings.Contains(output.String(), `"text":"cancelled"`) {
		t.Fatalf("turn not cancelled: %v %s", err, output.String())
	}
}
