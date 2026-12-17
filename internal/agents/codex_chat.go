package agents

import (
	"bytes"
	"context"
	"crypto/rand"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"time"

	"aidlc/internal/workflow"
)

const codexResumePrefix = "codex-app-server:"

func nativeCodexQuestions() bool { return os.Getenv("AIDLC_NATIVE_QUESTIONS") == "1" }

func startCodex(ctx context.Context, env []string, executable string) (*acpConnection, error) {
	directory := os.TempDir()
	if project, ok := ctx.Value(turnScopeKey{}).(*coordinatorSession); ok {
		directory = project.store.Root()
	}
	connection, err := startAgentRPC(ctx, env, directory, executable, []string{"app-server", "--listen", "stdio://"}, true)
	if err != nil {
		return nil, err
	}
	startup, cancel := context.WithTimeout(ctx, 4*time.Second)
	defer cancel()
	if err := connection.call(startup, "initialize", map[string]any{
		"clientInfo":   map[string]string{"name": "aidlc-interface", "title": "AI DLC", "version": "0.1.0"},
		"capabilities": map[string]any{"optOutNotificationMethods": []string{"item/reasoning/textDelta"}, "experimentalApi": nativeCodexQuestions()},
	}, nil, nil); err != nil {
		connection.close()
		return nil, err
	}
	if err := connection.send(rpcMessage{Method: "initialized"}); err != nil {
		connection.close()
		return nil, err
	}
	return connection, nil
}

type codexModel struct {
	ID              string   `json:"id"`
	Model           string   `json:"model"`
	DisplayName     string   `json:"displayName"`
	DefaultEffort   string   `json:"defaultReasoningEffort"`
	InputModalities []string `json:"inputModalities"`
	Efforts         []struct {
		Value string `json:"reasoningEffort"`
	} `json:"supportedReasoningEfforts"`
	ServiceTiers []struct {
		ID          string `json:"id"`
		Name        string `json:"name"`
		Description string `json:"description"`
	} `json:"serviceTiers"`
}

func runCodex(ctx context.Context, connection *acpConnection, workspace, resumeID string, input io.Reader, output io.Writer, profile *workflow.Profile) error {
	startup, cancel := context.WithTimeout(ctx, 25*time.Second)
	defer cancel()
	var thread struct {
		Thread struct {
			ID  string `json:"id"`
			CWD string `json:"cwd"`
		} `json:"thread"`
		CWD    string `json:"cwd"`
		Model  string `json:"model"`
		Effort string `json:"reasoningEffort"`
		Tier   string `json:"serviceTier"`
	}
	method := "thread/start"
	params := map[string]any{"approvalPolicy": "on-request", "sandbox": "workspace-write"}
	readOnly, _ := ctx.Value(readOnlyKey{}).(bool)
	project, _ := ctx.Value(turnScopeKey{}).(*coordinatorSession)
	externalSandbox := project != nil && len(project.protected) != 0
	if readOnly || externalSandbox {
		params["approvalPolicy"], params["sandbox"] = "never", "read-only"
	}
	if resumeID != "" {
		method = "thread/resume"
		params["threadId"] = resumeID
		params["excludeTurns"] = true
	} else {
		params["cwd"] = workspace
	}
	if err := connection.call(startup, method, params, &thread, nil); err != nil {
		if resumeID != "" {
			err = resumeError(err)
		}
		return fmt.Errorf("abrir conversa do Codex: %w", err)
	}
	if resumeID != "" && thread.Thread.ID != resumeID {
		return fmt.Errorf("%w: o Codex não confirmou a conversa solicitada", ErrResumeUnavailable)
	}
	if thread.Thread.ID == "" {
		return errors.New("o Codex não confirmou a conversa solicitada")
	}
	if workspace != "" && (resumeID != "" || project != nil) {
		directory := thread.CWD
		if !filepath.IsAbs(directory) {
			directory = thread.Thread.CWD
		}
		if directory != "" || resumeID != "" {
			resolved, err := filepath.EvalSymlinks(directory)
			if err != nil || resolved != workspace {
				return fmt.Errorf("%w: a conversa do Codex pertence a outra pasta", ErrResumeUnavailable)
			}
		}
	}
	for _, directory := range []string{thread.CWD, thread.Thread.CWD, workspace} {
		if filepath.IsAbs(directory) {
			connection.artifactWorkspace = directory
			break
		}
	}
	available, err := listCodexModels(startup, connection)
	if err != nil {
		return fmt.Errorf("obter modelos do Codex: %w", err)
	}
	encoder := json.NewEncoder(output)
	settings := codexChatSettings(available, thread.Model, thread.Effort, thread.Tier)
	canAttach := func(model string) bool {
		return slices.ContainsFunc(available, func(item codexModel) bool {
			return (item.Model == model || item.Model == "" && item.ID == model) && slices.Contains(item.InputModalities, "image")
		})
	}
	skills := codexComposerSkills(startup, connection, connection.artifactWorkspace, profile)
	ready := settings.event("ready", "Sessão Codex aberta")
	ready.Provider = "codex"
	ready.Transport = "codex-app-server"
	ready.ResumeID = codexResumePrefix + thread.Thread.ID
	ready.SessionID = ready.ResumeID
	imageInput := canAttach(settings.model.Current)
	ready.CanAttachImage = &imageInput
	ready.CanSteer = true
	ready.NativeQuestions = nativeCodexQuestions()
	for _, skill := range skills {
		ready.Skills = append(ready.Skills, slashCommand{Name: skill.Name, Description: skill.Description})
	}
	usage := codexContext{thread: thread.Thread.ID, model: thread.Model,
		tracker: chatContextTracker{session: ready.SessionID, output: encoder}}
	if resumeID != "" && thread.Model != "" {
		ready.ContextRevision = usage.resume(startup, connection)
	}
	cancel()
	if profile != nil {
		ready.ProfileRevision = profile.Revision
	}
	if err := encoder.Encode(ready); err != nil {
		return err
	}
	inputContext, stop := context.WithCancel(ctx)
	defer stop()
	commands := chatCommands{input: readChatCommands(inputContext, input)}
	for {
		command, ok := commands.next(ctx, connection, func(message rpcMessage) error {
			if handled, err := usage.handle(message); handled || err != nil {
				return err
			}
			return connection.replyUnhandled(message)
		})
		if !ok {
			return ctx.Err()
		}
		if command.err != nil {
			return command.err
		}
		if command.QuestionResponse != nil {
			continue
		}
		if command.SteerTurn != "" {
			if err := encoder.Encode(ChatEvent{Kind: "steerResult", Request: command.DeliveryRequest, Text: "O turno que receberia a orientação já terminou."}); err != nil {
				return err
			}
			continue
		}
		if command.Model != "" || command.Control != "" {
			label := ""
			oldModel := settings.model.Current
			if slices.ContainsFunc(settings.model.Choices, func(option modelChoice) bool { return option.Value == command.Model }) {
				settings = codexChatSettings(available, command.Model, "", "")
			} else {
				index := slices.IndexFunc(settings.controls, func(option chatSelect) bool { return option.ID == command.Control })
				if index >= 0 && slices.ContainsFunc(settings.controls[index].Choices, func(option modelChoice) bool { return option.Value == command.Value }) {
					settings.controls[index].Current = command.Value
				} else {
					label = "Esta opção não está disponível no Codex."
				}
			}
			event := settings.event("modelResult", label)
			event.Request = command.OptionRequest
			imageInput = canAttach(settings.model.Current)
			event.CanAttachImage = &imageInput
			if err := encoder.Encode(event); err != nil {
				return err
			}
			if oldModel != settings.model.Current {
				usage.begin(settings.model.Current)
				if err := usage.tracker.clear(settings.model.Current); err != nil {
					return err
				}
			}
		} else if strings.TrimSpace(command.Text) != "" || len(command.Images) != 0 {
			images, err := composerImageInputs(command.Images, true)
			if len(command.Images) != 0 && !imageInput {
				err = errors.New("este modelo não aceita imagens no prompt")
			}
			if err != nil {
				if err := encoder.Encode(composerRejected(err)); err != nil {
					return err
				}
				continue
			}
			if err := workflow.ValidateProjectReferences(connection.artifactWorkspace, command.References); err != nil {
				if err := encoder.Encode(composerRejected(err)); err != nil {
					return err
				}
				continue
			}
			if err := beginCoordinatorTurn(ctx, command); err != nil {
				if err := encoder.Encode(composerRejected(err)); err != nil {
					return err
				}
				continue
			}
			text := command.Text
			if profile != nil {
				text = profile.TurnPrompt(text)
			}
			turn := codexTurn{connection: connection, output: encoder, threadID: thread.Thread.ID,
				phases: make(map[string]string), permissions: make(map[string]codexPermission),
				readOnly: readOnly || externalSandbox, externallySandboxed: externalSandbox, contextUsage: &usage,
				nativeQuestions: ready.NativeQuestions, imageInputs: images, skills: skills, selectedSkills: command.Skills}
			if err := turn.run(ctx, settings, text, &commands); err != nil {
				return fmt.Errorf("turno do Codex: %w", err)
			}
		}
	}
}

func listCodexModels(ctx context.Context, connection *acpConnection) ([]codexModel, error) {
	var models []codexModel
	params := map[string]any{"limit": 100}
	seen := make(map[string]bool)
	for range 10 {
		var page struct {
			Data       []codexModel `json:"data"`
			NextCursor string       `json:"nextCursor"`
		}
		if err := connection.call(ctx, "model/list", params, &page, nil); err != nil {
			var refused *rpcError
			if !errors.As(err, &refused) {
				return nil, err
			}
			break
		}
		models = append(models, page.Data...)
		if page.NextCursor == "" || seen[page.NextCursor] {
			break
		}
		seen[page.NextCursor] = true
		params["cursor"] = page.NextCursor
	}
	return models, nil
}

func codexChatSettings(models []codexModel, current, effort, tier string) chatSettings {
	settings := chatSettings{model: chatSelect{ID: "model", Category: "model", Name: "Modelo", Current: current}}
	for _, item := range models {
		value := item.Model
		if value == "" {
			value = item.ID
		}
		if value == "" {
			continue
		}
		if slices.ContainsFunc(settings.model.Choices, func(choice modelChoice) bool { return choice.Value == value }) {
			continue
		}
		label := item.DisplayName
		if label == "" {
			label = value
		}
		settings.model.Choices = append(settings.model.Choices, modelChoice{Value: value, Name: label})
		if value != current {
			continue
		}
		selected := chatSelect{ID: "effort", Category: "thought_level", Name: "Esforço", Current: effort}
		for _, option := range item.Efforts {
			selected.Choices = append(selected.Choices, modelChoice{Value: option.Value, Name: option.Value})
		}
		if !slices.ContainsFunc(selected.Choices, func(choice modelChoice) bool { return choice.Value == selected.Current }) {
			selected.Current = ""
			if slices.ContainsFunc(selected.Choices, func(choice modelChoice) bool { return choice.Value == item.DefaultEffort }) {
				selected.Current = item.DefaultEffort
			}
		}
		if len(selected.Choices) != 0 {
			settings.controls = append(settings.controls, selected)
		}
		if len(item.ServiceTiers) != 0 {
			speed := chatSelect{ID: "serviceTier", Category: "speed", Name: "Velocidade", Current: "default",
				Choices: []modelChoice{{Value: "default", Name: "Padrão"}}}
			for _, service := range item.ServiceTiers {
				if service.ID == "" || service.ID == "default" || service.Name == "" {
					continue
				}
				speed.Choices = append(speed.Choices, modelChoice{Value: service.ID, Name: service.Name, Description: service.Description})
				if service.ID == tier {
					speed.Current = tier
				}
			}
			if len(speed.Choices) > 1 {
				settings.controls = append(settings.controls, speed)
			}
		}
	}
	return settings
}

type codexPermission struct {
	id      json.RawMessage
	choices []permissionOption
}

type codexTurn struct {
	readOnly            bool
	externallySandboxed bool
	connection          *acpConnection
	output              *json.Encoder
	threadID            string
	turnID              string
	phases              map[string]string
	permissions         map[string]codexPermission
	commandBytes        map[string]int
	cancelled           bool
	contextUsage        *codexContext
	pendingUsage        []rpcMessage
	imageInputs         []map[string]string
	skills              []composerSkill
	selectedSkills      []string
	confirmedTurn       string
	steerRPC            json.RawMessage
	steerRequest        string
	nativeQuestions     bool
	pendingQuestion     *pendingNativeQuestion
	questionRPCs        map[string]struct{}
}

func (turn *codexTurn) run(ctx context.Context, settings chatSettings, text string, commands *chatCommands) (failure error) {
	defer func() { failure = diagnosticPhase(failure, "turn/start", turn.connection) }()
	if turn.contextUsage != nil {
		turn.contextUsage.begin(settings.model.Current)
	}
	ctx, cancel := context.WithTimeout(ctx, chatTurnLimit)
	defer cancel()
	cancelWrite := context.AfterFunc(ctx, func() { _ = turn.connection.stdin.Close() })
	defer cancelWrite()
	defer turn.takeQuestion()
	blocks := append([]map[string]any{{"type": "text", "text": text, "text_elements": []any{}}}, codexSkillInputs(turn.selectedSkills, turn.skills)...)
	for _, image := range turn.imageInputs {
		blocks = append(blocks, map[string]any{"type": image["type"], "path": image["path"]})
	}
	params := map[string]any{"threadId": turn.threadID, "input": blocks}
	if turn.externallySandboxed {
		// The App Server and its children already inherit the host's write restrictions.
		// A second Seatbelt sandbox cannot be applied inside the first on macOS.
		params["sandboxPolicy"] = map[string]string{"type": "externalSandbox", "networkAccess": "enabled"}
	}
	if settings.model.Current != "" {
		params["model"] = settings.model.Current
	}
	for _, option := range settings.controls {
		if option.Current == "" {
			continue
		}
		switch option.ID {
		case "effort":
			params["effort"] = option.Current
		case "serviceTier":
			params["serviceTierForTurn"] = option.Current
		}
	}
	id, err := turn.connection.request("turn/start", params)
	if err != nil {
		return err
	}
	if err := turn.output.Encode(ChatEvent{Kind: "diagnostic", Detail: "agent_request_written",
		Diagnostic: &ChatDiagnostic{Phase: "turn/start"}}); err != nil {
		return err
	}
	var interruptDeadline <-chan time.Time
	canAsk := true
	for {
		if turn.cancelled && turn.turnID != "" && interruptDeadline == nil {
			if _, err := turn.connection.request("turn/interrupt", map[string]string{"threadId": turn.threadID, "turnId": turn.turnID}); err != nil {
				return err
			}
			interruptDeadline = time.After(12 * time.Second)
		}
		var questionDeadline <-chan time.Time
		if turn.pendingQuestion != nil {
			questionDeadline = turn.pendingQuestion.timer.C
		}
		select {
		case <-questionDeadline:
			if err := turn.closeQuestion("expired", true); err != nil {
				return err
			}
		case <-ctx.Done():
			if errors.Is(ctx.Err(), context.DeadlineExceeded) {
				return ErrTurnTimeout
			}
			return ctx.Err()
		case <-interruptDeadline:
			return ErrStopUnconfirmed
		case msg, ok := <-turn.connection.inbox:
			if !ok {
				return turn.connection.disconnected()
			}
			if msg.Method == "" {
				if len(turn.steerRPC) != 0 && bytes.Equal(msg.ID, turn.steerRPC) {
					var result struct {
						TurnID string `json:"turnId"`
					}
					feedback := ""
					if msg.Error != nil || json.Unmarshal(msg.Result, &result) != nil || result.TurnID != turn.confirmedTurn {
						feedback = "O agente não confirmou a orientação deste turno. Confira a conversa antes de reenviar."
					}
					if msg.Error != nil && (msg.Error.Code == -32601 || strings.Contains(msg.Error.Message, "unknown variant `turn/steer`")) {
						if err := turn.output.Encode(ChatEvent{Kind: "steerUnavailable"}); err != nil {
							return err
						}
						feedback = "Esta versão do Codex não aceita orientação durante o turno."
					}
					if err := turn.finishSteer(feedback); err != nil {
						return err
					}
					continue
				}
				if string(msg.ID) == string(id) {
					if msg.Error != nil {
						detail := fmt.Sprintf("O Codex recusou o início do turno (código %d).", msg.Error.Code)
						event := composerRejected(errors.New(detail))
						event.Diagnostic = DescribeChatFailure(diagnosticPhase(msg.Error, "turn/start", turn.connection))
						return turn.output.Encode(event)
					}
					var started struct {
						Turn struct {
							ID string `json:"id"`
						} `json:"turn"`
					}
					if err := json.Unmarshal(msg.Result, &started); err != nil {
						return err
					}
					turn.setID(started.Turn.ID)
					if started.Turn.ID != "" {
						turn.confirmedTurn = started.Turn.ID
						if err := turn.output.Encode(ChatEvent{Kind: "accepted", TurnID: started.Turn.ID}); err != nil {
							return err
						}
						for _, pending := range turn.pendingUsage {
							if _, err := turn.contextUsage.handle(pending); err != nil {
								return err
							}
						}
						turn.pendingUsage = nil
					}
				}
			} else if len(msg.ID) != 0 {
				if err := turn.request(msg, canAsk); err != nil {
					return err
				}
			} else if done, err := turn.notification(msg); err != nil || done {
				return err
			}
		case command, ok := <-commands.input:
			if !ok {
				commands.input = nil
				canAsk = false
				if err := turn.closeQuestion("withdrawn", true); err != nil {
					return err
				}
				for token := range turn.permissions {
					if err := turn.answer(token, "cancel"); err != nil {
						return err
					}
				}
				continue
			}
			if command.err != nil {
				return command.err
			}
			switch {
			case command.QuestionResponse != nil:
				if err := turn.answerQuestion(*command.QuestionResponse); err != nil {
					return err
				}
			case command.SteerTurn != "":
				if err := turn.steer(ctx, command); err != nil {
					return err
				}
			case command.Cancel:
				turn.cancelled = true
				if err := turn.closeQuestion("withdrawn", true); err != nil {
					return err
				}
				for token := range turn.permissions {
					if err := turn.answer(token, "cancel"); err != nil {
						return err
					}
				}
			case command.Permission != "":
				if err := turn.answer(command.Permission, command.Option); err != nil {
					return err
				}
			default:
				if err := commands.enqueue(command); err != nil {
					return err
				}
			}
		}
	}
}

func (turn *codexTurn) steer(ctx context.Context, command chatCommand) error {
	refuse := func(text string) error {
		return turn.output.Encode(ChatEvent{Kind: "steerResult", Request: command.DeliveryRequest, Text: text})
	}
	if command.DeliveryRequest == "" || command.SteerTurn != turn.confirmedTurn || turn.confirmedTurn == "" ||
		turn.cancelled || turn.pendingQuestion != nil || len(turn.permissions) != 0 || len(turn.steerRPC) != 0 || strings.TrimSpace(command.Text) == "" ||
		len(command.Images) != 0 || command.Intent != nil {
		return refuse("O turno atual não pode receber esta orientação.")
	}
	if project, ok := ctx.Value(turnScopeKey{}).(*coordinatorSession); ok && project.role != consultation {
		if project.intent != nil || project.store.AdmitTurn(ctx, project.role == construction, nil, command.Text) != nil {
			return refuse("Use o cartão de revisão para decidir sobre a etapa atual do AI-DLC.")
		}
	}
	if err := workflow.ValidateProjectReferences(turn.connection.artifactWorkspace, command.References); err != nil {
		return refuse(err.Error())
	}
	input := append([]map[string]any{{"type": "text", "text": command.Text, "text_elements": []any{}}}, codexSkillInputs(command.Skills, turn.skills)...)
	request, err := turn.connection.request("turn/steer", map[string]any{
		"threadId": turn.threadID, "expectedTurnId": turn.confirmedTurn,
		"input": input,
	})
	if err != nil {
		return err
	}
	turn.steerRPC, turn.steerRequest = request, command.DeliveryRequest
	return nil
}

func (turn *codexTurn) finishSteer(text string) error {
	request := turn.steerRequest
	turn.steerRPC, turn.steerRequest = nil, ""
	return turn.output.Encode(ChatEvent{Kind: "steerResult", Request: request, Text: text})
}

func (turn *codexTurn) setID(id string) {
	if turn.turnID == "" && id != "" {
		turn.turnID = id
		if turn.contextUsage != nil {
			turn.contextUsage.turn = id
		}
	}
}

func (turn *codexTurn) request(msg rpcMessage, canAsk bool) error {
	if msg.Method == "item/tool/requestUserInput" {
		if _, seen := turn.questionRPCs[string(msg.ID)]; seen {
			return nil
		}
		return turn.openQuestion(msg, canAsk)
	}
	if msg.Method != "item/commandExecution/requestApproval" && msg.Method != "item/fileChange/requestApproval" {
		return turn.connection.replyUnhandled(msg)
	}
	var request struct {
		ThreadID string `json:"threadId"`
		TurnID   string `json:"turnId"`
		ItemID   string `json:"itemId"`
		Command  string `json:"command"`
		Reason   string `json:"reason"`
		Network  *struct {
			Host string `json:"host"`
		} `json:"networkApprovalContext"`
		AvailableDecisions []json.RawMessage `json:"availableDecisions"`
	}
	if json.Unmarshal(msg.Params, &request) != nil || !canAsk || turn.readOnly || turn.cancelled || request.ThreadID != turn.threadID ||
		request.ItemID == "" || request.TurnID == "" || turn.turnID != "" && turn.turnID != request.TurnID {
		return turn.connection.send(rpcMessage{ID: msg.ID, Result: json.RawMessage(`{"decision":"cancel"}`)})
	}
	turn.setID(request.TurnID)
	choices := []permissionOption{
		{ID: "accept", Name: "Permitir uma vez", Kind: "allow_once"},
		{ID: "acceptForSession", Name: "Permitir na sessão", Kind: "allow_always"},
		{ID: "decline", Name: "Recusar", Kind: "reject_once"},
	}
	if request.AvailableDecisions != nil {
		choices = slices.DeleteFunc(choices, func(option permissionOption) bool {
			return !slices.ContainsFunc(request.AvailableDecisions, func(decision json.RawMessage) bool {
				var value string
				return json.Unmarshal(decision, &value) == nil && value == option.ID
			})
		})
	}
	if len(choices) == 0 {
		return turn.connection.send(rpcMessage{ID: msg.ID, Result: json.RawMessage(`{"decision":"cancel"}`)})
	}
	title, details := "Autorizar alterações de arquivos", request.Reason
	if msg.Method == "item/commandExecution/requestApproval" {
		title = "Autorizar execução de comando"
		details = strings.TrimSpace(request.Command + "\n" + request.Reason)
	}
	if request.Network != nil {
		title, details = "Autorizar acesso à rede", request.Network.Host
	}
	token := rand.Text()
	turn.permissions[token] = codexPermission{id: msg.ID, choices: choices}
	return turn.output.Encode(ChatEvent{Kind: "permission", Permission: &chatPermission{
		Request: token, Tool: chatTool{ID: request.ItemID, Title: title, Status: "pending"},
		Options: choices, Details: details,
	}})
}

func (turn *codexTurn) answer(token, selection string) error {
	pending, exists := turn.permissions[token]
	if !exists {
		return nil
	}
	if !slices.ContainsFunc(pending.choices, func(option permissionOption) bool { return option.ID == selection }) {
		selection = "cancel"
	}
	delete(turn.permissions, token)
	result, err := json.Marshal(map[string]string{"decision": selection})
	if err != nil {
		return err
	}
	if err := turn.connection.send(rpcMessage{ID: pending.id, Result: result}); err != nil {
		return err
	}
	return turn.output.Encode(ChatEvent{Kind: "permissionResolved", Request: token})
}

func (turn *codexTurn) notification(msg rpcMessage) (bool, error) {
	if turn.contextUsage != nil {
		if turn.turnID == "" && msg.Method == "thread/tokenUsage/updated" {
			var frame struct {
				Thread string `json:"threadId"`
			}
			if json.Unmarshal(msg.Params, &frame) == nil && frame.Thread == turn.threadID {
				if len(turn.pendingUsage) == 8 {
					turn.pendingUsage = turn.pendingUsage[1:]
				}
				turn.pendingUsage = append(turn.pendingUsage, msg)
			}
			return false, nil
		}
		if handled, err := turn.contextUsage.handle(msg); handled || err != nil {
			return false, err
		}
	}
	var event struct {
		ThreadID  string          `json:"threadId"`
		TurnID    string          `json:"turnId"`
		ItemID    string          `json:"itemId"`
		Delta     string          `json:"delta"`
		RequestID json.RawMessage `json:"requestId"`
		Turn      struct {
			ID     string `json:"id"`
			Status string `json:"status"`
		} `json:"turn"`
		Item struct {
			ID               string  `json:"id"`
			Type             string  `json:"type"`
			Phase            string  `json:"phase"`
			Text             string  `json:"text"`
			SavedPath        string  `json:"savedPath"`
			Result           string  `json:"result"`
			Status           string  `json:"status"`
			Command          string  `json:"command"`
			AggregatedOutput *string `json:"aggregatedOutput"`
			ExitCode         *int    `json:"exitCode"`
			Failure          *struct {
				Type string `json:"type"`
			} `json:"failure"`
		} `json:"item"`
	}
	if json.Unmarshal(msg.Params, &event) != nil || event.ThreadID != turn.threadID {
		return false, nil
	}
	if msg.Method == "serverRequest/resolved" {
		for token, pending := range turn.permissions {
			if bytes.Equal(pending.id, event.RequestID) {
				delete(turn.permissions, token)
				return false, turn.output.Encode(ChatEvent{Kind: "permissionResolved", Request: token})
			}
		}
		return false, turn.questionResolved(msg)
	}
	eventID := event.TurnID
	if eventID == "" {
		eventID = event.Turn.ID
	}
	if eventID == "" || turn.turnID != "" && turn.turnID != eventID {
		return false, nil
	}
	turn.setID(eventID)
	switch msg.Method {
	case "turn/completed":
		if len(turn.steerRPC) != 0 {
			if err := turn.finishSteer("O turno terminou antes de confirmar a orientação. Confira a conversa antes de reenviar."); err != nil {
				return false, err
			}
		}
		status := "end_turn"
		detail := ""
		switch event.Turn.Status {
		case "interrupted":
			status = "cancelled"
		case "completed":
		default:
			status, detail = "failed", "O Codex terminou o turno com erro."
		}
		if err := turn.closeQuestion("withdrawn", false); err != nil {
			return true, err
		}
		done := ChatEvent{Kind: "done", Text: status, Detail: detail}
		if status == "failed" {
			done.Diagnostic = &ChatDiagnostic{Phase: "turn/completed", Cause: "agent_turn_failed"}
		}
		return true, turn.output.Encode(done)
	case "item/agentMessage/delta":
		if phase, ok := turn.phases[event.ItemID]; ok {
			return false, turn.text(event.ItemID, phase, event.Delta, false)
		}
	case "item/commandExecution/outputDelta":
		if used, ok := turn.commandBytes[event.ItemID]; ok && used <= codexCommandOutputLimit && event.Delta != "" {
			remaining := codexCommandOutputLimit - used
			turn.commandBytes[event.ItemID] = used + min(len(event.Delta), remaining+1)
			text := boundedCodexOutput(event.Delta, remaining)
			return false, turn.output.Encode(ChatEvent{Kind: "toolOutput", ItemID: event.ItemID, Text: text})
		}
	case "item/started", "item/completed":
		item := event.Item
		if item.ID == "" {
			return false, nil
		}
		completed := msg.Method == "item/completed"
		if item.Type == "agentMessage" {
			if completed {
				if item.Phase == "" {
					item.Phase = turn.phases[item.ID]
				}
				return false, turn.text(item.ID, item.Phase, item.Text, true)
			}
			turn.phases[item.ID] = item.Phase
			return false, nil
		}
		title := codexItemTitle(item.Type)
		if title == "" {
			return false, nil
		}
		status := "in_progress"
		if completed {
			status = "completed"
			if item.Status == "failed" || item.Status == "declined" {
				status = "failed"
			}
		}
		tool := chatTool{ID: item.ID, Title: title, Status: status}
		if item.Command != "" {
			tool.Content = []toolContent{{Type: "content", Content: &agentText{Type: "text", Text: item.Command}}}
		}
		if item.Type == "commandExecution" {
			if !completed {
				if turn.commandBytes == nil {
					turn.commandBytes = make(map[string]int)
				}
				turn.commandBytes[item.ID] = 0
			} else {
				delete(turn.commandBytes, item.ID)
				if item.AggregatedOutput != nil {
					output := boundedCodexOutput(*item.AggregatedOutput, codexCommandOutputLimit)
					tool.Output = &output
				}
				if item.ExitCode != nil && *item.ExitCode != 0 {
					tool.Status = "failed"
					tool.Content = append(tool.Content, toolText(fmt.Sprintf("Código de saída: %d", *item.ExitCode))...)
				}
			}
		}
		if item.Type == "imageGeneration" && completed {
			if item.Status == "failed" || item.Failure != nil {
				tool.Status = "failed"
				label := "O Codex não concluiu a geração da imagem."
				if item.Failure != nil && item.Failure.Type == "usageLimitExceeded" {
					label = "O Codex atingiu o limite de geração de imagens."
				}
				tool.Content = toolText(label)
			} else if item.Status == "completed" {
				artifact, err := turn.connection.storeImage(imageContent{URI: item.SavedPath, Data: item.Result})
				if err != nil {
					tool.Status = "preview_unavailable"
					tool.Content = toolText(err.Error())
				} else {
					if err := turn.output.Encode(ChatEvent{Kind: "tool", Tool: &tool}); err != nil {
						return false, err
					}
					return false, turn.output.Encode(ChatEvent{Kind: "artifact", ItemID: item.ID, Artifact: &artifact})
				}
			} else {
				tool.Status = "preview_unavailable"
				tool.Content = toolText("O Codex terminou a operação sem disponibilizar uma prévia.")
			}
		}
		if err := turn.output.Encode(ChatEvent{Kind: "tool", Tool: &tool}); err != nil {
			return false, err
		}
	}
	return false, nil
}

const codexCommandOutputLimit = 8 * 1024

func boundedCodexOutput(text string, limit int) string {
	if len(text) <= limit {
		return text
	}
	return strings.ToValidUTF8(text[:limit], "") + "\n… Saída limitada a 8 KiB."
}

func toolText(text string) []toolContent {
	return []toolContent{{Type: "content", Content: &agentText{Type: "text", Text: text}}}
}

func (turn *codexTurn) text(id, phase, text string, replace bool) error {
	if text == "" && !replace {
		return nil
	}
	kind := "text"
	if phase == "commentary" {
		kind = "progress"
	}
	return turn.output.Encode(ChatEvent{Kind: kind, Text: text, ItemID: id, Replace: replace})
}

func codexItemTitle(kind string) string {
	switch kind {
	case "commandExecution":
		return "Executar comando"
	case "fileChange":
		return "Alterar arquivos"
	case "imageGeneration":
		return "Gerar imagem"
	case "imageView":
		return "Visualizar imagem"
	case "webSearch":
		return "Pesquisar na web"
	case "plan":
		return "Atualizar plano"
	case "mcpToolCall", "dynamicToolCall", "collabToolCall", "collabAgentToolCall":
		return "Usar ferramenta"
	default:
		return ""
	}
}
