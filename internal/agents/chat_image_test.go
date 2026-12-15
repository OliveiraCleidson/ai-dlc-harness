package agents

import (
	"bytes"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"image"
	"image/png"
	"io"
	"math/rand/v2"
	"os"
	"strings"
	"testing"
	"testing/synctest"
	"time"
)

func TestACPImageCharacterization(t *testing.T) {
	for _, size := range []string{"small", "large"} {
		t.Run(size, func(t *testing.T) {
			executable, err := os.Executable()
			if err != nil {
				t.Fatal(err)
			}
			connection, err := startACP(t.Context(), append(os.Environ(), "AIDLC_IMAGE_FIXTURE="+size),
				t.TempDir(), executable, []string{"-test.run=^TestACPImageFixture$"})
			if err != nil {
				t.Fatal(err)
			}
			defer connection.close()
			connection.artifactDir = t.TempDir()
			var output bytes.Buffer
			err = runChat(t.Context(), connection, t.TempDir(), "", strings.NewReader("{\"text\":\"imagem\"}\n{\"text\":\"segundo turno\"}\n"), &output, nil, "claude")
			if err != nil || strings.Count(output.String(), `"kind":"done"`) != 2 || strings.Contains(output.String(), "base64") {
				t.Fatalf("the same session must finish both turns: %v, %s", err, output.String())
			}
			decoder := json.NewDecoder(&output)
			var result *chatArtifact
			for decoder.More() {
				var event ChatEvent
				if err := decoder.Decode(&event); err != nil {
					t.Fatal(err)
				}
				if event.Artifact != nil {
					result = event.Artifact
				}
			}
			if result == nil || result.MimeType != "image/png" {
				t.Fatal("the image must be delivered by reference")
			}
			file, err := os.Open(result.Path)
			if err != nil {
				t.Fatal(err)
			}
			defer file.Close()
			if _, err := png.Decode(file); err != nil {
				t.Fatalf("saved artifact is not a valid PNG: %v", err)
			}
		})
	}
}

func TestACPImageFixture(t *testing.T) {
	size := os.Getenv("AIDLC_IMAGE_FIXTURE")
	if size == "" {
		return
	}
	width, height := 8, 8
	if size == "large" {
		width, height = 640, 512
	}
	picture := image.NewNRGBA(image.Rect(0, 0, width, height))
	random := rand.New(rand.NewPCG(1, 2))
	for i := range picture.Pix {
		picture.Pix[i] = byte(random.Uint32())
	}
	var imageBytes bytes.Buffer
	if err := png.Encode(&imageBytes, picture); err != nil {
		t.Fatal(err)
	}
	encoded := base64.StdEncoding.EncodeToString(imageBytes.Bytes())
	reader := json.NewDecoder(os.Stdin)
	writer := json.NewEncoder(os.Stdout)
	read := func() rpcMessage {
		t.Helper()
		var message rpcMessage
		if err := reader.Decode(&message); err != nil {
			t.Fatal(err)
		}
		return message
	}
	write := func(value any) {
		t.Helper()
		if err := writer.Encode(value); err != nil {
			t.Fatal(err)
		}
	}
	result := func(id json.RawMessage, data any) {
		write(map[string]any{"jsonrpc": "2.0", "id": id, "result": data})
	}
	update := func(fields map[string]any) {
		write(map[string]any{"jsonrpc": "2.0", "method": "session/update",
			"params": map[string]any{"sessionId": "fixture", "update": fields}})
	}
	result(read().ID, map[string]int{"protocolVersion": 1})
	result(read().ID, map[string]string{"sessionId": "fixture"})
	first := read()
	update(map[string]any{"sessionUpdate": "tool_call", "toolCallId": "image-1", "title": "Image generation", "status": "in_progress"})
	update(map[string]any{"sessionUpdate": "tool_call_update", "toolCallId": "image-1", "status": "completed",
		"rawOutput": map[string]string{"result": encoded},
		"content":   []map[string]any{{"type": "content", "content": map[string]string{"type": "image", "mimeType": "image/png", "data": encoded}}}})
	for i, request := range []rpcMessage{first, {}} {
		if i == 1 {
			request = read()
		}
		update(map[string]any{"sessionUpdate": "agent_message_chunk", "content": map[string]string{"type": "text", "text": fmt.Sprintf("resposta %d", i+1)}})
		result(request.ID, map[string]string{"stopReason": "end_turn"})
	}
	os.Exit(0)
}

func TestAgentFrameBoundaries(t *testing.T) {
	for _, mode := range []string{"fragmented", "limit", "oversize", "eof"} {
		t.Run(mode, func(t *testing.T) {
			executable, err := os.Executable()
			if err != nil {
				t.Fatal(err)
			}
			connection, err := startACP(t.Context(), append(os.Environ(), "AIDLC_FRAME_FIXTURE="+mode),
				t.TempDir(), executable, []string{"-test.run=^TestAgentFrameFixture$"})
			if err != nil {
				t.Fatal(err)
			}
			defer connection.close()
			frame, ok := <-connection.inbox
			if mode == "limit" || mode == "fragmented" {
				if !ok || string(frame.ID) != "1" {
					t.Fatalf("valid frame lost: %v", ok)
				}
				frame, ok = <-connection.inbox
				if ok {
					t.Fatalf("unexpected frame: %s", frame.ID)
				}
			}
			want := "encerrou a conexão"
			if mode == "oversize" {
				want = "limite de 16 MiB"
			}
			if ok || !strings.Contains(connection.disconnected().Error(), want) {
				t.Fatalf("wrong reason: %v", connection.disconnected())
			}
		})
	}
}

func TestAgentFrameFixture(t *testing.T) {
	mode := os.Getenv("AIDLC_FRAME_FIXTURE")
	if mode == "" {
		return
	}
	if mode == "eof" {
		os.Exit(0)
	}
	const prefix = `{"jsonrpc":"2.0","id":1,"result":"`
	const suffix = "\"}\n"
	size := 64
	if mode == "limit" || mode == "oversize" {
		size = maxAgentFrame - len(prefix) - len(suffix)
		if mode == "oversize" {
			size++
		}
	}
	fmt.Fprint(os.Stdout, prefix)
	if mode == "fragmented" {
		time.Sleep(20 * time.Millisecond)
	}
	padding := strings.Repeat("a", 4096)
	for size > 0 {
		chunk := min(size, len(padding))
		fmt.Fprint(os.Stdout, padding[:chunk])
		size -= chunk
	}
	fmt.Fprint(os.Stdout, suffix)
	os.Exit(0)
}

type discardWriteCloser struct{ io.Writer }

func (discardWriteCloser) Close() error { return nil }

func TestPromptDeadline(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		for _, native := range []bool{false, true} {
			begin := time.Now()
			connection := &acpConnection{native: native, stdin: discardWriteCloser{io.Discard}, inbox: make(chan rpcMessage)}
			output := json.NewEncoder(io.Discard)
			commands := chatCommands{}
			var err error
			if native {
				turn := codexTurn{connection: connection, output: output}
				err = turn.run(t.Context(), chatSettings{}, "test", &commands)
			} else {
				err = sendPrompt(t.Context(), connection, output, &chatSettings{}, "test", "test", &commands)
			}
			if err == nil || !strings.Contains(err.Error(), "5 minutos") || time.Since(begin) != 5*time.Minute {
				t.Fatalf("native=%v time=%v err=%v", native, time.Since(begin), err)
			}
		}
	})
}
