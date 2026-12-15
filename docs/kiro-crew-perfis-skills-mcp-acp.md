# Como o Kiro Crew configura agentes, skills e MCP sobre ACP

Investigação estática do [repositório oficial](https://github.com/kirodotdev/KiroCrew), feita em 15 de dezembro de 2026. Clone raso em [`../kiro-crew/`](../kiro-crew/), branch `main`, commit [`c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e`][commit]. O projeto declara a versão `0.17.0`. Nenhuma dependência foi instalada, e o gateway, os agentes e os servidores MCP do clone ficaram sem execução. As referências de código apontam para esse commit. [Manifesto][package]

## Resposta à hipótese

**O Kiro Crew monta agentes especializados por papel, etapa ou sessão.** O exemplo mais explícito é o `kirocrew-conductor`, cujo template combina instruções próprias, um conjunto de skills mapeadas e ferramentas MCP para criar sessões de trabalho e acompanhar resultados. O worker é outra configuração e pode receber o kit de um crewmate. O app Auto-Improvement também escolhe templates diferentes para descoberta, implementação e redação de PR. [Materialização do conductor][conductor] · [Spec efetivo do worker][worker-session] · [Papéis no Auto-Improvement][auto-roles] · [Templates do app][auto-manifest]

**A chamada individual de uma ferramenta costuma ser executada dentro da sessão já ativa.** Ela pode ter descrição, schema e regras de uso próprios. Um servidor MCP também pode enviar instruções. Quando uma ferramenta como `session_create` ou `work_dispatch` é usada para delegar, a operação pode abrir outra sessão com um template explícito. Esse é o ponto em que “uma ferramenta leva a outro agente” se confirma no código. O Dev Fleet mostra o caminho direto, em que uma declaração `agentTools` vira um handler do app sem abrir outra conversa. [Criar sessão][session-create] · [Dispatch de trabalho][work-dispatch] · [Ferramenta declarada no Dev Fleet][fleet-tool] · [Handler de ferramentas dos apps][app-tool-handler]

Chamar o Crew de **camada de orquestração e configuração sobre um harness** descreve o papel do gateway. Ele resolve identidade e ambiente, compõe contexto, monta capacidades, escolhe e supervisiona o processo e governa integrações. O harness selecionado executa o loop do modelo, as ferramentas nativas e o cliente MCP. O checkout usa **KAS como backend padrão quando selecionável**. A rota por Kiro CLI que carrega um agente com `--agent` existe, mas é apenas uma das integrações. [Arquitetura][architecture] · [Backend padrão e fallback][backend-default] · [Backend Kiro CLI][kiro-harness] · [Transporte KAS][kas-launch]

## O que pode significar “perfil”

| Conceito | Fonte | Efeito na sessão |
| --- | --- | --- |
| **Template do agente** | `~/.kiro/agents/` ou `.kiro/agents/` do projeto, sujeito ao suporte do harness e à resolução do Crew | Persona, `prompt`, `resources`, ferramentas, MCP, permissões, modelo e hooks. Cada backend consome o subconjunto que consegue representar. |
| **Membro da Crew** | `config.json`, em `agents.<nome>`, e registros de membro | Identidade estável ligada ao template `kiro_agent`, workspace, memória, preferências e contexto particular. Duas identidades podem referenciar o mesmo template. |
| **Perfil de governança** | `profiles/` no diretório de dados do Crew, combinado com a política do host | Restringe as operações por superfície, app ou tarefa. A avaliação usa o teto da política e o perfil ativo, com a regra mais restritiva. |
| **Kit do worker** | Spec do worker base e adições associadas à identidade do Bot ou crewmate | Compõe a configuração efetiva do worker daquela sessão, com instruções adicionais, MCP, recursos, seletores e restrições. |

[Formato de spec][agent-format] · [Resolução de bindings][bindings] · [Perfil de governança][governance] · [Seleção do escopo ativo][governance-active] · [Composição do worker][worker-merge]

O editor de capacidades usa seções como `mcpServers`, `tools`, `allowedTools`, `autoApprove`, `skills`, `prompt`, `model` e `resources`. Para templates com linhagem, o resolver compara a configuração já aceita, a origem atual e os overrides. Uma expansão que requer aprovação pode ficar pendente. Dois membros ligados à mesma definição compartilham as permissões do template. Uma cópia privada permite personalizar essas permissões sem alterar a definição compartilhada. [Seções versionadas][capability-sections] · [Resolução de mudanças][capability-review] · [Limites de configuração por membro][member-files]

### Diagrama de classes e contratos

`ResolvedBindings`, `AcpProvider`, `AcpRuntime` e `AcpSessionHandle` são tipos do código. As demais caixas representam configurações e payloads. A relação entre runtime e handle mostra a rota compartilhada usada por backends compatíveis. Outros caminhos usam um `AcpClient` próprio. [Bindings][bindings-type] · [AcpProvider][provider] · [AcpRuntime][runtime] · [AcpSessionHandle][handle] · [Estratégias de inicialização][provider-modes]

```mermaid
classDiagram
    direction TB
    class CrewMember {
        <<config>>
        kiro_agent
        workspace
        memory_store
    }
    class ResolvedBindings
    class AgentSpec {
        <<config>>
        prompt
        resources
        tools
        mcpServers
        permissions
    }
    class GovernanceProfile {
        <<policy>>
        surface, app, task
    }
    class ContextBuilder
    class AcpProvider
    class AcpRuntime
    class AcpSessionHandle
    class ClientCustomAgent {
        <<KAS payload>>
        id, prompt, tools
        permissions, mcpServers
    }
    class McpServer {
        <<MCP>>
        instructions
        tools
    }

    CrewMember --> ResolvedBindings : seleciona template e contexto
    ResolvedBindings --> AgentSpec : resolve template
    ContextBuilder ..> AgentSpec : monta contexto
    GovernanceProfile ..> AgentSpec : restringe concessoes
    AcpProvider --> AcpRuntime : usa runtime compativel
    AcpRuntime o-- AcpSessionHandle : gerencia sessoes
    AgentSpec ..> ClientCustomAgent : projeta para KAS
    AcpRuntime ..> ClientCustomAgent : envia por ACP
    ContextBuilder ..> AcpProvider : prepara conteudo do turno
    AgentSpec --> McpServer : declara servidores
```

## Do template à sessão ACP

### Materialização e seleção

O spec padrão vem de `config/defaults.json` e dos overrides `~/.kiro/crew/agent.json`, com campos calculados no rebuild. O Crew monta servidores gerenciados, mescla fontes MCP, ajusta seletores de ferramentas e filtra concessões antes de gravar `~/.kiro/agents/kirocrew.json`. O prompt principal do Crew vem de `config/prompt.md` ou da configuração autorizada do operador. No spec nativo gerado, o campo `prompt` pode ser um texto curto que aponta para as instruções entregues no contexto da conversa. O assembly decide se precisa enviar o bloco `[AGENT SYSTEM PROMPT]` ou se o harness já recebeu esse conteúdo sob um canal reconhecido. [Construção do spec][spec-build] · [Rebuild e concessões][spec-final] · [Prompt do spec nativo][prompt-stub] · [Resolução do prompt][prompt-resolve] · [Ordem dos blocos][context-blocks]

`resolve_agent_bindings()` distingue seleção de membro e de template. Selecionar um membro leva ao seu template, workspace, store de memória e preferências de modelo. Uma sessão de template pode usar um agente materializado pelo app ou pelo projeto, sem adotar a identidade de um membro com nome parecido. O Crew normaliza ainda o backend configurado. No caso de uma seleção Kiro CLI persistida, o código pode encaminhá-la ao KAS quando a detecção confirma suporte ao engine v3 e as condições do host permitem. [Bindings][bindings] · [Normalização do backend][backend-normalize] · [Contexto próprio do membro][member-context]

### Como cada rota carrega a configuração

| Rota | Como a sessão recebe o template | Como chega o MCP |
| --- | --- | --- |
| **Kiro CLI nativo** | O launcher monta `kiro-cli acp … --agent <nome>`, com flags de engine conforme a CLI. Ela lê o spec no disco. O Crew pode passar o nome de uma cópia de lançamento ou uma projeção do spec. | A CLI lê `mcpServers` do spec e, conforme opt-in, configurações MCP nativas. Elementos adicionais da sessão podem viajar em `session/new.mcpServers`, incluindo controles do Crew e stubs elegíveis. |
| **KAS** | O processo usa o relay da CLI para o engine v3 ou o bundle do engine escolhido pelo host. O Crew converte o spec em `ClientCustomAgent`, resolve o texto do prompt e envia a definição em `_meta.kiro.customAgents`. A extensão `_meta.kiro.modeId` pode informar o modo inicial. A abertura confere a identidade anunciada e usa `session/set_mode` quando a rota exige ativação. | O descritor pode conter `mcpServers`. O Crew move entradas gerenciadas e outras elegíveis do agente ativo para o array da sessão, evitando dupla declaração quando há stubs. |
| **Outros backends ACP** | O adapter implementa o contrato que o harness realmente oferece. Pode projetar arquivos locais, parâmetros de lançamento, opções de sessão ou contexto. O campo disponível num template depende do adapter e do tipo de sessão. | O Crew projeta o array de sessão nos backends que o aceitam e filtra transportes, seletores e restrições. Há backends com entrega por arquivo de configuração. |

[Launcher Kiro][kiro-harness] · [Relay KAS][kas-launch] · [Bundle KAS][kas-bundle] · [Tradução do spec KAS][kas-translate] · [Modo inicial][kas-mode] · [Confirmação e ativação][activate] · [Hoist dos servidores][kas-hoist] · [Campos por backend][field-matrix]

`cwd` e `mcpServers` fazem parte de `session/new`. Já `_meta.kiro.customAgents` e `_meta.kiro.modeId` pertencem à integração KAS. O projeto também usa canais separados para opções como modelo. Portanto, manter ACP como transporte deixa espaço para a mesma UI dirigir vários backends, com adaptadores próprios onde a configuração do agente exige semântica adicional. [Payload da sessão][session-params] · [Registro de agentes no wire][kas-attach] · [Especificação ACP v1](https://agentclientprotocol.com/protocol/v1/session-setup)

No caso de Codex e Claude, o Crew segue uma integração diferente da observada no Orca. Usa `codex-acp` sobre Codex App Server e `claude-agent-acp` para Claude Code. O adapter Codex recebe o MCP da sessão via `session/new`, com filtro pelas capacidades que anunciou. No Claude, o Crew passa MCP por sessão e pode materializar parte da configuração em `settings.local.json`. O formato de template do Kiro não é um arquivo nativo desses agentes. [Adapter Codex][codex-acp] · [Adapter Claude][claude-acp] · [Campos traduzidos][field-matrix] · [Estudo do Orca](orca-chat-arquitetura.md#resposta-sobre-acp)

```mermaid
sequenceDiagram
    actor U as Usuario ou app
    participant G as Gateway Crew
    participant B as Resolver de bindings
    participant S as Spec e fontes MCP
    participant H as Harness ACP

    U->>G: Abre chat ou solicita uma sessao de trabalho
    G->>B: Resolve membro ou template, workspace e backend
    B-->>G: ResolvedBindings
    G->>S: Resolve prompt, skills, ferramentas e MCP
    alt Kiro CLI nativo
        S-->>G: Spec em disco ou copia de lancamento
        G->>H: Inicia CLI com --agent
        G->>H: initialize
        G->>H: session/new com cwd e MCP adicional
    else KAS
        S-->>G: ClientCustomAgent e array MCP efetivo
        G->>H: Inicializa ou reaproveita o runtime ACP
        G->>H: session/new com customAgents e modo inicial
        H-->>G: ID de sessao e modos
        opt Ativacao solicitada pela rota
            G->>H: session/set_mode
        end
    else Outro backend
        G->>H: Aplica projecao suportada pelo adapter
        G->>H: session/new
    end
    G->>H: session/prompt com contexto aplicavel e pedido
    H-->>G: session/update e resultado do turno
```

O fluxo mostra abertura nova. Retomada usa operações de sessão conforme o backend e pode reconstruir o conjunto MCP ou o registro dos agentes. O runtime pode compartilhar um processo, mantendo handles separados por `sessionId`. Um template especializado, por si só, não exige um subprocesso dedicado. [Abertura da sessão][runtime-create] · [Retomada][runtime-load] · [Runtime e handles][runtime-layout] · [Montagem do primeiro contexto][context-start] · [Envio do turno][session-prompt]

## Skills, steering e instruções

O mapeamento explícito usa `resources` com URIs `skill://`. `agent_skill_globs()` lê o spec efetivo e expande os padrões contra os caminhos correspondentes, incluindo o projeto ativo. `file://` carrega arquivos de contexto ou steering por uma rota distinta. O dispatcher de contexto e a busca de skills consultam o template efetivo da sessão, inclusive o kit do worker quando ele está associado a um membro. [Scope de skills][skill-globs] · [Scope da sessão][session-skills] · [Steering do spec][steering] · [Spec efetivo do worker][worker-session]

| Caso | O que o Crew entrega |
| --- | --- |
| Template padrão ou worker compatível sem mapeamento | Diretório de descoberta com limite de tamanho e acesso ao catálogo elegível pela busca. O worker padrão acompanha a seleção de skills do template de origem quando ela existe. |
| Template com `skill://` | Diretório e busca no conjunto resolvido pelo mapeamento, com as regras de fontes e extensões do runtime. Uma seleção que não encontra arquivos não vira catálogo inteiro. |
| Template customizado sem mapeamento | O Crew normalmente não injeta seu catálogo. A rota nativa do Kiro CLI pode emprestar as árvores de skills herdadas se a configuração permitir. |
| Skill `always: true` | O corpo entra na abertura de sessões elegíveis, sujeito às admissões e limites do grupo aplicável. |
| Skill sob demanda | O contexto inicial mostra metadados com orçamento. O agente pode pedir `skill_search` para listar, buscar ou ler o corpo pelo identificador. Há também referência explícita por `$skill`. |

[Plano de injeção][skills-plan] · [Catálogo padrão e worker][whole-catalog] · [Entrega de skills][skills-delivery] · [Busca e leitura][skill-search] · [Guia de skills][skills-guide]

O default de `skills.max_triggered` é **0**. A especialização dos templates vem do contexto inicial, do mapeamento e da ativação explícita ou sob demanda. Um worker pode receber uma lista de skills para matching por turno via criação da sessão. Essa lista limita o matching, enquanto o template continua definindo o escopo geral de descoberta. No caminho nativo, o Crew pode montar uma cópia para servir skills pelo seu próprio `skill_search`, com o spec autoral preservado. No KAS, há regras na capacidade `skill` para estreitar o catálogo nativo quando o engine oferece a semântica necessária. [Defaults de skills][skills-config] · [Skills selecionadas no worker][worker-triggers-doc] · [Projeção nativa][native-skill-projection] · [Escopo nativo KAS][kas-skills]

Instalar um app e habilitar uma skill para um template são decisões distintas. O manifesto pode declarar diretórios de skills, arquivos de agentes e servidores MCP. O Crew registra os diretórios de skills do app no catálogo e materializa cópias dos agentes, aplicando política e referências MCP. Um template customizado continua sujeito à sua seleção de `resources`; a simples presença dos dois campos no manifesto do app não prova que todos os agentes dele carreguem todas as skills. [Manifesto de app][manifest-resources] · [Registro das skills][app-skills] · [Materialização dos agentes][app-agents] · [MCP em agentes de app][app-agent-mcp]

## MCP, visibilidade e autorização

A montagem envolve decisões distintas. **Declarar servidor** define transporte e configuração. **Expor ferramenta** usa seletores como `@servidor` e `@servidor/ferramenta` em `tools`, com exclusões e filtros. **Autorizar execução** passa por permissões efetivas, `allowedTools`, autoaprovação do servidor e gate aplicável. Os writers filtram concessões para evitar que uma preaprovação permaneça onde a política exige avaliação. Nos caminhos com gate, o host pode considerar sessão, app, perfil e argumentos reais. Nos servidores gerenciados do Crew pode haver filtragem adicional de `tools/list` e `tools/call` pela política da sessão. [Campos de tools e permissões][tool-fields] · [Allowlist da sessão][mcp-allowlist] · [Filtragem dos grants][spec-final] · [Avaliação da governança][governance-permits] · [Política de MCP dos apps][app-mcp-policy]

No agente padrão, o rebuild converge defaults, overrides, servidores gerenciados, ativos de apps, configuração global do Kiro e store MCP do Crew. O merge considera a origem de cada entrada. O gerado normalmente fixa `includeMcpJson: false` porque o Crew já montou o conjunto a partir das suas fontes. Uma definição customizada pode optar por outras fontes conforme o backend. A tradução para ACP normaliza stdio e servidores com URL, exclui entradas silenciadas e entrega somente o que a rota suporta. Quando há pooling e stubs configurados, o stub recebe chamadas do harness e encaminha para o backend compartilhado, com identidade do chamador. [Ordem de merge][mcp-merge-doc] · [Merge de fontes][mcp-merge] · [Default do spec][defaults] · [Elementos ACP][mcp-element] · [Filtro de servidores][mcp-session] · [Montagem de stubs][mcp-pooled] · [Encaminhamento de stub][mcp-stubs]

A regra de um servidor pode viajar no `instructions` de seu `initialize` MCP. A regra de uma ferramenta pode viajar no `description` do schema que o harness consulta. Uma skill, em contraste, contém um procedimento de trabalho e pode orientar quando combinar várias ferramentas. O Tool Search carrega definições de ferramentas disponíveis. `skill_search` carrega instruções de skills. As duas buscas operam sobre catálogos distintos. [Resposta initialize MCP][mcp-instructions] · [Instruções de servidor e ferramenta][mcp-instructions-doc] · [Ponteiros para as ferramentas de cada backend][tool-names] · [Busca de skills][skill-search]

```mermaid
sequenceDiagram
    participant Model as Modelo na sessao ativa
    participant Harness as Harness e cliente MCP
    participant Server as Servidor MCP ou stub
    participant Gateway as Gateway Crew
    participant App as Handler do app ou backend MCP

    Harness->>Server: MCP initialize e tools/list
    Server-->>Harness: Instrucoes e definicoes elegiveis
    Model->>Harness: Seleciona uma ferramenta
    opt Execucao exige decisao do Crew
        Harness-->>Gateway: Pedido de permissao ou hook aplicavel
        Gateway-->>Harness: Decisao efetiva
    end
    Harness->>Server: tools/call
    alt Tool declarada por app via kirocrew-core
        Server->>Gateway: Encaminha nome e argumentos
        Gateway->>App: Valida e chama a rota registrada
        App-->>Gateway: Resultado da operacao
        Gateway-->>Server: Resultado
    else Servidor independente ou backend compartilhado
        Server->>App: Handler local ou encaminhamento pelo stub
        App-->>Server: Resultado
    end
    Server-->>Harness: Resultado MCP
    Harness-->>Model: Insere resultado na sessao atual
    Harness-->>Gateway: Eventos ACP de ferramenta quando emitidos
```

No caminho direto, o handler do app recebe a operação e devolve o resultado. Se a função da ferramenta for criar trabalho delegado, o handler pode acionar o gerenciador de sessões. Por exemplo, `session_create` resolve o agente explicitamente indicado ou herda o template do chamador em um caminho comum. Em uma delegação a template feita por membro, a persona da sessão filha pode mudar enquanto a identidade e a memória do membro permanecem associadas. [Registro e schemas do app][app-tool-schema] · [Handler MCP][app-tool-mcp] · [Validação do gateway][app-tool-handler] · [Seleção da sessão filha][session-create] · [Herança em delegação][member-dispatch]

## Dois exemplos que mostram onde está a especialização

**Conductor e worker.** O autor do template do conductor define o charter e mapeia `goal-conductor`, `dashboard` e as skills de visuais usadas pelo prompt. Monta ferramentas de coordenação em `kirocrew-dashboard` e `kirocrew-work`. A skill contém o procedimento de patrulha, delegação e aceitação. Ao abrir um worker, a escolha do template delimita suas ferramentas e o kit do membro pode acrescentar instruções, recursos e servidores. Assim, a especialização está na sessão e na função que ela cumpre na tarefa. [Spec do conductor][conductor] · [Mapeamento do prompt para skills][map-prompt-skills] · [Skill goal-conductor][goal-skill] · [Worker derivado][worker-base] · [Kit efetivo][worker-merge]

**Auto-Improvement e Dev Fleet.** O manifesto Auto-Improvement declara quatro arquivos de agente, duas skills e um servidor MCP. Os papéis persistentes Scout e Engineer têm descrições e templates próprios. O runner de descoberta passa seu `agent_name` à fábrica do provedor. O template PR Author tem `tools: []`, uma especialização por instrução e formato de saída. Já `pod_up` do Dev Fleet é uma ferramenta descrita no manifesto e encaminhada ao backend do app. Ela exemplifica o uso de instruções e schema no próprio tool. [Manifesto Auto-Improvement][auto-manifest] · [Papéis Scout e Engineer][auto-roles] · [Seleção de runtime da etapa][auto-runner] · [PR Author][auto-pr-author] · [Definição no Dev Fleet][fleet-tool]

### Quando uma ferramenta abre outro agente

`work_dispatch` registra a tarefa, abre uma sessão com o agente escolhido, vincula a tarefa à sessão e só então envia o primeiro pedido. A ferramenta retorna a identidade da sessão ao conductor, que pode acompanhar o trabalho. As opções de `agent`, `backend` e `skills` decorrem dos argumentos da delegação e da validação do Crew. Nesse caminho, uma nova conversa tem seu próprio perfil efetivo e pode rodar num processo já existente. [Implementação em quatro etapas][work-dispatch] · [Herança em delegação][member-dispatch] · [Runtime e handles][runtime-layout]

```mermaid
sequenceDiagram
    participant C as Sessao do conductor
    participant D as Tool work_dispatch
    participant L as Work ledger
    participant G as Gateway de sessoes
    participant W as Sessao do worker

    C->>D: Informa agente, tarefa e criterio de aceite
    D->>L: Cria item de trabalho
    L-->>D: item_id
    D->>G: Abre sessao com o template solicitado
    G-->>D: Chave da nova sessao
    D->>L: Vincula item a sessao
    L-->>D: Confirma vinculo
    D->>G: Envia o primeiro pedido ao destino
    G->>W: Entrega pedido com o contexto do worker
    D-->>C: Retorna item e chave para acompanhamento
```

## Relação com o AI DLC Interface

O [estudo do Orca](orca-chat-arquitetura.md) rastreou como diferentes agentes publicam eventos que convergem numa interface de conversa. O padrão complementar do Crew é resolver **uma configuração efetiva por sessão** antes do primeiro prompt. Ela inclui template, workspace, instruções, escopo de skills, seletores de ferramentas e servidores MCP. Um cliente como o AI DLC pode modelar isso internamente e entregar ao backend o que ele suporta. ACP padrão pode transportar `cwd`, `mcpServers` e mensagens. Seleção de template por arquivo, registro de `ClientCustomAgent`, permissões nativas e isolamento do escopo exigem suporte ou adaptação do backend. A UI pode mostrar atividades compartilhadas sem exigir que todos os agentes consumam a mesma configuração no wire. [Chat ACP atual do AI DLC](../internal/agents/chat.go#L46-L119) · [Contrato ACP](https://agentclientprotocol.com/protocol/v1/session-setup) · [Diferenças de projeção no Crew][field-matrix]

## Verificação reproduzível

```sh
git -C kiro-crew config --get remote.origin.url
git -C kiro-crew rev-parse --is-shallow-repository
git -C kiro-crew rev-list --count HEAD
git -C kiro-crew log -1 --format='%H %cI %s'
git -C kiro-crew status --porcelain
```

A origem configurada é `https://github.com/kirodotdev/KiroCrew.git`. O Git retornou `true` para clone raso, `1` para a contagem a partir de `HEAD` e status limpo. As referências foram conferidas no clone. Os quatro diagramas Mermaid geraram SVG com o Pele da instalação local do Orca, em Chromium headless. A leitura confirma os caminhos e defaults implementados no checkout. A escolha efetiva do backend, os servidores MCP montados e a autorização de uma chamada real dependem de versão, credenciais, política e ambiente e não foram verificados em execução.

[commit]: https://github.com/kirodotdev/KiroCrew/commit/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e
[package]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/pyproject.toml#L5-L10
[architecture]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/docs/architecture/overview.md#L15-L43
[conductor]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/agent_materialization/conductor_agents.py#L730-L804
[worker-session]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/mate_worker.py#L1073-L1105
[worker-merge]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/mate_worker.py#L525-L595
[worker-base]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/agent_materialization/worker_agent.py#L659-L716
[auto-roles]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/apps/builtins/auto_improvement/backend/crew.py#L36-L54
[auto-manifest]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/apps/builtins/auto_improvement/app.json#L25-L50
[auto-runner]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/apps/builtins/auto_improvement/spine/agent_runner.py#L879-L917
[auto-pr-author]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/apps/builtins/auto_improvement/agents/pr-author.json#L1-L7
[fleet-tool]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/apps/builtins/dev_fleet/app.json#L63-L75
[goal-skill]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/builtin_skills/goal-conductor/SKILL.md#L1-L42
[map-prompt-skills]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/agent_materialization/skill_resources.py#L65-L85
[session-create]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/dashboard/session_control_parts/session_create.py#L476-L516
[work-dispatch]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/mcp_dashboard_session_runs.py#L1582-L1697
[member-dispatch]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/docs/architecture/context-management.md#L1090-L1115
[member-context]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/context_assembly/member.py#L388
[member-files]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/docs/architecture/context-management.md#L1117-L1135
[agent-format]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/agent_spec_format.py#L1-L34
[bindings]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/config/loader_agents.py#L184-L229
[bindings-type]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/config/sections_session.py#L852
[capability-sections]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/agent_state.py#L197-L208
[capability-review]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/agent_capabilities.py#L281-L329
[governance]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/platform/governance.py#L1-L18
[governance-active]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/platform/governance_profiles.py#L1581
[governance-permits]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/platform/governance_profiles.py#L1374-L1398
[backend-default]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/agent_sdk/backends.py#L564-L571
[backend-normalize]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/config/loader_builders.py#L554-L585
[kiro-harness]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/acp/harness/kiro.py#L123-L155
[kas-launch]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/acp/kas_transport.py#L121-L161
[kas-bundle]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/acp/kas_transport.py#L173-L202
[kas-translate]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/acp/kas_agents.py#L1-L64
[kas-mode]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/acp/harness/kas.py#L1524-L1585
[activate]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/acp/runtime_session_create.py#L1480-L1553
[kas-hoist]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/acp/runtime_session_create.py#L594-L645
[field-matrix]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/docs/agent-spec-fields.md#L240-L259
[session-params]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/acp/_dispatch.py#L128-L164
[kas-attach]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/acp/_dispatch.py#L184-L244
[provider]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/providers/acp.py#L147
[provider-modes]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/docs/system-specs/modules/providers.md#L2342-L2361
[runtime]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/acp/runtime_class.py#L81
[handle]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/acp/session_handle_class.py#L96
[runtime-layout]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/acp/runtime.py#L1-L13
[runtime-create]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/acp/runtime_session_create.py#L690-L728
[runtime-load]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/acp/runtime_session_load.py#L602-L626
[session-prompt]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/acp/session_handle_turn.py#L266-L298
[spec-build]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/agent_parts/spec_build.py#L615-L679
[spec-final]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/agent_parts/spec_rebuild.py#L849-L880
[prompt-stub]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/agent_parts/spec_build.py#L531-L561
[prompt-resolve]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/context_assembly/agent_spec.py#L1095-L1144
[context-blocks]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/docs/architecture/context-management.md#L54-L87
[context-start]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/context_assembly/session_start.py#L271-L310
[skill-globs]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/agent_discovery_parts/skill_scope.py#L182-L286
[session-skills]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/agent_discovery_parts/skill_scope.py#L334-L372
[whole-catalog]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/agent_discovery_parts/skill_scope.py#L48-L55
[skills-plan]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/context.py#L1471-L1513
[skills-delivery]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/skill_runtime/delivery.py#L253-L324
[skill-search]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/mcp_tools/skills.py#L46-L123
[skills-guide]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/docs/skills.md#L3-L13
[skills-config]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/config/memory_sections.py#L1443-L1475
[worker-triggers-doc]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/docs/architecture/context-management.md#L945-L978
[native-skill-projection]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/acp/skill_projection_parts/preparation.py#L244-L286
[kas-skills]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/acp/kas_skill_scope.py#L1-L45
[steering]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/context_assembly/agent_spec.py#L242-L298
[manifest-resources]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/docs/app-kit/manifest-reference.md#L109-L118
[app-skills]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/apps/bridges_skills.py#L138-L167
[app-agents]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/apps/bridges_agents.py#L1122-L1160
[app-agent-mcp]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/apps/bridges_agents.py#L1292-L1322
[mcp-merge-doc]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/docs/architecture/mcp.md#L72
[mcp-merge]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/agent_materialization/mcp_sources.py#L753-L815
[mcp-element]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/acp/session_mcp.py#L195-L254
[mcp-session]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/acp/session_mcp.py#L1066-L1116
[mcp-allowlist]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/acp/session_mcp_tools_allowlist.py#L14-L64
[mcp-pooled]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/acp/runtime_session_setup.py#L159-L216
[mcp-stubs]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/mcp_gateway/backend_stubs.py#L1-L15
[mcp-instructions]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/mcp_shared_listing.py#L117-L147
[mcp-instructions-doc]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/docs/architecture/mcp.md#L4431-L4490
[app-mcp-policy]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/docs/architecture/mcp.md#L3183-L3211
[tool-fields]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/docs/agent-spec-fields.md#L824-L869
[tool-names]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/context_assembly/tool_names.py
[defaults]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/config/defaults.json#L69-L75
[app-tool-schema]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/apps/app_agent_tools.py#L487
[app-tool-mcp]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/mcp_tools/app_tools.py#L138-L175
[app-tool-handler]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/dashboard/handlers/app_agent_tools.py#L129-L183
[codex-acp]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/acp/harness/codex.py#L1-L13
[claude-acp]: https://github.com/kirodotdev/KiroCrew/blob/c1740eb61f6e29f8dfce0945fdc861e6eb55eb6e/src/kiro_crew/acp/harness/claude.py#L554-L591

