package agents

import (
	"encoding/json"
	"os"
	"path/filepath"
	"slices"
	"testing"
)

func TestChatContentExchange(t *testing.T) {
	root := os.Getenv("AIDLC_CONTRACT_DIR")
	if root == "" {
		t.Skip("run scripts/verify_contracts.py --case chat.content.v1")
	}
	t.Run("produce", func(t *testing.T) {
		file, err := os.Create(filepath.Join(root, "content.jsonl"))
		if err != nil {
			t.Fatal(err)
		}
		defer file.Close()
		yes := true
		encoder := json.NewEncoder(file)
		tool := chatTool{ID: "tool", Title: "Inspecionar", Status: "in_progress"}
		for _, event := range []ChatEvent{
			{Kind: "ready", Provider: "codex", Transport: "codex-app-server", ResumeID: "session",
				ModelValue: "a", ModelName: "Modelo A", CanAttachImage: &yes, CanSteer: true,
				Skills: []slashCommand{{Name: "revisar", Description: "Revise"}},
				Models: []modelChoice{{Value: "a", Name: "Modelo A"}, {Value: "b", Name: "Modelo B"}}},
			{Kind: "modelResult", Request: "obsolete", ModelValue: "wrong"},
			{Kind: "accepted", TurnID: "remote-turn"},
			{Kind: "text", ItemID: "response", Text: "Fragmento"},
			{Kind: "future", Text: "Ignore"},
			{Kind: "text", ItemID: "response", Text: "Resposta canônica", Replace: true},
			{Kind: "progress", ItemID: "comment", Text: "Em revisão"},
			{Kind: "progress", ItemID: "comment", Text: "Revisado", Replace: true},
			{Kind: "tool", Tool: &tool},
			{Kind: "tool"},
			{Kind: "toolOutput", ItemID: "tool", Text: "Saída"},
			{Kind: "tool", Tool: &chatTool{ID: "tool", Status: "completed"}},
			{Kind: "artifact", ItemID: "image", Artifact: &chatArtifact{ID: "image", Path: "diagrama.png", MimeType: "image/png"}},
			{Kind: "commands", Commands: []slashCommand{{Name: "plan", Description: "Planeje"}}},
			{Kind: "contextUsage", ContextUsage: &chatContextUsage{Session: "stale", Used: 999, Window: 1000}},
			{Kind: "contextUsage", ContextUsage: &chatContextUsage{Session: "session", Model: "a", Used: 100, Window: 1000}},
			{Kind: "permission", Permission: &chatPermission{Request: "provider-permission", Tool: chatTool{ID: "permission"},
				Options: []permissionOption{{ID: "allow", Name: "Autorizar ferramenta", Kind: "allow_once"}}}},
			{Kind: "permissionResolved", Request: "provider-permission"},
			{Kind: "notice", Text: "Aviso sintético"},
			{Kind: "steerResult", Request: "obsolete"},
			{Kind: "steerUnavailable"},
			{Kind: "done", Text: "end_turn"},
			{Kind: "models", ModelValue: "b", ModelName: "Modelo B"},
			{Kind: "disconnected", Text: "Fim do processo"},
			{Kind: "error", Detail: "resume_unavailable", Text: "Sessão antiga"},
			{Kind: "error", Detail: "project_access_unavailable", Text: "Proteção indisponível"},
			{Kind: "error", Detail: "turn_timeout", Text: "Prazo", Diagnostic: DescribeChatFailure(ErrTurnTimeout)},
			{Kind: "error", Detail: "stop_unconfirmed", Text: "Parada incerta"},
			{Kind: "error", Text: "Falha genérica"},
		} {
			if err := encoder.Encode(event); err != nil {
				t.Fatal(err)
			}
		}
	})
	t.Run("consume", func(t *testing.T) {
		stream, err := os.Open(filepath.Join(root, "content-commands.jsonl"))
		if err != nil {
			t.Fatal(err)
		}
		defer stream.Close()
		var commands []chatCommand
		for command := range readChatCommands(t.Context(), stream) {
			if command.err != nil {
				t.Fatal(command.err)
			}
			commands = append(commands, command)
		}
		if len(commands) != 4 {
			t.Fatalf("FA34 Swift → Go: expected four intents, got %d", len(commands))
		}
		if commands[0].Model != "b" || commands[0].OptionRequest == "" ||
			commands[1].Text != "Pedido sintético" || !slices.Equal(commands[1].References, []string{"docs/a.md"}) ||
			!slices.Equal(commands[1].Images, []string{"synthetic.png"}) || !slices.Equal(commands[1].Skills, []string{"revisar"}) ||
			commands[2].SteerTurn != "remote-turn" || commands[2].Text != "Oriente" || commands[2].DeliveryRequest == "" ||
			commands[3].Permission != "provider-permission" || commands[3].Option != "allow" {
			t.Fatal("FA34 Swift → Go: mixed or missing model, prompt, file, skill, steering or permission fields")
		}
	})
}
