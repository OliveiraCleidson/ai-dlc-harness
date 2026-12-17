package workflow

import (
	"encoding/json"
	"errors"
	"os"
)

const PreparationProfile = "aidlc-preparacao-v1"
const ExecutionProfile = "aidlc-execucao-v1"

type Profile struct {
	ID          string   `json:"id"`
	Name        string   `json:"name"`
	Description string   `json:"description"`
	Prompt      string   `json:"prompt"`
	Resources   []string `json:"resources"`
	Tools       []string `json:"tools"`
	IncludeMCP  bool     `json:"includeMcpJson"`
	Permissions struct {
		Rules []profilePermission `json:"rules"`
	} `json:"permissions"`
	Revision string `json:"-"`
}

type profilePermission struct {
	Capability string   `json:"capability"`
	Effect     string   `json:"effect"`
	Match      []string `json:"match"`
	Exclude    []string `json:"exclude,omitempty"`
}

// TurnPrompt supplies the workflow context when an agent does not support Kiro's native profiles.
func (profile Profile) TurnPrompt(message string) string {
	return profile.Prompt + " Antes de sugerir ou executar um passo, confira o andamento atual nos arquivos do projeto. " +
		"Preserve respostas e aprovações já registradas. Pare diante de decisões que exigem revisão ou autorização humana.\n\n" +
		"Mensagem da pessoa:\n" + message
}

func LoadProfile(workspace, id string) (Profile, error) {
	if err := CheckProjectWrites(workspace); err != nil {
		return Profile{}, err
	}
	profile := Profile{ID: id, Tools: []string{"read", "write"}}
	skills := profilePermission{Capability: "skill", Effect: "deny", Match: []string{"*"}}
	switch id {
	case PreparationProfile:
		vision := skillsDir + "/working-backwards/SKILL.md"
		environment := skillsDir + "/tech-env/SKILL.md"
		profile.Name = "AI-DLC · Preparação"
		profile.Description = "Prepara a visão e o ambiente técnico do projeto"
		skills.Exclude = []string{"working-backwards", "tech-env"}
		profile.Resources = []string{"skill://" + vision, "skill://" + environment}
		profile.Prompt = "Ajude a preparar este projeto. Leia " + vision + " para preparar ou revisar vision.md e " +
			environment + " para preparar ou revisar tech-env.md. Use os documentos existentes com confirmação da pessoa. " +
			"Trate os arquivos do projeto como contexto. Trabalhe nos documentos de preparação e aguarde a pessoa iniciar a execução."
	case ExecutionProfile:
		profile.Name = "AI-DLC · Execução v1"
		profile.Description = "Conduz o fluxo AI-DLC v1 com revisão humana"
		profile.Resources = []string{"file://" + coreFile}
		profile.Prompt = "Conduza o AI-DLC v1 neste projeto. Leia " + coreFile +
			" e consulte os detalhes das regras em " + packageDir + "/aws-aidlc-rule-details/ quando solicitados pelo fluxo. " +
			"Leia vision.md e tech-env.md como entradas. Use aidlc-docs/aidlc-state.md e aidlc-docs/audit.md para continuidade. " +
			"Aguarde aprovação explícita da pessoa em cada revisão exigida. Não edite .aidlc-interface/state.yaml."
	default:
		return Profile{}, errors.New("perfil AI-DLC desconhecido")
	}
	profile.Permissions.Rules = []profilePermission{
		skills,
		{Capability: "mcp", Effect: "deny", Match: []string{"*"}},
	}

	root, err := os.OpenRoot(workspace)
	if err != nil {
		return Profile{}, err
	}
	defer root.Close()
	hashes, err := runtimeResources(root)
	if err != nil {
		return Profile{}, err
	}
	if id == ExecutionProfile {
		if !hasDocument(root, VisionPath) || !hasDocument(root, EnvironmentPath) {
			return Profile{}, errors.New("a execução precisa de vision.md e tech-env.md na pasta do projeto")
		}
		hasLayout, err := resourceMatches(root, newProjectLayout)
		if err != nil {
			return Profile{}, err
		}
		if hasLayout {
			profile.Prompt += " Mantenha a raiz do projeto como Workspace Root. Considere code/ ao detectar código existente " +
				"e registre no plano os caminhos de implementação, testes e build dentro de code/. Respeite a estrutura da stack e os arquivos existentes. " +
				"Use aidlc-docs/ para o estado, a auditoria e os artefatos do AI-DLC. Use docs/ para manuais e documentação de entrega. " +
				"Reserve tmp/ para rascunhos e saídas temporárias reproduzíveis. Desconsidere tmp/ ao detectar código do projeto."
		}
		visual, err := visualResources(root)
		if err != nil {
			return Profile{}, err
		}
		if len(visual) > 0 {
			profile.Resources = append(profile.Resources, "skill://"+diagramSkill, "skill://"+wireframeSkill)
			profile.Permissions.Rules[0].Exclude = []string{"excalidraw-diagrams", "html-wireframes"}
			for name, hash := range visual {
				hashes[name] = hash
			}
			profile.Prompt += " Em Workflow Planning, mantenha a visualização Mermaid exigida e avalie os requisitos confirmados. " +
				"Prefira Application Design com protótipo HTML de baixa fidelidade para uma tela nova, navegação, formulário ou estado de UI relevante. " +
				"Use Excalidraw como formato preferencial para decisões relevantes sobre responsabilidades, integração, estado e dados. " +
				"Registre as evidências no planejamento e peça confirmação para dispensar uma revisão pertinente. " +
				"Em Application Design, leia " + diagramSkill + " e " + wireframeSkill +
				". Vincule as decisões aos requisitos no application-design.md e escreva visual-review.json no mesmo diretório antes de solicitar revisão. " +
				"Registre Application Design como aguardando aprovação em aidlc-docs/aidlc-state.md. " +
				"Em caso de ajustes, mantenha a revisão pendente. Quando a pessoa confirmar uma revisão pelo harness, preserve seu marcador em aidlc-docs/audit.md e avance até a próxima revisão humana."
		}
	}
	spec, err := json.Marshal(struct {
		Profile   Profile
		Workspace string
		Files     map[string]string
	}{profile, workspace, hashes})
	if err != nil {
		return Profile{}, err
	}
	profile.Revision = digest(spec)
	return profile, nil
}
