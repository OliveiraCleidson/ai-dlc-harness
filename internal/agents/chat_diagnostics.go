package agents

import (
	"context"
	"errors"
	"strings"
	"sync"
	"time"
)

const chatTurnLimit = 5 * time.Minute

// ChatDiagnostic carries codes only. Provider messages and stderr are excluded from the wire record.
type ChatDiagnostic struct {
	Phase              string   `json:"phase,omitempty"`
	Cause              string   `json:"cause,omitempty"`
	RPCCode            *int     `json:"rpcCode,omitempty"`
	DeadlineMs         int64    `json:"deadlineMs,omitempty"`
	ProcessExit        *int     `json:"agentExit,omitempty"`
	ProcessSignal      *int     `json:"agentSignal,omitempty"`
	StderrHints        []string `json:"stderrHints,omitempty"`
	InvalidAgentFrames int      `json:"invalidAgentFrames,omitempty"`
}

type chatDiagnosticError struct {
	error
	data ChatDiagnostic
}

func (failure *chatDiagnosticError) Unwrap() error { return failure.error }

func diagnosticPhase(err error, phase string, connection *acpConnection) error {
	if err == nil {
		return nil
	}
	data := ChatDiagnostic{Phase: phase}
	if connection.stderr != nil {
		data.StderrHints = connection.stderr.hints()
	}
	return &chatDiagnosticError{err, data}
}

func DescribeChatFailure(err error) *ChatDiagnostic {
	var result ChatDiagnostic
	for failure := err; failure != nil; failure = errors.Unwrap(failure) {
		if diagnostic, ok := failure.(*chatDiagnosticError); ok {
			if diagnostic.data.Phase != "" {
				result.Phase = diagnostic.data.Phase
			}
			if diagnostic.data.Cause != "" {
				result.Cause = diagnostic.data.Cause
			}
			if diagnostic.data.ProcessExit != nil || diagnostic.data.ProcessSignal != nil {
				result.ProcessExit, result.ProcessSignal = diagnostic.data.ProcessExit, diagnostic.data.ProcessSignal
			}
			if diagnostic.data.StderrHints != nil {
				result.StderrHints = diagnostic.data.StderrHints
			}
			if diagnostic.data.InvalidAgentFrames != 0 {
				result.InvalidAgentFrames = diagnostic.data.InvalidAgentFrames
			}
		}
	}
	var rpc *rpcError
	switch {
	case errors.Is(err, ErrTurnTimeout):
		result.Cause, result.DeadlineMs = "turn_timeout", chatTurnLimit.Milliseconds()
	case errors.Is(err, ErrStopUnconfirmed):
		result.Cause = "stop_unconfirmed"
	case errors.Is(err, ErrResumeUnavailable):
		result.Cause = "resume_unavailable"
	case errors.Is(err, ErrProjectAccessUnavailable):
		result.Cause = "project_access_unavailable"
	case errors.Is(err, context.DeadlineExceeded):
		result.Cause = "rpc_timeout"
	case errors.As(err, &rpc):
		result.Cause = "rpc_error"
	case errors.Is(err, ErrAgentDisconnected) && result.Cause == "":
		result.Cause = "agent_disconnected"
	case result.Cause == "":
		result.Cause = "agent_error"
	}
	if rpc != nil || errors.As(err, &rpc) {
		result.RPCCode = &rpc.Code
	}
	return &result
}

// Keep just enough bytes between writes to recognize tokens split across chunks.
// Only the recognized hints survive beyond that window.
type agentStderr struct {
	mu   sync.Mutex
	tail string
	seen map[string]bool
}

var stderrHintTokens = []struct{ token, hint string }{
	{"authentication_error", "authentication"}, {"rate_limit_error", "rate_limit"},
	{"overloaded_error", "overloaded"}, {"econnreset", "network"},
	{"etimedout", "network"}, {"enotfound", "network"},
}

func (stderr *agentStderr) Write(data []byte) (int, error) {
	stderr.mu.Lock()
	defer stderr.mu.Unlock()
	chunk := strings.ToLower(stderr.tail + string(data))
	if stderr.seen == nil {
		stderr.seen = make(map[string]bool)
	}
	stderr.seen["present"] = true
	for _, entry := range stderrHintTokens {
		if strings.Contains(chunk, entry.token) {
			stderr.seen[entry.hint] = true
		}
	}
	stderr.tail = strings.Clone(chunk[max(0, len(chunk)-24):])
	return len(data), nil
}

func (stderr *agentStderr) hints() []string {
	stderr.mu.Lock()
	defer stderr.mu.Unlock()
	var result []string
	for _, hint := range []string{"present", "authentication", "rate_limit", "overloaded", "network"} {
		if stderr.seen[hint] {
			result = append(result, hint)
		}
	}
	return result
}
