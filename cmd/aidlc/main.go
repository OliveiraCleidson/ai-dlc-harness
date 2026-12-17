package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"os/signal"
	"strconv"
	"syscall"
	"time"

	"aidlc/internal/agents"
	"aidlc/internal/core"
	"aidlc/internal/harness"
	"aidlc/internal/projectimport"
	"aidlc/internal/projectlock"
	"aidlc/internal/projectupgrade"
	"aidlc/internal/voice"
	"aidlc/internal/workflow"
)

var debugFixtures string
var buildVersion = "dev"

func main() {
	arguments := os.Args[1:]
	switch {
	case len(arguments) == 0:
		fmt.Println(core.Greeting())
	case len(arguments) == 1 && arguments[0] == "version":
		encode(struct {
			Build         string `json:"build"`
			ProjectFormat int    `json:"projectFormat"`
		}{buildVersion, workflow.CurrentProjectFormat}, nil)
	case len(arguments) == 2 && arguments[0] == "agents" && arguments[1] == "discover":
		if err := json.NewEncoder(os.Stdout).Encode(agents.Discover(context.Background())); err != nil {
			fail(err)
		}
	case len(arguments) == 3 && arguments[0] == "agents" && arguments[1] == "discover" && arguments[2] == "--stream":
		ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
		err := agents.StreamDiscovery(ctx, os.Stdout)
		stopped := ctx.Err() != nil
		stop()
		if err != nil && !stopped {
			fail(err)
		}
	case len(arguments) == 3 && arguments[0] == "agents" && arguments[1] == "install":
		ctx, cancel := context.WithTimeout(context.Background(), 2*time.Minute)
		err := agents.InstallAdapter(ctx, arguments[2])
		cancel()
		if err != nil {
			fail(err)
		}
	case len(arguments) == 2 && arguments[0] == "agents" && arguments[1] == "metadata":
		var prompt string
		decodeLimit(&prompt, 64<<10)
		ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
		result, err := agents.GenerateConversationMetadata(ctx, prompt)
		stop()
		encode(result, err)
	case len(arguments) >= 3 && len(arguments) <= 4 && arguments[0] == "agents" && arguments[1] == "chat":
		runChat(func(ctx context.Context) error {
			return agents.Chat(ctx, arguments[2], optional(arguments[3:]), os.Stdin, os.Stdout)
		})
	case len(arguments) >= 4 && len(arguments) <= 5 && arguments[0] == "project" && arguments[1] == "assistant":
		runChat(func(ctx context.Context) error {
			return agents.ProjectAssistant(ctx, arguments[2], arguments[3], optional(arguments[4:]), os.Stdin, os.Stdout)
		})
	case len(arguments) >= 5 && len(arguments) <= 7 && arguments[0] == "project" && (arguments[1] == "workflow" || arguments[1] == "coordinate" || arguments[1] == "consult"):
		var revision string
		if len(arguments) == 7 {
			revision = arguments[6]
		}
		runChat(func(ctx context.Context) error {
			if arguments[1] == "consult" {
				return agents.ProjectConsult(ctx, arguments[2], arguments[3], arguments[4], optional(arguments[5:]), revision, os.Stdin, os.Stdout)
			}
			if debugFixtures == "1" && arguments[1] == "workflow" && os.Getenv("AIDLC_TEST_LEGACY_ENTRY") == "1" {
				return agents.ProjectWorkflow(ctx, arguments[2], arguments[3], arguments[4], optional(arguments[5:]), revision, os.Stdin, os.Stdout)
			}
			return agents.ProjectCoordinator(ctx, arguments[2], arguments[3], arguments[4], optional(arguments[5:]), revision, os.Stdin, os.Stdout)
		})
	case len(arguments) >= 4 && len(arguments) <= 6 && arguments[0] == "project" && arguments[1] == "chat":
		var savedRevision string
		if len(arguments) == 6 {
			savedRevision = arguments[5]
		}
		runChat(func(ctx context.Context) error {
			return agents.ProjectCoordinator(ctx, arguments[2], arguments[3], "kiro", optional(arguments[4:]), savedRevision, os.Stdin, os.Stdout)
		})
	case len(arguments) == 3 && arguments[0] == "project" && (arguments[1] == "init" || arguments[1] == "prepare" || arguments[1] == "status"):
		if arguments[1] != "status" {
			workspace := arguments[2]
			if err := workflow.CheckProjectWrites(workspace); err != nil {
				fail(err)
			}
			release, err := projectlock.Acquire(context.Background(), workspace)
			if err != nil {
				fail(err)
			}
			if arguments[1] == "init" {
				err = workflow.Initialize(workspace)
			} else {
				err = workflow.Prepare(workspace)
			}
			release()
			if err != nil {
				fail(err)
			}
		}
		state, err := harness.Status(arguments[2])
		encode(state, err)
	case len(arguments) == 3 && arguments[0] == "project" && arguments[1] == "overview":
		overview, err := harness.Overview(arguments[2])
		encode(overview, err)
	case len(arguments) >= 3 && len(arguments) <= 4 && arguments[0] == "project" && arguments[1] == "inspect-upgrade":
		ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
		defer stop()
		plan, err := projectupgrade.InspectUpgrade(ctx, arguments[2], optional(arguments[3:]))
		encode(plan, err)
	case len(arguments) == 3 && arguments[0] == "project" && arguments[1] == "analyze-upgrade":
		ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
		defer stop()
		report, err := agents.AnalyzeProjectUpgrade(ctx, arguments[2])
		encode(report, err)
	case len(arguments) == 3 && arguments[0] == "project" && arguments[1] == "apply-upgrade":
		ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
		defer stop()
		var request struct {
			projectupgrade.Request
			PreserveSkill string `json:"preserveSkill,omitempty"`
		}
		decode(&request)
		receipt, err := projectupgrade.ApplyUpgrade(ctx, arguments[2], request.Request, request.PreserveSkill, buildVersion)
		encode(receipt, err)
	case len(arguments) == 3 && arguments[0] == "project" && arguments[1] == "decide":
		var request harness.Decision
		decode(&request)
		state, err := harness.Decide(context.Background(), arguments[2], request)
		encode(state, err)
	case len(arguments) == 3 && arguments[0] == "project" && arguments[1] == "review-construction-plan":
		var request agents.PlanReviewRequest
		decodeLimit(&request, 384*1024)
		ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
		defer stop()
		reply, err := agents.ReviewConstructionPlan(ctx, arguments[2], request)
		encode(reply, err)
	case len(arguments) == 3 && arguments[0] == "project" && arguments[1] == "apply-construction-plan":
		var proposal harness.PlanProposal
		decodeLimit(&proposal, 384*1024)
		receipt, err := harness.ApplyConstructionPlan(context.Background(), arguments[2], proposal)
		encode(receipt, err)
	case len(arguments) >= 3 && len(arguments) <= 4 && arguments[0] == "project" && arguments[1] == "inspect-import":
		ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
		defer stop()
		plan, err := projectimport.Inspect(ctx, arguments[2], optional(arguments[3:]))
		encode(plan, err)
	case len(arguments) == 3 && arguments[0] == "project" && arguments[1] == "apply-import":
		ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
		defer stop()
		var request projectimport.Request
		decode(&request)
		receipt, err := projectimport.Apply(ctx, arguments[2], request)
		encode(receipt, err)
	case len(arguments) == 4 && arguments[0] == "project" && arguments[1] == "analyze-import":
		ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
		defer stop()
		analysis, err := agents.AnalyzeImport(ctx, arguments[2], arguments[3])
		encode(analysis, err)
	case len(arguments) == 3 && arguments[0] == "project" && arguments[1] == "review-inception":
		var request harness.ReviewRequest
		decode(&request)
		ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
		defer stop()
		review, err := agents.ReviewInception(ctx, arguments[2], request)
		encode(review, err)
	case len(arguments) == 5 && arguments[0] == "project" && arguments[1] == "cancel-review":
		review, err := harness.CancelReview(arguments[2], arguments[3], arguments[4])
		encode(review, err)
	case len(arguments) == 5 && arguments[0] == "project" && arguments[1] == "files":
		offset, err := strconv.Atoi(arguments[4])
		if err != nil {
			fail(err)
		}
		page, err := workflow.ProjectFiles(arguments[2], arguments[3], offset)
		encode(page, err)
	case len(arguments) == 4 && arguments[0] == "project" && arguments[1] == "read":
		file, err := workflow.ReadProjectFile(arguments[2], arguments[3])
		encode(file, err)
	case len(arguments) == 4 && arguments[0] == "project" && arguments[1] == "preview":
		file, err := workflow.PreviewProjectText(arguments[2], arguments[3])
		encode(file, err)
	case len(arguments) == 4 && arguments[0] == "project" && arguments[1] == "search-files":
		ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
		defer stop()
		entries, err := workflow.SearchProjectFiles(ctx, arguments[2], arguments[3])
		encode(entries, err)
	case len(arguments) == 3 && arguments[0] == "agents" && arguments[1] == "stage-image":
		image, err := agents.StageComposerImage(arguments[2])
		encode(image, err)
	case len(arguments) >= 4 && len(arguments) <= 5 && arguments[0] == "project" && arguments[1] == "render-diagram":
		ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
		defer stop()
		image, err := agents.RenderProjectDiagram(ctx, arguments[2], arguments[3], optional(arguments[4:]))
		encode(image, err)
	case len(arguments) == 3 && arguments[0] == "project" && arguments[1] == "questions":
		batch, err := workflow.ProjectQuestions(arguments[2])
		encode(batch, err)
	case len(arguments) == 3 && arguments[0] == "project" && arguments[1] == "answers":
		var submission workflow.QuestionSubmission
		decodeLimit(&submission, 256*1024)
		batch, err := harness.SaveAnswers(context.Background(), arguments[2], submission)
		encode(batch, err)
	case len(arguments) == 2 && arguments[0] == "voice":
		if err := voice.Run(context.Background(), arguments[1], os.Stdin, os.Stdout); err != nil {
			fail(err)
		}
	default:
		fail(fmt.Errorf("comando inválido: aidlc agents discover [--stream] | aidlc agents install <agente> | aidlc agents chat <agente> [sessão] | aidlc project init/prepare/status <pasta> | aidlc project chat <pasta> <perfil> [sessão] | aidlc project workflow <pasta> <perfil> <agente> [sessão] [revisão] | aidlc project assistant <pasta> <agente> [sessão] | aidlc voice transcribe | aidlc voice speak"))
	}
}

func encode(value any, err error) {
	if err != nil {
		fail(err)
	}
	if err := json.NewEncoder(os.Stdout).Encode(value); err != nil {
		fail(err)
	}
}

func decode(value any) {
	decodeLimit(value, 64*1024)
}

func decodeLimit(value any, limit int64) {
	payload, err := io.ReadAll(io.LimitReader(os.Stdin, limit+1))
	if err != nil {
		fail(err)
	}
	if int64(len(payload)) > limit {
		fail(fmt.Errorf("a solicitação excede o limite de %d bytes", limit))
	}

	decoder := json.NewDecoder(bytes.NewReader(payload))
	decoder.DisallowUnknownFields()
	if err := decoder.Decode(value); err != nil {
		fail(err)
	}
	if _, err := decoder.Token(); err != io.EOF {
		fail(errors.New("a solicitação deve conter um único valor JSON"))
	}
}

func optional(arguments []string) string {
	if len(arguments) == 0 {
		return ""
	}
	return arguments[0]
}

func runChat(chat func(context.Context) error) {
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	err := chat(ctx)
	stopped := ctx.Err() != nil
	stop()
	if err != nil && !stopped {
		event := agents.ChatEvent{Kind: "error", Text: err.Error(), Diagnostic: agents.DescribeChatFailure(err)}
		switch {
		case errors.Is(err, agents.ErrAgentDisconnected):
			event.Kind = "disconnected"
		case errors.Is(err, agents.ErrResumeUnavailable):
			event.Detail = "resume_unavailable"
		case errors.Is(err, agents.ErrProjectAccessUnavailable):
			event.Detail = "project_access_unavailable"
		case errors.Is(err, agents.ErrTurnTimeout):
			event.Detail = "turn_timeout"
		case errors.Is(err, agents.ErrStopUnconfirmed):
			event.Detail = "stop_unconfirmed"
		}
		_ = json.NewEncoder(os.Stdout).Encode(event)
		fail(err)
	}
}

func fail(err error) {
	fmt.Fprintln(os.Stderr, err)
	os.Exit(1)
}
