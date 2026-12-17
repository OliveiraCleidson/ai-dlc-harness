package harness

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
	"slices"
	"strings"

	"aidlc/internal/workflow"
)

const artifactLimit = 8 << 20

func readRegular(root *os.Root, name string, limit int64) ([]byte, error) {
	if err := checkDirectories(root, path.Dir(name)); err != nil {
		return nil, err
	}
	info, err := root.Lstat(name)
	if err != nil {
		return nil, err
	}
	if !info.Mode().IsRegular() || info.Size() > limit {
		return nil, fmt.Errorf("arquivo fora do limite ou do formato: %s", name)
	}
	file, err := root.Open(name)
	if err != nil {
		return nil, err
	}
	defer file.Close()
	current, err := file.Stat()
	if err != nil || !os.SameFile(info, current) {
		return nil, fmt.Errorf("arquivo mudou durante a leitura: %s", name)
	}
	data, err := io.ReadAll(io.LimitReader(file, limit+1))
	if int64(len(data)) > limit {
		return nil, fmt.Errorf("arquivo excede o limite: %s", name)
	}
	return data, err
}

func writeFile(root *os.Root, name string, data []byte) error {
	return writeFileMode(root, name, data, 0o600)
}

func writeFileMode(root *os.Root, name string, data []byte, mode fs.FileMode) error {
	if err := checkDirectories(root, path.Dir(name)); err != nil && !errors.Is(err, fs.ErrNotExist) {
		return err
	}
	if err := root.MkdirAll(path.Dir(name), 0o755); err != nil {
		return err
	}
	temporary := path.Join(path.Dir(name), ".aidlc-"+rand.Text())
	if err := root.WriteFile(temporary, data, mode); err != nil {
		return err
	}
	defer root.Remove(temporary)
	return root.Rename(temporary, name)
}

func checkDirectories(root *os.Root, directory string) error {
	if directory == "." {
		return nil
	}
	prefix := ""
	for component := range strings.SplitSeq(directory, "/") {
		prefix = path.Join(prefix, component)
		info, err := root.Lstat(prefix)
		if err != nil {
			return err
		}
		if !info.IsDir() {
			return fmt.Errorf("o caminho de artefatos contém uma pasta indireta: %s", prefix)
		}
	}
	return nil
}

func collectArtifacts(workspace string) (map[string][]byte, error) {
	files := make(map[string][]byte)
	root, err := os.OpenRoot(workspace)
	if err != nil {
		return nil, err
	}
	defer root.Close()
	for _, name := range []string{workflow.VisionPath, workflow.EnvironmentPath} {
		data, err := readRegular(root, name, artifactLimit)
		if errors.Is(err, fs.ErrNotExist) {
			continue
		}
		if err != nil {
			return nil, err
		}
		files[name] = data
	}
	total := 0
	err = fs.WalkDir(root.FS(), "aidlc-docs/inception", func(name string, entry fs.DirEntry, err error) error {
		if errors.Is(err, fs.ErrNotExist) && name == "aidlc-docs/inception" {
			return nil
		}
		if err != nil {
			return err
		}
		if strings.HasPrefix(entry.Name(), ".") {
			if entry.IsDir() {
				return fs.SkipDir
			}
			return nil
		}
		if entry.IsDir() {
			return nil
		}
		data, err := readRegular(root, name, artifactLimit)
		if err != nil {
			return err
		}
		total += len(data)
		if len(files) >= 300 || total > 32<<20 {
			return errors.New("o pacote de Inception excede o limite de 300 arquivos ou 32 MiB")
		}
		files[name] = data
		return nil
	})
	return files, err
}

func artifactList(files map[string][]byte) []workflow.Artifact {
	names := make([]string, 0, len(files))
	for name := range files {
		names = append(names, name)
	}
	slices.Sort(names)
	items := make([]workflow.Artifact, 0, len(names))
	for _, name := range names {
		items = append(items, workflow.Artifact{Path: name, Title: path.Base(name), Group: "Inception"})
	}
	return items
}

func collectPlanning(workspace string) (map[string][]byte, error) {
	files, err := collectArtifacts(workspace)
	if err != nil {
		return nil, err
	}
	root, err := os.OpenRoot(workspace)
	if err != nil {
		return nil, err
	}
	defer root.Close()
	for _, name := range []string{workflow.AuditPath, statePath} {
		data, err := readRegular(root, name, artifactLimit)
		if errors.Is(err, fs.ErrNotExist) {
			continue
		}
		if err != nil {
			return nil, err
		}
		files[name] = data
	}
	return files, nil
}

type PlanningWorkspace struct {
	store  *Store
	Path   string
	source string
	base   map[string][]byte
}

// OpenPlanningArtifacts stages only AI-DLC output. The provider runs from the
// real project and publishes these documents through the existing lease.
func (store *Store) OpenPlanningArtifacts() (*PlanningWorkspace, error) {
	stage, err := os.MkdirTemp("", "aidlc-planning-artifacts-")
	if err != nil {
		return nil, err
	}
	canonical, err := filepath.EvalSymlinks(stage)
	if err != nil {
		_ = os.RemoveAll(stage)
		return nil, err
	}
	working := &PlanningWorkspace{Path: canonical, source: store.root, store: store}
	if err := workflow.Prepare(canonical); err != nil {
		working.Close()
		return nil, err
	}
	return working, nil
}

func (working *PlanningWorkspace) Close() { _ = os.RemoveAll(working.Path) }

// Refresh makes answers or external edits visible to an existing provider
// session. Only this scoped set ever flows back to the canonical project.
func (working *PlanningWorkspace) Refresh() error {
	base, err := collectPlanning(working.source)
	if err != nil {
		return err
	}
	previous, err := collectPlanning(working.Path)
	if err != nil {
		return err
	}
	root, err := os.OpenRoot(working.Path)
	if err != nil {
		return err
	}
	defer root.Close()
	for name := range previous {
		if _, exists := base[name]; !exists {
			if err := root.Remove(name); err != nil {
				return err
			}
		}
	}
	for name, data := range base {
		if old, exists := previous[name]; exists && bytes.Equal(old, data) {
			continue
		}
		if err := writeFile(root, name, data); err != nil {
			return err
		}
	}
	working.base = base
	return nil
}

func (working *PlanningWorkspace) Publish() error {
	return working.publish(false, nil)
}

func (working *PlanningWorkspace) PublishPreparation() error {
	return working.publish(true, nil)
}

func (working *PlanningWorkspace) PublishTurn(preparation bool, intent *Intent) error {
	return working.publish(preparation, intent)
}

func (working *PlanningWorkspace) publish(preparation bool, intent *Intent) error {
	step, checkpoint, _, err := working.store.journey()
	if err != nil {
		return err
	}
	var before workflow.State
	if step != "" {
		before, err = workflow.InspectState(working.source)
		if err != nil {
			return err
		}
		if before.SourceRevision != checkpoint.StateDigest {
			return errors.New("o andamento do projeto mudou durante o turno. Confira a revisão atual")
		}
		if intent != nil {
			_, projected, err := working.store.projectJourney(before)
			if err != nil {
				return err
			}
			revision := projected.GateRevision
			switch intent.Operation {
			case PrepareQuestionsOperation:
				revision = projected.QuestionRecoveryRevision
			case PrepareReviewOperation:
				revision = projected.GateRecoveryRevision
			}
			if intent.Gate != projected.Gate || intent.Revision == "" || intent.Revision != revision {
				return errors.New("a revisão mudou durante o turno. Confira a decisão atual antes de publicar")
			}
		}
		if step == journeyFirstQuestions && before.Phase == "preparation" {
			revision, err := preparationRevision(working.source)
			if err != nil {
				return err
			}
			if revision != checkpoint.ConfirmedPreparation {
				if !preparation {
					return errors.New("as entradas da Preparação mudaram durante o turno. Confirme a revisão atual")
				}
				step = journeyPreparation
			}
		}
		if step == journeyFirstQuestions && (before.Phase == "preparation" || before.QuestionRecoveryRevision != "") {
			proposal, err := workflow.InspectState(working.Path)
			if err != nil {
				return err
			}
			if proposal.Phase == "construction" || proposal.Phase == "operations" {
				return errors.New("a preparação das perguntas não autoriza Construction")
			}
			if err := workflow.StageFirstQuestions(working.Path); err != nil {
				return err
			}
		}
		if step == journeyPreparation {
			preparation = true
		}
	}

	updated, err := collectPlanning(working.Path)
	if err != nil {
		return err
	}
	status, err := workflow.ProjectState(working.Path)
	if err != nil {
		return err
	}
	if status.Phase == "construction" || status.Phase == "operations" {
		return errors.New("o agente tentou avançar para Construction sem autorização. O projeto mantém a etapa anterior")
	}
	if status.Stale {
		return errors.New("o agente registrou um andamento inválido. O projeto mantém a etapa anterior")
	}
	current, err := collectPlanning(working.source)
	if err != nil {
		return err
	}
	changes := make(map[string]journeyFile)
	for name, data := range updated {
		baseline, hadBefore := working.base[name]
		if hadBefore && bytes.Equal(baseline, data) {
			continue
		}
		if preparation && name != workflow.VisionPath && name != workflow.EnvironmentPath {
			return fmt.Errorf("a Preparação só pode publicar vision.md e tech-env.md: %s", name)
		}
		if step == journeyInception && intent != nil && intent.Operation == PrepareQuestionsOperation && name != before.GateDocument {
			return fmt.Errorf("a recuperação só pode publicar o documento atual de perguntas: %s", before.GateDocument)
		}
		now, exists := current[name]
		if exists && bytes.Equal(data, now) {
			continue
		}
		if hadBefore != exists || exists && !bytes.Equal(baseline, now) {
			return fmt.Errorf("o artefato %s foi alterado durante o turno. Atualize o andamento para evitar sobrescrita", name)
		}
		changes[name] = journeyFile{Before: fileDigest(now), After: data}
	}
	if step != "" {
		if status.Gate == "questions" && status.GateRevision != "" && status.GateDocument != before.GateDocument &&
			before.Gate != "questions" {
			batch, err := workflow.ProjectQuestions(working.Path)
			if err != nil {
				return err
			}
			for _, question := range batch.Questions {
				if question.Answer != "" {
					return errors.New("um novo lote precisa manter os campos [Answer] em branco")
				}
			}
		}
		next, err := planJourneyPublication(step, before, status, intent)
		if err != nil {
			return err
		}
		// Confirm only effects that actually satisfy the decision. A failed
		// review stays pending and is visible through the existing receipt.
		var confirmed *Intent
		if intent != nil && !preparing(intent) && confirmTurnReceipt(status, *intent) == nil {
			confirmed = intent
		}
		checkpoint = checkpoint.withState(status)
		return working.store.recordPublication(journeyPublication{
			Step: next, Checkpoint: checkpoint, Files: changes, Intent: confirmed,
		})
	}
	root, err := os.OpenRoot(working.source)
	if err != nil {
		return err
	}
	defer root.Close()
	names := make([]string, 0, len(changes))
	for name := range changes {
		if name != statePath {
			names = append(names, name)
		}
	}
	slices.Sort(names)
	if _, exists := changes[statePath]; exists {
		names = append(names, statePath)
	}
	for _, name := range names {
		if err := writeFile(root, name, changes[name].After); err != nil {
			return err
		}
	}
	return nil
}
