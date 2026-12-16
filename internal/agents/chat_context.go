package agents

import (
	"context"
	"encoding/json"
	"slices"
	"strings"
	"time"
)

type chatContextCategory struct {
	Name     string `json:"name"`
	Tokens   int64  `json:"tokens"`
	OnDemand bool   `json:"onDemand,omitempty"`
}

type chatContextUsage struct {
	Session    string                `json:"session"`
	Model      string                `json:"model,omitempty"`
	Revision   string                `json:"revision,omitempty"`
	Used       int64                 `json:"used"`
	Window     int64                 `json:"window"`
	Estimated  bool                  `json:"estimated,omitempty"`
	Categories []chatContextCategory `json:"categories,omitempty"`
}

type chatContextTracker struct {
	session string
	output  *json.Encoder
	latest  chatContextUsage
}

func (tracker *chatContextTracker) publish(usage chatContextUsage) error {
	usage.Session = tracker.session
	last := tracker.latest
	if usage.Model == last.Model && usage.Revision == last.Revision &&
		usage.Used == last.Used && usage.Window == last.Window && usage.Estimated == last.Estimated &&
		slices.Equal(usage.Categories, last.Categories) {
		return nil
	}
	tracker.latest = usage
	return tracker.output.Encode(ChatEvent{Kind: "contextUsage", ContextUsage: &usage})
}

func (tracker *chatContextTracker) clear(model string) error {
	if tracker.latest.Window == 0 && tracker.latest.Revision == "" {
		return nil
	}
	return tracker.publish(chatContextUsage{Model: model})
}

func (tracker *chatContextTracker) acp(data json.RawMessage, model string) error {
	var update struct {
		Used       *int64                `json:"used"`
		Size       int64                 `json:"size"`
		Categories []chatContextCategory `json:"categories"`
	}
	if json.Unmarshal(data, &update) != nil || update.Used == nil || *update.Used < 0 {
		return nil
	}
	if update.Size <= 0 {
		return tracker.clear(model)
	}
	categories := slices.DeleteFunc(update.Categories, func(value chatContextCategory) bool {
		return value.Tokens < 0 || len(value.Name) > 120 || strings.TrimSpace(value.Name) == ""
	})
	return tracker.publish(chatContextUsage{Model: model, Used: *update.Used, Window: update.Size,
		Estimated: true, Categories: categories[:min(len(categories), 40)]})
}

type codexContext struct {
	tracker         chatContextTracker
	thread          string
	turn            string
	model           string
	compaction      string
	compacting      bool
	unknownBoundary bool
}

func (state *codexContext) begin(model string) {
	state.turn, state.model, state.compaction = "", model, ""
	state.compacting, state.unknownBoundary = false, false
}

func (state *codexContext) resume(ctx context.Context, connection *acpConnection) string {
	check, cancel := context.WithTimeout(ctx, 2*time.Second)
	defer cancel()
	var latest struct {
		Data []struct {
			ID        string `json:"id"`
			Status    string `json:"status"`
			ItemsView string `json:"itemsView"`
			Items     []struct {
				ID   string `json:"id"`
				Type string `json:"type"`
			} `json:"items"`
		} `json:"data"`
	}
	params := map[string]any{"threadId": state.thread, "sortDirection": "desc", "limit": 1, "itemsView": "full"}
	// Context is supplemental. An older server can leave this request unanswered.
	if err := connection.exchange(check, "thread/turns/list", params, &latest, nil); err != nil || len(latest.Data) != 1 {
		return ""
	}
	turn := latest.Data[0]
	if turn.ID == "" || turn.Status != "completed" || turn.ItemsView != "full" {
		return ""
	}
	for _, item := range turn.Items {
		if item.Type == "contextCompaction" {
			if item.ID == "" {
				return ""
			}
			state.compaction = item.ID
		}
	}
	state.turn = turn.ID
	state.tracker.latest.Revision = turn.ID + "#" + state.compaction
	return state.tracker.latest.Revision
}

func (state *codexContext) handle(message rpcMessage) (bool, error) {
	switch message.Method {
	case "thread/tokenUsage/updated", "thread/compacted", "item/started", "item/completed":
	default:
		return false, nil
	}
	var frame struct {
		Thread string `json:"threadId"`
		Turn   string `json:"turnId"`
		Usage  struct {
			Window int64 `json:"modelContextWindow"`
			Last   struct {
				Used int64 `json:"totalTokens"`
			} `json:"last"`
		} `json:"tokenUsage"`
		Item struct {
			ID   string `json:"id"`
			Type string `json:"type"`
		} `json:"item"`
	}
	if json.Unmarshal(message.Params, &frame) != nil {
		return false, nil
	}
	isItem := message.Method == "item/started" || message.Method == "item/completed"
	if isItem && frame.Item.Type != "contextCompaction" {
		return false, nil
	}
	if frame.Thread != state.thread || frame.Turn == "" || frame.Turn != state.turn {
		return true, nil
	}
	switch message.Method {
	case "item/started":
		if frame.Item.ID != "" && state.compaction == frame.Item.ID {
			return true, nil
		}
		state.compaction = frame.Item.ID
		state.compacting = true
	case "item/completed":
		if !state.compacting && frame.Item.ID != "" && frame.Item.ID == state.compaction {
			return true, nil
		}
		state.compacting, state.unknownBoundary, state.compaction = false, frame.Item.ID == "", frame.Item.ID
	case "thread/compacted":
		// Older servers can report a compaction without identifying its item.
		if state.compaction != "" || state.unknownBoundary {
			return true, nil
		}
		state.unknownBoundary = true
	case "thread/tokenUsage/updated":
		if state.compacting || frame.Usage.Last.Used <= 0 {
			return true, nil
		}
		if frame.Usage.Window > 0 {
			revision := ""
			if !state.unknownBoundary {
				revision = frame.Turn + "#" + state.compaction
			}
			return true, state.tracker.publish(chatContextUsage{Model: state.model, Revision: revision,
				Used: frame.Usage.Last.Used, Window: frame.Usage.Window})
		}
	}
	return true, state.tracker.clear(state.model)
}
