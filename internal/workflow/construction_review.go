package workflow

import (
	"errors"
	"io"
	"os"
	"path"
	"strconv"
	"strings"
	"unicode"
)

const ConstructionPlanGate = "construction-plan"
const constructionPlans = "aidlc-docs/construction/plans"
const codePlanSuffix = "-code-generation-plan.md"

func ConstructionPlanRevision(document string, plan []byte) string {
	return digest(append([]byte(document+"\x00"), plan...))
}

func awaitingConstructionPlan(state State) (pending, planning bool) {
	normalize := strings.NewReplacer("-", " ", "_", " ", "–", " ", "—", " ")
	stage := normalize.Replace(strings.ToLower(state.Stage))
	status := normalize.Replace(strings.ToLower(state.Status))
	situation := stage + " " + status
	if state.Stale || state.Phase != "construction" || !awaitingReview(situation) {
		return false, false
	}
	if !strings.Contains(stage, "code generation") && !strings.Contains(stage, "codegen") &&
		!strings.Contains(stage, "geração de código") {
		return false, false
	}
	for _, execution := range []string{"part 2", "parte 2", "plan execution", "executing the plan", "execução do plano",
		"generation complete", "geração concluída", "code review", "revisão do código"} {
		if strings.Contains(situation, execution) {
			return false, false
		}
	}
	for _, plan := range []string{"part 1", "parte 1", "planning", "planejamento", "generation plan", "plano"} {
		if strings.Contains(situation, plan) {
			return true, true
		}
	}
	return true, false
}

func currentUnit(markdown string) string {
	inStatus := false
	for line := range strings.SplitSeq(markdown, "\n") {
		line = strings.TrimSpace(line)
		if strings.HasPrefix(line, "## ") {
			inStatus = line == "## Current Status"
		}
		if inStatus {
			for _, prefix := range []string{"- **Current Unit**:", "- **Current Unit:**"} {
				if value, ok := strings.CutPrefix(line, prefix); ok {
					name, _, _ := strings.Cut(strings.Trim(value, " *\x60"), " (")
					return name
				}
			}
		}
	}
	return ""
}

func unitPlanNames(label string) (name, shortName, code string) {
	name = strings.Join(strings.FieldsFunc(strings.ToLower(label), func(r rune) bool {
		return !unicode.IsLetter(r) && !unicode.IsDigit(r)
	}), "-")
	if name == "unit" || name == "unidade" {
		return "", "", ""
	}
	parts := strings.SplitN(name, "-", 3)
	if digits, ok := strings.CutPrefix(parts[0], "u"); ok {
		if _, err := strconv.ParseUint(digits, 10, 32); err == nil {
			code = parts[0]
		}
	}
	if len(parts) > 1 && (parts[0] == "unit" || parts[0] == "unidade") {
		if _, err := strconv.ParseUint(parts[1], 10, 32); err == nil {
			code = "u" + parts[1]
			if len(parts) == 3 {
				shortName = parts[2]
			}
		}
	}
	return name, shortName, code
}

func constructionReview(root *os.Root, markdown string) (string, []byte, error) {
	unitName, shortName, unitCode := unitPlanNames(currentUnit(markdown))
	if unitName == "" {
		return "", nil, errors.New("Identifique a unidade atual no estado do AI-DLC para localizar seu plano.")
	}
	if err := checkProjectParents(root, constructionPlans+"/entry"); err != nil {
		return "", nil, err
	}
	dir, err := root.Open(constructionPlans)
	if err != nil {
		return "", nil, errors.New("Aguardando o plano de geração de código da unidade atual.")
	}
	defer dir.Close()
	entries, err := dir.ReadDir(129)
	if (err != nil && !errors.Is(err, io.EOF)) || len(entries) > 128 {
		return "", nil, errors.New("Não foi possível identificar um plano de geração de código para revisão.")
	}
	var selected string
	for _, entry := range entries {
		name := entry.Name()
		stem, ok := strings.CutSuffix(strings.ToLower(name), codePlanSuffix)
		if !ok || !entry.Type().IsRegular() || stem == "" {
			continue
		}
		matchesCode := unitCode != "" && (stem == unitCode || strings.HasPrefix(stem, unitCode+"-"))
		if stem != unitName && stem != shortName && !matchesCode {
			continue
		}
		if selected != "" {
			return "", nil, errors.New("Há mais de um plano possível. Confira a unidade atual no estado do AI-DLC.")
		}
		selected = path.Join(constructionPlans, name)
	}
	if selected == "" {
		return "", nil, errors.New("Aguardando o plano de geração de código da unidade atual.")
	}
	data, _, err := readProjectRegular(root, selected, 1024*1024)
	if err != nil || len(data) == 0 {
		return "", nil, errors.New("O plano da unidade ainda precisa estar disponível para leitura.")
	}
	return selected, data, nil
}
