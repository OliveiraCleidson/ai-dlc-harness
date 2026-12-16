package harness

import (
	"bytes"
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"strings"
	"time"
	"unicode/utf8"

	"aidlc/internal/workflow"
)

const MaxPlanProposal = 48 * 1024
const planApplication = "apply-construction-plan"

type PlanReviewScope struct {
	Document string `json:"document"`
	Revision string `json:"revision"`
	Unit     string `json:"unit"`
}

type PlanProposal struct {
	Scope   PlanReviewScope `json:"scope"`
	Content string          `json:"content"`
	Digest  string          `json:"digest"`
}

type PlanReceipt struct {
	ID         string          `json:"id"`
	Scope      PlanReviewScope `json:"scope"`
	Digest     string          `json:"digest"`
	Revision   string          `json:"revision"`
	RecordedAt string          `json:"recordedAt"`
}

func NewPlanProposal(scope PlanReviewScope, original []byte, content string) (PlanProposal, error) {
	if len(content) > MaxPlanProposal || !utf8.ValidString(content) || strings.ContainsRune(content, 0) ||
		strings.TrimSpace(content) == "" {
		return PlanProposal{}, errors.New("a proposta precisa conter um plano Markdown em UTF-8 de até 48 KB")
	}
	if strings.TrimSpace(content) == strings.TrimSpace(string(original)) {
		return PlanProposal{}, errors.New("a proposta não contém mudanças no plano")
	}
	return PlanProposal{Scope: scope, Content: content, Digest: planDigest(content)}, nil
}

func planDigest(text string) string {
	sum := sha256.Sum256([]byte(text))
	return hex.EncodeToString(sum[:])
}

// SnapshotConstructionPlan holds the turn lease only while capturing the exact
// document. The caller can release it before waiting for the agent.
func SnapshotConstructionPlan(ctx context.Context, workspace string, scope PlanReviewScope) ([]byte, error) {
	store, err := Open(workspace)
	if err != nil {
		return nil, err
	}
	defer store.Close()
	release, err := store.Lease(ctx)
	if err != nil {
		return nil, err
	}
	defer release()
	plan, _, err := store.readConstructionPlan(scope)
	return plan, err
}

func (store *Store) readConstructionPlan(scope PlanReviewScope) ([]byte, fs.FileMode, error) {
	state, err := workflow.InspectState(store.root)
	if err != nil {
		return nil, 0, err
	}
	if !state.Installed || state.Gate != workflow.ConstructionPlanGate || state.GateDocument != scope.Document ||
		state.GateUnit != scope.Unit || state.GateRevision != scope.Revision || scope.Unit == "" {
		return nil, 0, errors.New("a unidade ou a revisão do plano mudou. Atualize o andamento")
	}
	progress, err := store.progress(state)
	if err != nil {
		return nil, 0, err
	}
	if progress.Boundary == nil || progress.Boundary.Mode == "closed" {
		return nil, 0, errors.New("a revisão do plano não está disponível neste estado do AI-DLC")
	}
	root, err := os.OpenRoot(store.root)
	if err != nil {
		return nil, 0, err
	}
	defer root.Close()
	plan, err := readRegular(root, scope.Document, 1024*1024)
	if err != nil {
		return nil, 0, err
	}
	if workflow.ConstructionPlanRevision(scope.Document, plan) != scope.Revision {
		return nil, 0, errors.New("o plano mudou durante a leitura. Atualize o andamento")
	}
	info, err := root.Lstat(scope.Document)
	if err != nil {
		return nil, 0, err
	}
	return plan, info.Mode().Perm(), nil
}

func ApplyConstructionPlan(ctx context.Context, workspace string, proposal PlanProposal) (PlanReceipt, error) {
	if _, err := NewPlanProposal(proposal.Scope, nil, proposal.Content); err != nil {
		return PlanReceipt{}, err
	}
	if proposal.Digest != planDigest(proposal.Content) || proposal.Scope.Document == "" ||
		proposal.Scope.Revision == "" || proposal.Scope.Unit == "" {
		return PlanReceipt{}, errors.New("a proposta não corresponde à revisão informada")
	}
	store, err := Open(workspace)
	if err != nil {
		return PlanReceipt{}, err
	}
	defer store.Close()
	release, err := store.Lease(ctx)
	if err != nil {
		return PlanReceipt{}, err
	}
	defer release()
	return store.applyConstructionPlan(ctx, proposal)
}

func (store *Store) applyConstructionPlan(ctx context.Context, proposal PlanProposal) (PlanReceipt, error) {
	scope := proposal.Scope
	nextRevision := workflow.ConstructionPlanRevision(scope.Document, []byte(proposal.Content))
	if nextRevision == scope.Revision {
		return PlanReceipt{}, errors.New("a proposta não altera a revisão do plano")
	}
	receipt := PlanReceipt{
		ID:    planDigest(scope.Revision + "\x00" + scope.Unit + "\x00" + proposal.Digest),
		Scope: scope, Digest: proposal.Digest, Revision: nextRevision,
		RecordedAt: time.Now().UTC().Format(time.RFC3339),
	}
	var payload, status string
	err := store.db.QueryRowContext(ctx, "SELECT payload,state FROM decisions WHERE id=? AND kind=?", receipt.ID, planApplication).
		Scan(&payload, &status)
	if err == nil {
		if err := json.Unmarshal([]byte(payload), &receipt); err != nil {
			return PlanReceipt{}, err
		}
		if status == "accepted" {
			return receipt, nil
		}
	} else if !errors.Is(err, sql.ErrNoRows) {
		return PlanReceipt{}, err
	}

	root, err := os.OpenRoot(store.root)
	if err != nil {
		return PlanReceipt{}, err
	}
	defer root.Close()
	_, mode, err := store.readConstructionPlan(scope)
	recovering := false
	if err != nil && status == "pending" {
		// The rename may have succeeded just before a cancelled helper or a
		// failed audit write. Complete only the receipt when the bytes match.
		current, readErr := readRegular(root, scope.Document, MaxPlanProposal)
		recovering = readErr == nil && workflow.ConstructionPlanRevision(scope.Document, current) == receipt.Revision
	}
	if err != nil && !recovering {
		return PlanReceipt{}, err
	}
	audit, err := readRegular(root, workflow.AuditPath, artifactLimit)
	if err != nil && !errors.Is(err, fs.ErrNotExist) {
		return PlanReceipt{}, err
	}
	if !recovering {
		if err := store.checkPendingPlanApproval(ctx, scope); err != nil {
			return PlanReceipt{}, err
		}
		if status == "" {
			data, err := json.Marshal(receipt)
			if err != nil {
				return PlanReceipt{}, err
			}
			if _, err := store.db.ExecContext(ctx, "INSERT INTO decisions VALUES(?,?,?,?,?)",
				receipt.ID, planApplication, scope.Revision, string(data), "pending"); err != nil {
				return PlanReceipt{}, err
			}
		}
		if _, _, err := store.readConstructionPlan(scope); err != nil {
			return PlanReceipt{}, err
		}
		if err := writeFileMode(root, scope.Document, []byte(proposal.Content), mode); err != nil {
			return PlanReceipt{}, err
		}
	}
	marker := "<!-- aidlc-plan-applied:" + receipt.ID + " -->"
	if !bytes.Contains(audit, []byte(marker)) {
		audit = fmt.Appendf(audit, "\n\n## %s — Ajuste aplicado ao plano de Construction\n\n- **Unidade**: %q\n- **Plano**: %q\n- **Revisão anterior**: %s\n- **Nova revisão**: %s\n- **Estado**: aguardando aprovação humana da nova revisão.\n\n%s\n",
			receipt.RecordedAt, scope.Unit, scope.Document, scope.Revision, receipt.Revision, marker)
		if err := writeFile(root, workflow.AuditPath, audit); err != nil {
			return PlanReceipt{}, err
		}
	}
	_, err = store.db.ExecContext(ctx, "UPDATE decisions SET state='accepted' WHERE id=? AND kind=?", receipt.ID, planApplication)
	return receipt, err
}

func (store *Store) checkPendingPlanApproval(ctx context.Context, scope PlanReviewScope) error {
	rows, err := store.db.QueryContext(ctx, "SELECT revision,payload,state FROM decisions WHERE kind='approve-construction-plan' AND state IN ('pending','accepted')")
	if err != nil {
		return err
	}
	defer rows.Close()
	for rows.Next() {
		var revision, payload, status string
		if err := rows.Scan(&revision, &payload, &status); err != nil {
			return err
		}
		var approval struct{ Document, Unit, Text string }
		if err := json.Unmarshal([]byte(payload), &approval); err != nil {
			return err
		}
		if approval.Document == "" {
			// Older clients only stored the canonical path in the approval message.
			text, _ := strings.CutPrefix(approval.Text, "Aprovo explicitamente o plano desta unidade em ")
			approval.Document, _, _ = strings.Cut(text, ", revisão ")
			if text == approval.Text || !strings.HasPrefix(approval.Document, "aidlc-docs/construction/plans/") {
				approval.Document = ""
			}
		}
		if revision == scope.Revision || status == "pending" &&
			(approval.Document == "" || approval.Document == scope.Document || approval.Unit == scope.Unit) {
			return errors.New("há uma aprovação iniciada para este plano. Confira a auditoria e reconcilie o envio antes de aplicar outro ajuste")
		}
	}
	return rows.Err()
}
