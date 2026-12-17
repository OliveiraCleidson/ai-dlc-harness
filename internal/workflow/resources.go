package workflow

import (
	"bytes"
	"crypto/rand"
	"crypto/sha256"
	"embed"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path"
	"strings"
)

const (
	packageDir    = ".aidlc/aidlc-rules"
	skillsDir     = ".aidlc-interface/skills"
	coreFile      = packageDir + "/aws-aidlc-rules/core-workflow.md"
	installRecord = ".aidlc-interface/resources.json"
)

//go:embed assets/aws assets/aws-source.json assets/skills
var resources embed.FS

//go:embed resource-history.json
var resourceHistory []byte

type resourceFile struct {
	path string
	data []byte
}

type resourceVersion struct {
	Version string            `json:"version"`
	SHA256  map[string]string `json:"sha256"`
}

func (file resourceFile) documentation() bool {
	return path.Base(file.path) == "README.md"
}

func (file resourceFile) runtime() bool {
	return strings.HasSuffix(file.path, ".md") && !file.documentation()
}

func digest(data []byte) string {
	return fmt.Sprintf("%x", sha256.Sum256(data))
}

func bundledFiles() ([]resourceFile, error) {
	var files []resourceFile
	err := fs.WalkDir(resources, "assets", func(name string, item fs.DirEntry, err error) error {
		if err != nil || item.IsDir() {
			return err
		}
		var destination string
		switch {
		case strings.HasPrefix(name, "assets/aws/aidlc-rules/"):
			destination = path.Join(packageDir, strings.TrimPrefix(name, "assets/aws/aidlc-rules/"))
		case name == "assets/aws/LICENSE":
			destination = path.Join(packageDir, "LICENSE")
		case name == "assets/aws-source.json":
			destination = path.Join(packageDir, "source.json")
		case strings.HasPrefix(name, "assets/skills/"):
			destination = path.Join(skillsDir, strings.TrimPrefix(name, "assets/skills/"))
		}
		if destination == "" {
			return fmt.Errorf("recurso AI-DLC desconhecido: %s", name)
		}
		data, err := resources.ReadFile(name)
		if err != nil {
			return err
		}
		files = append(files, resourceFile{destination, data})
		return nil
	})
	return files, err
}

func Prepare(workspace string) error {
	return prepareWorkspace(workspace, false)
}

func Initialize(workspace string) error {
	return prepareWorkspace(workspace, true)
}

func prepareWorkspace(workspace string, initialize bool) error {
	if err := CheckProjectWrites(workspace); err != nil {
		return err
	}
	root, err := os.OpenRoot(workspace)
	if err != nil {
		return fmt.Errorf("abrir pasta do projeto: %w", err)
	}
	defer root.Close()
	files, err := bundledFiles()
	if err != nil {
		return err
	}
	if err := prepareResources(root, files); err != nil || !initialize {
		return err
	}
	if err := initializeLayout(root); err != nil {
		return err
	}
	// Existing workspaces acquire a manifest through a confirmed migration.
	if hasDocument(root, stateSource) || hasDocument(root, "aidlc-state.md") || hasDocument(root, ".aidlc/aidlc-state.md") {
		return nil
	}
	return initializeProjectManifest(root)
}

type preparedResource struct {
	file resourceFile
	old  string
}

func planResources(root *os.Root, files []resourceFile) ([]preparedResource, error) {
	return planResourceReplacement(root, files, "")
}

func planResourceReplacement(root *os.Root, files []resourceFile, preserve string) ([]preparedResource, error) {
	var known []resourceVersion
	if err := json.Unmarshal(resourceHistory, &known); err != nil {
		return nil, fmt.Errorf("ler revisões incorporadas: %w", err)
	}
	previous, err := readInstallRecord(root)
	if err != nil {
		return nil, err
	}
	var changes []preparedResource
	record := resourceVersion{SHA256: make(map[string]string, len(files))}
	for _, item := range files {
		if err := checkProjectParents(root, item.path); err != nil {
			return nil, err
		}
		old, err := resourceDigest(root, item.path)
		if item.documentation() && (err == nil && old != "" || errors.Is(err, errResourceConflict)) {
			continue
		}
		if err != nil {
			return nil, err
		}
		current := digest(item.data)
		if !item.documentation() {
			record.SHA256[item.path] = current
		}
		if old == current {
			continue
		}
		if old != "" && item.path != preserve {
			recognized := false
			for _, version := range known {
				if version.SHA256[item.path] == old {
					recognized = true
					break
				}
			}
			if !recognized {
				return nil, resourceConflict(item.path)
			}
		}
		changes = append(changes, preparedResource{item, old})
	}
	hashes, err := json.Marshal(record.SHA256)
	if err != nil {
		return nil, err
	}
	record.Version = digest(hashes)
	data, err := json.MarshalIndent(record, "", "  ")
	if err != nil {
		return nil, err
	}
	data = append(data, '\n')
	if !bytes.Equal(previous, data) {
		changes = append(changes, preparedResource{resourceFile{installRecord, data}, contentDigest(previous)})
	}
	return changes, nil
}

func prepareResources(root *os.Root, files []resourceFile) error {
	changes, err := planResources(root, files)
	if err != nil {
		return err
	}
	for _, change := range changes {
		item := change.file
		if err := checkProjectParents(root, item.path); err != nil {
			return err
		}
		if err := root.MkdirAll(path.Dir(item.path), 0o755); err != nil {
			return fmt.Errorf("preparar %s: %w", item.path, err)
		}
		actual, err := resourceDigest(root, item.path)
		if err != nil {
			return err
		}
		if actual == digest(item.data) || item.documentation() && actual != "" {
			continue
		}
		if actual != change.old {
			return resourceConflict(item.path)
		}
		err = publish(root, item.path, item.data, actual != "")
		if errors.Is(err, fs.ErrExist) {
			if match, checkErr := resourceMatches(root, item); match && checkErr == nil {
				continue
			}
		}
		if err != nil {
			return fmt.Errorf("preparar %s: %w", item.path, err)
		}
	}
	return nil
}

func contentDigest(data []byte) string {
	if data == nil {
		return ""
	}
	return digest(data)
}

func readInstallRecord(root *os.Root) ([]byte, error) {
	info, err := root.Lstat(installRecord)
	if errors.Is(err, fs.ErrNotExist) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	if !info.Mode().IsRegular() || info.Size() > 64*1024 {
		return nil, resourceConflict(installRecord)
	}
	data, err := root.ReadFile(installRecord)
	if err != nil {
		return nil, err
	}
	var previous resourceVersion
	if json.Unmarshal(data, &previous) != nil || len(previous.Version) != sha256.Size*2 || len(previous.SHA256) == 0 {
		return nil, resourceConflict(installRecord)
	}
	hashes, err := json.Marshal(previous.SHA256)
	if err != nil || previous.Version != digest(hashes) {
		return nil, resourceConflict(installRecord)
	}
	return data, nil
}

func resourceMatches(root *os.Root, item resourceFile) (bool, error) {
	content, err := resourceDigest(root, item.path)
	if err != nil || content == "" {
		return false, err
	}
	if content != digest(item.data) {
		return false, resourceConflict(item.path)
	}
	return true, nil
}

func runtimeResources(root *os.Root) (map[string]string, error) {
	files, err := bundledFiles()
	if err != nil {
		return nil, err
	}
	hashes := make(map[string]string, len(files))
	for _, item := range files {
		if !item.runtime() || item.path == diagramSkill || item.path == wireframeSkill {
			continue
		}
		match, err := resourceMatches(root, item)
		if err != nil {
			return nil, err
		}
		if !match {
			return nil, fmt.Errorf("prepare os recursos AI-DLC antes de abrir uma conversa: falta %s", item.path)
		}
		hashes[item.path] = digest(item.data)
	}
	return hashes, nil
}

func visualResources(root *os.Root) (map[string]string, error) {
	hashes := make(map[string]string, 2)
	for _, name := range []string{diagramSkill, wireframeSkill} {
		data, err := resources.ReadFile("assets/skills/" + strings.TrimPrefix(name, skillsDir+"/"))
		if err != nil {
			return nil, err
		}
		match, err := resourceMatches(root, resourceFile{name, data})
		if errors.Is(err, errResourceConflict) {
			return nil, nil
		}
		if err != nil || !match {
			return nil, err
		}
		hashes[name] = digest(data)
	}
	return hashes, nil
}

var errResourceConflict = errors.New("conflito com recurso do AI-DLC")

func resourceConflict(name string) error {
	return &conflictingResource{path: name}
}

type conflictingResource struct{ path string }

func (conflict *conflictingResource) Unwrap() error { return errResourceConflict }

func (conflict *conflictingResource) Error() string {
	return fmt.Sprintf("%v: o arquivo %s já existe com outro conteúdo e foi preservado", errResourceConflict, conflict.path)
}

func resourceDigest(root *os.Root, name string) (string, error) {
	info, err := root.Lstat(name)
	if errors.Is(err, fs.ErrNotExist) {
		return "", nil
	}
	if err != nil {
		return "", fmt.Errorf("acessar %s: %w", name, err)
	}
	if !info.Mode().IsRegular() || info.Size() > 2*1024*1024 {
		return "", resourceConflict(name)
	}
	data, err := root.ReadFile(name)
	if err != nil {
		return "", fmt.Errorf("acessar %s: %w", name, err)
	}
	return digest(data), nil
}

func publish(root *os.Root, destination string, data []byte, replace bool) error {
	temporary := path.Join(path.Dir(destination), ".aidlc-"+rand.Text())
	if err := root.WriteFile(temporary, data, 0o644); err != nil {
		_ = root.Remove(temporary)
		return err
	}
	defer root.Remove(temporary)
	if replace {
		return root.Rename(temporary, destination)
	}
	return root.Link(temporary, destination)
}
