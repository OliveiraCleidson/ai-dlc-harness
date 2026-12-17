package agents

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"os"
	"path/filepath"
	"reflect"
	"runtime"
	"strings"
	"testing"
	"time"

	"aidlc/internal/workflow"
)

func TestIdleACPReportsDisconnect(t *testing.T) {
	inbox := make(chan rpcMessage)
	close(inbox)
	commands := chatCommands{input: make(chan chatCommand)}
	ctx, cancel := context.WithTimeout(context.Background(), time.Second)
	defer cancel()
	command, ok := commands.next(ctx, &acpConnection{inbox: inbox}, nil)
	if !ok || !errors.Is(command.err, ErrAgentDisconnected) {
		t.Fatalf("expected idle disconnect, got %#v (available: %t)", command, ok)
	}
}

func TestACPWriteToClosedPipeReportsDisconnect(t *testing.T) {
	reader, writer := io.Pipe()
	defer writer.Close()
	reader.Close()
	connection := &acpConnection{stdin: writer}
	if err := connection.send(rpcMessage{Method: "fixture"}); !errors.Is(err, ErrAgentDisconnected) {
		t.Fatalf("expected disconnect, got %v", err)
	}
}

func TestProjectAssistantUsesProjectDirectoryWithoutWorkflowProfile(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("fixture uses a POSIX shell")
	}
	bin, workspace := t.TempDir(), t.TempDir()
	t.Setenv("PATH", bin)
	writeCommand(t, bin, "kiro-cli", `
IFS= read -r request
case "$request" in *'"method":"initialize"'*) ;; *) exit 1 ;; esac
printf '%s\n' '{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1}}'
IFS= read -r request
case "$request" in *'"customAgents"'*) exit 2 ;; esac
case "$request" in *'"method":"session/new"'*'"cwd":"'"$(pwd -P)"'"'*) ;; *) exit 3 ;; esac
printf '%s\n' '{"jsonrpc":"2.0","id":2,"result":{"sessionId":"assistant-session"}}'
# The client closes stdin after receiving the session response.
IFS= read -r request && exit 4
exit 0
`)
	var output bytes.Buffer
	if err := ProjectAssistant(t.Context(), workspace, "kiro", "", strings.NewReader(""), &output); err != nil {
		t.Fatal(err)
	}
	var event ChatEvent
	if err := json.NewDecoder(&output).Decode(&event); err != nil || event.Kind != "ready" || event.Provider != "kiro" {
		t.Fatalf("unexpected assistant event: %+v, %v", event, err)
	}
	if err := ProjectAssistant(t.Context(), filepath.Join(workspace, "missing"), "kiro", "", strings.NewReader(""), io.Discard); err == nil {
		t.Fatal("started an assistant with a missing workspace")
	}
}

func TestPortableWorkflowSuppliesProfileWithoutKiroMetadata(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("fixture uses a POSIX shell")
	}
	dir := t.TempDir()
	if err := workflow.Prepare(dir); err != nil {
		t.Fatal(err)
	}
	for _, name := range []string{workflow.VisionPath, workflow.EnvironmentPath} {
		if err := os.WriteFile(filepath.Join(dir, name), []byte("Entrada confirmada"), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	profile, err := workflow.LoadProfile(dir, workflow.ExecutionProfile)
	if err != nil {
		t.Fatal(err)
	}
	writeCommand(t, dir, "portable-profile", `
IFS= read -r request
printf '%s\n' '{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1,"agentCapabilities":{"loadSession":true}}}'
IFS= read -r request
case "$request" in *'"customAgents"'*) exit 2 ;; esac
case "$request" in *'"method":"session/new"'*) ;; *) exit 3 ;; esac
printf '%s\n' '{"jsonrpc":"2.0","id":2,"result":{"sessionId":"portable"}}'
IFS= read -r request
case "$request" in *'.aidlc-interface/skills/excalidraw-diagrams/SKILL.md'*'.aidlc-interface/skills/html-wireframes/SKILL.md'*'Mensagem da pessoa:'*'Qual é o próximo passo?'*) ;; *) exit 4 ;; esac
printf '%s\n' '{"jsonrpc":"2.0","id":3,"result":{"stopReason":"end_turn"}}'
`)
	connection, err := startACP(t.Context(), os.Environ(), dir, filepath.Join(dir, "portable-profile"), nil)
	if err != nil {
		t.Fatal(err)
	}
	defer connection.close()
	var output bytes.Buffer
	input := strings.NewReader("{\"text\":\"Qual é o próximo passo?\"}\n")
	if err := runChat(t.Context(), connection, dir, "", input, &output, &profile, "claude"); err != nil {
		t.Fatal(err)
	}
	decoder := json.NewDecoder(&output)
	var ready, written, done ChatEvent
	if err := decoder.Decode(&ready); err != nil || ready.Provider != "claude" || ready.ProfileRevision != profile.Revision || ready.ResumeID != "portable" {
		t.Fatalf("unexpected portable ready event: %+v, %v", ready, err)
	}
	if err := decoder.Decode(&written); err != nil || written.Kind != "diagnostic" || written.Detail != "agent_request_written" ||
		written.Diagnostic == nil || written.Diagnostic.Phase != "session/prompt" {
		t.Fatalf("agent request diagnostic: %+v, %v", written, err)
	}
	if err := decoder.Decode(&done); err != nil || done.Kind != "done" {
		t.Fatalf("agent did not confirm the workflow turn: %+v, %v", done, err)
	}
}

func TestProjectChatRequiresConfirmedMode(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("fixture uses a POSIX shell")
	}
	dir := t.TempDir()
	writeCommand(t, dir, "project-mode-fixture", `
IFS= read -r request
printf '%s\n' '{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1}}'
IFS= read -r request
case "$request" in *'"customAgents":['*'"modeId":"aidlc-preparacao-v1"'*'"cwd":"'"$(pwd -P)"'"'*) ;; *) exit 2 ;; esac
printf '%s\n' '{"jsonrpc":"2.0","id":2,"result":{"sessionId":"fixture","modes":{"currentModeId":"vibe"}}}'
`)
	dir, err := filepath.EvalSymlinks(dir)
	if err != nil {
		t.Fatal(err)
	}
	connection, err := startACP(t.Context(), os.Environ(), dir, filepath.Join(dir, "project-mode-fixture"), nil)
	if err != nil {
		t.Fatal(err)
	}
	defer connection.close()
	var output bytes.Buffer
	profile := workflow.Profile{ID: workflow.PreparationProfile, Name: "Preparação"}
	input := strings.NewReader("{\"text\":\"não enviar sem confirmar perfil\"}\n")
	if err := runChat(t.Context(), connection, dir, "", input, &output, &profile, "kiro"); err == nil ||
		!strings.Contains(err.Error(), "não confirmou") || output.Len() != 0 {
		t.Fatalf("unconfirmed fallback was not blocked: %v, %s", err, output.String())
	}
}

func TestProjectSessionLoadRequiresConfirmedProfile(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("fixture uses a POSIX shell")
	}
	for _, variant := range []struct {
		name, mode string
		wantReady  bool
	}{
		{"confirmed", `,"modes":{"currentModeId":"aidlc-execucao-v1"}`, true},
		{"missing", "", false},
		{"different", `,"modes":{"currentModeId":"vibe"}`, false},
	} {
		t.Run(variant.name, func(t *testing.T) {
			dir, err := filepath.EvalSymlinks(t.TempDir())
			if err != nil {
				t.Fatal(err)
			}
			writeCommand(t, dir, "project-load-fixture", `
IFS= read -r request
printf '%s\n' '{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1,"agentCapabilities":{"loadSession":true}}}'
IFS= read -r request
case "$request" in *'"method":"session/load"'*'"includeMcpJson":false'*'"cwd":"'"$(pwd -P)"'"'*'"sessionId":"saved-project"'*) ;; *) exit 2 ;; esac
printf '%s\n' '{"jsonrpc":"2.0","id":2,"result":{"sessionId":"saved-project"`+variant.mode+`}}'
# Keep the adapter open until the client handles the load result.
IFS= read -r request && exit 3
exit 0
`)
			connection, err := startACP(t.Context(), os.Environ(), dir, filepath.Join(dir, "project-load-fixture"), nil)
			if err != nil {
				t.Fatal(err)
			}
			defer connection.close()
			var output bytes.Buffer
			profile := workflow.Profile{ID: workflow.ExecutionProfile, Name: "Execução v1", Revision: "revision"}
			err = runChat(t.Context(), connection, dir, "saved-project", strings.NewReader(""), &output, &profile, "kiro")
			if !variant.wantReady {
				if err == nil || !strings.Contains(err.Error(), "não confirmou") || output.Len() != 0 {
					t.Fatalf("unconfirmed load sent output: %v, %s", err, output.String())
				}
				return
			}
			var event ChatEvent
			if err != nil || json.NewDecoder(&output).Decode(&event) != nil || event.Kind != "ready" ||
				event.ResumeID != "saved-project" || event.ProfileRevision != "revision" || event.Provider != "kiro" || event.Transport != "acp" {
				t.Fatalf("failed to resume the configured profile: %+v, %v", event, err)
			}
		})
	}
}

func TestProjectChatRejectsChangedProfileBeforeLaunching(t *testing.T) {
	dir := t.TempDir()
	if err := workflow.Prepare(dir); err != nil {
		t.Fatal(err)
	}
	err := ProjectChat(t.Context(), dir, workflow.PreparationProfile, "saved", "old", strings.NewReader(""), io.Discard)
	if err == nil || !strings.Contains(err.Error(), "perfil mudaram") {
		t.Fatalf("changed profile should require a fresh session: %v", err)
	}
}

func TestChatStreamsMultiplePromptsInOneSession(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("fixture uses a POSIX shell")
	}
	dir := t.TempDir()
	writeCommand(t, dir, "fixture", `
IFS= read -r request
case "$request" in *'"method":"initialize"'*) ;; *) exit 1 ;; esac
printf '%s\n' '{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1}}'
IFS= read -r request
case "$request" in *'"method":"session/new"'*) ;; *) exit 2 ;; esac
printf '%s\n' '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"test-session","update":{"sessionUpdate":"config_option_update","configOptions":[{"id":"model","category":"model","type":"select","currentValue":"standard","options":[{"value":"standard","name":"Padrão"},{"group":"extra","options":[{"value":"other","name":"Alternativo"}]}]}]}}}'
printf '%s\n' '{"jsonrpc":"2.0","id":2,"result":{"sessionId":"test-session"}}'
IFS= read -r request
case "$request" in *'"method":"session/set_config_option"'*'"value":"other"'*) ;; *) exit 5 ;; esac
printf '%s\n' '{"jsonrpc":"2.0","id":3,"result":{"configOptions":[{"id":"model","category":"model","type":"select","currentValue":"other","options":[{"value":"standard","name":"Padrão"},{"value":"other","name":"Alternativo"}]}]}}'
IFS= read -r request
case "$request" in *'"method":"session/set_config_option"'*'"value":"standard"'*) ;; *) exit 6 ;; esac
printf '%s\n' '{"jsonrpc":"2.0","id":4,"error":{"code":-32602,"message":"Opção recusada"}}'
for turn in 5 6; do
    IFS= read -r request
    case "$request" in *'"method":"session/prompt"'*'"sessionId":"test-session"'*) ;; *) exit 3 ;; esac
    printf '%s\n' '{"jsonrpc":"2.0","id":"permission","method":"session/request_permission","params":{}}'
    IFS= read -r reply
    case "$reply" in *'"id":"permission"'*'"outcome":"cancelled"'*) ;; *) exit 4 ;; esac
    printf '%s\n' '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"other","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"ignored"}}}}'
    printf '%s\n' '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"other","update":{"sessionUpdate":"usage_update","used":3,"size":10}}}'
    printf '%s\n' '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"test-session","update":{"sessionUpdate":"usage_update","used":7,"size":10}}}'
    printf '%s\n' '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"test-session","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"Olá"}}}}'
    printf '%s\n' '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"test-session","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"!"}}}}'
    printf '{"jsonrpc":"2.0","id":%s,"result":{"stopReason":"end_turn"}}\n' "$turn"
done
`)
	connection, err := startACP(t.Context(), os.Environ(), dir, filepath.Join(dir, "fixture"), nil)
	if err != nil {
		t.Fatal(err)
	}
	defer connection.close()
	var output bytes.Buffer
	input := strings.NewReader(`{"model":"inexistente","optionRequest":"absent"}
{"model":"other","optionRequest":"accepted"}
{"model":"standard","optionRequest":"refused"}
{"text":"um"}
{"text":"dois"}
`)
	if err := runChat(t.Context(), connection, dir, "", input, &output, nil, "claude"); err != nil {
		t.Fatal(err)
	}

	decoder := json.NewDecoder(&output)
	var events []ChatEvent
	for {
		var event ChatEvent
		if err := decoder.Decode(&event); err != nil {
			if errors.Is(err, io.EOF) {
				break
			}
			t.Fatal(err)
		}
		events = append(events, event)
	}
	choices := []modelChoice{{Value: "standard", Name: "Padrão"}, {Value: "other", Name: "Alternativo"}}
	want := []ChatEvent{
		{Kind: "ready", Provider: "claude", Transport: "acp", SessionID: "test-session", ModelName: "Padrão", ModelValue: "standard", Models: choices},
		{Kind: "modelResult", Request: "absent", Text: "Este modelo não está disponível nesta sessão.", ModelName: "Padrão", ModelValue: "standard", Models: choices},
		{Kind: "modelResult", Request: "accepted", ModelName: "Alternativo", ModelValue: "other", Models: choices},
		{Kind: "modelResult", Request: "refused", Text: "Opção recusada (ACP -32602)", ModelName: "Alternativo", ModelValue: "other", Models: choices},
	}
	for index := range 2 {
		want = append(want, ChatEvent{Kind: "diagnostic", Detail: "agent_request_written", Diagnostic: &ChatDiagnostic{Phase: "session/prompt"}})
		want = append(want, ChatEvent{Kind: "notice", Text: "Pedido de permissão cancelado nesta conversa."})
		if index == 0 {
			want = append(want, ChatEvent{Kind: "contextUsage", ContextUsage: &chatContextUsage{
				Session: "test-session", Model: "other", Used: 7, Window: 10, Estimated: true}})
		}
		want = append(want, ChatEvent{Kind: "text", Text: "Olá"}, ChatEvent{Kind: "text", Text: "!"}, ChatEvent{Kind: "done", Text: "end_turn"})
	}
	if !reflect.DeepEqual(events, want) {
		t.Fatalf("unexpected events: %+v", events)
	}
}

func TestChatToolsPermissionsAndCancellation(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("fixture uses a POSIX shell")
	}
	ctx, cancel := context.WithTimeout(t.Context(), 8*time.Second)
	defer cancel()
	dir := t.TempDir()
	writeCommand(t, dir, "controlled", `
IFS= read -r request
printf '%s\n' '{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1}}'
IFS= read -r request
printf '%s\n' '{"jsonrpc":"2.0","id":2,"result":{"sessionId":"session"}}'
IFS= read -r request
case "$request" in *'"method":"session/prompt"'*) ;; *) exit 1 ;; esac
printf '%s\n' '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"another","update":{"sessionUpdate":"tool_call","toolCallId":"foreign"}}}'
printf '%s\n' '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"session","update":{"sessionUpdate":"tool_call","toolCallId":"read","title":"Read file","status":"in_progress"}}}'
printf '%s\n' '{"jsonrpc":"2.0","id":82,"method":"session/request_permission","params":{"sessionId":"session","toolCall":{"toolCallId":"read"},"options":[{"optionId":"read-once","name":"Allow once","kind":"allow_once"}]}}'
IFS= read -r reply
case "$reply" in *'"id":82'*'"optionId":"read-once"'*'"outcome":"selected"'*) ;; *) exit 2 ;; esac
printf '%s\n' '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"session","update":{"sessionUpdate":"tool_call_update","toolCallId":"read","status":"completed","rawOutput":"result","content":[{"type":"content","content":{"type":"text","text":"result"}}]}}}'
printf '%s\n' '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"session","update":{"sessionUpdate":"tool_call","toolCallId":"list","title":"List files","status":"pending"}}}'
printf '%s\n' '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"session","update":{"sessionUpdate":"tool_call_update","toolCallId":"list","status":"completed","rawOutput":[{"type":"text","text":"result"}]}}}'
printf '%s\n' '{"jsonrpc":"2.0","id":3,"result":{"stopReason":"end_turn"}}'
IFS= read -r request
case "$request" in *'"method":"session/prompt"'*) ;; *) exit 3 ;; esac
printf '%s\n' '{"jsonrpc":"2.0","id":"wait","method":"session/request_permission","params":{"sessionId":"session","toolCall":{"toolCallId":"wait"},"options":[{"optionId":"allow","name":"Allow","kind":"allow_once"}]}}'
IFS= read -r reply
case "$reply" in *'"method":"session/cancel"'*'"sessionId":"session"'*) ;; *) exit 4 ;; esac
IFS= read -r reply
case "$reply" in *'"id":"wait"'*'"outcome":"cancelled"'*) ;; *) exit 5 ;; esac
printf '%s\n' '{"jsonrpc":"2.0","id":4,"result":{"stopReason":"cancelled"}}'
IFS= read -r request
case "$request" in *'"method":"session/prompt"'*'"sessionId":"session"'*) ;; *) exit 6 ;; esac
printf '%s\n' '{"jsonrpc":"2.0","id":5,"result":{"stopReason":"end_turn"}}'
# Keep the transport open until the client closes it after the final turn.
IFS= read -r request || :
`)
	connection, err := startACP(ctx, os.Environ(), dir, filepath.Join(dir, "controlled"), nil)
	if err != nil {
		t.Fatal(err)
	}
	defer connection.close()

	input, commands := io.Pipe()
	output, events := io.Pipe()
	defer input.Close()
	defer commands.Close()
	defer output.Close()
	defer events.Close()
	done := make(chan error, 1)
	go func() {
		err := runChat(ctx, connection, dir, "", input, events, nil, "claude")
		_ = events.CloseWithError(err)
		done <- err
	}()
	decoder := json.NewDecoder(output)
	encoder := json.NewEncoder(commands)
	next := func(kind string) ChatEvent {
		t.Helper()
		var event ChatEvent
		if err := decoder.Decode(&event); err != nil || event.Kind != kind {
			t.Fatalf("wanted %s, got %+v (%v)", kind, event, err)
		}
		return event
	}
	send := func(command chatCommand) {
		t.Helper()
		if err := encoder.Encode(command); err != nil {
			t.Fatal(err)
		}
	}

	next("ready")
	send(chatCommand{Text: "one"})
	next("diagnostic")
	if tool := next("tool").Tool; tool == nil || tool.ID != "read" || tool.Status != "in_progress" {
		t.Fatalf("unexpected tool: %+v", tool)
	}
	request := next("permission").Permission
	if request == nil || request.Request == "" || len(request.Options) != 1 || request.Options[0].ID != "read-once" {
		t.Fatalf("unexpected permission: %+v", request)
	}
	send(chatCommand{Permission: "82", Option: "read-once"})
	send(chatCommand{Permission: request.Request, Option: "unadvertised"})
	send(chatCommand{Permission: request.Request, Option: "read-once"})
	next("permissionResolved")
	if tool := next("tool").Tool; tool == nil || tool.ID != "read" || tool.Status != "completed" ||
		len(tool.Content) != 1 || tool.Content[0].Content == nil || tool.Content[0].Content.Text != "result" {
		t.Fatalf("unexpected tool result: %+v", tool)
	}
	if tool := next("tool").Tool; tool == nil || tool.ID != "list" || tool.Status != "pending" {
		t.Fatalf("unexpected pending tool: %+v", tool)
	}
	if tool := next("tool").Tool; tool == nil || tool.ID != "list" || tool.Status != "completed" {
		t.Fatalf("unexpected completion with array output: %+v", tool)
	}
	next("done")

	send(chatCommand{Text: "two"})
	next("diagnostic")
	next("permission")
	send(chatCommand{Cancel: true})
	next("permissionResolved")
	if event := next("done"); event.Text != "cancelled" {
		t.Fatalf("unexpected stop reason: %q", event.Text)
	}

	send(chatCommand{Text: "three"})
	next("diagnostic")
	next("done")
	_ = commands.Close()
	if err := <-done; err != nil {
		t.Fatal(err)
	}
}

func TestChatUsesOnlySupportedSelectOptions(t *testing.T) {
	options := []json.RawMessage{
		json.RawMessage(`{"id":"extra","category":"other","type":"select","options":[{"value":"x","name":"Other"}]}`),
		json.RawMessage(`{"id":"mode","name":"Mode","category":"mode","type":"select","currentValue":"ask","options":[{"value":"ask","name":"Ask"},{"value":"plan","name":"Plan"}]}`),
		json.RawMessage(`{"id":"thinking","name":"Effort","category":"thought_level","type":"select","currentValue":"high","options":[{"value":"high","name":"High"}]}`),
	}
	event := readChatSettings(options).event("ready", "")
	if len(event.Controls) != 2 || event.Controls[0].ID != "mode" || event.Controls[0].currentName() != "Ask" ||
		event.Controls[1].ID != "thinking" || event.Controls[1].currentName() != "High" {
		t.Fatalf("unexpected controls: %+v", event.Controls)
	}
}

func TestChatLoadsAdvertisedSessionWithoutDuplicatingLocalHistory(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("fixture uses a POSIX shell")
	}
	ctx, cancel := context.WithTimeout(t.Context(), 5*time.Second)
	defer cancel()
	dir := t.TempDir()
	writeCommand(t, dir, "loadable", `
IFS= read -r request
printf '%s\n' '{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1,"agentCapabilities":{"loadSession":true}}}'
IFS= read -r request
case "$request" in *'"method":"session/load"'*'"sessionId":"saved"'*) ;; *) exit 1 ;; esac
printf '%s\n' '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"saved","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"old history"}}}}'
printf '%s\n' '{"jsonrpc":"2.0","id":2,"result":{}}'
IFS= read -r request
case "$request" in *'"method":"session/prompt"'*'"sessionId":"saved"'*) ;; *) exit 2 ;; esac
printf '%s\n' '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"saved","update":{"sessionUpdate":"available_commands_update","availableCommands":[{"name":"help","description":"Help"}]}}}'
printf '%s\n' '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"saved","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"new answer"}}}}'
printf '%s\n' '{"jsonrpc":"2.0","id":3,"result":{"stopReason":"end_turn"}}'
`)
	connection, err := startACP(ctx, os.Environ(), dir, filepath.Join(dir, "loadable"), nil)
	if err != nil {
		t.Fatal(err)
	}
	defer connection.close()
	var output bytes.Buffer
	if err := runChat(ctx, connection, dir, "saved", strings.NewReader("{\"text\":\"continue\"}\n"), &output, nil, "claude"); err != nil {
		t.Fatal(err)
	}
	want := []ChatEvent{
		{Kind: "ready", Provider: "claude", Transport: "acp", ResumeID: "saved", SessionID: "saved"},
		{Kind: "diagnostic", Detail: "agent_request_written", Diagnostic: &ChatDiagnostic{Phase: "session/prompt"}},
		{Kind: "commands", Commands: []slashCommand{{Name: "help", Description: "Help"}}},
		{Kind: "text", Text: "new answer"},
		{Kind: "done", Text: "end_turn"},
	}
	decoder := json.NewDecoder(&output)
	for _, expected := range want {
		var event ChatEvent
		if err := decoder.Decode(&event); err != nil || !reflect.DeepEqual(event, expected) {
			t.Fatalf("wanted %+v, got %+v (%v)", expected, event, err)
		}
	}
}
