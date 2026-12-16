package workflow

import (
	"context"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"mime"
	"os"
	"path/filepath"
	"slices"
	"strings"
)

var newProjectLayout = resourceFile{path: ".aidlc-interface/project-layout", data: []byte("1\n")}

func initializeLayout(root *os.Root) error {
	for _, name := range []string{"code", "docs", "tmp"} {
		if err := root.Mkdir(name, 0o755); err != nil && !errors.Is(err, fs.ErrExist) {
			return fmt.Errorf("criar pasta %s: %w", name, err)
		}
		info, err := root.Lstat(name)
		if err != nil {
			return fmt.Errorf("verificar pasta %s: %w", name, err)
		}
		if !info.IsDir() {
			return fmt.Errorf("%s precisa ser uma pasta dentro do projeto", name)
		}
	}
	if err := publish(root, "tmp/.gitignore", []byte("*\n"), false); err != nil && !errors.Is(err, fs.ErrExist) {
		return fmt.Errorf("configurar arquivos temporários: %w", err)
	}
	if err := publish(root, newProjectLayout.path, newProjectLayout.data, false); err != nil {
		if errors.Is(err, fs.ErrExist) {
			if match, checkErr := resourceMatches(root, newProjectLayout); match && checkErr == nil {
				return nil
			}
			return resourceConflict(newProjectLayout.path)
		}
		return fmt.Errorf("registrar estrutura do projeto: %w", err)
	}
	return nil
}

const (
	VisionPath        = "vision.md"
	EnvironmentPath   = "tech-env.md"
	QuestionsPath     = "aidlc-docs/inception/requirements/requirement-verification-questions.md"
	RequirementsPath  = "aidlc-docs/inception/requirements/requirements.md"
	AuditPath         = "aidlc-docs/audit.md"
	ExecutionPlanPath = "aidlc-docs/inception/plans/execution-plan.md"
	StoryPlanPath     = "aidlc-docs/inception/plans/story-generation-plan.md"
	DesignPlanPath    = "aidlc-docs/inception/plans/application-design-plan.md"
	UnitsPath         = "aidlc-docs/inception/application-design/unit-of-work.md"
	UnitsPlanPath     = "aidlc-docs/inception/plans/unit-of-work-plan.md"
)

type Artifact struct {
	Path  string `json:"path"`
	Title string `json:"title"`
	Group string `json:"group"`
}

func projectArtifacts(root *os.Root) []Artifact {
	var result []Artifact
	for _, entry := range []Artifact{
		{VisionPath, "Visão do projeto", "Entradas"},
		{EnvironmentPath, "Ambiente técnico", "Entradas"},
		{QuestionsPath, "Perguntas de requisitos", "Análise de requisitos"},
		{RequirementsPath, "Requisitos", "Análise de requisitos"},
		{"aidlc-docs/inception/user-stories/stories.md", "Histórias de usuário", "Planejamento"},
		{ExecutionPlanPath, "Plano do workflow", "Planejamento"},
		{StoryPlanPath, "Plano de histórias de usuário", "Planejamento"},
		{DesignPlanPath, "Plano de design da aplicação", "Planejamento"},
		{UnitsPath, "Unidades de trabalho", "Planejamento"},
		{UnitsPlanPath, "Plano de divisão em unidades", "Planejamento"},
		{stateSource, "Estado do AI-DLC", "Andamento"},
		{AuditPath, "Auditoria", "Andamento"},
	} {
		if info, err := root.Lstat(filepath.FromSlash(entry.Path)); err == nil && info.Mode().IsRegular() {
			result = append(result, entry)
		}
	}
	return result
}

type FileEntry struct {
	Path      string `json:"path"`
	Name      string `json:"name"`
	Directory bool   `json:"directory"`
}
type FilePage struct {
	Entries []FileEntry `json:"entries"`
	Next    int         `json:"next,omitempty"`
}
type ProjectFile struct {
	Path     string `json:"path"`
	MIMEType string `json:"mimeType"`
	Data     []byte `json:"data"`
}

func SearchProjectFiles(ctx context.Context, workspace, query string) ([]FileEntry, error) {
	root, err := os.OpenRoot(workspace)
	if err != nil {
		return nil, err
	}
	defer root.Close()
	query = strings.ToLower(strings.TrimSpace(query))
	matches := []FileEntry{}
	directories := []string{"."}
	remaining := 20000
	for len(directories) != 0 && remaining > 0 {
		if err := ctx.Err(); err != nil {
			return nil, err
		}
		var directory string
		directory, directories = directories[0], directories[1:]
		file, err := root.Open(directory)
		if err != nil {
			if directory == "." {
				return nil, err
			}
			continue // A directory can disappear while the picker is loading.
		}
		for remaining > 0 && ctx.Err() == nil {
			entries, readErr := file.ReadDir(min(remaining, 200))
			remaining -= len(entries)
			for _, entry := range entries {
				if entry.Type()&fs.ModeSymlink != 0 || (!entry.IsDir() && !entry.Type().IsRegular()) {
					continue
				}
				path := filepath.ToSlash(filepath.Join(directory, entry.Name()))
				if _, err := projectPath(path, false); err != nil {
					continue
				}
				if entry.IsDir() && (entry.Name() == "node_modules" || entry.Name() == ".build") {
					continue
				}
				if entry.IsDir() {
					directories = append(directories, path)
				}
				if strings.Contains(strings.ToLower(path), query) {
					matches = append(matches, FileEntry{path, entry.Name(), entry.IsDir()})
				}
			}
			if readErr != nil {
				break
			}
		}
		file.Close()
	}
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	slices.SortFunc(matches, func(a, b FileEntry) int {
		aPrefix := strings.HasPrefix(strings.ToLower(a.Name), query)
		bPrefix := strings.HasPrefix(strings.ToLower(b.Name), query)
		if aPrefix != bPrefix {
			if aPrefix {
				return -1
			}
			return 1
		}
		return strings.Compare(strings.ToLower(a.Path), strings.ToLower(b.Path))
	})
	return matches[:min(len(matches), 20)], nil
}

func ValidateProjectReferences(workspace string, paths []string) error {
	if len(paths) == 0 {
		return nil
	}
	if len(paths) > 20 {
		return errors.New("use até 20 referências em uma mensagem")
	}
	root, err := os.OpenRoot(workspace)
	if err != nil {
		return err
	}
	defer root.Close()
	for _, path := range paths {
		name, err := projectPath(path, false)
		if err != nil {
			return err
		}
		for location := name; location != "."; location = filepath.Dir(location) {
			info, err := root.Lstat(location)
			if err != nil || info.Mode()&os.ModeSymlink != 0 || !info.IsDir() && !info.Mode().IsRegular() {
				return fmt.Errorf("referência indisponível no projeto: %s", path)
			}
		}
	}
	return nil
}

// The wire format always takes a relative slash-separated project path.
func projectPath(name string, allowRoot bool) (string, error) {
	if name == "." && allowRoot {
		return ".", nil
	}
	if name == "" || strings.ContainsAny(name, "\\:\x00") {
		return "", errors.New("caminho de projeto inválido")
	}
	for component := range strings.SplitSeq(name, "/") {
		if component == "" || component == "." || component == ".." || strings.EqualFold(component, ".git") {
			return "", errors.New("caminho fora dos arquivos do projeto")
		}
	}
	if name = filepath.FromSlash(name); !filepath.IsLocal(name) {
		return "", errors.New("caminho fora dos arquivos do projeto")
	}
	return name, nil
}

func ProjectFiles(workspace, directory string, offset int) (FilePage, error) {
	page := FilePage{Entries: []FileEntry{}}
	name, err := projectPath(directory, true)
	if err != nil || offset < 0 {
		return page, errors.New("pasta ou página inválida")
	}
	root, err := os.OpenRoot(workspace)
	if err != nil {
		return page, err
	}
	defer root.Close()
	file, err := root.Open(name)
	if err != nil {
		return page, err
	}
	defer file.Close()
	const batchSize = 200
	const maxEntries = 10000
	var entries []FileEntry
	for {
		batch, readErr := file.ReadDir(batchSize)
		for _, item := range batch {
			if strings.EqualFold(item.Name(), ".git") || item.Type()&os.ModeSymlink != 0 ||
				(!item.IsDir() && !item.Type().IsRegular()) {
				continue
			}
			relative := filepath.ToSlash(filepath.Join(name, item.Name()))
			if _, err := projectPath(relative, false); err != nil {
				continue
			}
			entries = append(entries, FileEntry{relative, item.Name(), item.IsDir()})
			if len(entries) > maxEntries {
				return page, errors.New("esta pasta tem mais de 10.000 itens; use o Finder para consultá-la")
			}
		}
		if errors.Is(readErr, io.EOF) {
			break
		}
		if readErr != nil {
			return page, readErr
		}
	}
	slices.SortFunc(entries, func(a, b FileEntry) int {
		if a.Directory != b.Directory {
			if a.Directory {
				return -1
			}
			return 1
		}
		if cmp := strings.Compare(strings.ToLower(a.Name), strings.ToLower(b.Name)); cmp != 0 {
			return cmp
		}
		return strings.Compare(a.Name, b.Name)
	})
	if offset >= len(entries) {
		return page, nil
	}
	end := min(offset+batchSize, len(entries))
	page.Entries = entries[offset:end]
	if end < len(entries) {
		page.Next = end
	}
	return page, nil
}

func ReadProjectFile(workspace, relative string) (ProjectFile, error) {
	var result ProjectFile
	name, err := projectPath(relative, false)
	if err != nil {
		return result, err
	}
	root, err := os.OpenRoot(workspace)
	if err != nil {
		return result, err
	}
	defer root.Close()
	ext := strings.ToLower(filepath.Ext(name))
	mediaType := mime.TypeByExtension(ext)
	maximum := int64(1024 * 1024)
	switch ext {
	case ".png", ".jpg", ".jpeg", ".gif", ".webp", ".pdf":
		maximum = 8 * 1024 * 1024
	case ".html", ".htm":
		mediaType = "text/html; charset=utf-8"
	case ".css":
		mediaType = "text/css; charset=utf-8"
	}
	data, _, err := readProjectRegular(root, name, maximum)
	if err != nil {
		return result, err
	}
	return ProjectFile{relative, mediaType, data}, nil
}

// PreviewProjectText returns a bounded text file for inert presentation in a conversation.
func PreviewProjectText(workspace, relative string) (ProjectFile, error) {
	name, err := projectPath(relative, false)
	if err != nil {
		return ProjectFile{}, err
	}
	ext := strings.ToLower(filepath.Ext(name))
	switch ext {
	case ".md", ".markdown", ".txt", ".html", ".htm", ".mmd", ".mermaid", ".excalidraw", ".json", ".yaml", ".yml":
	default:
		return ProjectFile{}, errors.New("tipo de arquivo sem prévia de texto")
	}
	root, err := os.OpenRoot(workspace)
	if err != nil {
		return ProjectFile{}, err
	}
	defer root.Close()
	data, _, err := readProjectRegular(root, name, 16*1024)
	if err != nil {
		return ProjectFile{}, err
	}
	return ProjectFile{relative, "text/plain; charset=utf-8", data}, nil
}

func readProjectRegular(root *os.Root, name string, maximum int64) ([]byte, os.FileMode, error) {
	initial, err := root.Lstat(name)
	if err != nil {
		return nil, 0, err
	}
	if !initial.Mode().IsRegular() {
		return nil, 0, errors.New("documento indisponível para leitura")
	}
	if initial.Size() > maximum {
		return nil, 0, errors.New("arquivo excede o limite da prévia")
	}
	file, err := root.Open(name)
	if err != nil {
		return nil, 0, err
	}
	defer file.Close()
	actual, err := file.Stat()
	if err != nil {
		return nil, 0, err
	}
	if !actual.Mode().IsRegular() || !os.SameFile(initial, actual) {
		return nil, 0, errors.New("o arquivo mudou durante a abertura")
	}
	data, err := io.ReadAll(io.LimitReader(file, maximum+1))
	if int64(len(data)) > maximum {
		return nil, 0, errors.New("arquivo excede o limite da prévia")
	}
	if err != nil {
		return nil, 0, fmt.Errorf("ler arquivo: %w", err)
	}
	return data, actual.Mode().Perm(), nil
}
