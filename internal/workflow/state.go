package workflow

import (
	"bytes"
	"crypto/sha256"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"regexp"
	"strings"
	"unicode"
)

const stateSource = "aidlc-docs/aidlc-state.md"
const stateProjection = ".aidlc-interface/state.yaml"
const projectionHeader = "schema_version: 1\nworkflow: aws-ai-dlc-v1\n"

type State struct {
	SourceRevision           string            `json:"-"`
	Installed                bool              `json:"installed"`
	Vision                   bool              `json:"vision"`
	Environment              bool              `json:"environment"`
	Phase                    string            `json:"phase"`
	Stage                    string            `json:"stage,omitempty"`
	Status                   string            `json:"status,omitempty"`
	ResourceIssue            string            `json:"resourceIssue,omitempty"`
	Stale                    bool              `json:"stale,omitempty"`
	Gate                     string            `json:"gate,omitempty"`
	GateRevision             string            `json:"gateRevision,omitempty"`
	GateIssue                string            `json:"gateIssue,omitempty"`
	GateDocument             string            `json:"gateDocument,omitempty"`
	GateDocumentDigest       string            `json:"gateDocumentDigest,omitempty"`
	GateUnit                 string            `json:"gateUnit,omitempty"`
	QuestionRecoveryRevision string            `json:"questionRecoveryRevision,omitempty"`
	GateRecoveryRevision     string            `json:"gateRecoveryRevision,omitempty"`
	VisualReview             *VisualReview     `json:"visualReview,omitempty"`
	VisualSkillsAvailable    bool              `json:"visualSkillsAvailable,omitempty"`
	OffersStories            bool              `json:"offersStories,omitempty"`
	Artifacts                []Artifact        `json:"artifacts,omitempty"`
	PhaseOutcomes            map[string]string `json:"phaseOutcomes,omitempty"`
	Stages                   []StageProgress   `json:"stages,omitempty"`
	GateDocuments            []GateDocument    `json:"gateDocuments,omitempty"`
	// reviewDocuments lists every document the gate revision covers.
	reviewDocuments []string
	// unit is the Current Unit the state file names.
	unit string
}

func ProjectState(workspace string) (State, error) {
	if err := CheckProjectWrites(workspace); err != nil {
		return State{}, err
	}
	return projectState(workspace, stateSource, true)
}

func InspectState(workspace string) (State, error) {
	return projectState(workspace, stateSource, false)
}

func projectState(workspace, source string, persist bool) (State, error) {
	root, err := os.OpenRoot(workspace)
	if err != nil {
		return State{}, fmt.Errorf("abrir pasta do projeto: %w", err)
	}
	defer root.Close()
	state := State{
		Vision: hasDocument(root, "vision.md"), Environment: hasDocument(root, "tech-env.md"),
		Phase: "preparation",
	}
	if _, err := runtimeResources(root); err == nil {
		state.Installed = true
	} else if hasDocument(root, coreFile) || hasDocument(root, installRecord) {
		state.ResourceIssue = err.Error()
	}
	visual, _ := visualResources(root)
	state.VisualSkillsAvailable = len(visual) > 0
	var sourceDigest string
	data, _, err := readProjectRegular(root, source, 256*1024)
	switch {
	case errors.Is(err, fs.ErrNotExist):
	case err != nil:
		state.Phase, state.Stale = "unknown", true
	default:
		state.Phase, state.Stage, state.Status = readProgress(string(data))
		state.Stale = state.Phase == "unknown"
		if !state.Stale {
			state.PhaseOutcomes = readPhaseOutcomes(string(data))
		}
		sourceDigest = fmt.Sprintf("%x", sha256.Sum256(data))
		state.SourceRevision = sourceDigest
	}
	state.Artifacts = projectArtifacts(root)
	state.Gate = projectGate(state)
	if pending, planning := awaitingConstructionPlan(state); pending {
		if !planning {
			state.GateIssue = "Confira Current Stage no arquivo de estado. Indique se Code Generation aguarda a revisão do plano ou a revisão do código."
		} else {
			document, plan, reviewErr := constructionReview(root, string(data))
			if reviewErr != nil {
				state.GateIssue = reviewErr.Error()
			} else {
				state.Gate = ConstructionPlanGate
				state.GateDocument = document
				state.GateDocumentDigest = digest(plan)
				state.GateRevision = ConstructionPlanRevision(document, plan)
				state.GateUnit = currentUnit(string(data))
				state.Artifacts = append(state.Artifacts, Artifact{document, "Plano de geração de código", "Construction"})
			}
		}
	}
	if unitStage := constructionQuestionStage(state); unitStage != "" {
		state.Gate, state.GateUnit = "questions", currentUnit(string(data))
		document, err := constructionQuestionDocument(root, string(data), unitStage)
		if err != nil {
			// Recovery prepares the batch where the agent is expected to write it.
			document = expectedConstructionQuestions(string(data), unitStage)
			if document == "" {
				state.GateIssue = err.Error()
			}
		}
		state.GateDocument = document
	}
	if stop := constructionStop(state); stop != "" && state.Gate == "" {
		state.Gate = stop
		applyConstructionReview(root, &state, string(data))
	}
	manifest := hasDocument(root, visualManifest)
	adoptedDesign := inApplicationDesign(state) && hasDocument(root, adoptionDesignMarker)
	if manifest || adoptedDesign || (inApplicationDesign(state) && state.VisualSkillsAvailable) {
		reader := loadVisualReview
		if adoptedDesign && !manifest {
			reader = loadAdoptedDesign
		}
		review, reviewErr := reader(root)
		if reviewErr == nil {
			state.VisualReview = &review
			state.Artifacts = append(state.Artifacts, review.artifacts()...)
		}
		if state.Gate != "questions" && inApplicationDesign(state) && awaitingReview(state.Stage+" "+state.Status) {
			state.Gate = "design"
			if reviewErr == nil {
				state.GateRevision = review.Revision
			} else {
				state.GateIssue = "A revisão visual precisa de um pacote válido. " + reviewErr.Error()
			}
		}
	} else if state.Gate == "" && inApplicationDesign(state) && awaitingReview(state.Stage+" "+state.Status) {
		// Without a visual package, the design documents themselves are reviewed.
		state.Gate = "design"
		applyDocumentReview(root, &state)
	}
	switch state.Gate {
	case "plan":
		state.GateDocument = ExecutionPlanPath
		if data, _, err := readProjectRegular(root, state.GateDocument, 1024*1024); err == nil {
			state.GateRevision = digest(data)
		} else {
			state.GateIssue = missingReviewDocument
		}
	case "units", ReverseEngineeringGate, StoriesGate:
		applyDocumentReview(root, &state)
	case "questions":
		if state.Phase != "construction" {
			state.GateDocument, _ = questionDocument(state)
		}
		if state.GateDocument == "" {
			if state.GateIssue == "" {
				state.GateIssue = "Confira Current Stage no bloco Current Status. O campo precisa indicar uma única etapa para localizar as perguntas."
			}
		} else {
			questions, _, readErr := readQuestions(root, state.GateDocument)
			batch, parseErr := parseQuestions(state.GateDocument, questions)
			if readErr == nil && parseErr == nil {
				state.GateRevision = batch.Revision
			} else {
				state.QuestionRecoveryRevision = digest([]byte("unavailable-questions\x00" + state.GateDocument + "\x00" + sourceDigest + "\x00" + digest(questions)))
				state.GateIssue = "O agente precisa preparar um documento válido para exibir as perguntas desta etapa."
			}
		}
	case "review":
		if requirements, _, err := readProjectRegular(root, RequirementsPath, 1024*1024); err == nil {
			state.GateRevision = digest(requirements)
		}
		if audit, _, err := readProjectRegular(root, AuditPath, 1024*1024); err == nil {
			for _, section := range strings.Split(strings.ToLower(string(audit)), "\n## ") {
				heading, _, _ := strings.Cut(section, "\n")
				if strings.Contains(heading, "requirements analysis") && strings.Contains(heading, "review") {
					state.OffersStories = strings.Contains(section, "add user stories") || strings.Contains(section, "incluir histórias")
				}
			}
		}
	}
	if state.Gate != "" && state.Gate != "questions" && state.GateRevision == "" {
		// A stop without a reviewable document can only ask the agent to prepare it.
		state.GateRecoveryRevision = digest([]byte("unavailable-review\x00" + state.Gate + "\x00" + state.GateDocument + "\x00" + sourceDigest))
	}
	plan, _, _ := readProjectRegular(root, ExecutionPlanPath, maxReviewDocument)
	audit, _, _ := readProjectRegular(root, AuditPath, maxReviewDocument)
	state.unit = currentUnit(string(data))
	state.Stages = projectStages(string(data), string(plan), string(audit), state)
	state.GateDocuments = gateDocuments(root, state)
	previous, err := root.Lstat(stateProjection)
	if errors.Is(err, fs.ErrNotExist) && !state.Installed {
		return state, nil
	}
	if err != nil && !errors.Is(err, fs.ErrNotExist) {
		return state, err
	}
	var old []byte
	if previous != nil {
		if previous.Mode().IsRegular() && previous.Size() < 4096 {
			old, err = root.ReadFile(stateProjection)
		}
		if err != nil || !bytes.HasPrefix(old, []byte(projectionHeader)) {
			return state, errors.New("o arquivo .aidlc-interface/state.yaml já existe e foi preservado")
		}
	}
	if state.Phase == "preparation" && old != nil {
		if bytes.Contains(old, []byte("stale: true")) || bytes.Contains(old, []byte("\nsource_sha256: \"")) {
			state.Phase, state.Stale = "unknown", true
		}
	}
	if !persist {
		return state, nil
	}
	projection := stateProjectionBytes(state, sourceDigest)
	if bytes.Equal(old, projection) {
		return state, nil
	}
	if err := checkProjectParents(root, stateProjection); err != nil {
		return state, err
	}
	if err := root.MkdirAll(".aidlc-interface", 0o755); err != nil {
		return state, err
	}
	return state, publish(root, stateProjection, projection, true)
}

func stateProjectionBytes(state State, sourceDigest string) []byte {
	projection := fmt.Appendf([]byte(projectionHeader), "phase: %q\nstage: %q\nstatus: %q\nstale: %t\nvision: %t\ntech_env: %t\n",
		state.Phase, state.Stage, state.Status, state.Stale, state.Vision, state.Environment)
	if sourceDigest != "" {
		projection = fmt.Appendf(projection, "source: %q\nsource_sha256: %q\n", stateSource, sourceDigest)
	}
	return projection
}

var pendingRequirementsReview = regexp.MustCompile(`\b(?:awaiting|waiting for|pending)\s+(?:(?:formal|explicit|human|user)\s+)*(?:approval|review)\b`)

func awaitingReview(situation string) bool {
	situation = strings.ToLower(situation)
	if pendingRequirementsReview.MatchString(situation) {
		return true
	}
	for _, marker := range []string{"aguardando aprovação", "aguardando revisão", "approval gate", "formal review", "review required"} {
		if strings.Contains(situation, marker) {
			return true
		}
	}
	return false
}

func inApplicationDesign(state State) bool {
	stage := strings.ToLower(state.Stage)
	return !state.Stale && state.Phase == "inception" &&
		(strings.Contains(stage, "application design") || strings.Contains(stage, "design da aplicação"))
}

func projectGate(state State) string {
	if state.Stale || state.Phase != "inception" {
		return ""
	}
	stage := strings.ToLower(state.Stage)
	situation := stage + " " + strings.ToLower(state.Status)
	if _, waiting := questionDocument(state); waiting {
		return "questions"
	}
	if strings.Contains(stage, "workflow planning complete") && strings.EqualFold(state.Status, "ready to proceed") {
		return "plan"
	}
	if awaitingReview(situation) {
		switch {
		case strings.Contains(stage, "workflow planning") || strings.Contains(stage, "planejamento do workflow"):
			return "plan"
		case strings.Contains(stage, "units generation") || strings.Contains(stage, "geração de unidades"):
			return "units"
		}
		if definition := matchStage(stage); definition != nil &&
			(definition.Gate == ReverseEngineeringGate || definition.Gate == StoriesGate) {
			return definition.Gate
		}
	}
	if !strings.Contains(stage, "requirements analysis") && !strings.Contains(stage, "análise de requisitos") {
		return ""
	}
	if awaitingReview(situation) {
		for _, artifact := range state.Artifacts {
			if artifact.Path == RequirementsPath {
				return "review"
			}
		}
	}
	return ""
}

func hasDocument(root *os.Root, name string) bool {
	info, err := root.Stat(name)
	return err == nil && info.Mode().IsRegular() && info.Size() > 0
}

var workflowField = regexp.MustCompile(`^-\s+\*\*(Lifecycle Phase|Current Phase|Current Stage|Status)\*\*:\s*(.{1,120})$`)

func readProgress(markdown string) (phase, stage, status string) {
	lines := strings.Split(markdown, "\n")
	if len(lines) == 0 || strings.TrimSpace(lines[0]) != "# AI-DLC State Tracking" {
		return "unknown", "", ""
	}
	section := ""
	for _, line := range lines[1:] {
		line = strings.TrimSpace(line)
		if strings.HasPrefix(line, "## ") {
			section = line
		}
		if section != "## Project Information" && section != "## Current Status" {
			continue
		}
		field := workflowField.FindStringSubmatch(line)
		if field == nil {
			continue
		}
		value := strings.Trim(strings.TrimSpace(field[2]), "*\x60")
		switch field[1] {
		case "Lifecycle Phase", "Current Phase":
			phase = strings.ToLower(value)
		case "Current Stage":
			stage = value
			if prefix, name, ok := strings.Cut(stage, " - "); ok && knownPhase(strings.ToLower(prefix)) {
				phase, stage = strings.ToLower(prefix), name
			}
		case "Status":
			status = value
		}
	}
	if !knownPhase(phase) || stage == "" {
		return "unknown", "", ""
	}
	return phase, stage, status
}

func knownPhase(phase string) bool {
	return phase == "inception" || phase == "construction" || phase == "operations"
}

func readPhaseOutcomes(markdown string) map[string]string {
	type count struct{ total, complete, skipped int }
	phases := map[string]count{}
	current := ""
	for line := range strings.SplitSeq(markdown, "\n") {
		line = strings.ToLower(strings.TrimSpace(line))
		if strings.HasPrefix(line, "##") {
			current = ""
			if heading, ok := strings.CutPrefix(line, "### "); ok {
				heading = strings.TrimLeftFunc(strings.TrimSpace(strings.Trim(heading, "*")), func(r rune) bool { return !unicode.IsLetter(r) })
				current = strings.TrimSuffix(heading, " phase")
			}
		}
		if !knownPhase(current) || (!strings.HasPrefix(line, "- [x] ") && !strings.HasPrefix(line, "- [ ] ")) {
			continue
		}
		c := phases[current]
		c.total++
		if strings.Contains(line, "(skipped") || strings.Contains(line, "(skip approved") {
			c.skipped++
		} else if strings.HasPrefix(line, "- [x] ") {
			c.complete++
		}
		phases[current] = c
	}
	outcomes := map[string]string{}
	for phase, c := range phases {
		if c.skipped == c.total {
			outcomes[phase] = "skipped"
		} else if c.complete+c.skipped == c.total {
			outcomes[phase] = "complete"
		}
	}
	return outcomes
}
