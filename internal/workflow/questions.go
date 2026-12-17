package workflow

import (
	"bytes"
	"crypto/rand"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"sync"
)

const maxQuestionDocument = 256 * 1024

type QuestionOption struct {
	ID    string `json:"id"`
	Label string `json:"label"`
	Other bool   `json:"other,omitempty"`
}

type Question struct {
	ID         string           `json:"id"`
	Text       string           `json:"text"`
	Options    []QuestionOption `json:"options"`
	Answer     string           `json:"answer,omitempty"`
	start, end int
}

type QuestionBatch struct {
	Document  string     `json:"document"`
	Revision  string     `json:"revision"`
	Context   string     `json:"context,omitempty"`
	Questions []Question `json:"questions"`
}

type QuestionAnswer struct {
	ID     string `json:"id"`
	Option string `json:"option"`
	Detail string `json:"detail,omitempty"`
}

type QuestionSubmission struct {
	Revision string           `json:"revision"`
	Answers  []QuestionAnswer `json:"answers"`
	Document string           `json:"document,omitempty"`
}

var questionHeading = regexp.MustCompile(`(?i)^#{1,5}\s+(?:Question|Pergunta)\s+([0-9]+)\b[ \t]*(?:[:.)–—-][ \t]*)?(.*)$`)
var questionOption = regexp.MustCompile(`^(?:[-*]\s+)?(\**)([A-Z])\s*[.)](\**)[ \t]+(.+)$`)
var answerLine = regexp.MustCompile(`^\s*(?:\*\*)?\[Answer\]:(?:\*\*)?[ \t]*(.*)$`)
var answerWait = regexp.MustCompile(`\b(?:(?:awaiting|waiting for) (?:(?:user|your) )?answers?|question-answer gate|pending answers?)\b|aguardando (?:suas )?respostas?`)
var answerWaitNegation = regexp.MustCompile(`(?:\b(?:no|not|sem|nenhuma|nenhum|0)|não)\s+(?:(?:currently|mais)\s+)?$`)
var answerWaitCompleted = regexp.MustCompile(`^\s*(?:has\s+)?(?:passed|cleared|completed|resolved|closed)\b`)
var questionWrites sync.Mutex

func questionRevision(document string, data []byte) string {
	if document == QuestionsPath {
		// Keep the revision used by previously saved requirements drafts.
		return digest(data)
	}
	return digest(append([]byte(document+"\x00"), data...))
}

func parseQuestions(document string, data []byte) (QuestionBatch, error) {
	batch := QuestionBatch{Document: document, Revision: questionRevision(document, data)}
	var current *Question
	var prose []string
	offset := 0
	fence := ""
	for _, line := range bytes.SplitAfter(data, []byte("\n")) {
		position := offset
		offset += len(line)
		content := bytes.TrimRight(line, "\r\n")
		trimmed := strings.TrimSpace(string(content))
		if fence != "" || strings.HasPrefix(trimmed, "```") || strings.HasPrefix(trimmed, "~~~") {
			if fence == "" {
				info := strings.TrimLeft(trimmed, trimmed[:1])
				fence = trimmed[:len(trimmed)-len(info)]
			} else if len(trimmed) >= len(fence) && strings.Trim(trimmed, fence[:1]) == "" {
				fence = ""
			}
			if current != nil || len(batch.Questions) == 0 {
				prose = append(prose, string(content))
			}
			continue
		}
		if match := questionHeading.FindStringSubmatch(trimmed); match != nil {
			if current != nil {
				return batch, errors.New("pergunta anterior sem campo [Answer]")
			}
			if len(batch.Questions) == 0 {
				preamble := strings.TrimSpace(strings.Join(prose, "\n"))
				if strings.HasPrefix(preamble, "# ") {
					_, preamble, _ = strings.Cut(preamble, "\n")
				}
				batch.Context = strings.TrimSpace(preamble)
			}
			current = &Question{ID: match[1]}
			prose = nil
			if title := strings.TrimSpace(match[2]); title != "" {
				prose = append(prose, title)
			}
			continue
		}
		if current == nil {
			if len(batch.Questions) == 0 {
				prose = append(prose, string(content))
			}
			continue
		}
		if match := answerLine.FindSubmatchIndex(content); match != nil {
			current.start, current.end = position+match[2], position+match[3]
			current.Answer = strings.TrimSpace(string(content[match[2]:match[3]]))
			if current.Text == "" || len(current.Options) < 2 || len(batch.Questions) >= 50 {
				return batch, errors.New("formato de perguntas não reconhecido")
			}
			if context := strings.TrimSpace(strings.Join(prose, "\n")); context != "" {
				current.Text += "\n\n" + context
			}
			for _, previous := range batch.Questions {
				if previous.ID == current.ID {
					return batch, errors.New("há perguntas com a mesma identificação")
				}
			}
			batch.Questions = append(batch.Questions, *current)
			current = nil
			continue
		}
		if match := questionOption.FindStringSubmatch(trimmed); match != nil {
			if len(current.Options) == 0 {
				current.Text = strings.TrimSpace(strings.Join(prose, "\n"))
				prose = nil
			}
			opening, id, closing, label := match[1], match[2], match[3], match[4]
			if opening != "" && closing == "" && strings.HasSuffix(label, opening) {
				label = opening + label
			}
			lower := strings.ToLower(strings.TrimLeft(label, "*_ "))
			for _, previous := range current.Options {
				if previous.ID == id {
					return batch, errors.New("há opções repetidas na mesma pergunta")
				}
			}
			other := id == "X" || strings.HasPrefix(lower, "other") || strings.HasPrefix(lower, "outro") || strings.HasPrefix(lower, "outra")
			if other {
				label = "Outro"
			}
			current.Options = append(current.Options, QuestionOption{id, label, other})
		} else {
			prose = append(prose, string(content))
		}
	}
	if fence != "" || current != nil || len(batch.Questions) == 0 {
		return batch, errors.New("formato de perguntas não reconhecido")
	}
	return batch, nil
}

func questionDocument(state State) (document string, waiting bool) {
	if state.Stale || state.Phase != "inception" {
		return "", false
	}
	stage := strings.ToLower(state.Stage)
	status := strings.ToLower(state.Status)
	if !waitingForAnswers(status) && !waitingForAnswers(stage) {
		return "", false
	}
	for _, target := range []struct{ stage, translated, path string }{
		{"requirements analysis", "análise de requisitos", QuestionsPath},
		{"user stories", "histórias de usuário", StoryPlanPath},
		{"application design", "design da aplicação", DesignPlanPath},
		{"units generation", "geração de unidades", UnitsPlanPath},
	} {
		if strings.Contains(stage, target.stage) || strings.Contains(stage, target.translated) {
			if document != "" {
				return "", true
			}
			document = target.path
		}
	}
	return document, document != ""
}

// Construction stages whose question batches live in construction/plans/{unit}-{stage}-plan.md.
var constructionQuestionStages = []string{"functional-design", "nfr-requirements", "nfr-design", "infrastructure-design"}

// constructionQuestionStage returns the unit-scoped stage waiting for answers.
func constructionQuestionStage(state State) string {
	if state.Stale || state.Phase != "construction" ||
		!waitingForAnswers(strings.ToLower(state.Status)) && !waitingForAnswers(strings.ToLower(state.Stage)) {
		return ""
	}
	if definition := matchStage(state.Stage); definition != nil && slices.Contains(constructionQuestionStages, definition.ID) {
		return definition.ID
	}
	return ""
}

// constructionQuestionDocument locates the question batch of the current unit
// with the code plan rule: one candidate, or none.
func constructionQuestionDocument(root *os.Root, markdown, stage string) (string, error) {
	unitName, shortName, unitCode := unitPlanNames(currentUnit(markdown))
	if unitName == "" {
		return "", errors.New("Identifique a unidade atual no estado do AI-DLC para localizar as perguntas.")
	}
	if err := checkProjectParents(root, constructionPlans+"/entry"); err != nil {
		return "", err
	}
	suffix := "-" + stage + "-plan.md"
	directory, err := root.Open(constructionPlans)
	if err != nil {
		return "", errors.New("O agente precisa preparar um documento válido para exibir as perguntas desta etapa.")
	}
	defer directory.Close()
	entries, err := directory.ReadDir(maxReviewFolder + 1)
	if err != nil && !errors.Is(err, io.EOF) || len(entries) > maxReviewFolder {
		return "", errors.New("Não foi possível identificar o documento de perguntas da unidade atual.")
	}
	selected := ""
	for _, entry := range entries {
		stem, ok := strings.CutSuffix(strings.ToLower(entry.Name()), suffix)
		if !ok || !entry.Type().IsRegular() || stem == "" {
			continue
		}
		matchesCode := unitCode != "" && (stem == unitCode || strings.HasPrefix(stem, unitCode+"-"))
		if stem != unitName && stem != shortName && !matchesCode {
			continue
		}
		if selected != "" {
			return "", errors.New("Há mais de um documento de perguntas possível. Confira a unidade atual no estado do AI-DLC.")
		}
		selected = path.Join(constructionPlans, entry.Name())
	}
	if selected == "" {
		return "", errors.New("O agente precisa preparar um documento válido para exibir as perguntas desta etapa.")
	}
	return selected, nil
}

// expectedConstructionQuestions names the batch the agent should prepare when none exists yet.
func expectedConstructionQuestions(markdown, stage string) string {
	name, _, _ := unitPlanNames(currentUnit(markdown))
	if name == "" {
		return ""
	}
	return path.Join(constructionPlans, name+"-"+stage+"-plan.md")
}

func waitingForAnswers(situation string) bool {
	for _, match := range answerWait.FindAllStringIndex(situation, -1) {
		if !answerWaitNegation.MatchString(situation[:match[0]]) && !answerWaitCompleted.MatchString(situation[match[1]:]) {
			return true
		}
	}
	return false
}

func activeQuestionDocument(root *os.Root) (document string, hasState bool, err error) {
	data, _, err := readProjectRegular(root, stateSource, 256*1024)
	if errors.Is(err, fs.ErrNotExist) {
		return "", false, nil
	}
	if err != nil {
		return "", false, err
	}
	phase, stage, status := readProgress(string(data))
	if unitStage := constructionQuestionStage(State{Phase: phase, Stage: stage, Status: status}); unitStage != "" {
		document, err := constructionQuestionDocument(root, string(data), unitStage)
		return document, true, err
	}
	document, waiting := questionDocument(State{Phase: phase, Stage: stage, Status: status})
	if document == "" && waiting {
		return "", true, errors.New("o estado não identifica um único documento de perguntas")
	}
	return document, true, nil
}

func readQuestions(root *os.Root, document string) ([]byte, os.FileMode, error) {
	name := filepath.FromSlash(document)
	if err := checkProjectParents(root, name); err != nil {
		return nil, 0, err
	}
	return readProjectRegular(root, name, maxQuestionDocument)
}

func ReadQuestionBatch(workspace, document string) (QuestionBatch, error) {
	root, err := os.OpenRoot(workspace)
	if err != nil {
		return QuestionBatch{}, err
	}
	defer root.Close()
	data, _, err := readQuestions(root, document)
	if err != nil {
		return QuestionBatch{}, err
	}
	return parseQuestions(document, data)
}

func ProjectQuestions(workspace string) (QuestionBatch, error) {
	root, err := os.OpenRoot(workspace)
	if err != nil {
		return QuestionBatch{}, err
	}
	defer root.Close()
	document, _, err := activeQuestionDocument(root)
	if err != nil {
		return QuestionBatch{}, err
	}
	if document == "" {
		document = QuestionsPath
	}
	data, _, err := readQuestions(root, document)
	if err != nil {
		return QuestionBatch{}, err
	}
	return parseQuestions(document, data)
}

// PublishQuestionDocument copies only the unanswered form from a recovery turn.
func PublishQuestionDocument(workspace, planningPath, revision string) error {
	state, err := ProjectState(workspace)
	if err != nil {
		return err
	}
	if state.QuestionRecoveryRevision == "" || state.QuestionRecoveryRevision != revision {
		return errors.New("a etapa de perguntas mudou. Atualize o andamento para conferir o documento atual")
	}
	draft, err := os.OpenRoot(planningPath)
	if err != nil {
		return err
	}
	defer draft.Close()
	name := state.GateDocument
	data, _, err := readQuestions(draft, name)
	if err != nil {
		return fmt.Errorf("o agente ainda não disponibilizou o documento de perguntas em %s. Peça novamente na etapa atual: %w", name, err)
	}
	batch, err := parseQuestions(name, data)
	if err != nil {
		return fmt.Errorf("o agente precisa preparar perguntas com alternativas e campos [Answer] em %s: %w", name, err)
	}
	for _, question := range batch.Questions {
		if question.Answer != "" {
			return errors.New("o documento precisa manter os campos [Answer] em branco para receber suas escolhas")
		}
	}
	root, err := os.OpenRoot(workspace)
	if err != nil {
		return err
	}
	defer root.Close()
	if err := checkProjectParents(root, name); err != nil {
		return err
	}
	if err := root.MkdirAll(filepath.Dir(name), 0o755); err != nil {
		return err
	}
	return publish(root, name, data, false)
}

func SaveProjectAnswers(workspace string, submission QuestionSubmission) (QuestionBatch, error) {
	return SaveProjectAnswersWithReceipt(workspace, submission, nil)
}

func SaveProjectAnswersWithReceipt(workspace string, submission QuestionSubmission, reserve func(QuestionBatch) error) (QuestionBatch, error) {
	questionWrites.Lock()
	defer questionWrites.Unlock()
	root, err := os.OpenRoot(workspace)
	if err != nil {
		return QuestionBatch{}, err
	}
	defer root.Close()
	document, hasState, err := activeQuestionDocument(root)
	if err != nil {
		return QuestionBatch{}, err
	}
	if submission.Document != "" && submission.Document != document {
		return QuestionBatch{}, errors.New("a etapa de perguntas mudou. Confira o documento atual antes de enviar")
	}
	if document == "" {
		if hasState {
			return QuestionBatch{}, errors.New("o estado atual não aguarda respostas")
		}
		document = QuestionsPath
	}
	name := filepath.FromSlash(document)
	data, mode, err := readQuestions(root, document)
	if err != nil {
		return QuestionBatch{}, err
	}
	batch, err := parseQuestions(document, data)
	if err != nil {
		return QuestionBatch{}, err
	}
	if batch.Revision != submission.Revision {
		return QuestionBatch{}, errors.New("as perguntas mudaram. Reabra o documento antes de enviar")
	}
	values := map[string]string{}
	for _, answer := range submission.Answers {
		var question *Question
		for i := range batch.Questions {
			if batch.Questions[i].ID == answer.ID {
				question = &batch.Questions[i]
				break
			}
		}
		if question == nil || question.Answer != "" || values[answer.ID] != "" {
			return QuestionBatch{}, errors.New("a resposta não corresponde a uma pergunta pendente")
		}
		for _, option := range question.Options {
			if option.ID != answer.Option {
				continue
			}
			detail := strings.TrimSpace(answer.Detail)
			if len(detail) > 2000 || strings.ContainsAny(detail, "\r\n\x00") || (option.Other != (detail != "")) {
				return QuestionBatch{}, errors.New("preencha a descrição de Outro em uma linha")
			}
			values[answer.ID] = option.ID
			if option.Other {
				values[answer.ID] += " - " + detail
			}
			break
		}
		if values[answer.ID] == "" {
			return QuestionBatch{}, errors.New("opção inválida")
		}
	}
	if len(values) == 0 {
		return QuestionBatch{}, errors.New("a rodada não tem respostas pendentes")
	}
	var changed []byte
	from := 0
	for _, question := range batch.Questions {
		if question.Answer != "" {
			continue
		}
		response := values[question.ID]
		if response == "" {
			return QuestionBatch{}, errors.New("responda todas as perguntas pendentes")
		}
		changed = append(changed, data[from:question.start]...)
		if question.start > 0 && data[question.start-1] == ':' {
			changed = append(changed, ' ')
		}
		changed = append(changed, response...)
		from = question.end
	}
	changed = append(changed, data[from:]...)
	if len(changed) > maxQuestionDocument {
		return QuestionBatch{}, errors.New("o documento de perguntas ficou grande demais")
	}
	folder, err := root.OpenRoot(filepath.Dir(name))
	if err != nil {
		return QuestionBatch{}, err
	}
	defer folder.Close()
	base := filepath.Base(name)
	if hasState {
		current, _, err := activeQuestionDocument(root)
		if err != nil {
			return QuestionBatch{}, err
		}
		if current != document {
			return QuestionBatch{}, errors.New("a etapa de perguntas mudou durante o envio")
		}
	}
	saved, err := parseQuestions(document, changed)
	if err != nil {
		return QuestionBatch{}, err
	}
	if reserve != nil {
		if err := reserve(saved); err != nil {
			return QuestionBatch{}, err
		}
	}
	if err := saveAnswers(folder, base, changed, mode, digest(data)); err != nil {
		return QuestionBatch{}, err
	}
	return saved, nil
}

func saveAnswers(root *os.Root, name string, data []byte, mode os.FileMode, revision string) error {
	temp := ".aidlc-answers-" + rand.Text()
	file, err := root.OpenFile(temp, os.O_WRONLY|os.O_CREATE|os.O_EXCL, mode)
	if err != nil {
		return err
	}
	defer root.Remove(temp)
	_, writeErr := file.Write(data)
	closeErr := file.Close()
	if writeErr != nil {
		return writeErr
	}
	if closeErr != nil {
		return closeErr
	}
	current, _, err := readProjectRegular(root, name, maxQuestionDocument)
	if err != nil {
		return err
	}
	if digest(current) != revision {
		return errors.New("o documento foi alterado durante o envio")
	}
	if err := root.Rename(temp, name); err != nil {
		return fmt.Errorf("gravar respostas: %w", err)
	}
	return nil
}

// StageFirstQuestions projects a validated, unanswered requirements batch into
// the managed staging area. Only the Harness decides when to open the gate.
func StageFirstQuestions(workspace string) error {
	root, err := os.OpenRoot(workspace)
	if err != nil {
		return err
	}
	defer root.Close()
	data, _, err := readQuestions(root, QuestionsPath)
	if err != nil {
		return fmt.Errorf("o agente ainda precisa preparar as perguntas de requisitos: %w", err)
	}
	batch, err := parseQuestions(QuestionsPath, data)
	if err != nil {
		return err
	}
	for _, question := range batch.Questions {
		if question.Answer != "" {
			return errors.New("as perguntas iniciais precisam manter os campos [Answer] em branco")
		}
	}
	data, _, err = readProjectRegular(root, stateSource, 256*1024)
	if err != nil && !errors.Is(err, fs.ErrNotExist) {
		return err
	}
	const status = "## Current Status\n- **Lifecycle Phase**: INCEPTION\n- **Current Stage**: Requirements Analysis\n- **Status**: Waiting for user answers"
	var lines []string
	if err == nil {
		lines = strings.Split(strings.TrimRight(string(data), "\r\n"), "\n")
	}
	if len(lines) == 0 || strings.TrimSpace(lines[0]) != "# AI-DLC State Tracking" {
		lines = []string{"# AI-DLC State Tracking"}
	}
	result := make([]string, 0, len(lines)+2)
	inStatus, found := false, false
	for _, line := range lines {
		switch title := strings.TrimSpace(line); {
		case title == "## Current Status":
			inStatus, found = true, true
			result = append(result, status)
		case strings.HasPrefix(title, "## "):
			inStatus = false
			result = append(result, line)
		case !inStatus || !workflowField.MatchString(title):
			result = append(result, line)
		}
	}
	if !found {
		result = append(result, "", status)
	}
	if err := root.MkdirAll(filepath.Dir(stateSource), 0o755); err != nil {
		return err
	}
	return publish(root, stateSource, []byte(strings.Join(result, "\n")+"\n"), true)
}
