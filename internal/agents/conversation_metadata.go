package agents

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"time"
)

const metadataSchema = `{
  "type": "object",
  "properties": {
    "title": {"type": ["string", "null"]},
    "suggestions": {"type": "array", "items": {"type": "string"}}
  },
  "required": ["title", "suggestions"],
  "additionalProperties": false
}`

func GenerateConversationMetadata(ctx context.Context, prompt string) (json.RawMessage, error) {
	if strings.TrimSpace(prompt) == "" || len(prompt) > 32<<10 {
		return nil, errors.New("contexto inválido para gerar sugestões")
	}
	search := newSearchPath()
	cli := search.find("codex")
	if cli == "" {
		return nil, errors.New("Codex CLI indisponível")
	}
	dir, err := os.MkdirTemp("", "aidlc-metadata-")
	if err != nil {
		return nil, err
	}
	defer os.RemoveAll(dir)
	schema := filepath.Join(dir, "schema.json")
	answer := filepath.Join(dir, "answer.json")
	if err := os.WriteFile(schema, []byte(metadataSchema), 0600); err != nil {
		return nil, err
	}
	ctx, cancel := context.WithTimeout(ctx, 40*time.Second)
	defer cancel()
	command := exec.CommandContext(ctx, cli, "-a", "never", "exec",
		"--sandbox", "read-only", "--skip-git-repo-check", "--ephemeral", "--ignore-user-config", "--ignore-rules",
		"--disable", "shell_tool", "--disable", "unified_exec", "--disable", "apps",
		"--disable", "image_generation", "--disable", "hooks", "--disable", "multi_agent",
		"--disable", "multi_agent_v2", "-c", `web_search="disabled"`, "-c", `model_reasoning_effort="low"`,
		"--output-schema", schema, "--output-last-message", answer, "-")
	command.Dir = dir
	command.Env = slices.DeleteFunc(search.env(), func(value string) bool {
		return strings.HasPrefix(value, "OPENAI_API_KEY=") || strings.HasPrefix(value, "CODEX_API_KEY=")
	})
	command.Stdin = strings.NewReader(prompt)
	if err := command.Run(); err != nil {
		if ctx.Err() != nil {
			return nil, ctx.Err()
		}
		return nil, errors.New("o Codex CLI não conseguiu gerar os metadados")
	}
	file, err := os.Open(answer)
	if err != nil {
		return nil, errors.New("o Codex CLI não retornou metadados")
	}
	defer file.Close()
	data, err := io.ReadAll(io.LimitReader(file, (8<<10)+1))
	if err != nil || len(data) > 8<<10 || !json.Valid(data) {
		return nil, errors.New("o Codex CLI não retornou metadados válidos")
	}
	return json.RawMessage(data), nil
}
