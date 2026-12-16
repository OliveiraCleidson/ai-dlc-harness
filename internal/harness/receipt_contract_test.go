package harness

import (
	"encoding/json"
	"fmt"
	"strings"
	"testing"
)

func TestHistoricalConstructionReceiptIsNotReplayed(t *testing.T) {
	ctx := t.Context()
	root, store, scope, _ := planReviewFixture(t)
	progress, err := Status(root)
	if err != nil || progress.Boundary == nil {
		t.Fatalf("FA35 restore fixture: %+v, %v", progress, err)
	}
	_, err = Decide(ctx, root, Decision{ID: "authorize", Action: "authorize", Revision: progress.Boundary.Revision})
	if err != nil {
		t.Fatal(err)
	}

	intent := &Intent{ID: "receipt-v1", Gate: "construction-plan", Revision: scope.Revision, Operation: "approve"}
	const text = "Aprovo o plano"
	quoted := func(text string) string {
		data, err := json.Marshal(text)
		if err != nil {
			t.Fatal(err)
		}
		return string(data)
	}
	// Shape and key order from 81bf6fe, independent of the current turnReceipt encoder.
	payload := fmt.Sprintf(`{"Intent":{"id":"receipt-v1","gate":"construction-plan","revision":%s,"operation":"approve"},"Text":"Aprovo o plano","Document":%s,"Unit":%s}`,
		quoted(scope.Revision), quoted(scope.Document), quoted(scope.Unit))
	if _, err := store.db.Exec("INSERT INTO decisions VALUES(?,?,?,?,?)", intent.ID, "approve-construction-plan",
		scope.Revision, payload, "accepted"); err != nil {
		t.Fatal(err)
	}
	store.Close()

	for range 2 {
		reopened, err := Open(root)
		if err != nil {
			t.Fatal(err)
		}
		err = reopened.AdmitTurn(ctx, true, intent, text)
		if err == nil || !strings.Contains(err.Error(), "decisão já foi confirmada") {
			reopened.Close()
			t.Fatalf("FA35 / FA19 old receipt should be recognized and suppress replay: %v", err)
		}
		var count int
		err = reopened.db.QueryRow("SELECT count(*) FROM decisions WHERE id=? AND payload=? AND state='accepted'",
			intent.ID, payload).Scan(&count)
		reopened.Close()
		if err != nil || count != 1 {
			t.Fatalf("FA35 / FA19 historical receipt was changed or duplicated: count=%d, %v", count, err)
		}
	}
}
