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
