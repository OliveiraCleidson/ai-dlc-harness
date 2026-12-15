package voice

import (
	"bytes"
	"context"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestTranscribe(t *testing.T) {
	clip := []byte("synthetic M4A fixture")
	path := filepath.Join(t.TempDir(), "recording.m4a")
	if err := os.WriteFile(path, clip, 0o600); err != nil {
		t.Fatal(err)
	}

	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		checkRequest(t, r, "/v1/speech-to-text")
		file, header, err := r.FormFile("file")
		if err != nil {
			t.Errorf("missing recording: %v", err)
			w.WriteHeader(http.StatusBadRequest)
			return
		}
		defer file.Close()
		body, err := io.ReadAll(file)
		if err != nil || !bytes.Equal(body, clip) || header.Filename != "gravacao.m4a" {
			t.Errorf("unexpected upload: %v, %v, %v", body, header.Filename, err)
		}
		if actual := r.FormValue("model_id"); actual != "scribe_v3" {
			t.Errorf("unexpected transcription model %q", actual)
		}
		if r.FormValue("tag_audio_events") != "false" {
			t.Error("requests should transcribe speech without sound labels")
		}
		_, _ = io.WriteString(w, `{"text":"  Olá, Pétala!  "}`)
	}))
	defer server.Close()

	got := convert(t.Context(), server.Client(), server.URL, "transcribe", request{Key: "fixture", File: path})
	if got.Text != "Olá, Pétala!" || got.Error != "" {
		t.Fatalf("unexpected transcript: %+v", got)
	}

	empty := filepath.Join(t.TempDir(), "empty.m4a")
	if err := os.WriteFile(empty, nil, 0o600); err != nil {
		t.Fatal(err)
	}
	got = convert(t.Context(), server.Client(), server.URL, "transcribe", request{Key: "fixture", File: empty})
	if got.Error == "" {
		t.Fatal("empty clip should fail before the HTTP request")
	}
}

func TestSpeak(t *testing.T) {
	audio := []byte("ID3 fixture")
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		checkRequest(t, r, "/v1/text-to-speech/"+voiceID)
		if r.URL.Query().Get("output_format") != "mp3_44100_128" {
			t.Errorf("unexpected audio format: %q", r.URL.RawQuery)
		}
		var body map[string]string
		err := json.NewDecoder(r.Body).Decode(&body)
		if err != nil || body["text"] != "Pétala" || body["model_id"] != "eleven_flash_v2_5" {
			t.Errorf("unexpected synthesis request: %v, %v", body, err)
		}
		w.Header().Set("Content-Type", "audio/mpeg")
		_, _ = w.Write(audio)
	}))
	defer server.Close()

	got := convert(t.Context(), server.Client(), server.URL, "speak", request{Key: "fixture", Text: "Pétala"})
	if got.Error != "" || !bytes.Equal(got.Audio, audio) {
		t.Fatalf("unexpected audio result: %+v", got)
	}
}

func TestProviderErrors(t *testing.T) {
	path := filepath.Join(t.TempDir(), "recording.m4a")
	if err := os.WriteFile(path, []byte("audio"), 0o600); err != nil {
		t.Fatal(err)
	}
	for _, tc := range []struct {
		name, operation, contentType, body, expected string
		status                                       int
	}{
		{"invalid key", "speak", "application/json", "untrusted body", "recusou a chave", 401},
		{"scope denied", "transcribe", "application/json", "untrusted body", "recusou a chave", 403},
		{"quota", "speak", "application/json", "untrusted body", "limite de uso", 429},
		{"empty transcript", "transcribe", "application/json", `{"text":" "}`, "Não encontramos fala", 200},
		{"malformed transcript", "transcribe", "application/json", `{"text":`, "transcrição inválida", 200},
		{"empty audio", "speak", "audio/mpeg", "", "áudio inválido", 200},
		{"invalid audio", "speak", "application/json", `{"error":"untrusted body"}`, "áudio inválido", 200},
		{"large audio", "speak", "audio/mpeg", strings.Repeat("a", audioLimit+1), "limite de tamanho", 200},
	} {
		t.Run(tc.name, func(t *testing.T) {
			server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
				w.Header().Set("Content-Type", tc.contentType)
				w.WriteHeader(tc.status)
				_, _ = io.WriteString(w, tc.body)
			}))
			defer server.Close()
			got := convert(t.Context(), server.Client(), server.URL, tc.operation, request{
				Key: "fixture", File: path, Text: "Pétala",
			})
			if !strings.Contains(got.Error, tc.expected) || got.Text != "" || len(got.Audio) != 0 {
				t.Fatalf("expected %q and no content, got %q", tc.expected, got.Error)
			}
		})
	}
}

func TestProviderDeadline(t *testing.T) {
	release := make(chan struct{})
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		<-release
	}))
	defer server.Close()
	defer close(release)

	ctx, cancel := context.WithTimeout(t.Context(), 30*time.Millisecond)
	defer cancel()
	got := convert(ctx, server.Client(), server.URL, "speak", request{Key: "fixture", Text: "Pétala"})
	if !strings.Contains(got.Error, "demorou") {
		t.Fatalf("expected a timeout error, got %q", got.Error)
	}
}

func checkRequest(t *testing.T, r *http.Request, path string) {
	t.Helper()
	if r.Method != http.MethodPost || r.URL.Path != path || r.Header.Get("xi-api-key") != "fixture" {
		t.Errorf("unexpected %s request to %s or missing authorization", r.Method, r.URL.Path)
	}
}
