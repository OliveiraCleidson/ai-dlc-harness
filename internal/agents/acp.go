package agents

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"sync"
	"syscall"
	"time"
)

type initializedAgent struct {
	ProtocolVersion int `json:"protocolVersion"`
	Capabilities    struct {
		LoadSession bool `json:"loadSession"`
		Prompt      struct {
			Image bool `json:"image"`
		} `json:"promptCapabilities"`
		Session struct {
			Resume *struct{} `json:"resume"`
		} `json:"sessionCapabilities"`
	} `json:"agentCapabilities"`
	AgentInfo struct {
		Version string `json:"version"`
	} `json:"agentInfo"`
}

type rpcError struct {
	Code    int    `json:"code"`
	Message string `json:"message"`
	native  bool
}

func (failure *rpcError) Error() string {
	if failure.native {
		return fmt.Sprintf("%s (Codex App Server %d)", failure.Message, failure.Code)
	}
	if failure.Code == -32000 {
		return "o agente exige autenticação. Faça login pela CLI e tente novamente"
	}
	return fmt.Sprintf("%s (ACP %d)", failure.Message, failure.Code)
}

type rpcMessage struct {
	JSONRPC string          `json:"jsonrpc,omitempty"`
	ID      json.RawMessage `json:"id,omitempty"`
	Method  string          `json:"method,omitempty"`
	Params  json.RawMessage `json:"params,omitempty"`
	Result  json.RawMessage `json:"result,omitempty"`
	Error   *rpcError       `json:"error,omitempty"`
}

type acpConnection struct {
	command           *exec.Cmd
	stdin             io.WriteCloser
	cancel            context.CancelFunc
	inbox             chan rpcMessage
	nextID            int
	native            bool
	nativeForms       bool
	readErr           error // read after inbox has closed
	invalidFrames     int   // read after inbox has closed
	stderr            *agentStderr
	waitOnce          sync.Once
	exited            chan struct{}
	artifactDir       string
	artifactWorkspace string
}

func startACP(parent context.Context, env []string, dir, executable string, arguments []string) (*acpConnection, error) {
	return startAgentRPC(parent, env, dir, executable, arguments, false)
}

const maxAgentFrame = 16 * 1024 * 1024

var ErrAgentDisconnected = errors.New("o agente encerrou a conexão")

func startAgentRPC(parent context.Context, env []string, dir, executable string, arguments []string, native bool) (*acpConnection, error) {
	ctx, cancel := context.WithCancel(parent)
	executable, arguments, env = restrictProjectAgent(parent, executable, arguments, env)
	command := exec.CommandContext(ctx, executable, arguments...)
	command.Dir = dir
	command.Env = env
	command.WaitDelay = 350 * time.Millisecond
	stderr := &agentStderr{}
	command.Stderr = stderr

	stdin, err := command.StdinPipe()
	if err != nil {
		cancel()
		return nil, err
	}
	stdout, err := command.StdoutPipe()
	if err != nil {
		stdin.Close()
		cancel()
		return nil, err
	}
	if err := command.Start(); err != nil {
		stdin.Close()
		stdout.Close()
		cancel()
		return nil, &chatDiagnosticError{err, ChatDiagnostic{Cause: "agent_start_failed"}}
	}

	connection := &acpConnection{command: command, stdin: stdin, cancel: cancel, inbox: make(chan rpcMessage, 4),
		native: native, stderr: stderr, exited: make(chan struct{})}
	go func() {
		defer close(connection.inbox)
		lines := bufio.NewScanner(stdout)
		lines.Buffer(make([]byte, 32*1024), maxAgentFrame)
		for lines.Scan() {
			var message rpcMessage
			if json.Unmarshal(lines.Bytes(), &message) != nil || (!native && message.JSONRPC != "2.0") {
				connection.invalidFrames++
				continue
			}
			select {
			case connection.inbox <- message:
			case <-ctx.Done():
				return
			}
		}
		connection.readErr = lines.Err()
	}()
	return connection, nil
}

func (connection *acpConnection) disconnected() error {
	cause, failure := "agent_output_closed", ErrAgentDisconnected
	if errors.Is(connection.readErr, bufio.ErrTooLong) {
		cause = "agent_frame_too_large"
		failure = fmt.Errorf("o evento do agente excedeu o limite de %d MiB do transporte", maxAgentFrame/(1024*1024))
	} else if connection.readErr != nil {
		cause = "agent_read_failed"
		failure = fmt.Errorf("%w ao ler eventos: %w", ErrAgentDisconnected, connection.readErr)
	}
	diagnostic := ChatDiagnostic{Cause: cause, InvalidAgentFrames: connection.invalidFrames}
	if connection.command != nil && connection.readErr == nil {
		connection.startWait()
		select {
		case <-connection.exited:
			if state := connection.command.ProcessState; state != nil {
				if status, ok := state.Sys().(syscall.WaitStatus); ok && status.Signaled() {
					signal := int(status.Signal())
					diagnostic.ProcessSignal = &signal
				} else {
					code := state.ExitCode()
					diagnostic.ProcessExit = &code
				}
			}
		case <-time.After(150 * time.Millisecond):
		}
	}
	if connection.stderr != nil {
		diagnostic.StderrHints = connection.stderr.hints()
	}
	return &chatDiagnosticError{failure, diagnostic}
}

func (connection *acpConnection) startWait() {
	connection.waitOnce.Do(func() {
		go func() {
			_ = connection.command.Wait()
			close(connection.exited)
		}()
	})
}

func (connection *acpConnection) close() {
	_ = connection.stdin.Close()
	connection.startWait()
	select {
	case <-connection.exited:
	case <-time.After(350 * time.Millisecond):
		connection.cancel()
		<-connection.exited
	}
	connection.cancel()
}

func (connection *acpConnection) request(method string, params any) (json.RawMessage, error) {
	parameters, err := json.Marshal(params)
	if err != nil {
		return nil, err
	}
	connection.nextID++
	id := json.RawMessage(fmt.Appendf(nil, "%d", connection.nextID))
	return id, connection.send(rpcMessage{ID: id, Method: method, Params: parameters})
}

func (connection *acpConnection) send(message rpcMessage) error {
	if !connection.native {
		message.JSONRPC = "2.0"
	}
	err := json.NewEncoder(connection.stdin).Encode(message)
	if errors.Is(err, syscall.EPIPE) || errors.Is(err, io.ErrClosedPipe) || errors.Is(err, os.ErrClosed) {
		return fmt.Errorf("%w ao enviar solicitação: %w", ErrAgentDisconnected, err)
	}
	return err
}

func (connection *acpConnection) replyUnhandled(message rpcMessage) error {
	if len(message.ID) == 0 {
		return nil
	}
	reply := rpcMessage{ID: message.ID}
	if message.Method == "session/request_permission" {
		reply.Result = json.RawMessage(`{"outcome":{"outcome":"cancelled"}}`)
	} else {
		reply.Error = &rpcError{Code: -32601, Message: "Method not found"}
	}
	return connection.send(reply)
}

func (connection *acpConnection) call(ctx context.Context, method string, params any, result any, notify func(rpcMessage) error) error {
	if err := ctx.Err(); err != nil {
		return err
	}
	stopTimeout := context.AfterFunc(ctx, func() { _ = connection.stdin.Close() })
	defer stopTimeout()
	return connection.exchange(ctx, method, params, result, notify)
}

func (connection *acpConnection) exchange(ctx context.Context, method string, params any, result any, notify func(rpcMessage) error) (failure error) {
	defer func() { failure = diagnosticPhase(failure, method, connection) }()
	if err := ctx.Err(); err != nil {
		return err
	}
	id, err := connection.request(method, params)
	if err != nil {
		return err
	}
	for {
		select {
		case <-ctx.Done():
			return ctx.Err()
		case message, ok := <-connection.inbox:
			if !ok {
				return connection.disconnected()
			}
			if message.Method != "" {
				if err := connection.replyUnhandled(message); err != nil {
					return err
				}
				if notify != nil {
					if err := notify(message); err != nil {
						return err
					}
				}
				continue
			}
			if string(message.ID) != string(id) {
				continue
			}
			if message.Error != nil {
				message.Error.native = connection.native
				return message.Error
			}
			if result == nil {
				return nil
			}
			return json.Unmarshal(message.Result, result)
		}
	}
}

func (connection *acpConnection) initialize(ctx context.Context) (initializedAgent, error) {
	var result initializedAgent
	capabilities := map[string]any{}
	if nativeACPForms() {
		capabilities["elicitation"] = map[string]any{"form": struct{}{}}
	}
	params := map[string]any{
		"protocolVersion": 1, "clientCapabilities": capabilities,
		"clientInfo": map[string]string{"name": "aidlc-interface", "version": "0.1.0"},
	}
	if err := connection.call(ctx, "initialize", params, &result, nil); err != nil {
		return result, err
	}
	if result.ProtocolVersion != 1 {
		return result, fmt.Errorf("versão ACP incompatível: %d", result.ProtocolVersion)
	}
	connection.nativeForms = nativeACPForms()
	return result, nil
}

func initialize(parent context.Context, env []string, executable string, arguments []string) (initializedAgent, bool) {
	ctx, cancel := context.WithTimeout(parent, 9*time.Second)
	defer cancel()
	connection, err := startACP(ctx, env, os.TempDir(), executable, arguments)
	if err != nil {
		return initializedAgent{}, false
	}
	defer connection.close()
	result, err := connection.initialize(ctx)
	return result, err == nil
}
