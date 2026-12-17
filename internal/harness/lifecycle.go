package harness

import (
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"time"

	"aidlc/internal/projectlock"
	"aidlc/internal/workflow"
)

const (
	planPath    = workflow.ExecutionPlanPath
	HandoffPath = "aidlc-docs/handoff.md"
	statePath   = "aidlc-docs/aidlc-state.md"
)

type Boundary struct {
	Mode     string              `json:"mode"`
	Revision string              `json:"revision,omitempty"`
	Stage    string              `json:"stage,omitempty"`
	Files    []workflow.Artifact `json:"files,omitempty"`
}

type Progress struct {
	workflow.State
	Boundary            *Boundary `json:"boundary,omitempty"`
	Reviews             []Review  `json:"reviews,omitempty"`
	ReviewRevision      string    `json:"reviewRevision,omitempty"`
	Journey             *Journey  `json:"journey,omitempty"`
	GateApprovalStarted bool      `json:"gateApprovalStarted,omitempty"`
}

// AcceptProgressAction accepts a state file that diverges from the checkpoint.
const AcceptProgressAction = "accept-progress"

type Decision struct {
	ID       string `json:"id"`
	Action   string `json:"action"`
	Revision string `json:"revision"`
}

type Store struct {
	root string
	db   *sql.DB
}

func Open(root string) (*Store, error) {
	if err := workflow.CheckProjectWrites(root); err != nil {
		return nil, err
	}
	return openStore(root)
}

func openStore(root string) (*Store, error) {
	absolute, err := filepath.Abs(root)
	if err != nil {
		return nil, err
	}
	root, err = filepath.EvalSymlinks(absolute)
	if err != nil {
		return nil, err
	}
	db, err := projectlock.OpenDatabase(root, "workflow.sqlite3")
	if err != nil {
		return nil, err
	}
	_, err = db.Exec(`
CREATE TABLE IF NOT EXISTS lifecycle (
  singleton INTEGER PRIMARY KEY CHECK(singleton=1),
  mode TEXT NOT NULL, revision TEXT NOT NULL, snapshot TEXT NOT NULL,
  started INTEGER NOT NULL DEFAULT 0
);
CREATE TABLE IF NOT EXISTS decisions (
  id TEXT PRIMARY KEY, kind TEXT NOT NULL, revision TEXT NOT NULL, payload TEXT NOT NULL,
  state TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS reviews (
  id TEXT PRIMARY KEY, revision TEXT NOT NULL, agent TEXT NOT NULL, category TEXT NOT NULL,
  attempt TEXT NOT NULL, status TEXT NOT NULL, report TEXT NOT NULL DEFAULT '',
  message TEXT NOT NULL DEFAULT ''
);
CREATE INDEX IF NOT EXISTS reviews_by_revision ON reviews(revision, category);
CREATE UNIQUE INDEX IF NOT EXISTS review_active ON reviews(revision, category)
  WHERE status IN ('reserved', 'connecting', 'running', 'cancelling');
CREATE TABLE IF NOT EXISTS review_steps (
  attempt TEXT NOT NULL, kind TEXT NOT NULL, dispatch TEXT NOT NULL,
  status TEXT NOT NULL, report TEXT NOT NULL DEFAULT '',
  PRIMARY KEY(attempt, kind)
);
` + journeySchema)
	if err != nil {
		db.Close()
		return nil, err
	}
	return &Store{root: root, db: db}, nil
}

func (store *Store) Close() { _ = store.db.Close() }

func (store *Store) Root() string { return store.root }

// A separate database keeps the turn lease independent of status reads and
// releases the write authority if the coordinator process exits.
func (store *Store) Lease(ctx context.Context) (func(), error) {
	return projectlock.Acquire(ctx, store.root)
}

func Status(root string) (Progress, error) {
	state, err := workflow.ProjectState(root)
	progress := Progress{State: state}
	if err != nil || !state.Installed {
		return progress, err
	}
	store, err := Open(root)
	if err != nil {
		return progress, err
	}
	defer store.Close()
	// The pending journal remains visible when a conflicting edit prevents recovery.
	_, _, pending, err := store.journey()
	if err != nil {
		return progress, err
	}
	if len(pending) != 0 {
		_ = store.recoverIdlePublication()
		state, err = workflow.ProjectState(store.root)
		if err != nil {
			return progress, err
		}
	}
	return store.progress(state)
}

func (store *Store) progress(state workflow.State) (Progress, error) {
	progress := Progress{State: state}
	current, err := candidate(store.root, state)
	if err != nil {
		return progress, err
	}
	var mode, revision, snapshot string
	var started bool
	err = store.db.QueryRow("SELECT mode, revision, snapshot, started FROM lifecycle WHERE singleton=1").Scan(&mode, &revision, &snapshot, &started)
	if err != nil && !errors.Is(err, sql.ErrNoRows) {
		return progress, err
	}
	var closed *Boundary
	if mode == "closed" {
		var record Boundary
		if err := json.Unmarshal([]byte(snapshot), &record); err != nil {
			return progress, err
		}
		closed = &record
	}
	progress.Boundary = projectBoundary(state, current, closed, mode, revision, started)
	progress.Journey, progress.State, err = store.projectJourney(state)
	if err != nil {
		return progress, err
	}
	if progress.Journey != nil {
		progress.Journey.Action = journeyAction(progress)
	}
	if progress.Journey != nil && progress.Journey.Issue != "" {
		progress.Boundary = nil
		return progress, nil
	}
	state = progress.State
	if progress.Boundary != nil && progress.Boundary.Mode == "closed" {
		progress.Artifacts = append(progress.Artifacts, workflow.Artifact{Path: HandoffPath, Title: "Handoff do AI-DLC", Group: "Entrega"})
	}
	if state.Phase == "inception" {
		files, err := collectArtifacts(store.root)
		if err != nil {
			return progress, err
		}
		if len(files) >= 3 {
			progress.ReviewRevision, err = fileRevision(files)
			if err != nil {
				return progress, err
			}
		}
	}
	if state.Gate == workflow.ConstructionPlanGate && state.GateRevision != "" {
		err := store.db.QueryRow("SELECT EXISTS(SELECT 1 FROM decisions WHERE kind=? AND revision=? AND state IN ('pending','accepted'))",
			"approve-"+state.Gate, state.GateRevision).Scan(&progress.GateApprovalStarted)
		if err != nil {
			return progress, err
		}
	}
	records, err := store.approvalRecords()
	if err != nil {
		return progress, err
	}
	progress.Stages = progress.State.RecordApprovals(records)
	progress.Reviews, err = store.reviews()
	return progress, err
}

const maxApprovalRecords = 1000

// approvalRecords reads the accepted approvals without the text sent to the agent.
func (store *Store) approvalRecords() ([]workflow.ApprovalRecord, error) {
	rows, err := store.db.Query("SELECT kind, payload FROM decisions WHERE kind LIKE 'approve-%' AND state='accepted' ORDER BY rowid DESC LIMIT ?", maxApprovalRecords)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var records []workflow.ApprovalRecord
	for rows.Next() {
		var kind, payload string
		if err := rows.Scan(&kind, &payload); err != nil {
			return nil, err
		}
		var receipt struct{ Unit, Stage string }
		// Older receipts may not carry the stage; the gate in the kind still identifies it.
		_ = json.Unmarshal([]byte(payload), &receipt)
		records = append(records, workflow.ApprovalRecord{Gate: strings.TrimPrefix(kind, "approve-"), Stage: receipt.Stage, Unit: receipt.Unit})
	}
	return records, rows.Err()
}

// Candidate snapshots the approved planning inputs without hashing the live
// status or audit, both of which legitimately change during Construction.
func candidate(root string, state workflow.State) (*Boundary, error) {
	if !boundaryEligible(state) {
		return nil, nil
	}
	files, err := collectArtifacts(root)
	if err != nil {
		return nil, err
	}
	return buildBoundary(state, files)
}

func revisionOf(data []byte) string { return fmt.Sprintf("%x", sha256.Sum256(data)) }

func fileRevision(files map[string][]byte) (string, error) {
	hashes := make(map[string]string, len(files))
	for name, data := range files {
		hashes[name] = revisionOf(data)
	}
	data, err := json.Marshal(hashes)
	return fmt.Sprintf("%x", sha256.Sum256(data)), err
}

func Decide(ctx context.Context, root string, decision Decision) (Progress, error) {
	store, err := Open(root)
	if err != nil {
		return Progress{}, err
	}
	defer store.Close()
	release, err := store.Lease(ctx)
	if err != nil {
		return Progress{}, err
	}
	defer release()
	if err := store.decide(ctx, decision); err != nil {
		return Progress{}, err
	}
	state, err := workflow.ProjectState(store.root)
	if err != nil {
		return Progress{}, err
	}
	return store.progress(state)
}

func (store *Store) decide(ctx context.Context, decision Decision) error {
	if decision.ID == "" || decision.Revision == "" {
		return errors.New("a decisão exige identidade e revisão")
	}
	if err := store.recoverPublication(); err != nil {
		return err
	}
	if decision.Action == "start-preparation" || decision.Action == "confirm-preparation" {
		return store.decidePreparation(ctx, decision)
	}
	if decision.Action == AcceptProgressAction {
		return store.acceptProgress(ctx, decision)
	}
	state, err := workflow.ProjectState(store.root)
	if err != nil {
		return err
	}
	progress, err := store.progress(state)
	if err != nil {
		return err
	}
	step, checkpoint, _, err := store.journey()
	if err != nil {
		return err
	}
	tx, err := store.db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	payload, err := json.Marshal(decision)
	if err != nil {
		return err
	}
	var recorded string
	err = tx.QueryRowContext(ctx, "SELECT payload FROM decisions WHERE id=?", decision.ID).Scan(&recorded)
	if err != nil && !errors.Is(err, sql.ErrNoRows) {
		return err
	}
	var previous *string
	if err == nil {
		previous = &recorded
	}
	boundary := progress.Boundary
	change, err := planLifecycleDecision(boundary, decision, string(payload), previous)
	if err != nil || change == lifecycleUnchanged {
		return err
	}
	if change == lifecycleExit {
		if step != "" {
			return store.stageExit(ctx, tx, decision, string(payload), progress, state, step, checkpoint)
		}
		if err := store.writeHandoff(boundary, state); err != nil {
			return err
		}
		if err := cancelLifecycleReviews(tx); err != nil {
			return err
		}
	}
	snapshot, err := json.Marshal(boundary)
	if err != nil {
		return err
	}
	if err := persistLifecycle(tx, string(change), boundary.Revision, string(snapshot)); err != nil {
		return err
	}
	if _, err = tx.ExecContext(ctx, "INSERT INTO decisions VALUES(?,?,?,?,?)", decision.ID, decision.Action, decision.Revision, string(payload), "accepted"); err != nil {
		return err
	}
	return tx.Commit()
}

func persistLifecycle(tx *sql.Tx, mode, revision, snapshot string) error {
	_, err := tx.Exec(`INSERT INTO lifecycle(singleton,mode,revision,snapshot,started) VALUES(1,?,?,?,0)
ON CONFLICT(singleton) DO UPDATE SET mode=excluded.mode,revision=excluded.revision,snapshot=excluded.snapshot,started=0`, mode, revision, snapshot)
	return err
}

func cancelLifecycleReviews(tx *sql.Tx) error {
	_, err := tx.Exec("UPDATE reviews SET status='cancelled' WHERE status IN ('reserved','connecting','running')")
	return err
}

func (store *Store) writeHandoff(boundary *Boundary, state workflow.State) error {
	report := renderHandoff(*boundary, state, time.Now())
	root, err := os.OpenRoot(store.root)
	if err != nil {
		return err
	}
	defer root.Close()
	if err := root.MkdirAll("aidlc-docs", 0o755); err != nil {
		return err
	}
	return writeFile(root, HandoffPath, report)
}

// Mode is checked at every turn and again immediately before its writes are
// published. A live session can cross bands only by reconnecting on purpose.
func (store *Store) Mode() (string, error) {
	state, err := workflow.ProjectState(store.root)
	if err != nil {
		return "", err
	}
	progress, err := store.progress(state)
	if err != nil {
		return "", err
	}
	if progress.Boundary == nil {
		return "planning", nil
	}
	switch progress.Boundary.Mode {
	case "authorized", "construction":
		return "construction", nil
	default:
		return progress.Boundary.Mode, nil
	}
}

func (store *Store) MarkConstructionStarted() error {
	_, err := store.db.Exec("UPDATE lifecycle SET started=1 WHERE singleton=1 AND mode='authorized'")
	return err
}
