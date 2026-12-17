package main

import (
	"encoding/json"
	"go/ast"
	"go/parser"
	"go/token"
	"maps"
	"os"
	"slices"
	"strconv"
	"strings"
	"testing"
)

func TestCLIContractInventoriesRoutes(t *testing.T) {
	data, err := os.ReadFile("../../contracts/aidlc-cli/routes.json")
	if err != nil {
		t.Fatal(err)
	}
	var inventory struct {
		Version  int
		App      map[string][]string
		Terminal map[string]string
	}
	if err := json.Unmarshal(data, &inventory); err != nil || inventory.Version != 1 {
		t.Fatalf("FA34: unreadable route inventory: %v", err)
	}
	routes := make(map[string]bool)
	for route, entry := range inventory.App {
		if len(entry) != 3 {
			t.Fatalf("FA34 %s: expected family, consumer and transport", route)
		}
		if _, err := os.Stat("../../apps/macos/AIDLC/" + entry[1]); err != nil {
			t.Fatalf("FA34 %s: missing Swift consumer: %v", route, err)
		}
		routes[route] = true
	}
	for route := range inventory.Terminal {
		if routes[route] {
			t.Fatalf("FA34 %s: duplicate app and terminal classification", route)
		}
		routes[route] = true
	}

	file, err := parser.ParseFile(token.NewFileSet(), "main.go", nil, parser.SkipObjectResolution)
	if err != nil {
		t.Fatal(err)
	}
	found := make(map[string]bool)
	for _, decl := range file.Decls {
		fn, ok := decl.(*ast.FuncDecl)
		if !ok || fn.Name.Name != "main" {
			continue
		}
		for _, statement := range fn.Body.List {
			dispatch, ok := statement.(*ast.SwitchStmt)
			if !ok || dispatch.Tag != nil {
				continue
			}
			for _, item := range dispatch.Body.List {
				clause := item.(*ast.CaseClause)
				if len(clause.List) == 0 {
					continue
				}
				for _, route := range routeNames(t, clause.List[0]) {
					found[route] = true
				}
			}
		}
	}
	if !maps.Equal(routes, found) {
		t.Fatalf("FA34 CLI route inventory differs: declared %v, found %v", slices.Sorted(maps.Keys(routes)), slices.Sorted(maps.Keys(found)))
	}
}

func routeNames(t *testing.T, condition ast.Expr) []string {
	t.Helper()
	names := map[int][]string{}
	greeting := false
	ast.Inspect(condition, func(node ast.Node) bool {
		compare, ok := node.(*ast.BinaryExpr)
		if !ok || compare.Op != token.EQL {
			return true
		}
		literal, ok := compare.Y.(*ast.BasicLit)
		if !ok {
			return true
		}
		if literal.Kind == token.INT && literal.Value == "0" {
			if call, ok := compare.X.(*ast.CallExpr); ok && len(call.Args) == 1 {
				greeting = astName(call.Fun) == "len" && astName(call.Args[0]) == "arguments"
			}
		}
		index, ok := compare.X.(*ast.IndexExpr)
		if !ok || astName(index.X) != "arguments" || literal.Kind != token.STRING {
			return true
		}
		position, ok := index.Index.(*ast.BasicLit)
		if !ok {
			t.Fatal("FA34 unsupported CLI route shape")
		}
		slot, err := strconv.Atoi(position.Value)
		if err != nil {
			t.Fatal(err)
		}
		value, err := strconv.Unquote(literal.Value)
		if err != nil {
			t.Fatal(err)
		}
		names[slot] = append(names[slot], value)
		return true
	})
	if greeting {
		return []string{"greeting"}
	}
	if slices.Equal(names[0], []string{"version"}) && len(names) == 1 {
		return []string{"version"}
	}
	if slices.Equal(names[0], []string{"voice"}) && len(names) == 1 {
		file, err := parser.ParseFile(token.NewFileSet(), "../../internal/voice/elevenlabs.go", nil, parser.SkipObjectResolution)
		if err != nil {
			t.Fatal(err)
		}
		var voice []string
		ast.Inspect(file, func(node ast.Node) bool {
			dispatch, ok := node.(*ast.SwitchStmt)
			if !ok || astName(dispatch.Tag) != "operation" {
				return true
			}
			for _, item := range dispatch.Body.List {
				for _, expression := range item.(*ast.CaseClause).List {
					literal, ok := expression.(*ast.BasicLit)
					if !ok || literal.Kind != token.STRING {
						t.Fatal("FA34 unrecognized voice operation")
					}
					voice = append(voice, "voice "+strings.Trim(literal.Value, `"`))
				}
			}
			return false
		})
		return voice
	}
	if len(names[0]) != 1 || len(names[1]) == 0 || len(names) > 3 || len(names[2]) > 1 {
		t.Fatalf("FA34 unclassified CLI dispatch branch: %v", names)
	}
	var routes []string
	for _, subcommand := range names[1] {
		parts := append([]string{names[0][0], subcommand}, names[2]...)
		routes = append(routes, strings.Join(parts, " "))
	}
	return routes
}

func astName(expr ast.Expr) string {
	if name, ok := expr.(*ast.Ident); ok {
		return name.Name
	}
	return ""
}
