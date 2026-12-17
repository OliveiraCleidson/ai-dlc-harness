package agents

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"time"

	"aidlc/internal/harness"
	"aidlc/internal/projectlock"
	"aidlc/internal/workflow"
)

type ChatEvent struct {
	Kind             string            `json:"kind"`
	Diagnostic       *ChatDiagnostic   `json:"diagnostic,omitempty"`
	Provider         string            `json:"provider,omitempty"`
	Transport        string            `json:"transport,omitempty"`
	Text             string            `json:"text,omitempty"`
	ModelName        string            `json:"modelName,omitempty"`
	ModelValue       string            `json:"modelValue,omitempty"`
	Controls         []chatSelect      `json:"controls,omitempty"`
	Models           []modelChoice     `json:"models,omitempty"`
	Tool             *chatTool         `json:"tool,omitempty"`
	Permission       *chatPermission   `json:"permission,omitempty"`
	Request          string            `json:"request,omitempty"`
	ResumeID         string            `json:"resumeId,omitempty"`
	ProfileRevision  string            `json:"profileRevision,omitempty"`
	Commands         []slashCommand    `json:"commands,omitempty"`
	ItemID           string            `json:"itemId,omitempty"`
	Replace          bool              `json:"replace,omitempty"`
	Artifact         *chatArtifact     `json:"artifact,omitempty"`
	Detail           string            `json:"detail,omitempty"`
	Workspace        string            `json:"workspace,omitempty"`
	ProjectRole      projectRole       `json:"projectRole,omitempty"`
	SessionID        string            `json:"sessionId,omitempty"`
	ContextRevision  string            `json:"contextRevision,omitempty"`
	ContextUsage     *chatContextUsage `json:"contextUsage,omitempty"`
	CanAttachImage   *bool             `json:"canAttachImage,omitempty"`
	CanSteer         bool              `json:"canSteer,omitempty"`
	TurnID           string            `json:"turnId,omitempty"`
	Skills           []slashCommand    `json:"skills,omitempty"`
	NativeQuestions  bool              `json:"nativeQuestions,omitempty"`
	Question         *questionRequest  `json:"question,omitempty"`
	DeliveryRejected bool              `json:"deliveryRejected,omitempty"`
}

var ErrResumeUnavailable = errors.New("a sessão anterior não está disponível")
var ErrProjectAccessUnavailable = errors.New("não foi possível proteger a escrita nesta sessão do projeto")

func resumeError(err error) error {
	var response *rpcError
	if errors.As(err, &response) && (response.Code == -32601 || response.Code == -32602) {
		return fmt.Errorf("%w: %w", ErrResumeUnavailable, err)
	}
	return err
}

func Chat(ctx context.Context, id, resumeID string, input io.Reader, output io.Writer) error {
	return chatWithDirectory(ctx, id, resumeID, "", input, output, nil)
}

func ProjectAssistant(ctx context.Context, workspace, id, resumeID string, input io.Reader, output io.Writer) error {
	if strings.TrimSpace(workspace) == "" {
		return errors.New("selecione uma pasta para o projeto")
	}
	absolute, err := filepath.Abs(workspace)
	if err != nil {
		return err
	}
	path, err := filepath.EvalSymlinks(absolute)
	if err != nil {
		return err
	}
	if info, err := os.Stat(path); err != nil || !info.IsDir() {
		return errors.New("pasta do projeto indisponível")
	}
	release, err := legacyProjectLease(ctx, path)
	if err != nil {
		return err
	}
	defer release()
	return chatWithDirectory(ctx, id, resumeID, path, input, output, nil)
}

func legacyProjectLease(ctx context.Context, workspace string) (func(), error) {
	if err := workflow.CheckProjectWrites(workspace); err != nil {
		return nil, err
	}
	release, err := projectlock.Acquire(ctx, workspace)
	if err != nil {
		return nil, err
	}
	if err := workflow.CheckProjectWrites(workspace); err != nil {
		release()
		return nil, err
	}
	return release, nil
}

func chatWithDirectory(ctx context.Context, id, resumeID, directory string, input io.Reader, output io.Writer, profile *workflow.Profile) error {
	forceACP := id == "codex-acp"
	if forceACP {
		id = "codex"
	}
	index := slices.IndexFunc(providers, func(item provider) bool { return item.id == id })
	if index < 0 {
		return errors.New("agente desconhecido")
	}
	search := newSearchPath()
	executable, arguments := providers[index].acpCommand(search)
	nativeResume, resumeNative := strings.CutPrefix(resumeID, codexResumePrefix)
	if id == "codex" && !forceACP && (resumeID == "" || resumeNative) {
		if cli := search.find("codex"); cli != "" {
			connection, err := startCodex(ctx, search.env(), cli)
			if err == nil {
				defer connection.close()
				workspace := directory
				if workspace == "" && !resumeNative {
					config, err := os.UserConfigDir()
					if err != nil {
						return err
					}
					root := filepath.Join(config, "AI DLC", "codex-workspaces")
					if err := os.MkdirAll(root, 0o700); err != nil {
						return err
					}
					workspace, err = os.MkdirTemp(root, "session-")
					if err != nil {
						return err
					}
				}
				return runCodex(ctx, connection, workspace, nativeResume, input, output, profile)
			}
			if resumeNative || executable == "" {
				return fmt.Errorf("iniciar Codex App Server: %w", err)
			}
		} else if resumeNative {
			return errors.New("o Codex CLI é necessário para retomar esta conversa")
		}
	}
	if resumeNative {
		return errors.New("esta conversa exige o Codex App Server")
	}
	if executable == "" {
		return errors.New("o executável ACP do agente não foi encontrado")
	}

	workspace := directory
	if workspace == "" {
		var err error
		workspace, err = os.MkdirTemp("", "aidlc-acp-chat-*")
		if err != nil {
			return err
		}
		defer os.RemoveAll(workspace)
	}

	return chatInWorkspace(ctx, search.env(), executable, arguments, workspace, resumeID, input, output, profile, providers[index].id)
}

func ProjectChat(ctx context.Context, workspace, profileID, resumeID, savedRevision string, input io.Reader, output io.Writer) error {
	return ProjectWorkflow(ctx, workspace, profileID, "kiro", resumeID, savedRevision, input, output)
}

func ProjectWorkflow(ctx context.Context, workspace, profileID, provider, resumeID, savedRevision string, input io.Reader, output io.Writer) error {
	if strings.TrimSpace(workspace) == "" {
		return errors.New("selecione uma pasta para o projeto")
	}
	absolute, err := filepath.Abs(workspace)
	if err != nil {
		return err
	}
	workspace, err = filepath.EvalSymlinks(absolute)
	if err != nil {
		return fmt.Errorf("abrir pasta do projeto: %w", err)
	}
	_, coordinated := ctx.Value(turnScopeKey{}).(*coordinatorSession)
	if !coordinated {
		release, err := legacyProjectLease(ctx, workspace)
		if err != nil {
			return err
		}
		defer release()
	}
	profile, err := workflow.LoadProfile(workspace, profileID)
	if err != nil {
		return err
	}
	profile = coordinatorProfile(ctx, profile)
	if resumeID != "" && (coordinated || savedRevision != "") && savedRevision != profile.Revision {
		return fmt.Errorf("os recursos, a pasta ou as permissões do perfil mudaram. Continue em uma nova conversa: %w", ErrResumeUnavailable)
	}
	if provider != "kiro" {
		return chatWithDirectory(ctx, provider, resumeID, workspace, input, output, &profile)
	}
	search := newSearchPath()
	executable := search.find("kiro-cli")
	if executable == "" {
		return errors.New("instale e autentique o Kiro CLI para usar os perfis AI-DLC")
	}
	if search.managed == "" {
		return errors.New("não foi possível localizar a pasta de dados do AI-DLC")
	}
	kiroHome := filepath.Join(filepath.Dir(search.managed), "kiro")
	if err := os.MkdirAll(kiroHome, 0o700); err != nil {
		return fmt.Errorf("preparar a configuração do Kiro para AI-DLC: %w", err)
	}
	env := slices.DeleteFunc(search.env(), func(item string) bool {
		return strings.HasPrefix(item, "KIRO_HOME=")
	})
	env = append(env, "KIRO_HOME="+kiroHome)
	args := []string{"acp", "--agent-engine", "v3", "--workspace-trust", "untrusted"}
	err = chatInWorkspace(ctx, env, executable, args, workspace, resumeID, input, output, &profile, "kiro")
	var auth *rpcError
	if errors.As(err, &auth) && auth.Code == -32000 {
		quotedPath := "'" + strings.ReplaceAll(kiroHome, "'", "'\"'\"'") + "'"
		return fmt.Errorf("o Kiro exige autenticação para a configuração do AI-DLC. No terminal, execute KIRO_HOME=%s kiro-cli login", quotedPath)
	}
	return err
}

func chatInWorkspace(ctx context.Context, env []string, executable string, arguments []string,
	workspace, resumeID string, input io.Reader, output io.Writer, profile *workflow.Profile, provider string) error {
	connection, err := startACP(ctx, env, workspace, executable, arguments)
	if err != nil {
		return fmt.Errorf("iniciar agente: %w", err)
	}
	defer connection.close()
	return runChat(ctx, connection, workspace, resumeID, input, output, profile, provider)
}

func runChat(ctx context.Context, connection *acpConnection, workspace, resumeID string, input io.Reader, output io.Writer,
	profile *workflow.Profile, provider string) error {
	startup, cancel := context.WithTimeout(ctx, 25*time.Second)
	defer cancel()
	agent, err := connection.initialize(startup)
	if err != nil {
		return fmt.Errorf("inicializar ACP: %w", err)
	}
	params := map[string]any{"cwd": workspace, "mcpServers": []any{}}
	kiroProfile := profile != nil && provider == "kiro"
	if kiroProfile {
		params["_meta"] = map[string]any{"kiro": map[string]any{
			"modeId": profile.ID, "customAgents": []workflow.Profile{*profile},
		}}
	}
	method := "session/new"
	resumable := agent.Capabilities.Session.Resume != nil || agent.Capabilities.LoadSession
	if resumeID != "" {
		switch {
		case agent.Capabilities.Session.Resume != nil:
			method = "session/resume"
		case agent.Capabilities.LoadSession:
			method = "session/load"
		default:
			return fmt.Errorf("%w: o agente não oferece retomada desta sessão", ErrResumeUnavailable)
		}
		params["sessionId"] = resumeID
	}
	var session struct {
		ID            string            `json:"sessionId"`
		ConfigOptions []json.RawMessage `json:"configOptions"`
		Modes         struct {
			Current string `json:"currentModeId"`
		} `json:"modes"`
	}
	encoder := json.NewEncoder(output)
	// Replay from session/load is skipped because the UI already restored the local transcript.
	var earlyCommands rpcMessage
	var earlySettings []json.RawMessage
	var earlySettingsSession string
	if err := connection.call(startup, method, params, &session, func(message rpcMessage) error {
		if _, ok := availableCommands(message, ""); ok {
			earlyCommands = message
		}
		if id, options := sessionConfigUpdate(message); id != "" && options != nil {
			earlySettingsSession, earlySettings = id, options
		}
		return nil
	}); err != nil {
		if resumeID != "" {
			err = resumeError(err)
		}
		return fmt.Errorf("abrir sessão ACP: %w", err)
	}
	cancel()
	if session.ID == "" {
		session.ID = resumeID
	}
	if session.ID == "" {
		return errors.New("o agente não retornou uma sessão ACP")
	}
	if kiroProfile && session.Modes.Current != profile.ID {
		return fmt.Errorf("o Kiro não confirmou a ativação do perfil %s nesta sessão", profile.Name)
	}
	settings := chatSettings{fixedMode: profile != nil, context: &chatContextTracker{session: session.ID, output: encoder}}
	settings.update(session.ConfigOptions)
	if len(session.ConfigOptions) == 0 && earlySettingsSession == session.ID {
		settings.update(earlySettings)
	}
	ready := settings.event("ready", "")
	ready.Provider = provider
	ready.Transport = "acp"
	ready.NativeQuestions = connection.nativeForms
	ready.SessionID = session.ID
	if agent.Capabilities.Prompt.Image {
		ready.CanAttachImage = &agent.Capabilities.Prompt.Image
	}
	if profile != nil {
		ready.ProfileRevision = profile.Revision
	}
	if resumable {
		ready.ResumeID = session.ID
	}
	if err := encoder.Encode(ready); err != nil {
		return err
	}
	if event, ok := availableCommands(earlyCommands, session.ID); ok && !settings.fixedMode {
		if err := encoder.Encode(event); err != nil {
			return err
		}
	}

	inputContext, stopInput := context.WithCancel(ctx)
	defer stopInput()
	commands := chatCommands{input: readChatCommands(inputContext, input)}
	idle := promptTurn{connection: connection, output: encoder, settings: &settings, sessionID: session.ID}
	for {
		prompt, ok := commands.next(ctx, connection, func(message rpcMessage) error { return idle.update(message, false) })
		if !ok {
			return ctx.Err()
		}
		if prompt.err != nil {
			return prompt.err
		}
		if prompt.Model != "" || prompt.Control != "" {
			if err := setChatOption(ctx, connection, encoder, &settings, session.ID, prompt, func(message rpcMessage) error {
				if message.Method == "session/update" && len(message.ID) == 0 {
					return idle.update(message, false)
				}
				return nil
			}); err != nil {
				return err
			}
			continue
		}
		if prompt.Cancel || prompt.Permission != "" || prompt.QuestionResponse != nil {
			continue
		}
		if prompt.SteerTurn != "" {
			if err := encoder.Encode(ChatEvent{Kind: "steerResult", Request: prompt.DeliveryRequest, Text: "Este agente não aceita orientação durante um turno."}); err != nil {
				return err
			}
			continue
		}
		if strings.TrimSpace(prompt.Text) == "" && len(prompt.Images) == 0 {
			return errors.New("mensagem ACP vazia ou inválida")
		}
		if profile != nil && strings.HasPrefix(strings.TrimSpace(prompt.Text), "/") {
			if err := encoder.Encode(ChatEvent{Kind: "text", Text: "Escolha o perfil na interface do projeto."}); err != nil {
				return err
			}
			if err := encoder.Encode(ChatEvent{Kind: "done", Text: "end_turn"}); err != nil {
				return err
			}
			continue
		}
		text := prompt.Text
		images, err := composerImageInputs(prompt.Images, false)
		if len(prompt.Images) != 0 && !agent.Capabilities.Prompt.Image {
			err = errors.New("este agente não aceita imagens no prompt")
		}
		if err != nil {
			if err := encoder.Encode(composerRejected(err)); err != nil {
				return err
			}
			continue
		}
		if err := workflow.ValidateProjectReferences(workspace, prompt.References); err != nil {
			if err := encoder.Encode(composerRejected(err)); err != nil {
				return err
			}
			continue
		}
		if err := beginCoordinatorTurn(ctx, prompt); err != nil {
			if err := encoder.Encode(composerRejected(err)); err != nil {
				return err
			}
			continue
		}
		if profile != nil && !kiroProfile {
			text = profile.TurnPrompt(text)
		}
		if err := sendPrompt(ctx, connection, encoder, &settings, session.ID, text, &commands, images...); err != nil {
			return fmt.Errorf("enviar mensagem ACP: %w", err)
		}
	}
}

type chatCommand struct {
	QuestionResponse *questionResponse `json:"questionResponse,omitempty"`
	Intent           *harness.Intent   `json:"intent,omitempty"`
	Text             string            `json:"text"`
	Model            string            `json:"model"`
	Control          string            `json:"control"`
	Value            string            `json:"value"`
	Cancel           bool              `json:"cancel"`
	Permission       string            `json:"permission"`
	Option           string            `json:"option"`
	OptionRequest    string            `json:"optionRequest,omitempty"`
	Images           []string          `json:"images,omitempty"`
	SteerTurn        string            `json:"steerTurn,omitempty"`
	DeliveryRequest  string            `json:"deliveryRequest,omitempty"`
	References       []string          `json:"references,omitempty"`
	Skills           []string          `json:"skills,omitempty"`
	err              error
}

func (command chatCommand) mixesQuestionResponse() bool {
	return command.QuestionResponse != nil && (command.Intent != nil || command.Text != "" || command.Model != "" ||
		command.Control != "" || command.Value != "" || command.Cancel || command.Permission != "" || command.Option != "" ||
		command.OptionRequest != "" || command.SteerTurn != "" || command.DeliveryRequest != "" || len(command.Images) != 0 ||
		len(command.References) != 0 || len(command.Skills) != 0)
}

func composerRejected(err error) ChatEvent {
	return ChatEvent{Kind: "done", Text: "failed", Detail: err.Error(), DeliveryRejected: true}
}

type chatCommands struct {
	input  <-chan chatCommand
	queued []chatCommand
}

func (commands *chatCommands) enqueue(command chatCommand) error {
	if len(commands.queued) == 32 {
		return errors.New("muitas mensagens pendentes")
	}
	commands.queued = append(commands.queued, command)
	return nil
}

func (commands *chatCommands) next(ctx context.Context, connection *acpConnection, update func(rpcMessage) error) (chatCommand, bool) {
	if len(commands.queued) != 0 {
		command := commands.queued[0]
		commands.queued = commands.queued[1:]
		return command, true
	}
	if commands.input == nil {
		return chatCommand{}, false
	}
	inbox := (<-chan rpcMessage)(connection.inbox)
	for {
		select {
		case command, ok := <-commands.input:
			return command, ok
		case message, ok := <-inbox:
			if !ok {
				return chatCommand{err: connection.disconnected()}, true
			} else if message.Method != "" {
				if err := update(message); err != nil {
					return chatCommand{err: err}, true
				}
			}
		case <-ctx.Done():
			return chatCommand{}, false
		}
	}
}

func readChatCommands(ctx context.Context, input io.Reader) <-chan chatCommand {
	channel := make(chan chatCommand)
	go func() {
		defer close(channel)
		send := func(command chatCommand) bool {
			select {
			case channel <- command:
				return true
			case <-ctx.Done():
				return false
			}
		}
		scanner := bufio.NewScanner(input)
		scanner.Buffer(make([]byte, 8*1024), 256*1024)
		for scanner.Scan() {
			var command chatCommand
			if json.Unmarshal(scanner.Bytes(), &command) != nil {
				send(chatCommand{err: errors.New("mensagem ACP inválida")})
				return
			}
			if command.mixesQuestionResponse() {
				continue
			}
			if !send(command) {
				return
			}
		}
		if err := scanner.Err(); err != nil {
			send(chatCommand{err: err})
		}
	}()
	return channel
}
