package harness

import (
	"encoding/json"
	"errors"
	"io/fs"
	"path/filepath"
	"strings"
	"time"

	"aidlc/internal/projectlock"
	"aidlc/internal/workflow"
)

// Overview reads the process projection. It neither takes the turn lease nor
// writes to the project, so it can run while the agent works.
func Overview(root string) (workflow.Overview, error) {
	records, receipts, err := readReceipts(root)
	if err != nil {
		return workflow.Overview{}, err
	}
	return workflow.ReadOverview(root, records, receipts)
}

// readReceipts lists the accepted decisions as approvals and timeline events.
// Only the decision kind, gate, stage, unit, and dates leave the database.
func readReceipts(root string) ([]workflow.ApprovalRecord, []workflow.TimelineEvent, error) {
	absolute, err := filepath.Abs(root)
	if err != nil {
		return nil, nil, err
	}
	db, err := projectlock.OpenDatabaseReadOnly(absolute, "workflow.sqlite3")
	if errors.Is(err, fs.ErrNotExist) {
		return nil, nil, nil
	}
	if err != nil {
		return nil, nil, err
	}
	defer db.Close()
	var audited bool
	if err := db.QueryRow("SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE type='table' AND name='journey_decision_audit')").Scan(&audited); err != nil {
		return nil, nil, err
	}
	query := "SELECT kind, payload, '', '' FROM decisions WHERE state='accepted' ORDER BY rowid DESC LIMIT ?"
	if audited {
		query = `SELECT d.kind, d.payload, COALESCE(a.confirmed_at, a.requested_at, ''), COALESCE(a.requested_by, '')
FROM decisions d LEFT JOIN journey_decision_audit a ON a.decision_id=d.id
WHERE d.state='accepted' ORDER BY d.rowid DESC LIMIT ?`
	}
	rows, err := db.Query(query, maxApprovalRecords)
	if err != nil {
		return nil, nil, err
	}
	defer rows.Close()
	var records []workflow.ApprovalRecord
	var events []workflow.TimelineEvent
	for rows.Next() {
		var kind, payload, at, actor string
		if err := rows.Scan(&kind, &payload, &at, &actor); err != nil {
			return nil, nil, err
		}
		var receipt struct {
			Intent      *struct{ Gate string }
			Unit, Stage string
		}
		_ = json.Unmarshal([]byte(payload), &receipt)
		event, record, ok := receiptEvent(kind, receipt.Unit, receipt.Stage)
		if !ok {
			continue
		}
		if record != nil {
			records = append(records, *record)
		}
		if parsed, err := time.Parse(time.RFC3339Nano, at); err == nil {
			event.At = parsed.UTC().Format(time.RFC3339)
		}
		event.Actor = "person"
		if actor == "harness" {
			event.Actor = "harness"
		}
		events = append(events, event)
	}
	return records, events, rows.Err()
}

var lifecycleEvents = map[string]string{
	"authorize":           "Autorizou Construction",
	"exit":                "Encerrou com artefatos",
	"reopen":              "Reabriu o AI-DLC",
	AcceptProgressAction:  "Aceitou o andamento atual",
	"confirm-preparation": "Iniciou Inception",
	"start-preparation":   "Começou a preparação",
	"write-answers":       "Respondeu às perguntas",
}

// receiptEvent names a decision for the timeline. Approvals also count as
// approval records.
func receiptEvent(kind, unit, stage string) (workflow.TimelineEvent, *workflow.ApprovalRecord, bool) {
	event := workflow.TimelineEvent{Kind: kind, Unit: unit, Source: "receipt"}
	if title, ok := lifecycleEvents[kind]; ok {
		event.Title = title
		if kind == "write-answers" {
			event.Kind = "answer"
		}
		return event, nil, true
	}
	operation, gate, ok := strings.Cut(kind, "-")
	if !ok || operation != "approve" && operation != "adjust" {
		return event, nil, false
	}
	event.Kind = operation
	definition := workflow.StageOf(stage, gate)
	name := gate
	if definition != nil {
		event.Stage, name = definition.ID, definition.Title
	}
	if operation == "adjust" {
		event.Title = "Pediu ajustes em " + name
		return event, nil, true
	}
	event.Title = "Aprovou " + name
	if gate == workflow.ConstructionPlanGate {
		event.Title = "Aprovou o plano de geração de código"
	}
	return event, &workflow.ApprovalRecord{Gate: gate, Stage: stage, Unit: unit}, true
}
