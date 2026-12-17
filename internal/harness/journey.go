package harness

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path"
	"slices"
	"strings"
	"time"

	"aidlc/internal/workflow"
)

const journeySchema = `
CREATE TABLE IF NOT EXISTS journey (
  singleton INTEGER PRIMARY KEY CHECK(singleton=1),
  step TEXT NOT NULL, checkpoint TEXT NOT NULL, pending BLOB
);
CREATE TABLE IF NOT EXISTS journey_decision_audit (
  decision_id TEXT PRIMARY KEY REFERENCES decisions(id), requested_by TEXT NOT NULL,
  requested_at TEXT NOT NULL, confirmed_at TEXT
);
CREATE TRIGGER IF NOT EXISTS journey_track_decision AFTER INSERT ON decisions
WHEN EXISTS (SELECT 1 FROM journey WHERE singleton=1)
BEGIN
  INSERT INTO journey_decision_audit VALUES (
    NEW.id, CASE WHEN NEW.kind='start-preparation' THEN 'harness' ELSE 'person' END,
    strftime('%Y-%m-%dT%H:%M:%fZ','now'),
    CASE WHEN NEW.state='accepted' THEN strftime('%Y-%m-%dT%H:%M:%fZ','now') END
  );
END;
CREATE TRIGGER IF NOT EXISTS journey_confirm_decision AFTER UPDATE OF state ON decisions
WHEN OLD.state!='accepted' AND NEW.state='accepted'
BEGIN
  UPDATE journey_decision_audit SET confirmed_at=strftime('%Y-%m-%dT%H:%M:%fZ','now')
  WHERE decision_id=NEW.id;
END;`

const (
	journeyPreparation    = "preparation"
	journeyFirstQuestions = "first-questions"
	journeyInception      = "inception"
)

type Journey struct {
	Step                 string `json:"step"`
	Action               string `json:"action"`
	PreparationRevision  string `json:"preparationRevision,omitempty"`
	PreparationConfirmed string `json:"preparationConfirmed,omitempty"`
	AnswerDelivery       string `json:"answerDelivery,omitempty"`
	Issue                string `json:"issue,omitempty"`
	// ReconcileRevision is set when the state file diverges from the checkpoint
	// and the person may review and accept it.
	ReconcileRevision string `json:"reconcileRevision,omitempty"`
	ObservedPhase     string `json:"observedPhase,omitempty"`
	ObservedStage     string `json:"observedStage,omitempty"`
	ObservedStatus    string `json:"observedStatus,omitempty"`
}

type journeyCheckpoint struct {
	StateDigest          string
	Phase                string
	Stage                string
	Status               string
	ConfirmedPreparation string
}

type journeyPublication struct {
	Step       string
	Checkpoint journeyCheckpoint
	Files      map[string]journeyFile
	Intent     *Intent
	Exit       *journeyExit
}

type journeyExit struct {
	ID       string
	Boundary Boundary
}

type journeyFile struct {
	Before string
	After  []byte
}

func (store *Store) journey() (string, journeyCheckpoint, []byte, error) {
	var step, snapshot string
	var pending []byte
	var checkpoint journeyCheckpoint
	err := store.db.QueryRow("SELECT step,checkpoint,pending FROM journey WHERE singleton=1").Scan(&step, &snapshot, &pending)
	if errors.Is(err, sql.ErrNoRows) {
		return "", checkpoint, nil, nil
	}
	if err == nil {
		err = json.Unmarshal([]byte(snapshot), &checkpoint)
	}
	return step, checkpoint, pending, err
}

func preparationRevision(root string) (string, error) {
	folder, err := os.OpenRoot(root)
	if err != nil {
		return "", err
	}
	defer folder.Close()
	files := map[string][]byte{}
	for _, name := range []string{workflow.VisionPath, workflow.EnvironmentPath} {
		data, err := readRegular(folder, name, artifactLimit)
		if errors.Is(err, fs.ErrNotExist) || err == nil && len(bytes.TrimSpace(data)) == 0 {
			return "", nil
		}
		if err != nil {
			return "", err
		}
		files[name] = data
	}
	return fileRevision(files)
}

func (store *Store) ManagedJourney() (bool, error) {
	step, _, _, err := store.journey()
	return step != "", err
}

// Recover if idle. Reads during an active turn keep the published checkpoint.
func (store *Store) recoverIdlePublication() error {
	_, _, pending, err := store.journey()
	if err != nil || len(pending) == 0 {
		return err
	}
	ctx, cancel := context.WithTimeout(context.Background(), 100*time.Millisecond)
	defer cancel()
	release, err := store.Lease(ctx)
	if err != nil {
		return nil
	}
	defer release()
	return store.recoverPublication()
}

func (store *Store) projectJourney(state workflow.State) (*Journey, workflow.State, error) {
	step, checkpoint, pending, err := store.journey()
	if err != nil || step == "" {
		return nil, state, err
	}
	journey := &Journey{Step: step, PreparationConfirmed: checkpoint.ConfirmedPreparation}
	if step == journeyPreparation || (step == journeyFirstQuestions && state.Phase == "preparation") {
		revision, readErr := preparationRevision(store.root)
		if readErr != nil {
			return journey, state, readErr
		}
		if step == journeyPreparation || revision != checkpoint.ConfirmedPreparation {
			journey.Step, journey.PreparationRevision = journeyPreparation, revision
		}
	}
	if state.SourceRevision != checkpoint.StateDigest {
		journey.Issue = "O arquivo de andamento diverge do ponto confirmado pelo Harness. Confira as alterações antes de continuar."
		journey.ReconcileRevision = reconcileRevision(checkpoint, state)
		journey.ObservedPhase, journey.ObservedStage, journey.ObservedStatus = state.Phase, state.Stage, state.Status
	}
	if len(pending) > 0 {
		journey.Issue = "Uma publicação do AI-DLC ainda aguarda recuperação. Atualize o andamento para continuar."
		journey.ReconcileRevision, journey.ObservedPhase, journey.ObservedStage, journey.ObservedStatus = "", "", "", ""
	}
	if journey.Issue != "" {
		if checkpoint.Phase != "" {
			state.Phase, state.Stage, state.Status = checkpoint.Phase, checkpoint.Stage, checkpoint.Status
			state.PhaseOutcomes = nil
		}
		state.Gate, state.GateRevision, state.QuestionRecoveryRevision, state.GateRecoveryRevision = "", "", "", ""
		return journey, state, err
	}
	if journey.Step == journeyFirstQuestions && state.Phase == "preparation" {
		state.Phase, state.Stage = "inception", "Requirements Analysis"
		state.Status, state.Gate = "Preparing questions", "questions"
		state.GateDocument = workflow.QuestionsPath
		state.QuestionRecoveryRevision = fileDigest([]byte("first-questions\x00" + checkpoint.ConfirmedPreparation))
		state.GateIssue = "As perguntas de requisitos ainda precisam ser preparadas."
	}
	if state.Gate == "questions" && state.GateRevision != "" {
		err = store.db.QueryRow(`SELECT CASE
  WHEN EXISTS (SELECT 1 FROM decisions WHERE revision=?1 AND kind='adopt-answers') THEN 'uncertain'
  WHEN NOT EXISTS (SELECT 1 FROM decisions WHERE revision=?1 AND kind='write-answers') THEN ''
  WHEN EXISTS (SELECT 1 FROM decisions WHERE revision=?1 AND kind IN ('answer-questions','resume-answers-questions')) THEN 'uncertain'
  ELSE 'written' END`, state.GateRevision).Scan(&journey.AnswerDelivery)
	}
	return journey, state, err
}

func (store *Store) decidePreparation(ctx context.Context, decision Decision) error {
	state, err := workflow.InspectState(store.root)
	if err != nil {
		return err
	}
	step, checkpoint, _, err := store.journey()
	if err != nil {
		return err
	}
	payload, err := json.Marshal(decision)
	if err != nil {
		return err
	}
	tx, err := store.db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	var previous string
	err = tx.QueryRowContext(ctx, "SELECT payload FROM decisions WHERE id=?", decision.ID).Scan(&previous)
	if err == nil {
		if previous != string(payload) {
			return errors.New("o pedido já foi utilizado para outra decisão")
		}
		return nil
	}
	if !errors.Is(err, sql.ErrNoRows) {
		return err
	}
	revision, err := preparationRevision(store.root)
	if err != nil {
		return err
	}
	step, err = planPreparation(step, state, checkpoint, revision, decision)
	if err != nil {
		return err
	}
	if step == journeyFirstQuestions {
		checkpoint.ConfirmedPreparation = revision
	}
	checkpoint = checkpoint.withState(state)
	snapshot, err := json.Marshal(checkpoint)
	if err != nil {
		return err
	}
	if _, err := tx.ExecContext(ctx, `INSERT INTO journey VALUES (1,?,?,NULL)
ON CONFLICT(singleton) DO UPDATE SET step=excluded.step,checkpoint=excluded.checkpoint`, step, string(snapshot)); err != nil {
		return err
	}
	if _, err := tx.ExecContext(ctx, "INSERT INTO decisions VALUES(?,?,?,?,?)", decision.ID, decision.Action, decision.Revision, string(payload), "accepted"); err != nil {
		return err
	}
	return tx.Commit()
}

// The journal is written before any file. Recovery accepts exactly the previous
// or expected bytes for every path, and only then rolls the publication forward.
func (store *Store) recordPublication(publication journeyPublication) error {
	data, err := json.Marshal(publication)
	if err != nil {
		return err
	}
	result, err := store.db.Exec("UPDATE journey SET pending=? WHERE singleton=1 AND pending IS NULL", data)
	if err != nil {
		return err
	}
	if count, err := result.RowsAffected(); err != nil || count != 1 {
		return errors.New("há uma publicação do AI-DLC pendente")
	}
	return store.recoverPublication()
}

func (store *Store) recoverPublication() error {
	_, _, pending, err := store.journey()
	if err != nil || len(pending) == 0 {
		return err
	}
	var publication journeyPublication
	if err := json.Unmarshal(pending, &publication); err != nil {
		return err
	}
	folder, err := os.OpenRoot(store.root)
	if err != nil {
		return err
	}
	defer folder.Close()
	names := make([]string, 0, len(publication.Files))
	for name, file := range publication.Files {
		isHandoff := name == HandoffPath && publication.Exit != nil
		if path.Clean(name) != name || (!isHandoff && name != statePath && name != workflow.AuditPath &&
			name != workflow.VisionPath && name != workflow.EnvironmentPath && !strings.HasPrefix(name, "aidlc-docs/inception/")) {
			return errors.New("a publicação pendente contém um arquivo fora do escopo do AI-DLC")
		}
		current, err := readRegular(folder, name, artifactLimit)
		if err != nil && !errors.Is(err, fs.ErrNotExist) {
			return err
		}
		if fileDigest(current) == fileDigest(file.After) {
			continue
		}
		if fileDigest(current) != file.Before {
			return fmt.Errorf("o artefato %s foi alterado após o início da publicação. Preserve a edição e confira o projeto", name)
		}
		if name != statePath {
			names = append(names, name)
		}
	}
	slices.Sort(names)
	if _, exists := publication.Files[statePath]; exists {
		names = append(names, statePath)
	}
	for _, name := range names {
		file := publication.Files[name]
		current, err := readRegular(folder, name, artifactLimit)
		if err != nil && !errors.Is(err, fs.ErrNotExist) {
			return err
		}
		if fileDigest(current) == fileDigest(file.After) {
			continue
		}
		if fileDigest(current) != file.Before {
			return fmt.Errorf("o artefato %s mudou durante a recuperação", name)
		}
		if err := writeFile(folder, name, file.After); err != nil {
			return err
		}
	}
	snapshot, err := json.Marshal(publication.Checkpoint)
	if err != nil {
		return err
	}
	tx, err := store.db.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()
	if publication.Exit != nil {
		exit := publication.Exit
		if err := commitExit(tx, exit.Boundary, exit.ID); err != nil {
			return err
		}
	}
	if publication.Intent != nil {
		if _, err := tx.Exec("UPDATE decisions SET state='accepted' WHERE id=? AND state='pending'", publication.Intent.ID); err != nil {
			return err
		}
	}
	if _, err := tx.Exec("UPDATE journey SET step=?,checkpoint=?,pending=NULL WHERE singleton=1", publication.Step, string(snapshot)); err != nil {
		return err
	}
	return tx.Commit()
}

func (store *Store) stageExit(ctx context.Context, tx *sql.Tx, decision Decision, payload string,
	progress Progress, state workflow.State, step string, checkpoint journeyCheckpoint) error {
	folder, err := os.OpenRoot(store.root)
	if err != nil {
		return err
	}
	defer folder.Close()
	before, err := readRegular(folder, HandoffPath, artifactLimit)
	if err != nil && !errors.Is(err, fs.ErrNotExist) {
		return err
	}
	boundary := *progress.Boundary
	publication, err := json.Marshal(journeyPublication{
		Step: step, Checkpoint: checkpoint.withState(state), Exit: &journeyExit{ID: decision.ID, Boundary: boundary},
		Files: map[string]journeyFile{HandoffPath: {Before: fileDigest(before), After: renderHandoff(boundary, state, time.Now())}},
	})
	if err != nil {
		return err
	}
	if _, err := tx.ExecContext(ctx, "INSERT INTO decisions VALUES(?,?,?,?,?)",
		decision.ID, decision.Action, decision.Revision, payload, "pending"); err != nil {
		return err
	}
	if _, err := tx.ExecContext(ctx, "UPDATE journey SET pending=? WHERE singleton=1", publication); err != nil {
		return err
	}
	if err := tx.Commit(); err != nil {
		return err
	}
	return store.recoverPublication()
}

func commitExit(tx *sql.Tx, boundary Boundary, id string) error {
	snapshot, err := json.Marshal(boundary)
	if err != nil {
		return err
	}
	if err := persistLifecycle(tx, "closed", boundary.Revision, string(snapshot)); err != nil {
		return err
	}
	if err := cancelLifecycleReviews(tx); err != nil {
		return err
	}
	_, err = tx.Exec("UPDATE decisions SET state='accepted' WHERE id=? AND state='pending'", id)
	return err
}

func (checkpoint journeyCheckpoint) withState(state workflow.State) journeyCheckpoint {
	checkpoint.StateDigest = state.SourceRevision
	checkpoint.Phase, checkpoint.Stage, checkpoint.Status = state.Phase, state.Stage, state.Status
	return checkpoint
}

func (store *Store) ConfirmConstructionProgress(intent *Intent) error {
	step, checkpoint, _, err := store.journey()
	if err != nil || step == "" {
		return err
	}
	state, err := workflow.InspectState(store.root)
	if err != nil {
		return err
	}
	if state.Stale || state.Phase == "preparation" ||
		(state.Phase == "operations" && checkpoint.Phase != "operations" &&
			(checkpoint.Phase != "construction" || state.PhaseOutcomes["construction"] != "complete")) ||
		(checkpoint.Phase == "operations" && state.Phase != "operations") ||
		(checkpoint.Phase == "construction" && state.Phase == "inception") {
		return errors.New("Construction retornou um andamento incompatível com a etapa confirmada")
	}
	// Compatible progress is confirmed even when the decision is not yet
	// satisfied. The receipt then stays pending and visible to the person.
	var confirmed *Intent
	var pending error
	if intent != nil && !preparing(intent) {
		if pending = confirmTurnReceipt(state, *intent); pending == nil {
			confirmed = intent
		}
	}
	if err := store.recordPublication(journeyPublication{Step: step, Checkpoint: checkpoint.withState(state), Intent: confirmed}); err != nil {
		return err
	}
	return pending
}

func fileDigest(data []byte) string {
	if data == nil {
		return ""
	}
	return revisionOf(data)
}

// acceptProgress moves the checkpoint to the current state file after the
// person reviewed the divergence. Files stay as they are.
func (store *Store) acceptProgress(ctx context.Context, decision Decision) error {
	payload, err := json.Marshal(decision)
	if err != nil {
		return err
	}
	var previous string
	err = store.db.QueryRowContext(ctx, "SELECT payload FROM decisions WHERE id=?", decision.ID).Scan(&previous)
	if err == nil {
		if previous != string(payload) {
			return errors.New("o pedido já foi utilizado para outra decisão")
		}
		return nil
	}
	if !errors.Is(err, sql.ErrNoRows) {
		return err
	}
	step, checkpoint, pending, err := store.journey()
	if err != nil {
		return err
	}
	if step == "" {
		return errors.New("o projeto não tem um ponto confirmado pelo Harness")
	}
	if len(pending) > 0 {
		return errors.New("uma publicação do AI-DLC ainda aguarda recuperação. Atualize o andamento antes de aceitar")
	}
	state, err := workflow.InspectState(store.root)
	if err != nil {
		return err
	}
	revision := reconcileRevision(checkpoint, state)
	if revision == "" || decision.Revision != revision {
		return errors.New("o andamento mudou. Confira as alterações atuais antes de aceitar")
	}
	var mode string
	err = store.db.QueryRowContext(ctx, "SELECT mode FROM lifecycle WHERE singleton=1").Scan(&mode)
	if err != nil && !errors.Is(err, sql.ErrNoRows) {
		return err
	}
	if err := planAcceptProgress(step, checkpoint, state, mode == "authorized"); err != nil {
		return err
	}
	snapshot, err := json.Marshal(checkpoint.withState(state))
	if err != nil {
		return err
	}
	tx, err := store.db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	result, err := tx.ExecContext(ctx, "UPDATE journey SET checkpoint=? WHERE singleton=1 AND pending IS NULL", string(snapshot))
	if err != nil {
		return err
	}
	if count, err := result.RowsAffected(); err != nil || count != 1 {
		return errors.New("uma publicação do AI-DLC ainda aguarda recuperação. Atualize o andamento antes de aceitar")
	}
	if _, err := tx.ExecContext(ctx, "INSERT INTO decisions VALUES(?,?,?,?,?)", decision.ID, decision.Action, decision.Revision, string(payload), "accepted"); err != nil {
		return err
	}
	return tx.Commit()
}
