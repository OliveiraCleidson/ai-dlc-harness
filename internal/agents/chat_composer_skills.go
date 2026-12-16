package agents

import (
	"context"
	"path/filepath"
	"regexp"
	"strings"
	"time"

	"aidlc/internal/workflow"
)

var composerSkillName = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$`)

type composerSkill struct {
	Name        string `json:"name"`
	Description string `json:"description"`
	Path        string `json:"path"`
	Enabled     bool   `json:"enabled"`
}

func codexComposerSkills(ctx context.Context, connection *acpConnection, workspace string, profile *workflow.Profile) []composerSkill {
	var skills []composerSkill
	if profile != nil {
		for _, item := range profile.Resources {
			if path, ok := strings.CutPrefix(item, "skill://"); ok {
				name := filepath.Base(filepath.Dir(path))
				if composerSkillName.MatchString(name) {
					skills = append(skills, composerSkill{Name: name, Path: filepath.Join(workspace, path), Enabled: true})
				}
			}
		}
		return skills
	}
	var result struct {
		Data []struct {
			Skills []composerSkill `json:"skills"`
		} `json:"data"`
	}
	check, cancel := context.WithTimeout(ctx, 1200*time.Millisecond)
	defer cancel()
	if err := connection.exchange(check, "skills/list", map[string]any{"cwds": []string{workspace}}, &result, nil); err != nil {
		return nil
	}
	seen := make(map[string]bool)
	for _, group := range result.Data {
		for _, skill := range group.Skills {
			if skill.Enabled && composerSkillName.MatchString(skill.Name) && filepath.IsAbs(skill.Path) && !seen[skill.Name] {
				seen[skill.Name] = true
				skills = append(skills, skill)
				if len(skills) == 80 {
					return skills
				}
			}
		}
	}
	return skills
}

func codexSkillInputs(names []string, skills []composerSkill) []map[string]any {
	var inputs []map[string]any
	selected := make(map[string]bool)
	for _, name := range names {
		selected[name] = true
	}
	for _, skill := range skills {
		if selected[skill.Name] {
			inputs = append(inputs, map[string]any{"type": "skill", "name": skill.Name, "path": skill.Path})
		}
	}
	return inputs
}
