package harness

import (
	"context"
	"crypto/rand"
	"database/sql"
	"errors"
	"fmt"
	"os"
	"strings"
	"time"

	"aidlc/internal/projectlock"
	"aidlc/internal/workflow"
)

type Review struct {
	ID       string `json:"id"`
	Revision string `json:"revision"`
	Agent    string `json:"agent"`
	Category string `json:"category"`
	Attempt  string `json:"attempt"`
	Status   string `json:"status"`
	Report   string `json:"report,omitempty"`
	Message  string `json:"message,omitempty"`
}

type ReviewRequest struct {
	ID       string `json:"id"`
	Revision string `json:"revision"`
	Agent    string `json:"agent"`
	Category string `json:"category"`
	RetryOf  string `json:"retryOf,omitempty"`
}

const reviewColumns = "id,revision,agent,category,attempt,status,report,message"

func scanReview(scanner interface{ Scan(...any) error }) (Review, error) {
	var review Review
	err := scanner.Scan(&review.ID, &review.Revision, &review.Agent, &review.Category, &review.Attempt, &review.Status, &review.Report, &review.Message)
	return review, err
}

func (store *Store) reviews() ([]Review, error) {
	rows, err := store.db.Query("SELECT " + reviewColumns + " FROM reviews ORDER BY rowid DESC LIMIT 30")
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	result := []Review{}
	for rows.Next() {
		review, err := scanReview(rows)
		if err != nil {
			return nil, err
		}
		result = append(result, review)
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}
	if err := rows.Close(); err != nil {
		return nil, err
	}
	for index, review := range result {
		switch review.Status {
		case "reserved", "connecting", "running":
			release, err := store.reviewLease(context.Background(), review.Attempt)
			if err != nil {
				continue
			}
			const message = "A sessão terminou antes da entrega. Você pode repetir a conferência."
			if err := store.reviewTransition(review, review.Status, "interrupted", "", message); err == nil {
				result[index].Status, result[index].Message = "interrupted", message
			}
			release()
		}
	}
	return result, nil
}

func (store *Store) reserveReview(ctx context.Context, request ReviewRequest, attempt string) (Review, bool, error) {
	tx, err := store.db.BeginTx(ctx, nil)
	if err != nil {
		return Review{}, false, err
	}
	defer tx.Rollback()
	old, err := scanReview(tx.QueryRowContext(ctx, "SELECT "+reviewColumns+" FROM reviews WHERE id=?", request.ID))
	if err == nil {
		if old.Revision != request.Revision || old.Agent != request.Agent || old.Category != request.Category {
			return Review{}, false, errors.New("o pedido já se refere a outra revisão")
		}
		return old, false, nil
	}
	if !errors.Is(err, sql.ErrNoRows) {
		return Review{}, false, err
	}
	if request.RetryOf != "" {
		previous, err := scanReview(tx.QueryRowContext(ctx, "SELECT "+reviewColumns+" FROM reviews WHERE attempt=?", request.RetryOf))
		if err != nil || previous.Revision != request.Revision || previous.Category != request.Category ||
			previous.Status != "failed" && previous.Status != "cancelled" && previous.Status != "interrupted" {
			return Review{}, false, errors.New("a tentativa anterior ainda não pode ser repetida")
		}
	}
	review := Review{ID: request.ID, Revision: request.Revision, Agent: request.Agent, Category: request.Category, Attempt: attempt, Status: "reserved"}
	if _, err := tx.ExecContext(ctx, "INSERT INTO reviews(id,revision,agent,category,attempt,status) VALUES(?,?,?,?,?,?)",
		review.ID, review.Revision, review.Agent, review.Category, review.Attempt, review.Status); err != nil {
		return Review{}, false, fmt.Errorf("já existe uma conferência ativa para essa revisão: %w", err)
	}
	if err := tx.Commit(); err != nil {
		return Review{}, false, err
	}
	return review, true, nil
}

func (store *Store) reviewTransition(review Review, from, to, report, message string) error {
	result, err := store.db.Exec("UPDATE reviews SET status=?,report=?,message=? WHERE id=? AND attempt=? AND status=?",
		to, report, message, review.ID, review.Attempt, from)
	if err != nil {
		return err
	}
	count, err := result.RowsAffected()
	if err != nil {
		return err
	}
	if count != 1 {
		return errors.New("a tentativa mudou antes de aceitar o resultado")
	}
	return nil
}

// RunReview sends only the chosen artifact snapshot to the executor. The result
// is accepted atomically with its terminal status and attributed to the attempt.
type ReviewExecutor func(context.Context, string, string, func() error) (string, error)

func RunReview(ctx context.Context, root string, request ReviewRequest, run ReviewExecutor) (Review, error) {
	if request.ID == "" || request.Agent != "codex" || request.Category != "consistency" {
		return Review{}, errors.New("a conferência de Inception requer um pedido válido do Codex")
	}
	store, err := Open(root)
	if err != nil {
		return Review{}, err
	}
	defer store.Close()
	mode, err := store.Mode()
	if err != nil {
		return Review{}, err
	}
	if mode == "closed" || mode == "construction" {
		return Review{}, errors.New("a conferência pertence à etapa de Inception")
	}
	files, err := collectArtifacts(store.root)
	if err != nil {
		return Review{}, err
	}
	revision, err := fileRevision(files)
	if err != nil {
		return Review{}, err
	}
	if request.Revision != revision || len(files) < 3 {
		return Review{}, errors.New("os artefatos mudaram ou ainda estão incompletos")
	}
	attempt := rand.Text()
	release, err := store.reviewLease(ctx, attempt)
	if err != nil {
		return Review{}, err
	}
	defer release()
	review, created, err := store.reserveReview(ctx, request, attempt)
	if err != nil || !created {
		return review, err
	}
	finish := func(from, to, report, message string) (Review, error) {
		err := store.reviewTransition(review, from, to, report, message)
		if err != nil {
			current, readErr := scanReview(store.db.QueryRow("SELECT "+reviewColumns+" FROM reviews WHERE id=?", review.ID))
			if readErr == nil && current.Status == "cancelled" {
				return current, nil
			}
			return Review{}, err
		}
		review.Status, review.Report, review.Message = to, report, message
		return review, nil
	}
	temp, err := os.MkdirTemp("", "aidlc-review-")
	if err != nil {
		return finish("reserved", "failed", "", err.Error())
	}
	defer os.RemoveAll(temp)
	directory, err := os.OpenRoot(temp)
	if err != nil {
		return finish("reserved", "failed", "", err.Error())
	}
	for name, data := range files {
		if err = writeFile(directory, name, data); err != nil {
			break
		}
	}
	directory.Close()
	if err != nil {
		return finish("reserved", "failed", "", err.Error())
	}
	if err = store.reviewTransition(review, "reserved", "connecting", "", ""); err != nil {
		return Review{}, err
	}
	from := "connecting"
	workerCtx, cancel := context.WithCancel(ctx)
	defer cancel()
	go func() {
		ticker := time.NewTicker(300 * time.Millisecond)
		defer ticker.Stop()
		for {
			select {
			case <-workerCtx.Done():
				return
			case <-ticker.C:
				var status string
				if store.db.QueryRowContext(workerCtx, "SELECT status FROM reviews WHERE id=? AND attempt=?", review.ID, review.Attempt).Scan(&status) == nil && status == "cancelled" {
					cancel()
					return
				}
			}
		}
	}()
	ready := func() error {
		if err := store.reviewTransition(review, "connecting", "running", "", ""); err != nil {
			return err
		}
		from = "running"
		return nil
	}
	var report string
	if mode == "ready" && approvedUnits(store.root) && len(files[workflow.UnitsPath]) > 0 &&
		len(files["aidlc-docs/inception/application-design/unit-of-work-dependency.md"]) > 0 {
		if err = ready(); err == nil {
			report, err = store.reviewUnits(workerCtx, review, temp, run)
		}
	} else {
		report, err = run(workerCtx, temp, "consistency", ready)
	}
	if workerCtx.Err() != nil {
		return finish(from, "interrupted", "", "A sessão terminou antes da entrega. Você pode repetir a conferência.")
	}
	if err != nil {
		return finish(from, "failed", "", err.Error())
	}
	report = strings.TrimSpace(report)
	if report == "" {
		return finish(from, "failed", "", "O agente terminou sem entregar o relatório.")
	}
	if len(report) > 64<<10 {
		return finish(from, "failed", "", "O relatório excedeu o limite da conferência.")
	}
	return finish(from, "completed", report, "")
}

func CancelReview(root, id, attempt string) (Review, error) {
	store, err := Open(root)
	if err != nil {
		return Review{}, err
	}
	defer store.Close()
	result, err := store.db.Exec(`UPDATE reviews SET status='cancelled' WHERE id=? AND attempt=?
AND status IN ('reserved','connecting','running','interrupted')`, id, attempt)
	if err != nil {
		return Review{}, err
	}
	if _, err = result.RowsAffected(); err != nil {
		return Review{}, err
	}
	return scanReview(store.db.QueryRow("SELECT "+reviewColumns+" FROM reviews WHERE id=? AND attempt=?", id, attempt))
}

// Active reviews use a distinct SQLite lease per attempt. A recovered UI can
// distinguish a living executor from a process that exited without a result.
func (store *Store) reviewLease(ctx context.Context, attempt string) (func(), error) {
	db, err := projectlock.OpenDatabase(store.root, "review-"+attempt+".sqlite3")
	if err != nil {
		return nil, err
	}
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		db.Close()
		return nil, err
	}
	return func() { _ = tx.Rollback(); _ = db.Close() }, nil
}
