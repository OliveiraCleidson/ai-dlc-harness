package agents

import (
	"encoding/json"
	"errors"
	"fmt"
	"runtime"
	"slices"
	"strings"
	"testing"
)

func TestChatDiagnosticsClassifyRPCAndTimeout(t *testing.T) {
	stderr := &agentStderr{}
	_, _ = stderr.Write([]byte("SECRET_SENTINEL rate_li"))
	_, _ = stderr.Write([]byte("mit_error ETIMEDOUT"))
	connection := &acpConnection{stderr: stderr}
	rpc := &rpcError{Code: -32041, Message: "PRIVATE_RPC_MESSAGE"}
	failure := fmt.Errorf("opening agent: %w", diagnosticPhase(rpc, "session/resume", connection))
	info := DescribeChatFailure(failure)
	if info.Cause != "rpc_error" || info.Phase != "session/resume" || info.RPCCode == nil || *info.RPCCode != rpc.Code ||
		!slices.Equal(info.StderrHints, []string{"present", "rate_limit", "network"}) {
		t.Fatalf("diagnostic: %+v", info)
	}
	data, err := json.Marshal(info)
	if err != nil || strings.Contains(string(data), "SECRET_SENTINEL") || strings.Contains(string(data), rpc.Message) {
		t.Fatalf("unexpected data in diagnostic: %s (%v)", data, err)
	}
	timeout := DescribeChatFailure(diagnosticPhase(ErrTurnTimeout, "turn/start", connection))
	if timeout.Cause != "turn_timeout" || timeout.Phase != "turn/start" || timeout.DeadlineMs != 300_000 {
		t.Fatalf("timeout diagnostic: %+v", timeout)
	}
}

func TestAgentExitDiagnosticReadsOnlyClassifiedStderr(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("fixture uses a POSIX shell")
	}
	for _, instance := range []struct {
		command string
		code    *int
		signal  *int
	}{
		{"exit 42", new(42), nil},
		{"kill -TERM $$", nil, new(15)},
	} {
		fixture := "printf '%s' 'SECRET_SENTINEL authentication_error' >&2; printf '%s\\n' 'INVALID_FRAME'; "
		connection, err := startACP(t.Context(), nil, t.TempDir(), "/bin/sh", []string{"-c", fixture + instance.command})
		if err != nil {
			t.Fatal(err)
		}
		for range connection.inbox {
		}
		failure := connection.disconnected()
		connection.close()
		info := DescribeChatFailure(failure)
		if !errors.Is(failure, ErrAgentDisconnected) || info.Cause != "agent_output_closed" || info.InvalidAgentFrames != 1 ||
			!equalExit(info.ProcessExit, instance.code) || !equalExit(info.ProcessSignal, instance.signal) ||
			!slices.Equal(info.StderrHints, []string{"present", "authentication"}) {
			t.Fatalf("expected classified process exit: %+v", info)
		}
	}
}

func equalExit(left, right *int) bool {
	return left == nil && right == nil || left != nil && right != nil && *left == *right
}
