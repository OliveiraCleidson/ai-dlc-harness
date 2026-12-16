package agents

import (
	"bytes"
	"encoding/json"
	"testing"
)

func TestCodexContextTracksOnlyCurrentTurnAndWindow(t *testing.T) {
	var output bytes.Buffer
	context := codexContext{tracker: chatContextTracker{session: "codex-app-server:main", output: json.NewEncoder(&output)}, thread: "main"}
	context.begin("model-a")
	context.turn = "now"
	for _, frame := range []string{
		`{"threadId":"other","turnId":"now","tokenUsage":{"last":{"totalTokens":7},"modelContextWindow":10}}`,
		`{"threadId":"main","turnId":"old","tokenUsage":{"last":{"totalTokens":7},"modelContextWindow":10}}`,
		`{"threadId":"main","turnId":"now","tokenUsage":{"last":{"totalTokens":9},"total":{"totalTokens":200},"modelContextWindow":10}}`,
		`{"threadId":"main","turnId":"now","tokenUsage":{"last":{"totalTokens":9},"total":{"totalTokens":300},"modelContextWindow":10}}`,
		`{"threadId":"main","turnId":"now","tokenUsage":{"last":{"totalTokens":8}}}`,
	} {
		if _, err := context.handle(rpcMessage{Method: "thread/tokenUsage/updated", Params: json.RawMessage(frame)}); err != nil {
			t.Fatal(err)
		}
	}
	decoder := json.NewDecoder(&output)
	var reading, cleared ChatEvent
	if decoder.Decode(&reading) != nil || decoder.Decode(&cleared) != nil || decoder.More() {
		t.Fatal("expected one reading followed by one invalidation")
	}
	if reading.ContextUsage == nil || reading.ContextUsage.Used != 9 || reading.ContextUsage.Window != 10 ||
		reading.ContextUsage.Revision != "now#" || reading.ContextUsage.Model != "model-a" ||
		cleared.ContextUsage == nil || cleared.ContextUsage.Window != 0 {
		t.Fatalf("unexpected context readings: %+v %+v", reading.ContextUsage, cleared.ContextUsage)
	}
}

func TestACPContextUsesOnlyReportedOccupancy(t *testing.T) {
	var output bytes.Buffer
	tracker := chatContextTracker{session: "test", output: json.NewEncoder(&output)}
	for _, frame := range []string{
		`{"size":10,"cost":{"amount":100}}`,
		`{"used":7,"size":10}`,
		`{"used":7,"size":10}`,
		`{"used":0,"size":10}`,
	} {
		if err := tracker.acp(json.RawMessage(frame), "model-a"); err != nil {
			t.Fatal(err)
		}
	}
	decoder := json.NewDecoder(&output)
	var reading, zero ChatEvent
	if decoder.Decode(&reading) != nil || decoder.Decode(&zero) != nil || decoder.More() ||
		reading.ContextUsage == nil || reading.ContextUsage.Used != 7 || !reading.ContextUsage.Estimated ||
		zero.ContextUsage == nil || zero.ContextUsage.Used != 0 || zero.ContextUsage.Window != 10 {
		t.Fatalf("unexpected ACP readings: %+v %+v", reading.ContextUsage, zero.ContextUsage)
	}
}

func TestCodexContextDiscardsReadingsDuringCompaction(t *testing.T) {
	var output bytes.Buffer
	state := codexContext{thread: "main", turn: "current", model: "model",
		tracker: chatContextTracker{session: "codex-app-server:main", output: json.NewEncoder(&output)}}
	for _, frame := range []rpcMessage{
		{Method: "thread/tokenUsage/updated", Params: json.RawMessage(`{"threadId":"main","turnId":"current","tokenUsage":{"last":{"totalTokens":9},"modelContextWindow":10}}`)},
		{Method: "item/started", Params: json.RawMessage(`{"threadId":"main","turnId":"current","item":{"id":"compact","type":"contextCompaction"}}`)},
		{Method: "thread/tokenUsage/updated", Params: json.RawMessage(`{"threadId":"main","turnId":"current","tokenUsage":{"last":{"totalTokens":10},"modelContextWindow":10}}`)},
		{Method: "item/completed", Params: json.RawMessage(`{"threadId":"main","turnId":"current","item":{"id":"compact","type":"contextCompaction"}}`)},
		{Method: "thread/tokenUsage/updated", Params: json.RawMessage(`{"threadId":"main","turnId":"current","tokenUsage":{"last":{"totalTokens":4},"modelContextWindow":10}}`)},
	} {
		if handled, err := state.handle(frame); err != nil || !handled {
			t.Fatalf("failed to handle %s: %v", frame.Method, err)
		}
	}
	decoder := json.NewDecoder(&output)
	for index, expected := range []struct {
		used, window int64
		revision     string
	}{{9, 10, "current#"}, {0, 0, ""}, {4, 10, "current#compact"}} {
		var event ChatEvent
		if err := decoder.Decode(&event); err != nil || event.ContextUsage == nil ||
			event.ContextUsage.Used != expected.used || event.ContextUsage.Window != expected.window || event.ContextUsage.Revision != expected.revision {
			t.Fatalf("unexpected measurement at position %d: %+v, %v", index, event.ContextUsage, err)
		}
	}
	if decoder.More() {
		t.Fatal("the compaction or duplicate invalidation reached the indicator")
	}
}

func TestACPExposesOnlyRecognizedModelConfiguration(t *testing.T) {
	settings := readChatSettings([]json.RawMessage{
		json.RawMessage(`{"id":"fast","name":"Fast","category":"model_config","type":"select","currentValue":"off","options":[{"value":"on","name":"On"},{"value":"off","name":"Off"}]}`),
		json.RawMessage(`{"id":"ultracode","name":"Ultracode","category":"model_config","type":"select","currentValue":"off","options":[{"value":"on","name":"On"},{"value":"off","name":"Off"}]}`),
		json.RawMessage(`{"id":"unknown","name":"Unknown","category":"model_config","type":"select","currentValue":"off","options":[{"value":"on","name":"On"},{"value":"off","name":"Off"}]}`),
	})
	if len(settings.controls) != 2 || settings.controls[0].Category != "speed" || settings.controls[1].Category != "reasoning_mode" {
		t.Fatalf("unexpected advanced options: %+v", settings.controls)
	}
}
