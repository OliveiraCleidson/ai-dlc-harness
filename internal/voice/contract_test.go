package voice

import (
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

type fixtureTransport func(*http.Request) (*http.Response, error)

func (fixture fixtureTransport) RoundTrip(request *http.Request) (*http.Response, error) {
	return fixture(request)
}

func TestVoiceContractExchange(t *testing.T) {
	root := os.Getenv("AIDLC_CONTRACT_DIR")
	if root == "" {
		t.Skip("run scripts/verify_contracts.py --family media for the cross-language exchange")
	}
	for operation, output := range map[string]string{"speak": "\x01\x02\x03", "transcribe": `{"text":"Texto sintético"}`} {
		t.Run(operation, func(t *testing.T) {
			request, err := os.Open(filepath.Join(root, "voice-input-"+operation+".json"))
			if err != nil {
				t.Fatal(err)
			}
			defer request.Close()
			file, err := os.Create(filepath.Join(root, "voice-"+operation+".json"))
			if err != nil {
				t.Fatal(err)
			}
			defer file.Close()
			client := &http.Client{Transport: fixtureTransport(func(req *http.Request) (*http.Response, error) {
				if req.URL.Host != "fixture.invalid" || req.Header.Get("xi-api-key") != "synthetic-fixture-key" {
					t.Fatal("FA34 voice: request route or fixture key differs")
				}
				body, err := io.ReadAll(req.Body)
				if err != nil {
					t.Fatal(err)
				}
				if operation == "speak" && (!strings.HasPrefix(req.URL.Path, "/v1/text-to-speech/") ||
					!strings.Contains(string(body), "Síntese")) {
					t.Fatal("FA34 Swift → Go voice: lost text")
				}
				if operation == "transcribe" && (req.URL.Path != "/v1/speech-to-text" ||
					!strings.Contains(string(body), "synthetic-recording")) {
					t.Fatal("FA34 Swift → Go voice: lost audio")
				}
				contentType := "application/json"
				if operation == "speak" {
					contentType = "audio/mpeg"
				}
				return &http.Response{StatusCode: 200, Header: http.Header{"Content-Type": {contentType}},
					Body: io.NopCloser(strings.NewReader(output))}, nil
			})}
			if err := run(t.Context(), client, "http://fixture.invalid", operation, request, file); err != nil {
				t.Fatal(err)
			}
		})
	}
}
