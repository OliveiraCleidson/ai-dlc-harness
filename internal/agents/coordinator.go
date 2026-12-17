package agents

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"strings"
	"time"

	"aidlc/internal/harness"
	"aidlc/internal/projectimport"
	"aidlc/internal/workflow"
)

type turnScopeKey struct{}
type readOnlyKey struct{}

type coordinatorSession struct {
	store          *harness.Store
	planning       *harness.PlanningWorkspace
	writer         io.Writer
	release        func()
	intent         *harness.Intent
	role           projectRole
	profile        string
	provider       string
	managedJourney bool
	protected      []string
	turnHead       checkoutHead
}

func ProjectCoordinator(ctx context.Context, workspace, profile, provider, resume, revision string, input io.Reader, output io.Writer) error {
	return coordinateProject(ctx, workspace, profile, provider, resume, revision, input, output, false)
}

func ProjectConsult(ctx context.Context, workspace, profile, provider, resume, revision string, input io.Reader, output io.Writer) error {
	return coordinateProject(ctx, workspace, profile, provider, resume, revision, input, output, true)
}

func coordinateProject(ctx context.Context, workspace, profile, provider, resume, revision string, input io.Reader, output io.Writer, observer bool) error {
	store, err := harness.Open(workspace)
	if err != nil {
		return err
	}
	defer store.Close()
	mode, err := store.Mode()
	if err != nil {
		return err
	}
	role, err := roleForProject(mode, observer)
	if err != nil {
		return err
	}
	session := &coordinatorSession{store: store, writer: output, role: role, profile: profile, provider: provider}
	defer session.finish()
	session.managedJourney, err = store.ManagedJourney()
	if err != nil {
		return err
	}
	if role != construction {
		if !canRestrictProjectAgent() {
			return fmt.Errorf("%w: a proteção do macOS está indisponível", ErrProjectAccessUnavailable)
		}
		session.protected, err = restrictedCheckoutPaths(ctx, store.Root())
		if err != nil {
			return fmt.Errorf("%w: %w", ErrProjectAccessUnavailable, err)
		}
	}
	ctx = context.WithValue(ctx, turnScopeKey{}, session)
	if len(session.protected) != 0 {
		if err := verifyProjectProtection(ctx, store.Root()); err != nil {
			return err
		}
	}
	if role == planning {
		session.planning, err = store.OpenPlanningArtifacts()
		if err != nil {
			return err
		}
		defer session.planning.Close()
	}
	return ProjectWorkflow(ctx, store.Root(), profile, provider, resume, revision, input, session)
}

func beginCoordinatorTurn(ctx context.Context, command chatCommand) error {
	session, ok := ctx.Value(turnScopeKey{}).(*coordinatorSession)
	if !ok {
		return nil
	}
	release, err := session.store.Lease(ctx)
	if err != nil {
		return err
	}
	session.release = release
	session.intent = command.Intent
	if session.role == consultation && command.Intent != nil {
		err = errors.New("a consulta não pode registrar decisões do AI-DLC")
	} else if session.role != consultation {
		err = session.store.AdmitTurn(ctx, session.role == construction, command.Intent, command.Text)
	}
	if err != nil {
		session.finish()
		return err
	}
	if session.planning != nil {
		if len(session.protected) > 1 {
			session.turnHead, err = currentCheckoutHead(ctx, session.store.Root())
			if err != nil {
				session.finish()
				return fmt.Errorf("conferir a branch e o commit do projeto: %w", err)
			}
		}
		if err = session.planning.Refresh(); err != nil {
			session.finish()
			return err
		}
	}
	if session.role == construction {
		if err := session.store.MarkConstructionStarted(); err != nil {
			session.finish()
			return err
		}
	}
	return nil
}

func (session *coordinatorSession) finish() {
	if session.release != nil {
		release := session.release
		session.release = nil
		release()
	}
	session.intent = nil
}

func (session *coordinatorSession) Write(data []byte) (int, error) {
	var event ChatEvent
	if json.Unmarshal(data, &event) != nil {
		return session.writer.Write(data)
	}
	if event.Kind == "ready" {
		event.Workspace = session.store.Root()
		event.ProjectRole = session.role
		encoded, err := json.Marshal(event)
		if err != nil {
			return 0, err
		}
		_, err = session.writer.Write(append(encoded, '\n'))
		return len(data), err
	}
	if session.release == nil || event.Kind != "done" {
		return session.writer.Write(data)
	}
	defer session.finish()
	if event.Text == "end_turn" {
		var err error
		if session.planning != nil {
			err = session.publishPlanning()
		}
		if err == nil && session.role != consultation {
			confirm := session.store.ConfirmTurn
			if session.role == construction && session.managedJourney {
				confirm = session.store.ConfirmConstructionProgress
			}
			if confirmErr := confirm(session.intent); confirmErr != nil {
				notice, _ := json.Marshal(ChatEvent{Kind: "notice", Text: confirmErr.Error()})
				if _, writeErr := session.writer.Write(append(notice, '\n')); writeErr != nil {
					return 0, writeErr
				}
			}
		}
		if err != nil {
			failed, _ := json.Marshal(ChatEvent{Kind: "done", Text: "failed", Detail: err.Error()})
			_, writeErr := session.writer.Write(append(failed, '\n'))
			return len(data), writeErr
		}
	} else if session.role == construction && session.managedJourney {
		// A cancelled or failed Construction turn may already have changed the
		// state file. Compatible progress is confirmed without its decision.
		// Otherwise the divergence stays visible for the person to accept.
		_ = session.store.ConfirmConstructionProgress(nil)
	}
	// The UI may request a new turn as soon as it sees the terminal event.
	session.finish()
	return session.writer.Write(data)
}

func (session *coordinatorSession) publishPlanning() error {
	if len(session.protected) > 1 {
		ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
		defer cancel()
		head, err := currentCheckoutHead(ctx, session.store.Root())
		if err != nil || head != session.turnHead {
			return errors.New("a branch ou o commit do projeto mudou durante o turno. Atualize o andamento antes de publicar os artefatos")
		}
	}
	if session.managedJourney {
		return session.planning.PublishTurn(session.profile == workflow.PreparationProfile, session.intent)
	}
	if session.intent != nil && session.intent.Operation == harness.PrepareQuestionsOperation {
		return session.store.PublishPreparedQuestions(session.planning.Path, session.intent.Revision)
	}
	if session.profile == workflow.PreparationProfile {
		return session.planning.PublishPreparation()
	}
	return session.planning.Publish()
}

func coordinatorProfile(ctx context.Context, profile workflow.Profile) workflow.Profile {
	session, ok := ctx.Value(turnScopeKey{}).(*coordinatorSession)
	if !ok {
		return profile
	}
	if session.role != construction {
		// Profile revisions already bind remote sessions to their directory. Include
		// the policy as well, without binding resumes to a temporary staging path.
		profile.Revision = "shared-v1:" + string(session.role) + ":" + profile.Revision
	}
	if session.role == consultation {
		profile.Prompt += " Esta sessão auxilia em leitura na pasta real do projeto. Confira o Git e os arquivos atuais quando forem relevantes. Indique as evidências. O agente responsável pela execução registra as decisões."
		profile.Tools = []string{"read"}
	} else if profile.ID == workflow.PreparationProfile {
		profile.Prompt += " Prepare somente vision.md e tech-env.md no diretório de artefatos indicado. Aguarde a ação da pessoa no aplicativo para iniciar Inception."
	} else if session.planning != nil {
		profile.Prompt += " Nesta sessão conduza somente a preparação e Inception. Leia o projeto na pasta atual. " +
			"Use aidlc-docs/inception/ para os artefatos, e atualize aidlc-docs/aidlc-state.md e aidlc-docs/audit.md. " +
			"Salve as perguntas de Requirements Analysis em " + workflow.QuestionsPath + ", de User Stories em " + workflow.StoryPlanPath +
			", de Application Design em " + workflow.DesignPlanPath + " e de Units Generation em " + workflow.UnitsPlanPath + ". " +
			"Use cabeçalhos '## Question N', alternativas com letra e os campos '[Answer]:' em branco. Mantenha Current Stage na etapa atual e registre 'Status: Waiting for user answers' em Current Status somente depois de gravar o documento de perguntas. " +
			"Execute as etapas aplicáveis até Units Generation quando previsto. Ao concluir as etapas aplicáveis, atualize o checklist sob '### 🔵 INCEPTION PHASE', com [x] para itens aprovados e '(skipped)' para dispensas confirmadas. " +
			"No bloco '## Current Status', mantenha 'Lifecycle Phase: INCEPTION' e registre 'Status: Ready for handoff' somente após concluir a última revisão aplicável. " +
			"Pare antes de Construction, inclusive após aprovar requisitos, plano ou design. A autorização para implementar é uma ação separada no aplicativo. " +
			"Leia o código somente como contexto; concentre a saída nos artefatos de Inception." + inceptionStopGuide
	} else {
		profile.Prompt += " A pessoa autorizou Construction para a revisão de Inception conferida pelo aplicativo. Continue do estado registrado e aplique as revisões humanas da metodologia. " +
			"Quando o estado indicar uma revisão pendente, identifique o artefato e aguarde uma decisão explícita antes de avançar." + constructionStopGuide
	}
	if session.managedJourney {
		profile.Prompt += " O aplicativo apresenta o AI-DLC uma única vez no início. Continue do contexto confirmado, sem repetir a apresentação. " +
			"Leia vision.md, tech-env.md e o andamento já salvo para recuperar o contexto em sessões novas. " +
			"Na Preparação, elabore visão e ambiente em quantos turnos a pessoa precisar, incorporando apenas o que foi discutido. " +
			"Em Inception, o aplicativo recebe as escolhas pelos cartões. Publique o lote, indique em uma frase que os cartões estão disponíveis e aguarde. " +
			"Peça confirmações pelo fluxo do aplicativo e não mande a pessoa editar campos [Answer] no Markdown."
	}
	if session.planning != nil {
		profile.Prompt += fmt.Sprintf(" O checkout atual fica em leitura. Para criar ou editar um artefato, use o caminho absoluto dentro de %q, preservando seu caminho relativo. Edições e respostas humanas já registradas estão disponíveis nesse diretório a cada turno. Leia o código e as skills na pasta atual. O Harness publica somente os artefatos admitidos depois que o turno termina.", session.planning.Path)
	}
	return profile
}

// The app recognizes each human stop from the state file. These formats keep
// the stop, its documents, and the projections readable without changing the
// installed rules.
const inceptionStopGuide = " Em cada parada humana, grave primeiro os documentos da revisão e depois registre em '## Current Status' " +
	"a etapa exata em Current Stage, com a parte quando houver, como 'User Stories - Part 1 Planning' ou 'Units Generation - Part 2 Generation', " +
	"e 'Status: Awaiting approval'. Em execution-plan.md, liste cada etapa com EXECUTE ou SKIP e uma linha 'Rationale'. " +
	"Identifique cada história com um ID como 'US-01' no título. Registre as dependências em " + workflow.UnitDependenciesPath +
	" como tabela com as colunas 'Unit' e 'Depends on', e o mapa de histórias em " + workflow.UnitStoryMapPath + " como tabela com 'Story' e 'Unit'."

const constructionStopGuide = " Em cada parada humana, grave primeiro os documentos da revisão e depois registre em '## Current Status' " +
	"'Current Unit' com o nome da pasta da unidade em aidlc-docs/construction/, Current Stage com a etapa e a parte, " +
	"como 'Functional Design' ou 'Code Generation - Part 2 Generation', e 'Status: Awaiting approval'. " +
	"Salve as perguntas da etapa em aidlc-docs/construction/plans/{unidade}-{etapa}-plan.md, com cabeçalhos '## Question N', " +
	"alternativas com letra e campos '[Answer]:' em branco, e registre 'Status: Waiting for user answers' somente depois de gravá-las. " +
	"No plano de geração de código, use caixas '- [ ]' agrupadas por título e marque '- [x]' a cada passo concluído. " +
	"Ao concluir o código da unidade, registre um resumo em aidlc-docs/construction/{unidade}/code/ antes de pedir a revisão."

type reviewOutput struct {
	start  func() error
	answer strings.Builder
	end    string
}

func (output *reviewOutput) Write(data []byte) (int, error) {
	var event ChatEvent
	if err := json.Unmarshal(data, &event); err != nil {
		return 0, err
	}
	switch event.Kind {
	case "ready":
		if err := output.start(); err != nil {
			return 0, err
		}
	case "text":
		if event.Replace {
			output.answer.Reset()
		}
		if output.answer.Len()+len(event.Text) > 64<<10 {
			return 0, errors.New("o relatório da conferência excedeu o limite")
		}
		output.answer.WriteString(event.Text)
	case "done":
		output.end = event.Text
	}
	return len(data), nil
}

func ReviewInception(ctx context.Context, workspace string, request harness.ReviewRequest) (harness.Review, error) {
	return harness.RunReview(ctx, workspace, request, func(ctx context.Context, dir, scope string, start func() error) (string, error) {
		prompt := "Confira os artefatos de Inception desta cópia do projeto AI-DLC. Verifique a rastreabilidade entre requisitos, plano, design e protótipo quando presentes. " +
			"Responda com um relatório curto em Markdown com achados, referências a arquivos e pendências. Trabalhe em leitura."
		switch scope {
		case "unitsScope":
			prompt += " Nesta conferência, examine responsabilidades, limites e entregáveis das unidades aprovadas."
		case "unitsDependencies":
			prompt += " Nesta conferência, examine dependências, ordem de execução e mapeamento de requisitos e histórias por unidade."
		}
		return readOnlyTurn(ctx, dir, prompt, start)
	})
}

func AnalyzeImport(ctx context.Context, folder, revision string) (projectimport.Analysis, error) {
	return projectimport.Analyze(ctx, folder, revision, func(ctx context.Context, dir, prompt string) (string, error) {
		return readOnlyTurn(ctx, dir, prompt, func() error { return nil })
	})
}

func readOnlyTurn(ctx context.Context, dir, prompt string, start func() error) (string, error) {
	search := newSearchPath()
	cli := search.find("codex")
	if cli == "" {
		return "", errors.New("o Codex CLI precisa estar disponível para a análise de leitura")
	}
	ctx = context.WithValue(ctx, readOnlyKey{}, true)
	connection, err := startCodex(ctx, search.env(), cli)
	if err != nil {
		return "", err
	}
	defer connection.close()
	var input bytes.Buffer
	if err = json.NewEncoder(&input).Encode(chatCommand{Text: prompt}); err != nil {
		return "", err
	}
	output := &reviewOutput{start: start}
	if err = runCodex(ctx, connection, dir, "", &input, output, nil); err != nil {
		return "", err
	}
	if output.end != "end_turn" {
		return "", fmt.Errorf("a análise terminou sem sucesso: %s", output.end)
	}
	return output.answer.String(), nil
}
