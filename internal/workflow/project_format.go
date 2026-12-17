package workflow

import (
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path"
	"strings"
)

const (
	CurrentProjectFormat = 2
	ProjectManifest      = ".aidlc-interface/project.json"
	UpgradeJournal       = ".aidlc-interface/upgrade.pending.json"
)

var ErrUpgradePending = errors.New("há uma atualização pendente. Abra a revisão da atualização para continuar")

type ProjectFormat struct {
	Version int `json:"formatVersion"`
}

func ReadProjectFormat(workspace string) (ProjectFormat, error) {
	root, err := os.OpenRoot(workspace)
	if err != nil {
		return ProjectFormat{}, err
	}
	defer root.Close()
	data, err := adoptionRead(root, ProjectManifest, 4096)
	if err != nil || data == nil {
		return ProjectFormat{}, err
	}
	var format ProjectFormat
	if err := json.Unmarshal(data, &format); err != nil || format.Version < 1 {
		return ProjectFormat{}, errors.New("o manifesto de versão do projeto está inválido")
	}
	return format, nil
}

// CheckProjectWrites is also used after acquiring the project lease. Existing
// unversioned workspaces retain their legacy read and write contract.
func CheckProjectWrites(workspace string) error {
	format, err := ReadProjectFormat(workspace)
	if err != nil {
		return err
	}
	if format.Version > CurrentProjectFormat {
		return fmt.Errorf("o projeto usa o formato %d. Atualize o AI-DLC Harness para trabalhar nele", format.Version)
	}
	if format.Version == 1 {
		return errors.New("atualize o formato deste projeto para continuar")
	}
	root, err := os.OpenRoot(workspace)
	if err != nil {
		return err
	}
	defer root.Close()
	_, err = root.Lstat(UpgradeJournal)
	if err == nil {
		return ErrUpgradePending
	}
	if errors.Is(err, fs.ErrNotExist) {
		return nil
	}
	return err
}

func ProjectManifestChange(before []byte) AdoptionFile {
	data := fmt.Appendf(nil, "{\"formatVersion\": %d}\n", CurrentProjectFormat)
	return adoptionFile(ProjectManifest, before, data)
}

func initializeProjectManifest(root *os.Root) error {
	if _, err := root.Lstat(ProjectManifest); err == nil {
		return nil
	} else if !errors.Is(err, fs.ErrNotExist) {
		return err
	}
	change := ProjectManifestChange(nil)
	if err := checkProjectParents(root, change.Path); err != nil {
		return err
	}
	if err := root.MkdirAll(path.Dir(change.Path), 0o700); err != nil {
		return err
	}
	return publish(root, change.Path, change.content, false)
}

// PlanUpgradeResources can preserve a customized bundled skill in an adjacent
// user-owned directory before restoring the official version.
func PlanUpgradeResources(workspace, preserveSkill string) ([]AdoptionFile, error) {
	root, err := os.OpenRoot(workspace)
	if err != nil {
		return nil, err
	}
	defer root.Close()
	files, err := bundledFiles()
	if err != nil {
		return nil, err
	}
	var changes []AdoptionFile
	if preserveSkill != "" {
		if !upgradeSkill(preserveSkill) {
			return nil, errors.New("selecione uma skill incorporada para revisar")
		}
		destination := path.Join(".aidlc-interface/custom-skills", strings.TrimPrefix(preserveSkill, skillsDir+"/"))
		original, err := adoptionRead(root, preserveSkill, 64<<10)
		if err != nil || original == nil {
			return nil, errors.New("a skill personalizada precisa estar disponível para a cópia")
		}
		saved, err := adoptionRead(root, destination, 64<<10)
		if err != nil {
			return nil, err
		}
		for _, file := range files {
			if file.path == preserveSkill && digest(original) != digest(file.data) {
				if saved != nil && digest(saved) != digest(original) {
					return nil, resourceConflict(destination)
				}
				if saved == nil {
					changes = append(changes, adoptionFile(destination, nil, original))
				}
				break
			}
		}
	}
	planned, err := planResourceReplacement(root, files, preserveSkill)
	if err != nil {
		return nil, err
	}
	for _, change := range planned {
		changes = append(changes, adoptionFileWithDigest(change))
	}
	return changes, nil
}

func adoptionFileWithDigest(change preparedResource) AdoptionFile {
	return AdoptionFile{change.file.path, change.old, digest(change.file.data), change.file.data}
}

func UpgradeSkillConflict(err error) string {
	var conflict *conflictingResource
	if errors.As(err, &conflict) && upgradeSkill(conflict.path) {
		return conflict.path
	}
	return ""
}

func ReadUpgradeSkill(workspace, name string) ([]byte, error) {
	if !upgradeSkill(name) {
		return nil, errors.New("selecione uma skill incorporada para revisar")
	}
	root, err := os.OpenRoot(workspace)
	if err != nil {
		return nil, err
	}
	defer root.Close()
	return adoptionRead(root, name, 64<<10)
}

func upgradeSkill(name string) bool {
	switch name {
	case skillsDir + "/working-backwards/SKILL.md", skillsDir + "/tech-env/SKILL.md", diagramSkill, wireframeSkill:
		return true
	default:
		return false
	}
}
