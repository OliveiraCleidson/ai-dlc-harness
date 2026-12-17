package architecture

import (
	"bytes"
	"encoding/json"
	"go/ast"
	"go/importer"
	"go/parser"
	"go/token"
	"go/types"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"testing"
)

type listedPackage struct {
	ImportPath string
	Dir        string
	Export     string
	GoFiles    []string
	CgoFiles   []string
}

func effect(pkg, name string) bool {
	switch pkg {
	case "time":
		return slices.Contains([]string{"Now", "Since", "Until", "Sleep", "After", "AfterFunc",
			"NewTimer", "NewTicker", "Tick", "LoadLocation"}, name)
	case "path/filepath":
		return slices.Contains([]string{"Abs", "EvalSymlinks", "Glob", "Walk", "WalkDir"}, name)
	case "aidlc/internal/workflow":
		return slices.Contains([]string{"ReadState", "Initialize", "Prepare", "ProjectFiles", "ReadProjectFile",
			"PreviewProjectText", "SearchProjectFiles"}, name)
	case "context":
		return strings.HasPrefix(name, "WithTimeout") || strings.HasPrefix(name, "WithDeadline")
	case "os", "os/exec", "os/signal", "syscall", "database/sql", "net", "net/http",
		"crypto/rand", "math/rand", "math/rand/v2", "github.com/google/uuid":
		if pkg == "github.com/google/uuid" && (strings.HasPrefix(name, "Parse") || name == "Nil" || name == "UUID") {
			return false
		}
		return true
	default:
		return false
	}
}

func effects(files []*ast.File, info types.Info, protected map[*ast.File]bool, report func(token.Pos, string)) {
	for _, file := range files {
		if !protected[file] {
			continue
		}
		ast.Inspect(file, func(node ast.Node) bool {
			name, ok := node.(*ast.Ident)
			if !ok {
				return true
			}
			obj := info.Uses[name]
			if obj == nil || obj.Pkg() == nil {
				return true
			}
			switch obj.(type) {
			case *types.Func, *types.Var:
				if pkg := obj.Pkg().Path(); effect(pkg, obj.Name()) {
					report(name.Pos(), pkg+"."+obj.Name())
				}
			}
			return true
		})
	}
}

func TestPurePolicies(t *testing.T) {
	root, err := filepath.Abs("../..")
	if err != nil {
		t.Fatal(err)
	}
	targets := map[string][]string{
		"aidlc/internal/harness":        {"turn_policy.go", "lifecycle_policy.go", "journey_policy.go"},
		"aidlc/internal/projectimport":  {"policy.go"},
		"aidlc/internal/projectupgrade": {"policy.go"},
		"aidlc/internal/workflow":       {"stages.go", "route.go", "audit.go", "units.go", "code_plan.go"},
	}
	cmd := exec.CommandContext(t.Context(), "go", "list", "-deps", "-export", "-json", "./internal/harness", "./internal/projectimport", "./internal/projectupgrade", "./internal/workflow")
	cmd.Dir = root
	raw, err := cmd.Output()
	if err != nil {
		t.Fatalf("FA15 incomplete: %v", err)
	}
	listed := make(map[string]listedPackage)
	dec := json.NewDecoder(bytes.NewReader(raw))
	for {
		var pkg listedPackage
		if err := dec.Decode(&pkg); err != nil {
			if err == io.EOF {
				break
			}
			t.Fatal(err)
		}
		listed[pkg.ImportPath] = pkg
	}

	for name, names := range targets {
		t.Run(name, func(t *testing.T) {
			fileset := token.NewFileSet()
			pkg := listed[name]
			var files []*ast.File
			protected := make(map[*ast.File]bool)
			for _, filename := range append(pkg.GoFiles, pkg.CgoFiles...) {
				file, err := parser.ParseFile(fileset, filepath.Join(pkg.Dir, filename), nil, parser.SkipObjectResolution)
				if err != nil {
					t.Fatal(err)
				}
				files = append(files, file)
				protected[file] = slices.Contains(names, filename)
			}
			matched := 0
			for _, include := range protected {
				if include {
					matched++
				}
			}
			if matched != len(names) {
				t.Fatalf("FA15 incomplete: resolved %d of %d required policy files", matched, len(names))
			}
			info := types.Info{Uses: make(map[*ast.Ident]types.Object)}
			config := types.Config{Importer: importer.ForCompiler(fileset, "gc", func(path string) (io.ReadCloser, error) {
				return os.Open(listed[path].Export)
			})}
			if _, err := config.Check(name, fileset, files, &info); err != nil {
				t.Fatalf("FA15 incomplete: unresolved policy symbols: %v", err)
			}
			effects(files, info, protected, func(pos token.Pos, symbol string) {
				position := fileset.Position(pos)
				relative, _ := filepath.Rel(root, position.Filename)
				t.Errorf("FA15 %s:%d: direct effect %s", relative, position.Line, symbol)
			})
		})
	}
}

func TestPurePolicyDetector(t *testing.T) {
	fileset := token.NewFileSet()
	file, err := parser.ParseFile(fileset, "probe.go", `package probe
import (
  clock "time"
  "path/filepath"
  "os"
  "os/exec"
  "net/http"
  "database/sql"
  "crypto/rand"
)
func example(date clock.Time, path string) string {
  _ = "clock.Now()"
  // exec.Command("echo")
  _ = date
  _ = clock.Now
  _, _ = os.ReadFile(path)
  _ = exec.Command("echo")
  _, _ = http.Get("http://example.invalid")
  _, _ = sql.Open("example", "")
  _ = rand.Text()
  return filepath.Join("docs", path)
}`, parser.SkipObjectResolution)
	if err != nil {
		t.Fatal(err)
	}
	info := types.Info{Uses: make(map[*ast.Ident]types.Object)}
	config := types.Config{Importer: importer.Default()}
	if _, err := config.Check("probe", fileset, []*ast.File{file}, &info); err != nil {
		t.Fatal(err)
	}
	var found []string
	effects([]*ast.File{file}, info, map[*ast.File]bool{file: true}, func(_ token.Pos, symbol string) {
		found = append(found, symbol)
	})
	expected := []string{"time.Now", "os.ReadFile", "os/exec.Command", "net/http.Get", "database/sql.Open", "crypto/rand.Text"}
	if !slices.Equal(found, expected) {
		t.Fatalf("FA15: expected %v, got %v", expected, found)
	}
}
