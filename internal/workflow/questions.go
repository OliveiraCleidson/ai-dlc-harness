package workflow

import (
	"bytes"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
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
	Revision  string     `json:"revision"`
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
}

var questionHeading = regexp.MustCompile(`(?i)^#{1,5}\s+(?:Question|Pergunta)\s+([0-9]+)\b[ \t]*(?:[:.)–—-][ \t]*)?(.*)$`)
var questionOption = regexp.MustCompile(`^(?:[-*]\s+)?\**([A-Z])\s*[.)]\**\s+(.+)$`)
var answerLine = regexp.MustCompile(`^\s*(?:\*\*)?\[Answer\]:(?:\*\*)?[ \t]*(.*)$`)
var questionWrites sync.Mutex

func parseQuestions(data []byte) (QuestionBatch, error) {
	batch := QuestionBatch{Revision: digest(data)}
	var current *Question
	var prose []string
	offset := 0
	inFence := false
	for _, line := range bytes.SplitAfter(data, []byte("\n")) {
		position := offset
		offset += len(line)
		content := bytes.TrimRight(line, "\r\n")
		trimmed := strings.TrimSpace(string(content))
		if strings.HasPrefix(trimmed, "```") || strings.HasPrefix(trimmed, "~~~") {
			inFence = !inFence
			continue
		}
		if inFence {
			continue
		}
		if match := questionHeading.FindStringSubmatch(trimmed); match != nil {
			if current != nil {
				return batch, errors.New("pergunta anterior sem campo [Answer]")
			}
			current = &Question{ID: match[1]}
			prose = nil
			if title := strings.TrimSpace(match[2]); title != "" {
				prose = append(prose, title)
			}
			continue
		}
		if current == nil {
			continue
		}
		if match := answerLine.FindSubmatchIndex(content); match != nil {
			current.start, current.end = position+match[2], position+match[3]
			current.Answer = strings.TrimSpace(string(content[match[2]:match[3]]))
			current.Text = strings.Join(prose, "\n")
			if current.Text == "" || len(current.Options) < 2 || len(batch.Questions) >= 50 {
				return batch, errors.New("formato de perguntas não reconhecido")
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
			label := strings.Trim(match[2], "* ")
			lower := strings.ToLower(label)
			for _, previous := range current.Options {
				if previous.ID == match[1] {
					return batch, errors.New("há opções repetidas na mesma pergunta")
				}
			}
			other := match[1] == "X" || strings.HasPrefix(lower, "other") || strings.HasPrefix(lower, "outro") || strings.HasPrefix(lower, "outra")
			if other {
				label = "Outro"
			}
			current.Options = append(current.Options, QuestionOption{match[1], label, other})
		} else if len(current.Options) == 0 && trimmed != "" {
			prose = append(prose, trimmed)
		}
	}
	if inFence || current != nil || len(batch.Questions) == 0 {
		return batch, errors.New("formato de perguntas não reconhecido")
	}
	return batch, nil
}

func ProjectQuestions(workspace string) (QuestionBatch, error) {
	root, err := os.OpenRoot(workspace)
	if err != nil {
		return QuestionBatch{}, err
	}
	defer root.Close()
	data, _, err := readProjectRegular(root, filepath.FromSlash(QuestionsPath), maxQuestionDocument)
	if err != nil {
		return QuestionBatch{}, err
	}
	return parseQuestions(data)
}

func SaveProjectAnswers(workspace string, submission QuestionSubmission) (QuestionBatch, error) {
	questionWrites.Lock()
	defer questionWrites.Unlock()
	root, err := os.OpenRoot(workspace)
	if err != nil {
		return QuestionBatch{}, err
	}
	defer root.Close()
	name := filepath.FromSlash(QuestionsPath)
	data, mode, err := readProjectRegular(root, name, maxQuestionDocument)
	if err != nil {
		return QuestionBatch{}, err
	}
	batch, err := parseQuestions(data)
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
	if err := saveAnswers(folder, base, changed, mode, batch.Revision); err != nil {
		return QuestionBatch{}, err
	}
	return parseQuestions(changed)
}

func saveAnswers(root *os.Root, name string, data []byte, mode os.FileMode, revision string) error {
	// A short, exclusive advisory lock serializes cooperating helper processes.
	lock := ".aidlc-question-write"
	if err := root.Mkdir(lock, 0o700); err != nil {
		return errors.New("as respostas estão bloqueadas por outra gravação. Confira o documento antes de tentar de novo")
	}
	defer root.Remove(lock)
	file, err := root.OpenFile(filepath.Join(lock, "answers"), os.O_WRONLY|os.O_CREATE|os.O_EXCL, mode)
	if err != nil {
		return err
	}
	defer root.Remove(filepath.Join(lock, "answers"))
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
	if err := root.Rename(filepath.Join(lock, "answers"), name); err != nil {
		return fmt.Errorf("gravar respostas: %w", err)
	}
	return nil
}
