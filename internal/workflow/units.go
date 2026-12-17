package workflow

import (
	"fmt"
	"regexp"
	"slices"
	"strings"
)

// Limits of the overview readers. A cut list is reported, never silent.
const (
	maxUnits   = 128
	maxStories = 500
)

// ReadIssue explains why part of the overview could not be read.
type ReadIssue struct {
	Source  string `json:"source"`
	Code    string `json:"code"`
	Message string `json:"message"`
}

// UnitInfo is one unit of work read from unit-of-work.md.
type UnitInfo struct {
	ID        string   `json:"id"`
	Name      string   `json:"name"`
	DependsOn []string `json:"dependsOn"`
	// aliases are the other names a document may use for the unit.
	aliases []string
}

// StoryInfo is one user story and the unit the story map assigns to it.
type StoryInfo struct {
	ID    string `json:"id"`
	Title string `json:"title"`
	Unit  string `json:"unit,omitempty"`
	Done  bool   `json:"done"`
}

var (
	unitHeading   = regexp.MustCompile(`(?i)^(?:unit|unidade)(?:\s+of\s+work|\s+de\s+trabalho)?\s*(\d+)?\s*[:.\-–—]\s*(.+)$`)
	unitSlug      = regexp.MustCompile("^`?([a-z0-9]+(?:-[a-z0-9]+)+)`?$")
	embeddedSlug  = regexp.MustCompile("[(`]([a-z0-9]+(?:-[a-z0-9]+)+)[)`]")
	storyID       = regexp.MustCompile(`(?i)\b(?:(US|HU)-?\s?(\d+(?:\.\d+)*)|(story|história|historia)\s+(\d+(?:\.\d+)*))\b`)
	mermaidNode   = regexp.MustCompile(`([A-Za-z0-9_]+)\s*(?:\[+|\(+|\{+)"?([^\]\)\}"]+)"?(?:\]+|\)+|\}+)`)
	mermaidEdge   = regexp.MustCompile(`([A-Za-z0-9_]+)(?:\s*(?:\[+|\(+|\{+)[^\]\)\}]*(?:\]+|\)+|\}+))?\s*(?:-->|-\.->|==>)\s*(?:\|[^|]*\|\s*)?([A-Za-z0-9_]+)`)
	markdownNoise = strings.NewReplacer("**", "", "__", "", "`", "", "<br>", ",", "<br/>", ",")
)

// readUnits reads the units from headings such as "## Unit 1: Orders" or
// "### u1-orders", or from a table with a Unit column when there are no such
// headings.
func readUnits(source, markdown string) ([]UnitInfo, bool, []ReadIssue) {
	var units []UnitInfo
	var issues []ReadIssue
	truncated := false
	add := func(name, number string) {
		name = strings.TrimSpace(strings.Trim(strings.TrimSpace(name), "*_`"))
		id := stageSlug(name)
		if match := embeddedSlug.FindStringSubmatch(name); match != nil {
			id = match[1]
		}
		if id == "" {
			return
		}
		for _, unit := range units {
			if unit.ID == id {
				issues = appendIssue(issues, source, "duplicate-unit", fmt.Sprintf("A unidade %s aparece mais de uma vez.", id))
				return
			}
		}
		if len(units) == maxUnits {
			truncated = true
			return
		}
		aliases := []string{id, stageSlug(name)}
		if number != "" {
			aliases = append(aliases, "unit-"+number, "unidade-"+number)
		}
		units = append(units, UnitInfo{ID: id, Name: clip(name, 120), DependsOn: []string{}, aliases: aliases})
	}
	fenced := false
	for line := range strings.SplitSeq(markdown, "\n") {
		line = strings.TrimSpace(line)
		if fence(line) {
			fenced = !fenced
		}
		heading, level := headingText(line)
		if fenced || level < 2 || level > 4 {
			continue
		}
		if match := unitHeading.FindStringSubmatch(heading); match != nil {
			add(match[2], match[1])
		} else if match := unitSlug.FindStringSubmatch(heading); match != nil {
			add(match[1], "")
		}
	}
	if len(units) == 0 {
		for _, table := range markdownTables(markdown) {
			column := tableColumn(table[0], "unit", "unidade")
			if column < 0 || tableColumn(table[0], "depends", "depende", "story", "história") == column {
				continue
			}
			for _, row := range table[1:] {
				if column < len(row) {
					add(row[column], "")
				}
			}
			break
		}
	}
	if len(units) == 0 {
		issues = appendIssue(issues, source, "unreadable-units", "Nenhuma unidade reconhecida. Use títulos como \"## Unit 1: Nome\".")
	}
	return units, truncated, issues
}

// readDependencies fills DependsOn from a table with a "Depends on" column,
// a unit × unit matrix, or Mermaid arrows, where "A --> B" means A depends on B.
func readDependencies(source, markdown string, units []UnitInfo) []ReadIssue {
	var issues []ReadIssue
	unknown := map[string]bool{}
	found := false
	link := func(from, to string) {
		left, okLeft := resolveUnit(from, units)
		right, okRight := resolveUnit(to, units)
		for name, ok := range map[string]bool{from: okLeft, to: okRight} {
			if !ok && len(unknown) < 8 {
				unknown[strings.TrimSpace(name)] = true
			}
		}
		found = true
		if !okLeft || !okRight || left == right {
			return
		}
		unit := &units[slices.IndexFunc(units, func(unit UnitInfo) bool { return unit.ID == left })]
		if !slices.Contains(unit.DependsOn, right) {
			unit.DependsOn = append(unit.DependsOn, right)
		}
	}
	for _, table := range markdownTables(markdown) {
		header := table[0]
		if column := tableColumn(header, "depends on", "depende de", "dependencies", "dependências", "dependencias"); column >= 0 {
			name := max(tableColumn(header, "unit", "unidade"), 0)
			for _, row := range table[1:] {
				if column >= len(row) || name >= len(row) {
					continue
				}
				found = true
				for _, target := range splitNames(row[column]) {
					link(row[name], target)
				}
			}
			continue
		}
		// A matrix names units across the header and down the first column.
		var targets []int
		for i, cell := range header[1:] {
			if _, ok := resolveUnit(cell, units); ok {
				targets = append(targets, i+1)
			}
		}
		if len(targets) < 2 {
			continue
		}
		for _, row := range table[1:] {
			for _, column := range targets {
				if column < len(row) && marked(row[column]) {
					link(row[0], header[column])
				}
			}
			found = true
		}
	}
	labels := map[string]string{}
	inMermaid := false
	var edges [][2]string
	for line := range strings.SplitSeq(markdown, "\n") {
		trimmed := strings.TrimSpace(line)
		if fence(trimmed) {
			inMermaid = !inMermaid && strings.Contains(strings.ToLower(trimmed), "mermaid")
			continue
		}
		if !inMermaid {
			continue
		}
		for _, node := range mermaidNode.FindAllStringSubmatch(trimmed, -1) {
			labels[node[1]] = node[2]
		}
		for _, edge := range mermaidEdge.FindAllStringSubmatch(trimmed, -1) {
			edges = append(edges, [2]string{edge[1], edge[2]})
		}
	}
	for _, edge := range edges {
		from, to := edge[0], edge[1]
		if label, ok := labels[from]; ok {
			from = label
		}
		if label, ok := labels[to]; ok {
			to = label
		}
		link(from, to)
	}
	if !found {
		return appendIssue(issues, source, "unreadable-dependencies",
			"Nenhuma dependência reconhecida. Use uma tabela com as colunas \"Unit\" e \"Depends on\".")
	}
	if len(unknown) > 0 {
		names := make([]string, 0, len(unknown))
		for name := range unknown {
			names = append(names, name)
		}
		slices.Sort(names)
		issues = appendIssue(issues, source, "unknown-unit", "Unidades que não aparecem em unit-of-work.md: "+strings.Join(names, ", ")+".")
	}
	if cycle := dependencyCycle(units); cycle != nil {
		issues = appendIssue(issues, source, "dependency-cycle", "As dependências formam um ciclo: "+strings.Join(cycle, " → ")+".")
	}
	return issues
}

// dependencyCycle returns one cycle in the dependency graph, or nil.
func dependencyCycle(units []UnitInfo) []string {
	index := map[string]int{}
	for i, unit := range units {
		index[unit.ID] = i
	}
	state := make([]int, len(units))
	var path []string
	var visit func(int) []string
	visit = func(i int) []string {
		state[i] = 1
		path = append(path, units[i].ID)
		for _, next := range units[i].DependsOn {
			j, ok := index[next]
			if !ok {
				continue
			}
			if state[j] == 1 {
				start := slices.Index(path, next)
				return append(slices.Clone(path[start:]), next)
			}
			if state[j] == 0 {
				if cycle := visit(j); cycle != nil {
					return cycle
				}
			}
		}
		path = path[:len(path)-1]
		state[i] = 2
		return nil
	}
	for i := range units {
		if state[i] == 0 {
			if cycle := visit(i); cycle != nil {
				return cycle
			}
		}
	}
	return nil
}

// readStories reads stories from headings, top-level items, and table rows
// that start with an identifier such as US-01 or Story 1.1.
func readStories(source, markdown string) ([]StoryInfo, bool, []ReadIssue) {
	var stories []StoryInfo
	truncated := false
	seen := map[string]bool{}
	fenced := false
	for raw := range strings.SplitSeq(markdown, "\n") {
		line := strings.TrimSpace(raw)
		if fence(line) {
			fenced = !fenced
		}
		if fenced {
			continue
		}
		text, ok := storyLine(raw, line)
		if !ok {
			continue
		}
		match := storyID.FindStringSubmatchIndex(text)
		if match == nil || strings.TrimSpace(strings.Trim(text[:match[0]], "*_[ ")) != "" {
			continue
		}
		id := normalizedStoryID(text[match[0]:match[1]])
		if seen[id] {
			continue
		}
		if len(stories) == maxStories {
			truncated = true
			break
		}
		seen[id] = true
		title := strings.TrimSpace(strings.Trim(strings.TrimSpace(text[match[1]:]), ":-–—|*_]) "))
		if cell, _, found := strings.Cut(title, "|"); found {
			title = strings.TrimSpace(cell)
		}
		stories = append(stories, StoryInfo{ID: id, Title: clip(title, 160)})
	}
	var issues []ReadIssue
	if len(stories) == 0 {
		issues = appendIssue(issues, source, "unreadable-stories", "Nenhuma história reconhecida. Use títulos como \"### US-01: Título\".")
	}
	return stories, truncated, issues
}

func storyLine(raw, line string) (string, bool) {
	if heading, level := headingText(line); level > 0 {
		return heading, true
	}
	topLevel := raw == strings.TrimLeft(raw, " \t")
	switch {
	case strings.HasPrefix(line, "|"):
		return markdownNoise.Replace(strings.TrimPrefix(line, "|")), true
	case topLevel && (strings.HasPrefix(line, "- ") || strings.HasPrefix(line, "* ")):
		return markdownNoise.Replace(line[2:]), true
	}
	return "", false
}

func normalizedStoryID(text string) string {
	match := storyID.FindStringSubmatch(text)
	if match[1] != "" {
		return strings.ToUpper(match[1]) + "-" + match[2]
	}
	return "Story " + match[4]
}

// readStoryMap assigns units to stories from a table with story and unit
// columns, from unit headings followed by story identifiers, or from lines
// such as "US-01 → Orders".
func readStoryMap(source, markdown string, units []UnitInfo, stories []StoryInfo) []ReadIssue {
	var issues []ReadIssue
	index := map[string]int{}
	for i, story := range stories {
		index[story.ID] = i
	}
	unknown, conflicting, found := map[string]bool{}, map[string]bool{}, false
	assign := func(text, unitName string) {
		unit, ok := resolveUnit(unitName, units)
		if !ok {
			if len(unknown) < 8 && strings.TrimSpace(unitName) != "" {
				unknown[strings.TrimSpace(unitName)] = true
			}
			return
		}
		for _, match := range storyID.FindAllString(text, -1) {
			i, known := index[normalizedStoryID(match)]
			if !known {
				continue
			}
			found = true
			if stories[i].Unit != "" && stories[i].Unit != unit {
				conflicting[stories[i].ID] = true
				continue
			}
			stories[i].Unit = unit
		}
	}
	for _, table := range markdownTables(markdown) {
		story := tableColumn(table[0], "story", "stories", "história", "histórias", "historia")
		unit := tableColumn(table[0], "unit", "unidade")
		if story < 0 || unit < 0 || story == unit {
			continue
		}
		for _, row := range table[1:] {
			if story < len(row) && unit < len(row) {
				assign(row[story], row[unit])
			}
		}
	}
	current := ""
	fenced := false
	for line := range strings.SplitSeq(markdown, "\n") {
		line = strings.TrimSpace(line)
		if fence(line) {
			fenced = !fenced
		}
		if fenced || strings.HasPrefix(line, "|") {
			continue
		}
		if heading, level := headingText(line); level > 0 {
			current = ""
			if _, ok := resolveUnit(heading, units); ok && storyID.FindString(heading) == "" {
				current = heading
			}
			continue
		}
		if !storyID.MatchString(line) {
			continue
		}
		for _, arrow := range []string{"→", "->", "=>", ":"} {
			if left, right, ok := strings.Cut(line, arrow); ok && storyID.MatchString(left) && !storyID.MatchString(right) {
				assign(left, strings.Trim(markdownNoise.Replace(right), " .*_"))
				break
			}
		}
		if current != "" {
			assign(line, current)
		}
	}
	if !found {
		return appendIssue(issues, source, "unreadable-story-map",
			"Nenhuma história associada a uma unidade. Use uma tabela com as colunas \"Story\" e \"Unit\".")
	}
	if len(unknown) > 0 {
		issues = appendIssue(issues, source, "unknown-unit", fmt.Sprintf("O mapa cita %d unidade(s) que não aparecem em unit-of-work.md.", len(unknown)))
	}
	if len(conflicting) > 0 {
		issues = appendIssue(issues, source, "duplicate-story", fmt.Sprintf("%d história(s) aparecem em mais de uma unidade; vale a primeira.", len(conflicting)))
	}
	return issues
}

// resolveUnit finds the unit a document names by identifier, name, number,
// or a single partial match.
func resolveUnit(name string, units []UnitInfo) (string, bool) {
	name = markdownNoise.Replace(name)
	if match := embeddedSlug.FindStringSubmatch(name); match != nil {
		name = match[1]
	}
	key := stageSlug(name)
	if key == "" {
		return "", false
	}
	for _, unit := range units {
		if slices.Contains(unit.aliases, key) {
			return unit.ID, true
		}
	}
	found := ""
	for _, unit := range units {
		if strings.Contains(key, unit.ID) || strings.Contains(unit.ID, key) {
			if found != "" {
				return "", false
			}
			found = unit.ID
		}
	}
	return found, found != ""
}

func splitNames(cell string) []string {
	cell = markdownNoise.Replace(cell)
	for _, separator := range []string{";", " e ", " and ", "/"} {
		cell = strings.ReplaceAll(cell, separator, ",")
	}
	var names []string
	for name := range strings.SplitSeq(cell, ",") {
		name = strings.TrimSpace(name)
		switch strings.ToLower(strings.Trim(name, ".")) {
		case "", "-", "—", "–", "none", "nenhuma", "nenhum", "n/a", "na":
			continue
		}
		names = append(names, name)
	}
	return names
}

func marked(cell string) bool {
	switch strings.ToLower(strings.TrimSpace(markdownNoise.Replace(cell))) {
	case "x", "✓", "✔", "●", "yes", "sim", "depends", "depende", "→", "↑", "←", "↓":
		return true
	}
	return false
}

// markdownTables returns each table as rows of trimmed cells, header first.
func markdownTables(markdown string) [][][]string {
	var tables [][][]string
	var table [][]string
	flush := func() {
		if len(table) > 1 {
			tables = append(tables, table)
		}
		table = nil
	}
	fenced := false
	for line := range strings.SplitSeq(markdown, "\n") {
		line = strings.TrimSpace(line)
		if fence(line) {
			fenced = !fenced
		}
		if fenced || !strings.HasPrefix(line, "|") {
			flush()
			continue
		}
		cells := strings.Split(strings.Trim(line, "|"), "|")
		separator := true
		for i, cell := range cells {
			cells[i] = strings.TrimSpace(markdownNoise.Replace(cell))
			if strings.Trim(cells[i], ":-") != "" {
				separator = false
			}
		}
		if !separator {
			table = append(table, cells)
		}
	}
	flush()
	return tables
}

func tableColumn(header []string, names ...string) int {
	for i, cell := range header {
		cell = strings.ToLower(cell)
		for _, name := range names {
			if strings.Contains(cell, name) {
				return i
			}
		}
	}
	return -1
}

func headingText(line string) (string, int) {
	level := 0
	for level < len(line) && line[level] == '#' {
		level++
	}
	if level == 0 || level > 6 || level == len(line) || line[level] != ' ' {
		return "", 0
	}
	return strings.TrimSpace(strings.Trim(strings.TrimSpace(line[level:]), "*_")), level
}

func fence(line string) bool {
	return strings.HasPrefix(line, "```") || strings.HasPrefix(line, "~~~")
}

func appendIssue(issues []ReadIssue, source, code, message string) []ReadIssue {
	for _, issue := range issues {
		if issue.Code == code {
			return issues
		}
	}
	return append(issues, ReadIssue{Source: source, Code: code, Message: clip(message, 400)})
}

// Board columns, in the order the first matching rule picks them.
const (
	ColumnYourTurn   = "your-turn"
	ColumnCodeReady  = "code-ready"
	ColumnGenerating = "generating"
	ColumnDesign     = "design"
	ColumnQueue      = "queue"
)

// unitProgress is what the files say about one unit for the board.
type unitProgress struct {
	current, openStop, codeApproved, planComplete bool
	inCodeGeneration, planApproved, hasDocuments  bool
}

// boardColumn places a unit on the board. Interrupted marks a unit with
// documents that is no longer the current one and did not finish its code.
func boardColumn(unit unitProgress) (column string, interrupted, approvalMissing bool) {
	switch {
	case unit.current && unit.openStop:
		return ColumnYourTurn, false, false
	case unit.codeApproved || unit.planComplete && !unit.current:
		return ColumnCodeReady, false, !unit.codeApproved
	case unit.current && unit.inCodeGeneration && unit.planApproved:
		return ColumnGenerating, false, false
	case unit.current || unit.hasDocuments:
		return ColumnDesign, !unit.current, false
	}
	return ColumnQueue, false, false
}
