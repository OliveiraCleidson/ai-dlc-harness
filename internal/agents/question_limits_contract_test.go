package agents

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestQuestionValidationContract(t *testing.T) {
	root := os.Getenv("AIDLC_CONTRACT_DIR")
	if root == "" {
		t.Skip("run scripts/verify_contracts.py --case chat.question.v1")
	}
	field := func(id string) questionField {
		return questionField{ID: id, Header: "Formato", Prompt: "Qual o formato?", Custom: true, Options: []questionOption{}}
	}
	fields := func(count int) []questionField {
		var result []questionField
		for i := range count {
			result = append(result, field(fmt.Sprintf("field-%d", i)))
		}
		return result
	}
	options := func(count int) []questionOption {
		var result []questionOption
		for i := range count {
			result = append(result, questionOption{Label: fmt.Sprintf("Opção %d", i)})
		}
		return result
	}
	file, err := os.Create(filepath.Join(root, "question-limits.jsonl"))
	if err != nil {
		t.Fatal(err)
	}
	defer file.Close()
	encoder := json.NewEncoder(file)
	for _, probe := range []struct {
		name     string
		want     bool
		mutation func(*questionRequest)
	}{
		{"one-field-one-second", true, func(q *questionRequest) { q.Timeout = 1 }},
		{"five-fields-120-seconds", true, func(q *questionRequest) { q.Fields = fields(5) }},
		{"no-fields", false, func(q *questionRequest) { q.Fields = []questionField{} }},
		{"six-fields", false, func(q *questionRequest) { q.Fields = fields(6) }},
		{"eight-options", true, func(q *questionRequest) { q.Fields[0].Options = options(8) }},
		{"nine-options", false, func(q *questionRequest) { q.Fields[0].Options = options(9) }},
		{"zero-seconds", false, func(q *questionRequest) { q.Timeout = 0 }},
		{"121-seconds", false, func(q *questionRequest) { q.Timeout = 121 }},
		{"multibyte-at-limit", true, func(q *questionRequest) { q.Fields[0].Prompt = strings.Repeat("á", 1000) }},
		{"multibyte-over-limit", false, func(q *questionRequest) { q.Fields[0].Prompt = strings.Repeat("á", 1000) + "x" }},
		{"repeated-ids", false, func(q *questionRequest) { q.Fields = append(q.Fields, q.Fields[0]) }},
		{"nul-field-id", false, func(q *questionRequest) { q.Fields[0].ID = "id\x00" }},
		{"nul-request-id", false, func(q *questionRequest) { q.ID = "id\x00" }},
		{"unicode-equivalent-labels", false, func(q *questionRequest) {
			q.Fields[0].Options = []questionOption{{Label: "é"}, {Label: "e\u0301"}}
		}},
		{"unicode-distinct-labels", true, func(q *questionRequest) {
			q.Fields[0].Options = []questionOption{{Label: "é"}, {Label: "e"}}
		}},
		{"unicode-equivalent-field-ids", false, func(q *questionRequest) {
			q.Fields = []questionField{field("é"), field("e\u0301")}
		}},
	} {
		request := questionRequest{Version: 1, ID: "question", Turn: "turn", Fields: fields(1), Timeout: 120}
		probe.mutation(&request)
		accepted := request.valid()
		if accepted != probe.want {
			t.Errorf("FA34 %s: Go accepted=%t, expected=%t", probe.name, accepted, probe.want)
		}
		record := struct {
			Name     string          `json:"name"`
			Accepted bool            `json:"goAccepted"`
			Request  questionRequest `json:"request"`
		}{probe.name, accepted, request}
		if err := encoder.Encode(record); err != nil {
			t.Fatal(err)
		}
	}
}
