package workflow

import (
	"errors"
	"io"
	"os"
	"path"
	"slices"
	"strings"
)

const (
	ReverseEngineeringPath = "aidlc-docs/inception/reverse-engineering/business-overview.md"
	StoriesPath            = "aidlc-docs/inception/user-stories/stories.md"
	PersonasPath           = "aidlc-docs/inception/user-stories/personas.md"
	ApplicationDesignPath  = "aidlc-docs/inception/application-design/application-design.md"
	UnitDependenciesPath   = "aidlc-docs/inception/application-design/unit-of-work-dependency.md"
	UnitStoryMapPath       = "aidlc-docs/inception/application-design/unit-of-work-story-map.md"

	reverseEngineeringFolder = "aidlc-docs/inception/reverse-engineering"
	applicationDesignFolder  = "aidlc-docs/inception/application-design"
	maxReviewDocument        = 1024 * 1024
	maxReviewFolder          = 128
)

const missingReviewDocument = "O documento da etapa ainda precisa ser disponibilizado para revisão."

// documentReview is the set of documents one approval covers. The revision
// changes when any of them changes.
type documentReview struct {
	main      string
	documents []string
	revision  string
	issue     string
}

// reviewDocuments resolves the documents of an Inception stop whose revision
// covers a set of files. It never returns a revision without the main document.
func reviewDocuments(root *os.Root, state State, gate string) documentReview {
	situation := state.Stage + " " + state.Status
	part := stagePart(situation)
	var review documentReview
	switch gate {
	case ReverseEngineeringGate:
		review.main = ReverseEngineeringPath
		review.documents = markdownIn(root, reverseEngineeringFolder, func(name string) bool {
			return !strings.Contains(name, "timestamp")
		})
	case StoriesGate:
		if part == 0 && hasDocument(root, StoriesPath) {
			part = 2
		}
		if part == 2 {
			review.main, review.documents = StoriesPath, existing(root, StoriesPath, PersonasPath)
		} else {
			review.main, review.documents = StoryPlanPath, existing(root, StoryPlanPath)
		}
	case "design":
		review.main = ApplicationDesignPath
		review.documents = markdownIn(root, applicationDesignFolder, func(name string) bool {
			return !strings.HasPrefix(name, "unit-of-work")
		})
	case "units":
		if part == 0 && hasDocument(root, UnitsPath) {
			part = 2
		}
		if part != 2 {
			// Keep the revision of plans already under review.
			review.main, review.documents = UnitsPlanPath, existing(root, UnitsPlanPath)
			if data, _, err := readProjectRegular(root, UnitsPlanPath, maxReviewDocument); err == nil {
				review.revision = digest(data)
			} else {
				review.issue = missingReviewDocument
			}
			return review
		}
		review.main, review.documents = UnitsPath, existing(root, UnitsPath, UnitDependenciesPath, UnitStoryMapPath)
	default:
		review.issue = missingReviewDocument
		return review
	}
	if !slices.Contains(review.documents, review.main) {
		review.issue = missingReviewDocument
		return review
	}
	revision, err := setRevision(root, gate, review.documents)
	if err != nil {
		review.issue = missingReviewDocument
		return review
	}
	review.revision = revision
	return review
}

func existing(root *os.Root, names ...string) []string {
	var found []string
	for _, name := range names {
		if hasDocument(root, name) {
			found = append(found, name)
		}
	}
	return found
}

// markdownIn lists the regular Markdown files directly inside folder.
func markdownIn(root *os.Root, folder string, keep func(string) bool) []string {
	if err := checkProjectParents(root, folder+"/entry"); err != nil {
		return nil
	}
	directory, err := root.Open(folder)
	if err != nil {
		return nil
	}
	defer directory.Close()
	entries, err := directory.ReadDir(maxReviewFolder + 1)
	if err != nil && !errors.Is(err, io.EOF) || len(entries) > maxReviewFolder {
		return nil
	}
	var names []string
	for _, entry := range entries {
		name := entry.Name()
		if entry.Type().IsRegular() && strings.HasSuffix(strings.ToLower(name), ".md") && !strings.HasPrefix(name, ".") && keep(name) {
			names = append(names, path.Join(folder, name))
		}
	}
	slices.Sort(names)
	return names
}

func setRevision(root *os.Root, gate string, documents []string) (string, error) {
	var manifest strings.Builder
	manifest.WriteString(gate)
	for _, name := range documents {
		data, _, err := readProjectRegular(root, name, maxReviewDocument)
		if err != nil {
			return "", err
		}
		manifest.WriteString("\x00" + name + "\x00" + digest(data))
	}
	return digest([]byte(manifest.String())), nil
}

func applyDocumentReview(root *os.Root, state *State) {
	review := reviewDocuments(root, *state, state.Gate)
	state.GateDocument, state.reviewDocuments = review.main, review.documents
	if review.issue != "" {
		state.GateIssue = review.issue
		return
	}
	state.GateRevision = review.revision
	for _, name := range review.documents {
		if !slices.ContainsFunc(state.Artifacts, func(artifact Artifact) bool { return artifact.Path == name }) {
			state.Artifacts = append(state.Artifacts, Artifact{name, path.Base(name), "Revisão atual"})
		}
	}
}

const (
	constructionFolder     = "aidlc-docs/construction"
	BuildAndTestPath       = "aidlc-docs/construction/build-and-test/build-and-test-summary.md"
	sharedInfrastructure   = "aidlc-docs/construction/shared-infrastructure.md"
	CodeGate               = "code"
	buildAndTestFolderName = "build-and-test"
)

// Main document of each unit-scoped design stop, inside construction/{unit}/{stage}/.
var unitStopDocuments = map[string]string{
	"functional-design":     "business-logic-model.md",
	"nfr-requirements":      "nfr-requirements.md",
	"nfr-design":            "nfr-design-patterns.md",
	"infrastructure-design": "infrastructure-design.md",
}

var codeExecution = []string{"part 2", "parte 2", "code review", "revisão do código", "generation complete", "geração concluída"}

// constructionStop finds the Construction approval stop described by the state,
// other than the code generation plan, which keeps its own reader.
func constructionStop(state State) string {
	situation := strings.ToLower(state.Stage + " " + state.Status)
	if state.Stale || state.Phase != "construction" ||
		!awaitingReview(situation) && !strings.Contains(situation, "awaiting code review") {
		return ""
	}
	definition := matchStage(state.Stage)
	if definition == nil {
		return ""
	}
	switch definition.ID {
	case "functional-design", "nfr-requirements", "nfr-design", "infrastructure-design", "build-and-test":
		return definition.Gate
	case "code-generation":
		situation = strings.NewReplacer("-", " ", "_", " ").Replace(situation)
		for _, marker := range codeExecution {
			if strings.Contains(situation, marker) {
				return CodeGate
			}
		}
	}
	return ""
}

// unitFolder locates construction/{unit} with the rule used for code plans:
// exactly one candidate, or none.
func unitFolder(root *os.Root, markdown string) (string, error) {
	unitName, shortName, unitCode := unitPlanNames(currentUnit(markdown))
	if unitName == "" {
		return "", errors.New("Identifique a unidade atual no estado do AI-DLC para localizar seus documentos.")
	}
	if err := checkProjectParents(root, constructionFolder+"/entry"); err != nil {
		return "", err
	}
	directory, err := root.Open(constructionFolder)
	if err != nil {
		return "", errors.New(missingReviewDocument)
	}
	defer directory.Close()
	entries, err := directory.ReadDir(maxReviewFolder + 1)
	if err != nil && !errors.Is(err, io.EOF) || len(entries) > maxReviewFolder {
		return "", errors.New("Não foi possível identificar a pasta da unidade atual.")
	}
	selected := ""
	for _, entry := range entries {
		stem := strings.ToLower(entry.Name())
		if !entry.IsDir() || stem == "plans" || stem == buildAndTestFolderName {
			continue
		}
		matchesCode := unitCode != "" && (stem == unitCode || strings.HasPrefix(stem, unitCode+"-"))
		if stem != unitName && stem != shortName && !matchesCode {
			continue
		}
		if selected != "" {
			return "", errors.New("Há mais de uma pasta possível para a unidade atual. Confira a unidade no estado do AI-DLC.")
		}
		selected = path.Join(constructionFolder, entry.Name())
	}
	if selected == "" {
		return "", errors.New(missingReviewDocument)
	}
	return selected, nil
}

// constructionDocuments resolves the documents and revision of a Construction stop.
func constructionDocuments(root *os.Root, gate, markdown string) documentReview {
	var review documentReview
	all := func(string) bool { return true }
	if gate == "build-and-test" {
		review.main = BuildAndTestPath
		review.documents = markdownIn(root, path.Dir(BuildAndTestPath), all)
	} else {
		folder, err := unitFolder(root, markdown)
		switch {
		case gate == CodeGate:
			// Summaries come first. Without them the approved plan is the document under review.
			if err == nil {
				review.documents = markdownIn(root, folder+"/code", all)
			}
			if len(review.documents) > 0 {
				review.main = review.documents[0]
			}
			if plan, _, planErr := constructionReview(root, markdown); planErr == nil {
				review.documents = append(review.documents, plan)
				if review.main == "" {
					review.main = plan
				}
			}
		case err != nil:
			review.issue = err.Error()
			return review
		default:
			stage := path.Join(folder, gate)
			review.main = path.Join(stage, unitStopDocuments[gate])
			review.documents = markdownIn(root, stage, all)
			if gate == "infrastructure-design" && hasDocument(root, sharedInfrastructure) {
				review.documents = append(review.documents, sharedInfrastructure)
			}
		}
	}
	if review.main == "" || !slices.Contains(review.documents, review.main) {
		review.issue = missingReviewDocument
		return review
	}
	revision, err := setRevision(root, gate, review.documents)
	if err != nil {
		review.issue = missingReviewDocument
		return review
	}
	review.revision = revision
	return review
}

func applyConstructionReview(root *os.Root, state *State, markdown string) {
	review := constructionDocuments(root, state.Gate, markdown)
	state.GateUnit = currentUnit(markdown)
	if state.Gate == "build-and-test" {
		state.GateUnit = ""
	}
	state.GateDocument, state.reviewDocuments = review.main, review.documents
	if review.issue != "" {
		state.GateIssue = review.issue
		return
	}
	state.GateRevision = review.revision
	for _, name := range review.documents {
		if !slices.ContainsFunc(state.Artifacts, func(artifact Artifact) bool { return artifact.Path == name }) {
			state.Artifacts = append(state.Artifacts, Artifact{name, path.Base(name), "Revisão atual"})
		}
	}
}

// GateDocument is one document the current stop covers, with the digest of
// the bytes the person reviews.
type GateDocument struct {
	Path   string `json:"path"`
	Title  string `json:"title"`
	Digest string `json:"digest"`
}

func gateDocuments(root *os.Root, state State) []GateDocument {
	names := state.reviewDocuments
	if len(names) == 0 && state.GateDocument != "" {
		names = []string{state.GateDocument}
	} else if len(names) == 0 && state.Gate == "review" {
		names = []string{RequirementsPath}
	}
	var documents []GateDocument
	for _, name := range names {
		data, _, err := readProjectRegular(root, name, maxReviewDocument)
		if err != nil {
			continue
		}
		title := strings.TrimSuffix(path.Base(name), path.Ext(name))
		for _, artifact := range state.Artifacts {
			if artifact.Path == name {
				title = artifact.Title
				break
			}
		}
		documents = append(documents, GateDocument{Path: name, Title: title, Digest: digest(data)})
	}
	return documents
}
