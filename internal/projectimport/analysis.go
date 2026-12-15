package projectimport

import (
	"bytes"
	"context"
	"embed"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"slices"
	"strings"
)

//go:embed skill/SKILL.md
var skill embed.FS

type Analysis struct {
	StateSource  string        `json:"stateSource"`
	Observations []Observation `json:"observations"`
	Pending      []string      `json:"pending"`
	Plan         *Plan         `json:"plan,omitempty"`
}

type Observation struct {
	Path string `json:"path"`
	Text string `json:"text"`
}

// Analyze shares a bounded documentary snapshot, without copying the repository,
// the original file paths of the host, or the Git and harness stores.
func Analyze(ctx context.Context, folder, revision string, run func(context.Context, string, string) (string, error)) (Analysis, error) {
	plan, err := inspect(ctx, folder, "")
	if err != nil {
		return Analysis{}, err
	}
	if plan.Kind != "ambiguous" || plan.Fingerprint != revision {
		return Analysis{}, errors.New("atualize a inspeção do caso ambíguo antes de analisar com o agente")
	}
	instructions, err := skill.ReadFile("skill/SKILL.md")
	if err != nil {
		return Analysis{}, err
	}
	temp, err := os.MkdirTemp("", "aidlc-import-analysis-")
	if err != nil {
		return Analysis{}, err
	}
	defer os.RemoveAll(temp)
	root, err := os.OpenRoot(plan.Folder)
	if err != nil {
		return Analysis{}, err
	}
	defer root.Close()
	files := make([]string, 0, len(plan.Evidence))
	for _, item := range plan.Evidence {
		extension := strings.ToLower(filepath.Ext(item.Path))
		if extension != ".md" && extension != ".yaml" && extension != ".yml" && extension != ".json" {
			continue
		}
		source, err := root.Open(item.Path)
		if err != nil {
			return Analysis{}, err
		}
		data, err := io.ReadAll(io.LimitReader(source, (512<<10)+1))
		source.Close()
		if err != nil {
			return Analysis{}, err
		}
		if len(data) > 512<<10 {
			continue
		}
		if scopeID(string(data)) != item.Digest {
			return Analysis{}, errors.New("um documento mudou na preparação da análise")
		}
		destination := filepath.Join(temp, filepath.FromSlash(item.Path))
		if err := os.MkdirAll(filepath.Dir(destination), 0o700); err != nil {
			return Analysis{}, err
		}
		if err := os.WriteFile(destination, data, 0o600); err != nil {
			return Analysis{}, err
		}
		files = append(files, item.Path)
	}
	var candidates []string
	for _, candidate := range plan.Candidates {
		candidates = append(candidates, candidate.Path)
	}
	input, err := json.Marshal(struct {
		Documents       []string `json:"documents"`
		StateCandidates []string `json:"stateCandidates"`
	}{files, candidates})
	if err != nil {
		return Analysis{}, err
	}
	explanation, err := run(ctx, temp, string(instructions)+"\n\nDocumentos da inspeção:\n"+string(input))
	if err != nil {
		return Analysis{}, err
	}
	response, err := parseAnalysis(explanation, files, candidates)
	if err != nil {
		return response, err
	}
	current, err := inspect(ctx, folder, "")
	if err != nil {
		return Analysis{}, err
	}
	if current.Fingerprint != revision {
		return Analysis{}, errors.New("a pasta mudou durante a análise. Atualize a prévia")
	}
	if response.StateSource != "" {
		mapped, err := Inspect(ctx, folder, response.StateSource)
		if err != nil {
			return Analysis{}, err
		}
		if mapped.Kind == "adopt" {
			response.Plan = &mapped
		}
	}
	return response, nil
}

func parseAnalysis(output string, files, candidates []string) (Analysis, error) {
	var result struct {
		StateSource  string        `json:"stateSource"`
		Observations []Observation `json:"observations"`
		Pending      []string      `json:"pending"`
	}
	output = strings.TrimSpace(output)
	if strings.HasPrefix(output, "```json\n") && strings.HasSuffix(output, "\n```") {
		output = strings.TrimSuffix(strings.TrimPrefix(output, "```json\n"), "\n```")
	}
	if len(output) > 32<<10 {
		return Analysis{}, errors.New("a análise do agente excedeu o tamanho permitido")
	}
	decoder := json.NewDecoder(bytes.NewBufferString(output))
	decoder.DisallowUnknownFields()
	if decoder.Decode(&result) != nil || decoder.Decode(new(any)) != io.EOF {
		return Analysis{}, errors.New("o agente não retornou uma proposta no formato da importação")
	}
	if result.StateSource != "" && !slices.Contains(candidates, result.StateSource) {
		return Analysis{}, errors.New("o agente indicou um estado fora dos candidatos reconhecidos")
	}
	if len(result.Observations) > 16 || len(result.Pending) > 16 {
		return Analysis{}, errors.New("a proposta excedeu o número de observações permitido")
	}
	for _, observation := range result.Observations {
		if !slices.Contains(files, observation.Path) || strings.TrimSpace(observation.Text) == "" {
			return Analysis{}, fmt.Errorf("a observação precisa citar um documento da inspeção: %s", observation.Path)
		}
	}
	return Analysis{StateSource: result.StateSource, Observations: result.Observations, Pending: result.Pending}, nil
}
