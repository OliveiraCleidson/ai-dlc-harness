package projectimport

import (
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"net/url"
	"os"
	"path/filepath"
	"slices"
	"strings"

	"aidlc/internal/workflow"
	_ "modernc.org/sqlite"
)

type Request struct {
	ID          string `json:"id"`
	Fingerprint string `json:"fingerprint"`
	Mapping     string `json:"mapping,omitempty"`
	Strategy    string `json:"strategy"`
	Branch      string `json:"branch,omitempty"`
	Supersedes  string `json:"supersedes,omitempty"`
}

type Receipt struct {
	Request  Request  `json:"request"`
	Plan     Plan     `json:"plan"`
	Complete bool     `json:"complete"`
	Branch   string   `json:"branch,omitempty"`
	Applied  []string `json:"applied,omitempty"`
	Issue    string   `json:"issue,omitempty"`
}

func receiptFolder(folder string) (string, error) {
	config, err := os.UserConfigDir()
	if err != nil {
		return "", err
	}
	return filepath.Join(config, "AI DLC", "imports", scopeID(folder)), nil
}

func scopeID(value string) string { return fmt.Sprintf("%x", sha256.Sum256([]byte(value))) }

func readReceipt(directory string) (*Receipt, error) {
	file, err := os.Open(filepath.Join(directory, "receipt.json"))
	if errors.Is(err, fs.ErrNotExist) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	defer file.Close()
	var receipt Receipt
	err = json.NewDecoder(io.LimitReader(file, 1<<20)).Decode(&receipt)
	return &receipt, err
}

func saveReceipt(directory string, receipt Receipt) error {
	return persistReceipt(directory, "receipt.json", receipt)
}

func persistReceipt(directory, name string, receipt Receipt) error {
	if err := os.MkdirAll(directory, 0o700); err != nil {
		return err
	}
	file, err := os.CreateTemp(directory, "receipt-*.json")
	if err != nil {
		return err
	}
	defer os.Remove(file.Name())
	err = json.NewEncoder(file).Encode(receipt)
	if err == nil {
		err = file.Sync()
	}
	if closeErr := file.Close(); err == nil {
		err = closeErr
	}
	if err != nil {
		return err
	}
	return os.Rename(file.Name(), filepath.Join(directory, name))
}

func lock(ctx context.Context, directory, scope string) (func(), error) {
	parent := filepath.Dir(directory)
	if err := os.MkdirAll(parent, 0o700); err != nil {
		return nil, err
	}
	name := filepath.ToSlash(filepath.Join(parent, scopeID(scope)+".sqlite3"))
	if !strings.HasPrefix(name, "/") {
		name = "/" + name
	}
	address := url.URL{Scheme: "file", Path: name, RawQuery: "_pragma=busy_timeout(1200)&_txlock=immediate"}
	db, err := sql.Open("sqlite", address.String())
	if err != nil {
		return nil, err
	}
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		db.Close()
		return nil, errors.New("já há uma importação em andamento para este repositório")
	}
	return func() { _ = tx.Rollback(); _ = db.Close() }, nil
}

func Apply(ctx context.Context, folder string, request Request) (Receipt, error) {
	canonical, err := filepath.EvalSymlinks(folder)
	if err != nil {
		return Receipt{}, err
	}
	canonical, err = filepath.Abs(canonical)
	if err != nil {
		return Receipt{}, err
	}
	directory, err := receiptFolder(canonical)
	if err != nil {
		return Receipt{}, err
	}
	return apply(ctx, canonical, directory, request)
}

func apply(ctx context.Context, folder, directory string, request Request) (Receipt, error) {
	if request.ID == "" || len(request.ID) > 96 || request.Fingerprint == "" {
		return Receipt{}, errors.New("a importação exige uma prévia e uma confirmação identificada")
	}
	current, err := inspect(ctx, folder, request.Mapping)
	if err != nil {
		return Receipt{}, err
	}
	folder = current.Folder
	scope := folder
	if current.Git != nil {
		scope = current.Git.Root
	}
	release, err := lock(ctx, directory, scope)
	if err != nil {
		return Receipt{}, err
	}
	defer release()
	current, err = inspect(ctx, folder, request.Mapping)
	if err != nil {
		return Receipt{}, err
	}
	currentScope := folder
	if current.Git != nil {
		currentScope = current.Git.Root
	}
	if scope != currentScope {
		return Receipt{}, errors.New("a raiz Git mudou. Confira uma nova prévia")
	}
	saved, err := readReceipt(directory)
	if err != nil {
		return Receipt{}, err
	}
	receipt := Receipt{Request: request, Plan: current}
	if saved != nil && saved.Request.ID == request.ID {
		if saved.Request != request || saved.Plan.Folder != folder {
			return Receipt{}, errors.New("a confirmação pertence a outro plano de importação")
		}
		if saved.Complete {
			return *saved, nil
		}
		receipt = *saved
		if err := validateResume(receipt, current, folder); err != nil {
			return receipt, err
		}
	} else {
		replacing := saved != nil && !saved.Complete && request.Supersedes == saved.Request.ID
		if saved != nil && !saved.Complete && !replacing {
			return *saved, errors.New("retome a importação pendente antes de confirmar outro plano")
		}
		if current.Fingerprint != request.Fingerprint {
			return Receipt{}, errors.New("a pasta mudou depois da prévia. Atualize a inspeção antes de importar")
		}
		if current.Kind != "adopt" && !(replacing && current.Kind == "compatible") {
			return Receipt{}, errors.New("a pasta precisa de uma prévia de adaptação pronta para confirmação")
		}
		if current.Kind == "adopt" {
			if err := validateChoice(ctx, current, request); err != nil {
				return Receipt{}, err
			}
		}
		if saved != nil {
			if err := persistReceipt(directory, scopeID(saved.Request.ID)+".json", *saved); err != nil {
				return Receipt{}, err
			}
		}
		if current.Kind == "compatible" {
			receipt.Complete = true
			return receipt, saveReceipt(directory, receipt)
		}
		if request.Supersedes != "" && !replacing {
			err := errors.New("a tentativa anterior mudou. Atualize a prévia")
			return Receipt{}, err
		}
		if err := saveReceipt(directory, receipt); err != nil {
			return Receipt{}, err
		}
	}
	fail := func(cause error) (Receipt, error) {
		receipt.Issue = cause.Error()
		receipt.Applied = appliedPaths(folder, receipt.Plan.Changes)
		return receipt, saveReceipt(directory, receipt)
	}
	if request.Strategy == "branch" {
		if current.Git == nil {
			return fail(errors.New("a raiz Git original não está disponível"))
		}
		if current.Git.Branch != request.Branch {
			_, err := gitText(ctx, current.Git.Root, "switch", "--no-guess", "--create", request.Branch, current.Git.Head)
			if err != nil {
				return fail(fmt.Errorf("criar branch: %w", err))
			}
		}
		receipt.Branch = request.Branch
		if err := saveReceipt(directory, receipt); err != nil {
			return receipt, err
		}
	}
	// Re-read after the branch effect. Only the specific destinations from the
	// confirmation can be published, including on the first attempt.
	fresh, err := inspect(ctx, folder, request.Mapping)
	if err != nil {
		return fail(err)
	}
	if err = validateResume(receipt, fresh, folder); err != nil {
		return fail(err)
	}
	if err = workflow.PublishAdoption(folder, fresh.Changes); err != nil {
		return fail(err)
	}
	receipt.Applied = appliedPaths(folder, receipt.Plan.Changes)
	if len(receipt.Applied) != len(receipt.Plan.Changes) {
		return fail(errors.New("a verificação encontrou arquivos pendentes após aplicar o plano"))
	}
	verified, err := inspect(ctx, folder, request.Mapping)
	if err != nil || !verified.State.Installed || verified.State.Stale || len(verified.Changes) != 0 {
		if err == nil {
			err = errors.New("os recursos ou o estado ainda precisam de revisão")
		}
		return fail(err)
	}
	if err := validateResume(receipt, verified, folder); err != nil {
		return fail(err)
	}
	receipt.Complete = true
	receipt.Issue = ""
	return receipt, saveReceipt(directory, receipt)
}

func validateChoice(ctx context.Context, plan Plan, request Request) error {
	if plan.Git == nil {
		if request.Strategy != "local" || request.Branch != "" {
			return errors.New("selecione a adaptação local para esta pasta")
		}
		return nil
	}
	git := *plan.Git
	if git.Busy {
		return errors.New("conclua a operação Git em andamento antes de importar")
	}
	switch request.Strategy {
	case "branch":
		if git.Head == "" || len(git.Dirty) > 0 {
			return errors.New("a branch nova exige um commit base e um checkout limpo")
		}
		if request.Branch == "" || strings.HasPrefix(request.Branch, "-") || strings.HasPrefix(request.Branch, "@") {
			return errors.New("informe um nome de branch válido")
		}
		canonical, err := gitText(ctx, git.Root, "check-ref-format", "--branch", request.Branch)
		if err != nil || canonical != request.Branch {
			return errors.New("o nome da branch não é válido")
		}
		if _, err := gitText(ctx, git.Root, "show-ref", "--verify", "--quiet", "refs/heads/"+request.Branch); err == nil {
			return errors.New("já existe uma branch com esse nome. Escolha outro")
		}
	case "current":
		if git.Branch == "" || request.Branch != "" {
			return errors.New("escolha uma branch para importar a partir do commit destacado")
		}
		if len(git.Conflicts) != 0 {
			return errors.New("há alterações locais nos destinos da adaptação. Confira esses arquivos antes de continuar")
		}
	default:
		return errors.New("confirme como a importação deve usar o Git")
	}
	return nil
}

func changePaths(changes []workflow.AdoptionFile) []string {
	result := make([]string, 0, len(changes))
	for _, change := range changes {
		result = append(result, change.Path)
	}
	return result
}

func fileDigest(root *os.Root, name string) (string, error) {
	info, err := root.Lstat(name)
	if errors.Is(err, fs.ErrNotExist) {
		return "", nil
	}
	if err != nil {
		return "", err
	}
	if !info.Mode().IsRegular() || info.Size() > 2<<20 {
		return "", fmt.Errorf("o destino %s mudou de formato", name)
	}
	data, err := root.ReadFile(name)
	if err != nil {
		return "", err
	}
	return fmt.Sprintf("%x", sha256.Sum256(data)), nil
}

func appliedPaths(folder string, changes []workflow.AdoptionFile) []string {
	result := []string{}
	root, err := os.OpenRoot(folder)
	if err != nil {
		return result
	}
	defer root.Close()
	for _, change := range changes {
		if seen, err := fileDigest(root, change.Path); err == nil && seen == change.After {
			result = append(result, change.Path)
		}
	}
	return result
}

func validateResume(receipt Receipt, current Plan, folder string) error {
	if current.Kind != "adopt" && current.Kind != "compatible" {
		return fmt.Errorf("a pasta precisa de nova revisão: %s", current.Issue)
	}
	if current.Folder != receipt.Plan.Folder || current.Mapping != receipt.Plan.Mapping {
		return errors.New("a pasta ou o mapeamento mudou e precisa de uma nova revisão")
	}
	before, after := receipt.Plan.Git, current.Git
	applied := appliedPaths(folder, receipt.Plan.Changes)
	if before == nil && after != nil || before != nil && after == nil {
		return errors.New("o contexto Git mudou durante a importação")
	}
	if before != nil {
		if after.Root != before.Root || after.Head != before.Head || after.Busy ||
			(after.Branch != before.Branch && (receipt.Request.Strategy != "branch" || after.Branch != receipt.Request.Branch)) ||
			(receipt.Branch != "" && after.Branch != receipt.Branch) {
			return errors.New("a branch ou o commit base mudou durante a importação")
		}
		allowed := make(map[string]bool)
		for _, name := range applied {
			rel, _ := filepath.Rel(after.Root, filepath.Join(folder, filepath.FromSlash(name)))
			allowed[filepath.ToSlash(rel)] = true
		}
		dirty := dirtyPaths(after.Dirty)
		dirty = slices.DeleteFunc(dirty, func(name string) bool { return allowed[name] })
		if !slices.Equal(dirty, dirtyPaths(before.Dirty)) {
			return errors.New("as alterações locais do Git mudaram durante a importação")
		}
	}
	snapshot := make(map[string]string)
	for _, item := range receipt.Plan.Evidence {
		snapshot[item.Path] = item.Digest
	}
	for _, change := range receipt.Plan.Changes {
		if change.Path == workflow.AdoptionState && slices.Contains(applied, change.Path) {
			snapshot[change.Path] = change.After
		}
	}
	if len(snapshot) != len(current.Evidence) {
		return errors.New("as evidências do projeto mudaram durante a importação")
	}
	for _, item := range current.Evidence {
		if snapshot[item.Path] != item.Digest {
			return fmt.Errorf("o documento %s mudou durante a importação", item.Path)
		}
	}
	approved := make(map[string]workflow.AdoptionFile, len(receipt.Plan.Changes))
	for _, change := range receipt.Plan.Changes {
		approved[change.Path] = change
	}
	for _, change := range current.Changes {
		expected, ok := approved[change.Path]
		if !ok || expected.Before != change.Before || expected.After != change.After {
			return fmt.Errorf("a adaptação de %s mudou após a confirmação", change.Path)
		}
	}
	if len(applied)+len(current.Changes) != len(receipt.Plan.Changes) {
		return errors.New("um destino confirmado mudou durante a adaptação")
	}
	return nil
}
