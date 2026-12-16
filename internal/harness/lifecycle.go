package harness

import (
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"time"

	"aidlc/internal/workflow"
	_ "modernc.org/sqlite"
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
	GateApprovalStarted bool      `json:"gateApprovalStarted,omitempty"`
}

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
	absolute, err := filepath.Abs(root)
	if err != nil {
		return nil, err
	}
	root, err = filepath.EvalSymlinks(absolute)
	if err != nil {
		return nil, err
	}
	db, err := openDatabase(root, "workflow.sqlite3")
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
`)
	if err != nil {
		db.Close()
		return nil, err
	}
	return &Store{root: root, db: db}, nil
}

func openDatabase(root, filename string) (*sql.DB, error) {
	folder := filepath.Join(root, ".aidlc-interface")
	if err := os.Mkdir(folder, 0o700); err != nil && !errors.Is(err, fs.ErrExist) {
		return nil, err
	}
	if info, err := os.Lstat(folder); err != nil || !info.IsDir() {
		return nil, errors.New("a pasta de controle do AI-DLC precisa ser local ao projeto")
	}
	for _, suffix := range []string{"", "-journal", "-wal", "-shm"} {
		info, err := os.Lstat(filepath.Join(folder, filename+suffix))
		if err == nil && !info.Mode().IsRegular() || err != nil && !errors.Is(err, fs.ErrNotExist) {
			return nil, errors.New("o arquivo de controle do AI-DLC não pode ser aberto")
		}
	}
	databasePath := filepath.ToSlash(filepath.Join(folder, filename))
	if !strings.HasPrefix(databasePath, "/") {
		databasePath = "/" + databasePath
	}
	query := "_pragma=busy_timeout(1200)&_txlock=immediate"
	if strings.HasPrefix(filename, "review-") {
		query = "_pragma=busy_timeout(25)&_txlock=immediate"
	}
	location := url.URL{Scheme: "file", Path: databasePath, RawQuery: query}
	db, err := sql.Open("sqlite", location.String())
	if err != nil {
		return nil, err
	}
	db.SetMaxOpenConns(1)
	return db, nil
}

func (store *Store) Close() { _ = store.db.Close() }

// A separate database keeps the turn lease independent of status reads and
// releases the write authority if the coordinator process exits.
func (store *Store) Lease(ctx context.Context) (func(), error) {
	db, err := openDatabase(store.root, "turn.sqlite3")
	if err != nil {
		return nil, err
	}
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		db.Close()
		return nil, errors.New("há outro turno AI-DLC em andamento neste projeto")
	}
	return func() { _ = tx.Rollback(); _ = db.Close() }, nil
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
	switch {
	case errors.Is(err, sql.ErrNoRows):
		progress.Boundary = current
	case err != nil:
		return progress, err
	case mode == "closed":
		var record Boundary
		if err := json.Unmarshal([]byte(snapshot), &record); err != nil {
			return progress, err
		}
		record.Mode = mode
		progress.Boundary = &record
	case mode == "authorized" && current != nil && current.Revision == revision &&
		(state.Gate == "" || state.Gate == workflow.ConstructionPlanGate):
		current.Mode = "authorized"
		if started {
			current.Mode = "construction"
		}
		progress.Boundary = current
	default:
		progress.Boundary = current
	}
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
	progress.Reviews, err = store.reviews()
	return progress, err
}

// Candidate snapshots the approved planning inputs without hashing the live
// status or audit, both of which legitimately change during Construction.
func candidate(root string, state workflow.State) (*Boundary, error) {
	if !state.Vision || !state.Environment || state.Stale || (state.Gate != "" && state.Gate != workflow.ConstructionPlanGate) {
		return nil, nil
	}
	continuing := state.Phase == "construction" || state.Phase == "operations"
	status := strings.ToLower(strings.TrimSpace(state.Status))
	if !continuing && (state.Phase != "inception" || state.PhaseOutcomes["inception"] != "complete" ||
		(status != "ready for handoff" && status != "inception approved")) {
		return nil, nil
	}
	files, err := collectArtifacts(root)
	if err != nil {
		return nil, err
	}
	if _, hasPlan := files[planPath]; !hasPlan && !continuing {
		return nil, nil
	}
	if state.VisualReview != nil && !state.VisualReview.Approved && !continuing {
		return nil, nil
	}
	revision, err := fileRevision(files)
	if err != nil {
		return nil, err
	}
	return &Boundary{Mode: "ready", Stage: state.Stage, Revision: revision, Files: artifactList(files)}, nil
}

func fileRevision(files map[string][]byte) (string, error) {
	hashes := make(map[string]string, len(files))
	for name, data := range files {
		hashes[name] = fmt.Sprintf("%x", sha256.Sum256(data))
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
	state, err := workflow.ProjectState(store.root)
	if err != nil {
		return err
	}
	progress, err := store.progress(state)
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
	if err == nil {
		if recorded != string(payload) {
			return errors.New("este pedido já foi usado para outra decisão")
		}
		return nil
	}
	if !errors.Is(err, sql.ErrNoRows) {
		return err
	}
	boundary := progress.Boundary
	if boundary == nil || boundary.Revision != decision.Revision {
		return errors.New("o pacote de Inception mudou. Revise o andamento antes de decidir")
	}
	mode := ""
	switch {
	case decision.Action == "exit" && (boundary.Mode == "ready" || boundary.Mode == "authorized" || boundary.Mode == "construction"):
		mode = "closed"
		if err := store.writeHandoff(boundary, state); err != nil {
			return err
		}
		if _, err := tx.ExecContext(ctx, "UPDATE reviews SET status='cancelled' WHERE status IN ('reserved','connecting','running')"); err != nil {
			return err
		}
	case decision.Action == "authorize" && boundary.Mode == "ready":
		mode = "authorized"
	case decision.Action == "reopen" && boundary.Mode == "closed":
		mode = "reopened"
	default:
		return errors.New("a decisão não está disponível para o estado atual do AI-DLC")
	}
	snapshot, err := json.Marshal(boundary)
	if err != nil {
		return err
	}
	if _, err = tx.ExecContext(ctx, `INSERT INTO lifecycle(singleton,mode,revision,snapshot,started) VALUES(1,?,?,?,0)
ON CONFLICT(singleton) DO UPDATE SET mode=excluded.mode,revision=excluded.revision,snapshot=excluded.snapshot,started=0`, mode, boundary.Revision, string(snapshot)); err != nil {
		return err
	}
	if _, err = tx.ExecContext(ctx, "INSERT INTO decisions VALUES(?,?,?,?,?)", decision.ID, decision.Action, decision.Revision, string(payload), "accepted"); err != nil {
		return err
	}
	return tx.Commit()
}

func (store *Store) writeHandoff(boundary *Boundary, state workflow.State) error {
	var report strings.Builder
	report.WriteString("# Handoff do AI-DLC\n\n")
	fmt.Fprintf(&report, "- Situação: execução encerrada pela pessoa\n- Fase: %s\n- Última etapa registrada: %s\n- Revisão: `%s`\n- Registro: %s\n\n",
		state.Phase, state.Stage, boundary.Revision, time.Now().UTC().Format(time.RFC3339))
	report.WriteString("## Artefatos da entrega\n\n")
	for _, item := range boundary.Files {
		link := strings.TrimPrefix(item.Path, "aidlc-docs/")
		if link == item.Path {
			link = "../" + link
		}
		fmt.Fprintf(&report, "- [%s](%s)\n", item.Title, (&url.URL{Path: link}).EscapedPath())
	}
	report.WriteString("\n## Decisões e continuidade\n\n- Consulte o [registro de andamento](aidlc-state.md) e a [auditoria](audit.md) para ver decisões e pendências.\n")
	report.WriteString("- Para continuar, reabra a execução no app, confira os artefatos e autorize Construction.\n")
	root, err := os.OpenRoot(store.root)
	if err != nil {
		return err
	}
	defer root.Close()
	if err := root.MkdirAll("aidlc-docs", 0o755); err != nil {
		return err
	}
	return writeFile(root, HandoffPath, []byte(report.String()))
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
