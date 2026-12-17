package harness

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"io/fs"
	"net/url"
	"os"
	"path/filepath"
	"time"

	"aidlc/internal/workflow"
)

// InspectUpgradeState reads the durable checkpoint and local receipts without
// running schema creation or creating SQLite sidecars in a project.
type UpgradeSnapshot struct {
	Fingerprint string
	Durable     bool
	Source      string
	Pending     bool
}

func InspectUpgradeState(root string) (UpgradeSnapshot, error) {
	var snapshot UpgradeSnapshot
	db, err := openUpgradeInspection(root)
	if err != nil || db == nil {
		return snapshot, err
	}
	defer db.Close()
	var rows []string
	for _, table := range []string{"lifecycle", "decisions", "journey"} {
		var exists bool
		if err := db.QueryRow("SELECT EXISTS (SELECT 1 FROM sqlite_master WHERE type='table' AND name=?)", table).Scan(&exists); err != nil {
			return snapshot, err
		}
		if !exists {
			continue
		}
		var query string
		switch table {
		case "lifecycle":
			query = "SELECT json_array(mode,revision,snapshot,started) FROM lifecycle"
		case "decisions":
			query = "SELECT json_array(id,kind,revision,payload,state) FROM decisions ORDER BY id"
		case "journey":
			query = "SELECT json_array(step,checkpoint,pending IS NOT NULL) FROM journey"
		}
		records, err := db.Query(query)
		if err != nil {
			return snapshot, err
		}
		for records.Next() {
			var row string
			if err := records.Scan(&row); err != nil {
				records.Close()
				return snapshot, err
			}
			rows = append(rows, table+":"+row)
			if table == "journey" {
				var parts []json.RawMessage
				if err := json.Unmarshal([]byte(row), &parts); err != nil || len(parts) != 3 {
					records.Close()
					return snapshot, errors.New("o checkpoint local é inválido")
				}
				var raw string
				var checkpoint journeyCheckpoint
				if json.Unmarshal(parts[1], &raw) != nil || json.Unmarshal([]byte(raw), &checkpoint) != nil {
					records.Close()
					return snapshot, errors.New("o checkpoint local é inválido")
				}
				snapshot.Durable, snapshot.Source = true, checkpoint.StateDigest
				snapshot.Pending = string(parts[2]) == "1"
			}
		}
		if err := records.Err(); err != nil {
			records.Close()
			return snapshot, err
		}
		records.Close()
	}
	data, err := json.Marshal(rows)
	snapshot.Fingerprint = revisionOf(data)
	return snapshot, err
}

// RecoverUpgradeDatabase lets SQLite resolve a hot journal after an
// interrupted write. Only a confirmed upgrade under the lease calls this.
func RecoverUpgradeDatabase(ctx context.Context, root string) error {
	folder := filepath.Join(root, ".aidlc-interface")
	name := filepath.Join(folder, "workflow.sqlite3")
	recovering := false
	for _, suffix := range []string{"-wal", "-shm", "-journal"} {
		info, err := os.Lstat(name + suffix)
		if errors.Is(err, fs.ErrNotExist) {
			continue
		}
		if err != nil || !info.Mode().IsRegular() {
			return errors.New("o arquivo de recuperação do banco é inválido")
		}
		recovering = recovering || info.Size() != 0
	}
	if !recovering {
		return nil
	}
	info, err := os.Lstat(name)
	if err != nil || !info.Mode().IsRegular() {
		return errors.New("o banco de recuperação precisa ser um arquivo local")
	}
	loc := url.URL{Scheme: "file", Path: filepath.ToSlash(name), RawQuery: "mode=rw&_pragma=busy_timeout(1200)"}
	db, err := sql.Open("sqlite", loc.String())
	if err != nil {
		return err
	}
	defer db.Close()
	var count int
	return db.QueryRowContext(ctx, "SELECT count(*) FROM sqlite_master").Scan(&count)
}

func openUpgradeInspection(root string) (*sql.DB, error) {
	folder := filepath.Join(root, ".aidlc-interface")
	info, err := os.Lstat(folder)
	if errors.Is(err, fs.ErrNotExist) {
		return nil, nil
	}
	if err != nil || !info.IsDir() {
		return nil, errors.New("a pasta de controle do projeto é inválida")
	}
	name := filepath.Join(folder, "workflow.sqlite3")
	for _, suffix := range []string{"-wal", "-journal"} {
		if info, err := os.Lstat(name + suffix); err == nil {
			if !info.Mode().IsRegular() || info.Size() > 0 {
				return nil, errors.New("o banco do projeto está em uso ou precisa de recuperação. Confira o andamento antes de atualizar")
			}
		} else if !errors.Is(err, fs.ErrNotExist) {
			return nil, err
		}
	}
	info, err = os.Lstat(name)
	if errors.Is(err, fs.ErrNotExist) {
		return nil, nil
	}
	if err != nil || !info.Mode().IsRegular() {
		return nil, errors.New("o banco do projeto precisa ser um arquivo local")
	}
	loc := url.URL{Scheme: "file", Path: filepath.ToSlash(name), RawQuery: "mode=ro&immutable=1"}
	return sql.Open("sqlite", loc.String())
}

type UpgradeRecord struct {
	ID          string `json:"id"`
	Fingerprint string `json:"fingerprint"`
	From        int    `json:"from"`
	To          int    `json:"to"`
	Build       string `json:"build"`
	Backup      string `json:"backup,omitempty"`
	FinishedAt  string `json:"finishedAt"`
}

const upgradeReceipts = `CREATE TABLE IF NOT EXISTS project_upgrades (
 id TEXT PRIMARY KEY, receipt TEXT NOT NULL
)`

func UpgradeReceipt(root, id string) (*UpgradeRecord, error) {
	db, err := openUpgradeInspection(root)
	if err != nil || db == nil {
		return nil, err
	}
	defer db.Close()
	return readUpgradeReceipt(context.Background(), db, id)
}

func readUpgradeReceipt(ctx context.Context, db *sql.DB, id string) (*UpgradeRecord, error) {
	var exists bool
	err := db.QueryRowContext(ctx, "SELECT EXISTS (SELECT 1 FROM sqlite_master WHERE type='table' AND name='project_upgrades')").Scan(&exists)
	if err != nil || !exists {
		return nil, err
	}
	var raw string
	err = db.QueryRowContext(ctx, "SELECT receipt FROM project_upgrades WHERE id=?", id).Scan(&raw)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	var record UpgradeRecord
	err = json.Unmarshal([]byte(raw), &record)
	return &record, err
}

func BackupUpgradeDatabase(ctx context.Context, root, destination string) error {
	db, err := openUpgradeInspection(root)
	if err != nil || db == nil {
		return err
	}
	defer db.Close()
	_, err = db.ExecContext(ctx, "VACUUM INTO ?", destination)
	return err
}

// CompleteProjectUpgrade installs a checkpoint only if there is no previous
// durable journey, and commits the checkpoint and migration receipt together.
func CompleteProjectUpgrade(ctx context.Context, root string, record UpgradeRecord) (UpgradeRecord, error) {
	if record.To != workflow.CurrentProjectFormat {
		return record, errors.New("a versão alvo da atualização mudou")
	}
	folder, err := os.OpenRoot(root)
	if err != nil {
		return record, err
	}
	_, err = readRegular(folder, workflow.UpgradeJournal, 2<<20)
	folder.Close()
	if err != nil {
		return record, err
	}
	state, err := workflow.InspectState(root)
	if err != nil {
		return record, err
	}
	step, err := adoptionStep(state)
	if err != nil {
		return record, err
	}
	store, err := openStore(root)
	if err != nil {
		return record, err
	}
	defer store.Close()
	if saved, err := readUpgradeReceipt(ctx, store.db, record.ID); err != nil || saved != nil {
		if saved != nil && saved.Fingerprint == record.Fingerprint {
			return *saved, err
		}
		if err == nil {
			err = errors.New("a confirmação já foi usada em outra atualização")
		}
		return record, err
	}
	journey, checkpoint, pending, err := store.journey()
	if err != nil {
		return record, err
	}
	if len(pending) != 0 || journey != "" && checkpoint.StateDigest != state.SourceRevision {
		return record, errors.New("o ponto confirmado pelo Harness precisa ser reconciliado antes da atualização")
	}
	record.FinishedAt = time.Now().UTC().Format(time.RFC3339Nano)
	raw, err := json.Marshal(record)
	if err != nil {
		return record, err
	}
	var adoptedAnswers string
	if journey == "" && state.Gate == "questions" && state.GateRevision != "" {
		batch, err := workflow.ProjectQuestions(root)
		if err != nil {
			return record, err
		}
		allAnswered := len(batch.Questions) != 0
		for _, question := range batch.Questions {
			allAnswered = allAnswered && question.Answer != ""
		}
		if allAnswered {
			adoptedAnswers = batch.Revision
		}
	}
	tx, err := store.db.BeginTx(ctx, nil)
	if err != nil {
		return record, err
	}
	defer tx.Rollback()
	if journey == "" {
		data, err := json.Marshal(checkpoint.withState(state))
		if err != nil {
			return record, err
		}
		if _, err := tx.ExecContext(ctx, "INSERT INTO journey VALUES (1,?,?,NULL)", step, string(data)); err != nil {
			return record, err
		}
		if adoptedAnswers != "" {
			if _, err := tx.ExecContext(ctx, "INSERT INTO decisions VALUES(?,?,?,?,?) ON CONFLICT(id) DO NOTHING",
				"adopt-answers:"+adoptedAnswers, "adopt-answers", adoptedAnswers, state.GateDocument, "accepted"); err != nil {
				return record, err
			}
		}
	}
	if _, err := tx.ExecContext(ctx, upgradeReceipts); err != nil {
		return record, err
	}
	if _, err := tx.ExecContext(ctx, "INSERT INTO project_upgrades VALUES (?,?)", record.ID, raw); err != nil {
		return record, err
	}
	if _, err := tx.ExecContext(ctx, "PRAGMA user_version = 1"); err != nil {
		return record, err
	}
	return record, tx.Commit()
}

func adoptionStep(state workflow.State) (string, error) {
	if !state.Installed || state.Stale {
		return "", errors.New("confira os recursos e o andamento do projeto antes de atualizar")
	}
	switch state.Phase {
	case "preparation":
		return journeyPreparation, nil
	case "inception", "construction", "operations":
		return journeyInception, nil
	default:
		return "", errors.New("a etapa do projeto precisa ser reconhecida antes de atualizar")
	}
}
