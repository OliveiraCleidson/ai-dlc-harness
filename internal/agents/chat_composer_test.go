package agents

import (
	"bytes"
	"encoding/json"
	"image"
	"image/png"
	"os"
	"path/filepath"
	"testing"
)

func TestComposerImagesAreValidatedAndMappedPerTransport(t *testing.T) {
	source := filepath.Join(t.TempDir(), "preview.png")
	var data bytes.Buffer
	if err := png.Encode(&data, image.NewRGBA(image.Rect(0, 0, 12, 12))); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(source, data.Bytes(), 0o600); err != nil {
		t.Fatal(err)
	}
	managed := t.TempDir()
	item, err := stageComposerImage(source, managed)
	if err != nil || item.Name != "preview.png" || !composerImageID.MatchString(item.ID) {
		t.Fatalf("stage image: %+v %v", item, err)
	}
	for _, native := range []bool{true, false} {
		inputs, err := composerImageInputsAt(managed, []string{item.ID}, native)
		if err != nil || len(inputs) != 1 {
			t.Fatalf("map image: %v %v", inputs, err)
		}
		if native && (inputs[0]["type"] != "localImage" || inputs[0]["path"] != item.Path) ||
			!native && (inputs[0]["mimeType"] != "image/png" || inputs[0]["data"] == "") {
			t.Fatalf("incorrect input for native=%v: %v", native, inputs)
		}
	}
	if _, err := composerImageInputsAt(managed, []string{"../preview.png"}, false); err == nil {
		t.Fatal("accepted a traversal")
	}
	if err := os.WriteFile(item.Path, []byte("not an image"), 0o600); err != nil {
		t.Fatal(err)
	}
	if _, err := composerImageInputsAt(managed, []string{item.ID}, true); err == nil {
		t.Fatal("accepted a modified image")
	}
}

func TestComposerSteeringRequiresTheConfirmedTurn(t *testing.T) {
	var requests, events bytes.Buffer
	connection := &acpConnection{native: true, stdin: nopCloser{&requests}}
	turn := codexTurn{connection: connection, output: json.NewEncoder(&events), threadID: "thread", confirmedTurn: "turn-two"}
	if err := turn.steer(t.Context(), chatCommand{Text: "use a smaller example", SteerTurn: "turn-one", DeliveryRequest: "stale"}); err != nil {
		t.Fatal(err)
	}
	if requests.Len() != 0 || !bytes.Contains(events.Bytes(), []byte(`"request":"stale"`)) {
		t.Fatal("stale turn was not rejected")
	}
	if err := turn.steer(t.Context(), chatCommand{Text: "use a smaller example", SteerTurn: "turn-two", DeliveryRequest: "current"}); err != nil {
		t.Fatal(err)
	}
	var request rpcMessage
	if err := json.NewDecoder(&requests).Decode(&request); err != nil || request.Method != "turn/steer" ||
		!bytes.Contains(request.Params, []byte(`"expectedTurnId":"turn-two"`)) {
		t.Fatalf("invalid steer request: %+v %v", request, err)
	}
	if err := turn.finishSteer(""); err != nil || !bytes.Contains(events.Bytes(), []byte(`"request":"current"`)) {
		t.Fatal("missing delivery confirmation")
	}
}

type nopCloser struct{ *bytes.Buffer }

func (nopCloser) Close() error { return nil }
