package workflow

import (
	"bytes"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path"
	"strings"
)

const AdoptionState = stateSource
const adoptionDesignMarker = ".aidlc-interface/imported-design"

var adoptionSources = []string{"aidlc-state.md", ".aidlc/aidlc-state.md"}

type AdoptionFile struct {
	Path    string `json:"path"`
	Before  string `json:"before"`
	After   string `json:"after"`
	content []byte
}

type StateCandidate struct {
	Path   string `json:"path"`
	Phase  string `json:"phase"`
	Stage  string `json:"stage"`
	Digest string `json:"digest"`
}

type Adoption struct {
	State      State
	Candidates []StateCandidate
	Changes    []AdoptionFile
	Issue      string
}

// InspectAdoption reads the same state and resource contracts as the ordinary
// preparation path without creating a projection, database or workspace.
func InspectAdoption(workspace, mapping string) (Adoption, error) {
	result := Adoption{}
	root, err := os.OpenRoot(workspace)
	if err != nil {
		return result, err
	}
	defer root.Close()
	for _, candidate := range adoptionSources {
		data, err := adoptionRead(root, candidate, 256*1024)
		if err != nil || data == nil {
			continue
		}
		phase, stage, _ := readProgress(string(data))
		if phase != "unknown" {
			result.Candidates = append(result.Candidates, StateCandidate{candidate, phase, stage, digest(data)})
		}
	}
	stateFile, err := adoptionRead(root, stateSource, 256*1024)
	if err != nil {
		result.Issue = err.Error()
	}
	source := stateSource
	if mapping != "" {
		var found bool
		for _, candidate := range result.Candidates {
			if candidate.Path == mapping {
				found = true
				break
			}
		}
		if !found {
			return result, errors.New("selecione um estado AI-DLC reconhecido na prévia")
		}
		mapped, err := adoptionRead(root, mapping, 256*1024)
		if err != nil {
			return result, err
		}
		if stateFile != nil && !bytes.Equal(mapped, stateFile) {
			return result, errors.New("o estado canônico já existe e precisa ser preservado")
		}
		if result.Issue != "" {
			return result, errors.New(result.Issue)
		}
		if stateFile == nil {
			result.Changes = append(result.Changes, adoptionFile(stateSource, nil, mapped))
			stateFile = mapped
			source = mapping
		}
	}
	result.State, err = projectState(workspace, source, false)
	if err != nil {
		result.Issue = err.Error()
	}
	files, err := bundledFiles()
	if err != nil {
		return result, err
	}
	resources, err := planResources(root, files)
	if err != nil {
		result.Issue = err.Error()
		return result, nil
	}
	if !hasDocument(root, installRecord) && inApplicationDesign(result.State) &&
		!hasDocument(root, visualManifest) && awaitingReview(result.State.Stage+" "+result.State.Status) {
		if _, err := loadAdoptedDesign(root); err != nil {
			result.Issue = err.Error()
			return result, nil
		}
		if !hasDocument(root, adoptionDesignMarker) {
			result.Changes = append(result.Changes, adoptionFile(adoptionDesignMarker, nil, []byte("1\n")))
		}
	}
	for _, change := range resources {
		result.Changes = append(result.Changes, AdoptionFile{change.file.path, change.old, digest(change.file.data), change.file.data})
	}
	old, err := adoptionRead(root, stateProjection, 4096)
	if err != nil {
		result.Issue = err.Error()
		return result, nil
	}
	if old != nil && !bytes.HasPrefix(old, []byte(projectionHeader)) {
		result.Issue = "A projeção existente tem um formato diferente e foi preservada."
		return result, nil
	}
	if stateFile != nil && !result.State.Stale {
		data := stateProjectionBytes(result.State, digest(stateFile))
		if !bytes.Equal(old, data) {
			result.Changes = append(result.Changes, adoptionFile(stateProjection, old, data))
		}
	}
	return result, nil
}

func adoptionFile(name string, before, after []byte) AdoptionFile {
	return AdoptionFile{name, contentDigest(before), digest(after), after}
}

func checkProjectParents(root *os.Root, name string) error {
	prefix := ""
	for part := range strings.SplitSeq(path.Dir(name), "/") {
		if part == "." {
			continue
		}
		prefix = path.Join(prefix, part)
		info, err := root.Lstat(prefix)
		if errors.Is(err, fs.ErrNotExist) {
			return nil
		}
		if err != nil {
			return err
		}
		if !info.IsDir() {
			return fmt.Errorf("a pasta %s é indireta ou incompatível com a importação", prefix)
		}
	}
	return nil
}

func adoptionRead(root *os.Root, name string, limit int64) ([]byte, error) {
	if err := checkProjectParents(root, name); err != nil {
		return nil, err
	}
	data, _, err := readProjectRegular(root, name, limit)
	if errors.Is(err, fs.ErrNotExist) {
		return nil, nil
	}
	return data, err
}

// PublishAdoption accepts only the recomputed changes from InspectAdoption.
// Each write compares against the inspected content and is atomic per file.
func PublishAdoption(workspace string, changes []AdoptionFile) error {
	root, err := os.OpenRoot(workspace)
	if err != nil {
		return err
	}
	defer root.Close()
	for _, change := range changes {
		if change.content == nil || digest(change.content) != change.After {
			return errors.New("o conteúdo da adaptação não corresponde ao plano")
		}
		old, err := adoptionRead(root, change.Path, 2<<20)
		if err != nil {
			return err
		}
		current := contentDigest(old)
		if current == change.After {
			continue
		}
		if current != change.Before {
			return resourceConflict(change.Path)
		}
		if err := root.MkdirAll(path.Dir(change.Path), 0o755); err != nil {
			return err
		}
		if err := publish(root, change.Path, change.content, old != nil); err != nil {
			return err
		}
	}
	return nil
}
