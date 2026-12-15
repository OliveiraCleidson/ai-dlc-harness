package workflow

import (
	"bytes"
	"encoding/json"
	"encoding/xml"
	"errors"
	"fmt"
	"io"
	"os"
	"path"
	"path/filepath"
	"slices"
	"strings"
	"unicode/utf8"
)

const (
	designDirectory = "aidlc-docs/inception/application-design"
	visualManifest  = designDirectory + "/visual-review.json"
	designDocument  = designDirectory + "/application-design.md"
	prototypeEntry  = designDirectory + "/prototype/index.html"
	visualFileLimit = 1 << 20
	diagramSkill    = skillsDir + "/excalidraw-diagrams/SKILL.md"
	wireframeSkill  = skillsDir + "/html-wireframes/SKILL.md"
)

type visualManifestData struct {
	Version      int      `json:"version"`
	Requirements []string `json:"requirements"`
	RequiresUI   *bool    `json:"requiresUI"`
	Reason       string   `json:"reason"`
	Diagrams     []string `json:"diagrams"`
	Prototype    string   `json:"prototype"`
}

type VisualReview struct {
	Revision  string            `json:"revision"`
	Diagrams  []string          `json:"diagrams,omitempty"`
	Prototype string            `json:"prototype,omitempty"`
	Approved  bool              `json:"approved,omitempty"`
	Files     map[string]string `json:"files"`
	Documents []string          `json:"documents,omitempty"`
}

func (review VisualReview) artifacts() []Artifact {
	items := []Artifact{{designDocument, "Design da aplicação", "Design da aplicação"}}
	if len(review.Documents) > 0 {
		items = nil
		for _, document := range review.Documents {
			items = append(items, Artifact{document, path.Base(document), "Design da aplicação"})
		}
	}
	for _, filename := range review.Diagrams {
		items = append(items, Artifact{filename, path.Base(filename), "Design da aplicação"})
	}
	if review.Prototype != "" {
		items = append(items, Artifact{review.Prototype, "Protótipo", "Design da aplicação"})
	}
	return items
}

func loadVisualReview(root *os.Root) (VisualReview, error) {
	var review VisualReview
	files := make(map[string]string)
	read := func(filename string) ([]byte, error) {
		data, _, err := readProjectRegular(root, filepath.FromSlash(filename), visualFileLimit)
		if err != nil {
			return nil, fmt.Errorf("ler %s: %w", filename, err)
		}
		files[filename] = digest(data)
		return data, nil
	}
	data, err := read(visualManifest)
	if err != nil {
		return review, err
	}
	var manifest visualManifestData
	decoder := json.NewDecoder(bytes.NewReader(data))
	decoder.DisallowUnknownFields()
	if decoder.Decode(&manifest) != nil || decoder.Decode(new(any)) != io.EOF ||
		manifest.Version != 1 || manifest.RequiresUI == nil || len(manifest.Requirements) == 0 ||
		strings.TrimSpace(manifest.Reason) == "" || len(manifest.Diagrams) > 12 {
		return review, errors.New("visual-review.json deve indicar requisitos, motivo, aplicabilidade de interface e artefatos válidos")
	}
	for _, requirement := range manifest.Requirements {
		if strings.TrimSpace(requirement) == "" {
			return review, errors.New("informe as referências dos requisitos revisados")
		}
	}
	if _, err := read(designDocument); err != nil {
		return review, err
	}
	for _, relative := range manifest.Diagrams {
		if path.Dir(relative) != "diagrams" || path.Ext(relative) != ".excalidraw" {
			return review, errors.New("os diagramas devem ser arquivos .excalidraw em diagrams/")
		}
		if _, err := projectPath(relative, false); err != nil {
			return review, err
		}
		filename := designDirectory + "/" + relative
		if slices.Contains(review.Diagrams, filename) {
			return review, errors.New("o manifesto repete um diagrama")
		}
		scene, err := read(filename)
		if err != nil {
			return review, err
		}
		if err := validateScene(scene); err != nil {
			return review, fmt.Errorf("%s: %w", filename, err)
		}
		review.Diagrams = append(review.Diagrams, filename)
	}
	if *manifest.RequiresUI {
		if manifest.Prototype != "prototype/index.html" {
			return review, errors.New("uma mudança de interface precisa do protótipo em prototype/index.html")
		}
		html, err := read(prototypeEntry)
		if err != nil {
			return review, err
		}
		if err := validatePrototype(html, func(name string) error {
			_, err := read(path.Dir(prototypeEntry) + "/" + name)
			return err
		}); err != nil {
			return review, err
		}
		if err := readPrototypeAssets(root, read); err != nil {
			return review, err
		}
		review.Prototype = prototypeEntry
	} else if manifest.Prototype != "" {
		return review, errors.New("o manifesto precisa indicar interface aplicável para incluir um protótipo")
	}
	return finalizeVisualReview(root, review, files)
}

func finalizeVisualReview(root *os.Root, review VisualReview, files map[string]string) (VisualReview, error) {
	snapshot, err := json.Marshal(files)
	if err != nil {
		return review, err
	}
	review.Revision = digest(snapshot)
	review.Files = files
	audit, _, err := readProjectRegular(root, AuditPath, visualFileLimit)
	if err == nil {
		for _, line := range strings.Split(string(audit), "\n") {
			if strings.TrimSpace(line) == "<!-- aidlc-design-approved:"+review.Revision+" -->" {
				review.Approved = true
				break
			}
		}
	}
	return review, nil
}

func loadAdoptedDesign(root *os.Root) (VisualReview, error) {
	var review VisualReview
	files := make(map[string]string)
	for _, name := range []string{"application-design.md", "components.md", "component-methods.md", "services.md", "component-dependency.md"} {
		filename := designDirectory + "/" + name
		data, err := adoptionRead(root, filename, visualFileLimit)
		if err != nil {
			return review, err
		}
		if len(data) == 0 {
			continue
		}
		review.Documents = append(review.Documents, filename)
		files[filename] = digest(data)
	}
	if len(review.Documents) == 0 {
		return review, errors.New("a revisão de design precisa de documentos históricos reconhecidos")
	}
	return finalizeVisualReview(root, review, files)
}

func staticPrototypeAsset(name string) bool {
	return slices.Contains([]string{".css", ".png", ".jpg", ".jpeg", ".gif", ".webp"}, strings.ToLower(path.Ext(name)))
}

func readPrototypeAssets(root *os.Root, read func(string) ([]byte, error)) error {
	directory := path.Dir(prototypeEntry)
	folder, err := root.Open(filepath.FromSlash(directory))
	if err != nil {
		return err
	}
	defer folder.Close()
	entries, err := folder.ReadDir(65)
	if err != nil && err != io.EOF {
		return err
	}
	if len(entries) > 64 {
		return errors.New("o protótipo excede o limite de 64 arquivos")
	}
	for _, entry := range entries {
		if staticPrototypeAsset(entry.Name()) {
			if _, err := read(directory + "/" + entry.Name()); err != nil {
				return err
			}
		}
	}
	return nil
}

// The viewer permits links in the current document. Checking targets also catches a broken
// journey before the user can record an approval. WebKit still enforces the content policy.
func validatePrototype(data []byte, readAsset func(string) error) error {
	if !utf8.Valid(data) {
		return errors.New("o protótipo deve usar HTML em UTF-8")
	}
	decoder := xml.NewDecoder(bytes.NewReader(data))
	decoder.Strict = false
	decoder.AutoClose = xml.HTMLAutoClose
	decoder.Entity = xml.HTMLEntity
	ids := make(map[string]bool)
	var links []string
	hasBody := false
	for {
		token, err := decoder.Token()
		if err == io.EOF {
			break
		}
		if err != nil {
			return errors.New("não foi possível ler a estrutura HTML do protótipo")
		}
		start, ok := token.(xml.StartElement)
		if !ok {
			continue
		}
		name := strings.ToLower(start.Name.Local)
		if name == "body" {
			hasBody = true
		}
		if slices.Contains([]string{"script", "iframe", "object", "embed", "base"}, name) {
			return errors.New("o protótipo aceita apenas conteúdo HTML estático")
		}
		for _, attr := range start.Attr {
			key := strings.ToLower(attr.Name.Local)
			switch {
			case key == "id":
				if attr.Value == "" || ids[attr.Value] {
					return errors.New("use identificadores únicos e preenchidos no protótipo")
				}
				ids[attr.Value] = true
			case (name == "a" || name == "area") && key == "href":
				target, ok := strings.CutPrefix(attr.Value, "#")
				if !ok || target == "" {
					return errors.New("links do protótipo devem apontar para uma seção do mesmo documento")
				}
				links = append(links, target)
			case key == "src" || name == "link" && key == "href":
				if path.Base(attr.Value) != attr.Value || !staticPrototypeAsset(attr.Value) {
					return errors.New("use apenas CSS e imagens estáticas na pasta do protótipo")
				}
				if err := readAsset(attr.Value); err != nil {
					return err
				}
			case strings.HasPrefix(key, "on"):
				return errors.New("o protótipo aceita apenas conteúdo HTML estático")
			}
		}
	}
	if !hasBody || len(ids) == 0 {
		return errors.New("adicione as telas do protótipo ao corpo do HTML com identificadores")
	}
	for _, target := range links {
		if !ids[target] {
			return fmt.Errorf("o destino #%s não existe no protótipo", target)
		}
	}
	return nil
}

func validateScene(data []byte) error {
	var scene struct {
		Type     string `json:"type"`
		Version  int    `json:"version"`
		Elements []struct {
			ID   string `json:"id"`
			Type string `json:"type"`
		} `json:"elements"`
		Files map[string]json.RawMessage `json:"files"`
	}
	if json.Unmarshal(data, &scene) != nil || scene.Type != "excalidraw" || scene.Version != 2 ||
		len(scene.Elements) == 0 || len(scene.Elements) > 2000 || len(scene.Files) != 0 {
		return errors.New("use uma cena Excalidraw v2 com formas e texto, até 2.000 elementos e sem anexos")
	}
	ids := make(map[string]bool, len(scene.Elements))
	for _, item := range scene.Elements {
		if item.ID == "" || ids[item.ID] || !slices.Contains([]string{"rectangle", "ellipse", "diamond", "text", "arrow", "line", "freedraw", "frame"}, item.Type) {
			return errors.New("a cena tem identificadores repetidos ou elementos incompatíveis com a prévia")
		}
		ids[item.ID] = true
	}
	return nil
}

func ReadProjectScene(workspace, relative string) (ProjectFile, error) {
	if strings.ToLower(filepath.Ext(relative)) != ".excalidraw" {
		return ProjectFile{}, errors.New("selecione um arquivo .excalidraw")
	}
	name, err := projectPath(relative, false)
	if err != nil {
		return ProjectFile{}, err
	}
	root, err := os.OpenRoot(workspace)
	if err != nil {
		return ProjectFile{}, err
	}
	defer root.Close()
	data, _, err := readProjectRegular(root, name, visualFileLimit)
	if err != nil {
		return ProjectFile{}, err
	}
	if err := validateScene(data); err != nil {
		return ProjectFile{}, err
	}
	return ProjectFile{Path: relative, MIMEType: "application/json", Data: data}, nil
}
