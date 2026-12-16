package harness

import (
	"os"
	"path/filepath"
	"strings"
	"testing"

	"aidlc/internal/workflow"
)

const reviewTestPlan = "aidlc-docs/construction/plans/u3-orders-code-generation-plan.md"

func planReviewFixture(t *testing.T) (string, *Store, PlanReviewScope, string) {
	t.Helper()
	root := t.TempDir()
	projectFiles(t, root, "- [x] Units Generation")
	put(t, root, statePath, "# AI-DLC State Tracking\n\n## Current Status\n"+
		"- **Lifecycle Phase**: CONSTRUCTION\n- **Current Unit**: U3 Orders\n"+
		"- **Current Stage**: Code Generation (Part 1: Planning)\n- **Status**: Awaiting approval\n")
	const original = "# Plano da unidade\n\n1. Verificar pedidos.\n"
	put(t, root, reviewTestPlan, original)
	put(t, root, workflow.AuditPath, "# Auditoria original\n")
	if err := workflow.Prepare(root); err != nil {
		t.Fatal(err)
	}
	store, err := Open(root)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(store.Close)
	state, err := workflow.InspectState(root)
	if err != nil || state.Gate != workflow.ConstructionPlanGate {
		t.Fatalf("identificar plano para revisão: %v %+v", err, state)
	}
	return root, store, PlanReviewScope{Document: reviewTestPlan, Revision: state.GateRevision, Unit: state.GateUnit}, original
}

func readPlanFixture(t *testing.T, root, file string) string {
	t.Helper()
	data, err := os.ReadFile(filepath.Join(root, file))
	if err != nil {
		t.Fatal(err)
	}
	return string(data)
}

func TestConstructionPlanProposalCanBeAppliedBeforeAuthorization(t *testing.T) {
	ctx := t.Context()
	root, store, scope, original := planReviewFixture(t)
	stateBefore := readPlanFixture(t, root, statePath)
	codeBefore := readPlanFixture(t, root, "code/arquivo.go")
	progressBefore, err := Status(root)
	if err != nil || progressBefore.Boundary == nil || progressBefore.Boundary.Mode != "ready" {
		t.Fatalf("fronteira inicial: %+v %v", progressBefore.Boundary, err)
	}
	snapshot, err := SnapshotConstructionPlan(ctx, root, scope)
	if err != nil || string(snapshot) != original {
		t.Fatalf("cópia da revisão: %q %v", snapshot, err)
	}
	for _, invalid := range []PlanReviewScope{
		{Document: statePath, Revision: scope.Revision, Unit: scope.Unit},
		{Document: scope.Document, Revision: scope.Revision, Unit: "U2"},
		{Document: scope.Document, Revision: "antiga", Unit: scope.Unit},
	} {
		if _, err := SnapshotConstructionPlan(ctx, root, invalid); err == nil {
			t.Fatal("capturou um contexto diferente da revisão")
		}
	}
	proposal, err := NewPlanProposal(scope, snapshot, "# Plano revisado\n\n1. Verificar pedidos e devoluções.\n")
	if err != nil {
		t.Fatal(err)
	}
	if readPlanFixture(t, root, scope.Document) != original || readPlanFixture(t, root, workflow.AuditPath) != "# Auditoria original\n" {
		t.Fatal("propor alterou o projeto")
	}
	tampered := proposal
	tampered.Content += "mudança sem digest"
	if _, err := ApplyConstructionPlan(ctx, root, tampered); err == nil {
		t.Fatal("aplicou conteúdo divergente do digest")
	}
	receipt, err := ApplyConstructionPlan(ctx, root, proposal)
	if err != nil || receipt.Revision == scope.Revision {
		t.Fatalf("aplicação: %+v %v", receipt, err)
	}
	if readPlanFixture(t, root, scope.Document) != proposal.Content ||
		readPlanFixture(t, root, statePath) != stateBefore || readPlanFixture(t, root, "code/arquivo.go") != codeBefore {
		t.Fatal("a aplicação alterou arquivos fora do plano")
	}
	progress, err := Status(root)
	if err != nil || progress.Boundary == nil || progress.GateRevision != receipt.Revision || progress.Gate != workflow.ConstructionPlanGate ||
		progress.Boundary.Mode != "ready" || progress.Boundary.Revision != progressBefore.Boundary.Revision {
		t.Fatalf("aplicação alterou o gate ou a autorização: %+v %v", progress, err)
	}
	// Simulate a helper losing the completion after the plan and audit writes.
	if _, err := store.db.ExecContext(ctx, "UPDATE decisions SET state='pending' WHERE id=?", receipt.ID); err != nil {
		t.Fatal(err)
	}
	replay, err := ApplyConstructionPlan(ctx, root, proposal)
	if err != nil || replay != receipt ||
		strings.Count(readPlanFixture(t, root, workflow.AuditPath), "aidlc-plan-applied:"+receipt.ID) != 1 {
		t.Fatalf("segunda entrega duplicou a auditoria ou perdeu o recibo: %+v %v", replay, err)
	}
	if _, err := Decide(ctx, root, Decision{ID: "autorizar", Action: "authorize", Revision: progress.Boundary.Revision}); err != nil {
		t.Fatal(err)
	}
	obsolete := &Intent{ID: "aceite-antigo", Gate: workflow.ConstructionPlanGate, Revision: scope.Revision, Operation: "approve"}
	if err := store.AdmitTurn(ctx, true, obsolete, "Aprovo"); err == nil {
		t.Fatal("aprovou a revisão anterior")
	}
	if _, err := SnapshotConstructionPlan(ctx, root, PlanReviewScope{Document: scope.Document, Revision: receipt.Revision, Unit: scope.Unit}); err != nil {
		t.Fatal("a consulta também deve funcionar depois da autorização:", err)
	}
}

func TestConstructionPlanProposalPreservesExternalEditsAndUncertainApproval(t *testing.T) {
	ctx := t.Context()
	root, store, scope, original := planReviewFixture(t)
	proposal, err := NewPlanProposal(scope, []byte(original), "# Proposta não aplicada\n")
	if err != nil {
		t.Fatal(err)
	}
	put(t, root, scope.Document, "# Outra edição\n")
	if _, err := ApplyConstructionPlan(ctx, root, proposal); err == nil || readPlanFixture(t, root, scope.Document) != "# Outra edição\n" {
		t.Fatal("uma proposta obsoleta sobrescreveu outra edição")
	}
	put(t, root, scope.Document, original)
	progress, err := Status(root)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := Decide(ctx, root, Decision{ID: "autorizar", Action: "authorize", Revision: progress.Boundary.Revision}); err != nil {
		t.Fatal(err)
	}
	intent := &Intent{ID: "aceite-pendente", Gate: workflow.ConstructionPlanGate, Revision: scope.Revision, Operation: "approve"}
	if err := store.AdmitTurn(ctx, true, intent, "Aprovo"); err != nil {
		t.Fatal(err)
	}
	put(t, root, scope.Document, "# Edição após envio incerto\n")
	state, err := workflow.InspectState(root)
	if err != nil {
		t.Fatal(err)
	}
	scope.Revision = state.GateRevision
	snapshot, err := SnapshotConstructionPlan(ctx, root, scope)
	if err != nil {
		t.Fatal("a situação incerta não bloqueia a consulta:", err)
	}
	proposal, err = NewPlanProposal(scope, snapshot, "# Nova proposta bloqueada\n")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := ApplyConstructionPlan(ctx, root, proposal); err == nil || !strings.Contains(err.Error(), "aprovação iniciada") {
		t.Fatalf("uma edição externa não deve apagar a pendência anterior: %v", err)
	}
	if _, err := Decide(ctx, root, Decision{ID: "encerrar", Action: "exit", Revision: progress.Boundary.Revision}); err != nil {
		t.Fatal(err)
	}
	if _, err := SnapshotConstructionPlan(ctx, root, scope); err == nil {
		t.Fatal("abriu revisão de plano em um projeto encerrado")
	}
}
