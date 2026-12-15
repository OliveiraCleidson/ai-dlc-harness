package harness

import (
	"context"
	"crypto/rand"
	"errors"
	"fmt"
	"strings"

	"aidlc/internal/workflow"
)

type reviewStep struct {
	kind, dispatch, title string
}

func approvedUnits(root string) bool {
	file, err := workflow.ReadProjectFile(root, statePath)
	if err != nil {
		return false
	}
	for line := range strings.SplitSeq(strings.ToLower(string(file.Data)), "\n") {
		line = strings.TrimSpace(line)
		if strings.HasPrefix(line, "- [x]") && (strings.Contains(line, "units generation") || strings.Contains(line, "geração de unidades")) &&
			!strings.Contains(line, "(skip") && !strings.Contains(line, "dispensad") {
			return true
		}
	}
	return false
}

// Two independent checks follow an approved unit breakdown. Both reports have
// to settle before consolidation can publish a result to the project.
func (store *Store) reviewUnits(ctx context.Context, review Review, dir string, run ReviewExecutor) (string, error) {
	steps := []reviewStep{
		{kind: "unitsScope", dispatch: rand.Text(), title: "Escopo e responsabilidades das unidades"},
		{kind: "unitsDependencies", dispatch: rand.Text(), title: "Dependências e rastreabilidade das unidades"},
	}
	summary := reviewStep{kind: "summary", dispatch: rand.Text()}
	tx, err := store.db.BeginTx(ctx, nil)
	if err != nil {
		return "", err
	}
	defer tx.Rollback()
	for _, step := range append(steps, summary) {
		if _, err := tx.ExecContext(ctx, "INSERT INTO review_steps(attempt,kind,dispatch,status) VALUES(?,?,?,'pending')",
			review.Attempt, step.kind, step.dispatch); err != nil {
			return "", err
		}
	}
	if err := tx.Commit(); err != nil {
		return "", err
	}
	outcomes := make(chan error, len(steps))
	for _, step := range steps {
		go func() {
			report, err := run(ctx, dir, step.kind, func() error {
				return store.settleStep(review, step, "pending", "running", "")
			})
			report = strings.TrimSpace(report)
			switch {
			case err != nil:
			case report == "" || len(report) > 24<<10:
				err = errors.New("a verificação da unidade terminou sem um relatório válido")
			default:
				err = store.settleStep(review, step, "running", "completed", report)
			}
			if err != nil {
				_, _ = store.db.Exec("UPDATE review_steps SET status='failed' WHERE attempt=? AND kind=? AND dispatch=? AND status IN ('pending','running')",
					review.Attempt, step.kind, step.dispatch)
			}
			outcomes <- err
		}()
	}
	var failure error
	for range steps {
		failure = errors.Join(failure, <-outcomes)
	}
	if failure != nil {
		return "", failure
	}
	var combined strings.Builder
	for _, step := range steps {
		var report string
		if err := store.db.QueryRowContext(ctx, "SELECT report FROM review_steps WHERE attempt=? AND kind=? AND dispatch=? AND status='completed'",
			review.Attempt, step.kind, step.dispatch).Scan(&report); err != nil {
			return "", err
		}
		fmt.Fprintf(&combined, "## %s\n\n%s\n\n", step.title, report)
	}
	output := combined.String()
	return output, store.settleStep(review, summary, "pending", "completed", output)
}

func (store *Store) settleStep(review Review, step reviewStep, from, to, report string) error {
	result, err := store.db.Exec(`UPDATE review_steps SET status=?,report=? WHERE attempt=? AND kind=? AND dispatch=? AND status=?
AND EXISTS (SELECT 1 FROM reviews WHERE id=? AND attempt=? AND status='running')`,
		to, report, review.Attempt, step.kind, step.dispatch, from, review.ID, review.Attempt)
	if err != nil {
		return err
	}
	count, err := result.RowsAffected()
	if err != nil {
		return err
	}
	if count != 1 {
		return errors.New("a execução mudou antes de confirmar a verificação da unidade")
	}
	return nil
}
