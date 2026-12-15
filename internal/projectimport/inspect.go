package projectimport

import (
	"context"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"strings"

	"aidlc/internal/workflow"
)

type Plan struct {
	Folder      string                    `json:"folder"`
	Kind        string                    `json:"kind"`
	State       workflow.State            `json:"state"`
	Evidence    []Evidence                `json:"evidence"`
	Changes     []workflow.AdoptionFile   `json:"changes"`
	Candidates  []workflow.StateCandidate `json:"candidates"`
	Git         *Git                      `json:"git,omitempty"`
	Issue       string                    `json:"issue,omitempty"`
	Mapping     string                    `json:"mapping,omitempty"`
	Fingerprint string                    `json:"fingerprint"`
	Recovery    *Receipt                  `json:"recovery,omitempty"`
}

type Evidence struct {
	Path   string `json:"path"`
	Digest string `json:"digest"`
}

func Inspect(ctx context.Context, folder, mapping string) (Plan, error) {
	plan, err := inspect(ctx, folder, mapping)
	if err != nil {
		return plan, err
	}
	if directory, storageErr := receiptFolder(plan.Folder); storageErr == nil {
		pending, receiptErr := readReceipt(directory)
		if receiptErr != nil {
			return plan, receiptErr
		}
		if pending != nil && !pending.Complete {
			plan.Recovery = pending
		}
	}
	return plan, nil
}

func inspect(ctx context.Context, folder, mapping string) (Plan, error) {
	absolute, err := filepath.Abs(folder)
	if err != nil {
		return Plan{}, err
	}
	folder, err = filepath.EvalSymlinks(absolute)
	if err != nil {
		return Plan{}, err
	}
	root, err := os.OpenRoot(folder)
	if err != nil {
		return Plan{}, err
	}
	defer root.Close()
	plan := Plan{Folder: folder, Kind: "plain", Mapping: mapping, Evidence: []Evidence{}, Changes: []workflow.AdoptionFile{}, Candidates: []workflow.StateCandidate{}}
	evidence, err := collectEvidence(ctx, root)
	if err != nil {
		return plan, err
	}
	plan.Evidence = evidence
	adoption, err := workflow.InspectAdoption(folder, mapping)
	if err != nil {
		return plan, err
	}
	plan.State, plan.Candidates, plan.Issue = adoption.State, adoption.Candidates, adoption.Issue
	if adoption.Candidates == nil {
		plan.Candidates = []workflow.StateCandidate{}
	}
	recognized := false
	for _, file := range evidence {
		if file.Path == workflow.AdoptionState || strings.HasPrefix(file.Path, "aidlc-docs/") ||
			strings.HasPrefix(file.Path, ".aidlc/") || file.Path == "aidlc-state.md" {
			recognized = true
			break
		}
	}
	switch {
	case adoption.Issue != "":
		plan.Kind = "ambiguous"
	case !recognized && adoption.State.Installed:
		plan.Kind = "compatible"
	case !recognized:
		plan.Kind = "plain"
	case adoption.State.Stale || adoption.State.Phase == "preparation" && !adoption.State.Installed:
		plan.Kind = "ambiguous"
		plan.Issue = "O andamento precisa de um documento de estado AI-DLC reconhecido."
	case len(adoption.Changes) == 0:
		plan.Kind = "compatible"
	default:
		plan.Kind = "adopt"
		plan.Changes = adoption.Changes
	}
	plan.Git, err = inspectGit(ctx, folder)
	if err != nil {
		if ctx.Err() != nil {
			return plan, err
		}
		plan.Issue = err.Error()
		if plan.Kind == "adopt" {
			plan.Kind = "ambiguous"
		}
	}
	if plan.Git != nil && plan.Kind == "adopt" {
		plan.Git.Conflicts = dirtyTargets(folder, *plan.Git, changePaths(plan.Changes))
	}
	signature, err := json.Marshal(plan)
	if err != nil {
		return plan, err
	}
	plan.Fingerprint = fmt.Sprintf("%x", sha256.Sum256(signature))
	return plan, nil
}

func collectEvidence(ctx context.Context, root *os.Root) ([]Evidence, error) {
	result := []Evidence{}
	var total int64
	add := func(name string) error {
		if err := ctx.Err(); err != nil {
			return err
		}
		info, err := root.Lstat(name)
		if errors.Is(err, fs.ErrNotExist) {
			return nil
		}
		if err != nil {
			return err
		}
		if !info.Mode().IsRegular() {
			return fmt.Errorf("o artefato %s precisa ser um arquivo regular dentro da pasta", name)
		}
		if info.Size() > 8<<20 || total+info.Size() > 32<<20 || len(result) >= 250 {
			return errors.New("os documentos da adoção excedem os limites da inspeção")
		}
		file, err := root.Open(name)
		if err != nil {
			return err
		}
		defer file.Close()
		actual, err := file.Stat()
		if err != nil || !os.SameFile(info, actual) {
			return errors.New("um documento mudou durante a inspeção")
		}
		hash := sha256.New()
		count, err := io.Copy(hash, io.LimitReader(file, info.Size()+1))
		if err != nil {
			return err
		}
		if count != info.Size() {
			return errors.New("um documento mudou durante a inspeção")
		}
		total += count
		result = append(result, Evidence{name, fmt.Sprintf("%x", hash.Sum(nil))})
		return nil
	}
	for _, name := range []string{"aidlc-state.md", "vision.md", "tech-env.md"} {
		if err := add(name); err != nil {
			return nil, err
		}
	}
	if info, err := root.Lstat(".aidlc"); err == nil {
		if !info.IsDir() {
			return nil, errors.New("a pasta .aidlc deve pertencer ao projeto")
		}
		if err := add(".aidlc/aidlc-state.md"); err != nil {
			return nil, err
		}
	} else if !errors.Is(err, fs.ErrNotExist) {
		return nil, err
	}
	err := fs.WalkDir(root.FS(), "aidlc-docs", func(name string, entry fs.DirEntry, err error) error {
		if errors.Is(err, fs.ErrNotExist) && name == "aidlc-docs" {
			return nil
		}
		if err != nil {
			return err
		}
		if strings.HasPrefix(entry.Name(), ".") {
			if entry.IsDir() {
				return fs.SkipDir
			}
			return nil
		}
		if !entry.IsDir() {
			return add(name)
		}
		return ctx.Err()
	})
	return result, err
}
