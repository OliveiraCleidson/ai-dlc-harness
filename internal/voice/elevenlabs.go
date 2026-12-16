package voice

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"mime/multipart"
	"net/http"
	"os"
	"strings"
	"time"
)

const (
	audioLimit = 8 << 20
	voiceID    = "JBFqnCBsd6RMkjVDRZzb"
)

type request struct {
	Key  string `json:"key"`
	File string `json:"file"`
	Text string `json:"text"`
}

type result struct {
	Text  string `json:"text,omitempty"`
	Audio []byte `json:"audio,omitempty"`
	Error string `json:"error,omitempty"`
}

func Run(ctx context.Context, operation string, input io.Reader, output io.Writer) error {
	client := &http.Client{
		Timeout: 25 * time.Second,
		CheckRedirect: func(*http.Request, []*http.Request) error {
			return http.ErrUseLastResponse
		},
	}
	return run(ctx, client, "https://api.elevenlabs.io", operation, input, output)
}

func run(ctx context.Context, client *http.Client, base, operation string, input io.Reader, output io.Writer) error {
	var payload request
	if err := json.NewDecoder(io.LimitReader(input, 256<<10)).Decode(&payload); err != nil {
		return json.NewEncoder(output).Encode(result{Error: "A solicitação de voz é inválida."})
	}

	return json.NewEncoder(output).Encode(convert(ctx, client, base, operation, payload))
}

func convert(ctx context.Context, client *http.Client, base, operation string, payload request) result {
	if strings.TrimSpace(payload.Key) == "" {
		return result{Error: "Conecte sua chave da ElevenLabs para usar a voz."}
	}

	var body bytes.Buffer
	var path, contentType string
	switch operation {
	case "transcribe":
		multipartBody := multipart.NewWriter(&body)
		if err := addRecording(multipartBody, payload.File); err != nil {
			return result{Error: "Não foi possível ler a gravação. Grave novamente."}
		}
		path = "/v1/speech-to-text"
		contentType = multipartBody.FormDataContentType()
	case "speak":
		if strings.TrimSpace(payload.Text) == "" {
			return result{Error: "A resposta do agente não contém texto para ler."}
		}
		data, err := json.Marshal(map[string]string{"text": payload.Text, "model_id": "eleven_flash_v2_5"})
		if err != nil {
			return result{Error: "Não foi possível preparar o texto para a ElevenLabs."}
		}
		body.Write(data)
		path = "/v1/text-to-speech/" + voiceID + "?output_format=mp3_44100_128"
		contentType = "application/json"
	default:
		return result{Error: "Operação de voz desconhecida."}
	}

	req, err := http.NewRequestWithContext(ctx, http.MethodPost, base+path, &body)
	if err != nil {
		return result{Error: "Não foi possível preparar a chamada à ElevenLabs."}
	}
	req.Header.Set("Content-Type", contentType)
	req.Header.Set("xi-api-key", payload.Key)
	response, err := client.Do(req)
	if err != nil {
		return result{Error: responseError(err)}
	}
	defer response.Body.Close()

	switch response.StatusCode {
	case http.StatusOK:
	case http.StatusUnauthorized, http.StatusForbidden:
		return result{Error: "A ElevenLabs recusou a chave. Verifique a chave e as permissões para transcrever e gerar voz."}
	case http.StatusPaymentRequired, http.StatusTooManyRequests:
		return result{Error: "A ElevenLabs atingiu um limite de uso. Confira a cota e tente novamente."}
	default:
		return result{Error: "A ElevenLabs não conseguiu concluir a solicitação."}
	}

	data, err := io.ReadAll(io.LimitReader(response.Body, audioLimit+1))
	if err != nil {
		return result{Error: responseError(err)}
	}
	if len(data) > audioLimit {
		return result{Error: "A resposta da ElevenLabs excedeu o limite de tamanho."}
	}

	if operation == "speak" {
		if len(data) == 0 || !strings.HasPrefix(response.Header.Get("Content-Type"), "audio/") {
			return result{Error: "A ElevenLabs retornou áudio inválido."}
		}
		return result{Audio: data}
	}

	var transcript result
	if err := json.Unmarshal(data, &transcript); err != nil {
		return result{Error: "A ElevenLabs retornou uma transcrição inválida."}
	}
	phrase := strings.TrimSpace(transcript.Text)
	if phrase == "" {
		return result{Error: "Não encontramos fala na gravação. Grave novamente ou envie uma mensagem em texto."}
	}
	return result{Text: phrase}
}

func addRecording(writer *multipart.Writer, path string) error {
	file, err := os.Open(path)
	if err != nil {
		return err
	}
	defer file.Close()

	for name, value := range map[string]string{"model_id": "scribe_v3", "tag_audio_events": "false"} {
		if err := writer.WriteField(name, value); err != nil {
			return err
		}
	}
	part, err := writer.CreateFormFile("file", "gravacao.m4a")
	if err != nil {
		return err
	}
	const recordingLimit = 5 << 20
	size, err := io.Copy(part, io.LimitReader(file, recordingLimit+1))
	if err != nil {
		return err
	}
	if size == 0 || size > recordingLimit {
		return errors.New("invalid recording size")
	}
	return writer.Close()
}

func responseError(err error) string {
	if errors.Is(err, context.DeadlineExceeded) {
		return "A ElevenLabs demorou para responder. Tente novamente."
	}
	return "Não foi possível acessar a ElevenLabs. Verifique sua conexão e tente novamente."
}
