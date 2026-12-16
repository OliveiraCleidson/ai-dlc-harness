package agents

import (
	"encoding/json"
	"reflect"
	"runtime"
	"testing"
)

func TestConversationMetadataUsesIsolatedCodexSession(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("fixture uses a POSIX shell")
	}
	bin := t.TempDir()
	t.Setenv("PATH", bin)
	t.Setenv("OPENAI_API_KEY", "ignored-test-key")
	writeCommand(t, bin, "codex", `
case " $* " in *" -a never exec "*"--sandbox read-only "*"--ephemeral "*"--ignore-user-config "*"--disable shell_tool "*) ;; *) exit 1 ;; esac
test -z "$OPENAI_API_KEY" || exit 2
test -f schema.json || exit 3
test ! -e .git || exit 4
IFS= read -r prompt
test "$prompt" = "Contexto sintético" || exit 5
printf '%s\n' '{"title":"Catálogo fictício","suggestions":["Definir o ISBN"]}' > answer.json
`)
	result, err := GenerateConversationMetadata(t.Context(), "Contexto sintético")
	if err != nil {
		t.Fatal(err)
	}
	var metadata struct {
		Title       string   `json:"title"`
		Suggestions []string `json:"suggestions"`
	}
	if err := json.Unmarshal(result, &metadata); err != nil || metadata.Title != "Catálogo fictício" ||
		!reflect.DeepEqual(metadata.Suggestions, []string{"Definir o ISBN"}) {
		t.Fatalf("unexpected metadata: %+v (%v)", metadata, err)
	}
}
