# Como o Orca renderiza as conversas do Codex e do Claude

Investigação de código-fonte do [Orca oficial](https://github.com/stablyai/orca), feita em 15 de dezembro de 2026. O clone está em [`../orca/`](../orca/), na branch `main`, commit [`7f3c8e2a6e599b2986adc08bf8079fd635db6651`][commit]. O Git confirmou clone raso e um commit acessível a partir de `HEAD`. A versão declarada em `package.json` é `1.4.214`. A análise é estática. Nenhum pacote foi instalado e nenhum build, teste, agente ou aplicativo do clone foi executado. Os links de código fixam o commit. [Manifesto do Orca][package]

## Resposta sobre ACP

**O Orca usa ACP para parte dos agentes. O chat estruturado de Codex usa Codex App Server, e o de Claude usa Claude Agent SDK**, que inicia e controla Claude Code em **stream-json**. O registro do Orca contém entradas distintas para `codex`, `claude`, `acp` e `pi`, com uma fábrica de adaptador para cada caso. A busca no manifesto, lockfile e código de produção de `src/main` e `src/shared` também não encontrou `codex-acp`, `claude-agent-acp` ou um import de `@agentclientprotocol`. A prova da rota vem do registro e do código que abre as conexões. [Catálogo de runtimes][runtime-catalog] · [Seleção de adaptadores][runtime-registration] · [Conexão do Codex][codex-connection] · [Conexão do Claude][claude-sdk]

| Superfície | Como o agente roda | De onde vêm as mensagens e ferramentas |
| --- | --- | --- |
| Chat estruturado de Codex | Processo `codex app-server` com JSON-RPC bidirecional em JSON por linha | Notificações de turnos, itens e deltas do App Server, mais suas requisições de aprovação e entrada |
| Chat estruturado de Claude | Claude Agent SDK `query()` com processo Claude Code stream-json | Mensagens e eventos parciais do SDK, blocos `tool_use` e `tool_result`, callbacks de permissão |
| Chat estruturado ACP | Cliente ACP do Orca conversa com a CLI do agente compatível | `session/update`, chamadas de permissão e resposta de `session/prompt` |
| Chat sobre terminal | CLI interativa numa PTY, com um compositor e um transcript em cima | Arquivos de sessão do agente, decodificados pelo Orca, complementados por estado e hooks quando aplicável |
| Terminal | CLI interativa numa PTY | Saída da CLI interpretada pelo xterm.js, incluindo a interface de terminal do agente |

[Integrações estruturadas][runtime-catalog] · [Documentação do Chat UI][orca-chat-doc] · [Terminal xterm.js][terminal-xterm]

## Caminho de uma mensagem

```mermaid
flowchart LR
    UI["Chat UI do Orca"]
    Host["Host de sessões estruturadas"]
    CX["Codex App Server"]
    CL["Claude Code via Agent SDK"]
    ACP["Agente compatível com ACP"]
    Journal["Journal e projeção de transcript"]

    UI -->|"send, cancel, respostas a cartões"| Host
    Host <-->|"JSON-RPC do Codex"| CX
    Host <-->|"stream-json e callbacks"| CL
    Host <-->|"ACP v1"| ACP
    Host -->|"itens, revisões e estado"| Journal
    Journal -->|"snapshot, atualizações e detalhes"| UI
```

O renderer chama o runtime por métodos como `agentSession.create`, `agentSession.send`, `agentSession.subscribe` e `agentSession.history`. O adaptador de cada agente traduz a entrada e interpreta as respostas. O journal recebe os itens por uma interface de escrita comum. O contrato contém linhas de mensagem, ferramenta, diff, aprovação, pergunta, estado e turno, com identidade de item e posição. Assim, uma resposta pode ocupar a mesma linha enquanto cresce e uma ferramenta ganha resultado no item ao qual pertence. O desktop usa Electron e React. Os clientes pareados consomem a API do host que detém a sessão, e o mobile também assina `agentSession.subscribe`. [Métodos de sessão][session-rpc] · [Subscription][session-subscribe] · [Entrada do journal][journal-sink] · [Tipos do journal][journal-types] · [Subscription mobile][mobile-subscribe] · [Manifesto][package]

## Codex

1. **Abrir a conversa.** O Orca resolve o executável, os argumentos, o diretório de trabalho e o ambiente do agente, incluindo o perfil de conta aplicável. A resolução acrescenta `app-server` ao comando. No transporte por pipes, o cliente escreve JSON terminado em quebra de linha no stdin e recebe mensagens pela saída do processo. Faz `initialize`, anuncia `initialized` e abre ou retoma a thread com `thread/start` ou `thread/resume`. A implementação também tem caminhos para servidores compartilhados e reanexação via relay. [Resolução do comando][codex-launch] · [Handshake][codex-handshake] · [Abertura da thread][codex-thread] · [Relay][codex-relay]
2. **Enviar e interromper.** `turn/start` leva `threadId`, conteúdo, ID da mensagem do cliente e parâmetros aplicáveis de modelo, colaboração e permissões. O adaptador usa `turn/steer` para direcionar um turno ativo e `turn/interrupt` para interrompê-lo. O Orca usa `turn/completed` e o estado informado pelo provedor para assentar o turno. [Início do turno][codex-turn] · [Steer][codex-steer] · [Interrupção][codex-interrupt] · [Liquidação do turno][codex-turn-end]
3. **Exibir a resposta.** `item/started` e `item/completed` delimitam itens. O Orca acumula deltas como `item/agentMessage/delta`, resumos de raciocínio e `item/commandExecution/outputDelta`, associando-os à identidade do item. A tradução trata `agentMessage`, `commandExecution`, `fileChange`, `mcpToolCall` e outros tipos. Alterações de arquivos podem virar um diff quando há patch suficiente. Chamadas MCP carregam dados como nome, argumentos e resultado, quando emitidos pelo agente. [Eventos em streaming][codex-stream-events] · [Ciclo do item no journal][codex-journal-items] · [Tradução de itens][codex-items]
4. **Responder a permissões e perguntas.** O App Server pode enviar requisições como `item/commandExecution/requestApproval`, `item/fileChange/requestApproval`, `item/tool/requestUserInput` e `mcpServer/elicitation/request`. O Orca registra o pedido, apresenta um cartão e devolve a resposta ao request correspondente. Para aprovações suportadas, o mapeamento inclui `accept`, `acceptForSession`, `decline` e `cancel`. A política do turno pode passar parâmetros de sandbox e revisão ao Codex. O dispatcher aplica respostas específicas a requisições sem suporte, incluindo `success: false` para `item/tool/call`. Isso torna explícita a diferença entre uma chamada observada no transcript e uma ferramenta dinâmica entregue ao cliente para execução. [Registro de prompts][codex-prompts] · [Respostas de aprovação][codex-prompt-replies] · [Política do turno][codex-permissions] · [Dispatcher de requisições][codex-server-requests]

O ciclo de inferência, a execução das ferramentas nativas e seus resultados ficam no Codex. A responsabilidade do Orca passa por configurar e supervisionar a sessão, oferecer ações e integrações de host, registrar eventos e desenhar a conversa. [Código do App Server no Orca][codex-connection] · [Documentação oficial do App Server](https://learn.chatgpt.com/docs/app-server)

## Claude

1. **Abrir a conversa.** O Orca declara `@anthropic-ai/claude-agent-sdk` na versão `0.3.346` neste checkout. `openClaudeStreamJsonConnection()` carrega o SDK e chama `query()` com uma fila assíncrona de mensagens, `cwd`, ambiente, caminho da CLI e um `spawnClaudeCodeProcess` sob gestão do Orca. Habilita `includePartialMessages` e `replay-user-messages`, usa o preset `claude_code` e as fontes de configuração do Claude. Há também um transporte para reanexar uma sessão mantida pelo relay. [Dependência][package] · [Query e spawn][claude-sdk] · [Opções de lançamento][claude-options] · [Relay do Claude][claude-relay]
2. **Exibir a resposta.** O Orca consome as mensagens da query conforme chegam. `stream_event` e `content_block_delta` alimentam texto e raciocínio parciais. A tradução usa identidade da sessão e do bloco para posicionar o texto e reconciliar o conteúdo final com o que já apareceu. `tool_use` identifica a chamada. `tool_result` aponta para ela por `tool_use_id`. O resultado revisa o mesmo item com saída e estado de sucesso ou falha quando informados. `parent_tool_use_id` ajuda a atribuir conteúdo a trabalho filho. [Leitura do SDK][claude-sdk-read] · [Identidade de blocos][claude-blocks] · [Journal de mensagens e resultados][claude-journal] · [Tradução de ferramentas][claude-items]
3. **Responder a permissões e perguntas.** O SDK chama `canUseTool` quando a política do Claude delega uma decisão. O Orca pode devolver uma resposta imediata segundo a política aplicável ou registrar a solicitação e esperar a decisão da UI. O resultado volta como `allow` ou `deny`. O mesmo caminho de prompts trata perguntas estruturadas, como `AskUserQuestion`, e `onElicitation` recebe formulários de servidores MCP. Aborto do provedor encerra a espera. O SDK oferece também comandos para interromper, trocar modelo e atualizar o modo de permissão. [Callbacks de permissão][claude-permissions] · [Registro de prompts][claude-prompts] · [Controle da query][claude-control] · [Permissões do Claude Agent SDK](https://code.claude.com/docs/en/agent-sdk/permissions)

A ferramenta normal de Claude Code, como `Bash`, `Read` ou `Edit`, roda sob a lógica do Claude. O Orca recebe o pedido e a evidência que o SDK publica. Uma aprovação pode existir antes do resultado, e uma ferramenta autorizada pela política do agente pode aparecer somente como atividade. [Registro de ferramentas][claude-journal] · [Política do SDK](https://code.claude.com/docs/en/agent-sdk/permissions)

## Onde o ACP entra

O Orca implementa um cliente **ACP v1** em `src/main/acp`, com schemas gerados, transporte de processo, negociação de capacidades e ajustes por agente. A implementação faz `initialize`, consegue abrir sessão por `session/new` e usa comandos de retomada conforme o agente. Durante `session/prompt`, interpreta `session/update` com variantes como `agent_message_chunk`, `agent_thought_chunk`, `tool_call` e `tool_call_update`. O canal é bidirecional, com `session/request_permission` para decisões e `session/cancel` para cancelamento. As capacidades padrão de acesso a arquivos e terminal oferecidas pelo cliente aparecem como desabilitadas na inicialização, antes de eventuais opções específicas. Isso é diferente das ferramentas de arquivos e terminal que o agente já possui do próprio lado. [Versão e schemas][acp-schema] · [Conexão ACP][acp-connection] · [Inicialização, prompt e cancelamento][acp-runtime] · [Abertura de sessão][acp-setup] · [Tradução de updates][acp-updates] · [Permissões ACP][acp-permissions] · [Especificação ACP v1](https://agentclientprotocol.com/protocol/v1/prompt-turn)

Exemplos do registro são OpenCode (`opencode acp`), Gemini CLI (`gemini --acp` com argumentos adicionais do Orca), Kiro (`kiro-cli acp` com opções da integração) e DeepSeek Harness (`dsh --profile acp`). O registro também inclui Grok, OMP, Antigravity, Copilot, Kimi, Cursor, Hermes, Goose, Auggie, Kilo, MiMo, Droid, Qwen, Cline, Devin, CodeBuddy e Qoder CN. A entrada de Pi segue seu próprio runtime RPC. O registro comprova as rotas disponíveis no código. Versão de CLI, autenticação, ambiente e capacidades do host determinam o que pode rodar em uma sessão concreta. [Registro ACP][acp-registry] · [Comandos Kiro e DSH][acp-commands] · [Gemini][gemini] · [Registro de Pi, Codex e Claude][runtime-catalog]

| Interface | Conecta | Exemplo neste Orca |
| --- | --- | --- |
| Codex App Server | Cliente rico ao runtime do Codex | `turn/start`, `item/agentMessage/delta` |
| Claude Agent SDK | Aplicação ao Claude Code | `query()`, `canUseTool`, blocos de mensagem |
| ACP | Cliente compatível a agente compatível | `session/prompt`, `session/update` |
| MCP | Agente ou host a servidor de ferramentas e recursos | Status de servidores, chamada de ferramenta, leitura de recurso |
| RPC do Orca | UI desktop, web ou mobile ao host Orca | `agentSession.send`, `agentSession.subscribe`, resposta a cartões |

[Registro de runtimes][runtime-registration] · [RPC do Orca][session-rpc] · [RPC de MCP do Orca][mcp-rpc] · [Visão geral do ACP](https://agentclientprotocol.com/protocol/v1/overview)

## Como o transcript vira interface

O chat estruturado do desktop tem três representações. `AgentJournalRenderItem` é o item publicado pelo host. `NativeChatMessage` é a projeção que o renderer usa para texto, chamadas, resultados e outros blocos. `NativeChatTranscriptSlot` descreve o que a lista vai montar, incluindo grupos de atividade, recibos e linhas de subagentes. O mesmo item pode ganhar várias revisões sem virar várias bolhas. Também pode ocupar um grupo recolhido ou contribuir só com estado de turno. [Contrato do item][render-journal-item] · [Projeção do item][render-project-item] · [Tipos de mensagem e bloco][render-message-types] · [Tipos de slot][render-slot-types]

### Diagrama de classes e contratos

O diagrama usa os nomes do código. As duas classes de adaptador e a classe de publicação são implementações TypeScript. As demais caixas mostram contratos de dados, uma interface de leitura e componentes React funcionais. As setas descrevem composição e fluxo de dados. [Adaptador Codex][render-codex-adapter] · [Adaptador Claude][render-claude-adapter] · [Publicação do host][render-subscribers] · [Contrato de leitura][render-read-contract] · [Vista da conversa][render-structured-view]

```mermaid
classDiagram
    direction TB
    class CodexStructuredSessionAdapter
    class ClaudeStructuredSessionAdapter
    class AgentSessionSubscribers
    class AgentJournalRenderItem {
        +string itemId
        +number revision
        +number sequence
        +AgentJournalItemBody body
    }
    class AgentJournalItemBody {
        <<union>>
        message, tool-call, diff
        approval, question, status, turn
    }
    class StructuredAgentSessionReadOwner {
        <<interface>>
        +getSnapshot()
        +subscribe(listener)
        +loadOlder()
    }
    class NativeChatMessage {
        +string id
        +NativeChatRole role
        +NativeChatBlock[] blocks
    }
    class NativeChatBlock {
        <<union>>
    }
    class NativeChatTranscriptSlot {
        <<union>>
        message ou subagent
    }
    class NativeChatMessageList {
        <<React>>
    }
    class NativeChatTranscriptRow {
        <<React>>
    }
    class MessageRow {
        <<React>>
    }

    CodexStructuredSessionAdapter ..> AgentJournalRenderItem : alimenta o journal
    ClaudeStructuredSessionAdapter ..> AgentJournalRenderItem : alimenta o journal
    AgentSessionSubscribers ..> AgentJournalRenderItem : publica itens
    AgentJournalRenderItem *-- AgentJournalItemBody : body
    StructuredAgentSessionReadOwner ..> AgentSessionSubscribers : via agentSession.subscribe
    AgentJournalRenderItem ..> NativeChatMessage : projeta
    NativeChatMessage *-- NativeChatBlock : blocks
    NativeChatTranscriptSlot --> NativeChatMessage : slot de mensagem
    NativeChatMessageList ..> NativeChatTranscriptSlot : organiza
    NativeChatMessageList ..> NativeChatTranscriptRow : monta via viewport
    NativeChatTranscriptRow ..> MessageRow : delega a mensagem
```

### Da aba à linha React

| Etapa | Arquivo e símbolo | Responsabilidade |
| --- | --- | --- |
| Montagem | [`NativeChatView.tsx`][render-view-entry] · [`NativeChatStructuredSession.tsx`][render-structured-view] | Seleciona a vista estruturada ou a apoiada no terminal. A vista estruturada liga sessão, transcript de subagentes, composer e área de prompts. |
| Leitura compartilhada | [`use-structured-agent-session-read.ts`][render-read-hook] · [`structured-agent-session-read-owner-registry.ts`][render-read-registry] | Usa um leitor por host e sessão. O hook React chama `useSyncExternalStore` sobre o leitor. Aberturas recentes podem reaproveitar o transcript em memória. |
| Transporte | [`runtime-rpc-subscribe.ts`][render-rpc-transport] · [`structured-agent-session-subscribe-method.ts`][session-subscribe] | A assinatura local passa pela API de preload do Electron. Um cliente pareado assina pelo ambiente remoto. O host pode iniciar com snapshot ou retomar do cursor informado. |
| Estado | [`structured-agent-session-frame-handler.ts`][render-frame-handler] · [`structured-agent-session-reducer.ts`][render-reducer] | Trata `snapshot`, `reset`, `batch` e fim do stream. O reducer valida o cursor, atualiza itens, remove IDs aposentados e mantém a janela de histórico e as submissões. |
| Projeção | [`use-structured-agent-session-transcript.ts`][render-transcript-hook] · [Projeção desktop][ui-projection] · [`structured-agent-session-item-blocks.ts`][render-item-blocks] | Escolhe o histórico ou a ponta ao vivo, aplica o limite do último `/clear` e cruza envios locais com o journal. Converte cada item projetável em mensagem e blocos. |
| Agrupamento | [`use-native-chat-transcript-projection.ts`][render-projection-hook] · [Unidades de agrupamento][ui-fold] · [`native-chat-transcript-slots.ts`][render-slot-builder] | Separa a conversa principal dos subagentes, agrupa trechos por turno e gera slots de mensagens, atividade e subagentes. |
| Montagem das linhas | [`NativeChatMessageList.tsx`][render-message-list] · [`NativeChatTranscriptItems.tsx`][render-transcript-items] · [`NativeChatTranscriptRow.tsx`][ui-transcript-row] | Interliga histórico, posição de rolagem e viewport. A lista usa chaves estáveis, estimativa e medição de alturas e margem de renderização ao redor da área visível. |
| Escolha do componente | [`NativeChatMessageRow.tsx`][render-message-row] · [`NativeChatAssistantMessageRow.tsx`][render-assistant-row] | `MessageRow` escolhe entre mensagem do usuário, raciocínio, avisos e resposta do agente. A resposta compõe Markdown, anexos, ferramentas e ações da mensagem. |

### Sequência de uma resposta em streaming

A primeira gravação estabelece a posição da linha no journal. Codex e Claude podem então publicar uma versão do texto em memória para quem está vendo a conversa entre gravações intermediárias. `StructuredAgentSessionLiveTextRows` reaproveita os metadados da linha já gravada. No Codex, o caminho transitório de texto é para resposta e raciocínio. A saída de comando progride por gravações intermediárias, com limite de idade para a saída ainda pendente de gravação. [Streaming Codex][render-codex-streams] · [Checkpoints Claude][render-claude-checkpoints] · [Linhas de texto ao vivo][render-live-text-rows]

```mermaid
sequenceDiagram
    participant V as Vista React
    participant R as Leitor e reducer
    participant H as Host Orca
    participant J as Journal SQLite
    participant A as Adaptador
    participant P as Codex ou Claude

    V->>R: Ativa leitura da sessão
    R->>H: agentSession.subscribe com cursor se houver
    H-->>R: snapshot ou lotes de retomada
    R-->>V: Snapshot do store via useSyncExternalStore
    V->>H: agentSession.send
    H->>A: Despacha o envio
    alt Codex
        A->>P: turn/start
        P-->>A: item/agentMessage/delta
    else Claude
        A->>P: Mensagem de usuário na fila do SDK
        P-->>A: stream_event content_block_delta
    end
    A->>J: Grava a primeira versão da linha
    J-->>H: Item com identidade e posição
    H-->>R: batch com o item
    loop Conforme novos trechos chegam
        P-->>A: Delta do mesmo item ou bloco
        alt Checkpoint devido
            A->>J: Grava revisão do texto
            J-->>H: Item revisado
        else Texto ao vivo para leitor elegível
            A-->>H: Texto acumulado em memória
        end
        H-->>R: batch com item ou textAppend negociado
        R->>R: Recompõe texto e aplica estado
        R-->>V: Atualiza a mesma linha React
        V->>V: Revela texto em NativeChatPacedMarkdown
    end
    P-->>A: Evento final
    A->>J: Consolida item e estado do turno
    H-->>R: Estado final publicado
    R-->>V: Linha final
```

O `textAppend` do RPC é uma otimização própria do Orca. Se negociado, o host pode enviar o sufixo e o comprimento esperado da base. O cliente reconstitui o texto quando a base bate. Se a recomposição falha, o leitor troca a assinatura. A camada de leitura agrupa lotes de resposta e raciocínio, aplica alterações estruturais sem a mesma espera e evita que uma revisão atrasada substitua outra mais nova no lote. O decoder do provedor, o RPC e a animação da UI operam em ritmos diferentes. [Protocolo da assinatura][render-wire] · [Codificação e leitura de textAppend][render-text-append] · [Gestão do cursor][render-live-read] · [Agrupamento de lotes][render-ui-coalescer]

`projectStructuredItemToNativeChat()` conserva `itemId` como o ID da mensagem e carrega a revisão e a posição no journal. A projeção usa cache por objeto e reaproveita trechos da lista quando só parte dela mudou. O viewport do TanStack Virtual mede a altura a partir das linhas montadas e tem janela própria para grupos extensos de ferramentas. Ao carregar histórico anterior, a janela de itens preserva a leitura recente conforme a posição e o estado do leitor. [Identidade e posição][render-row-origin] · [Cache da projeção][render-project-item] · [Reuso da projeção de mensagens][render-stream-projection] · [Virtualização][ui-virtualization] · [Grupos virtualizados][ui-tool-virtualization] · [Retenção de histórico][render-history-retention]

### Como o Markdown é desenhado

`NativeChatAssistantMessageRow` passa texto e estado de streaming a `NativeChatPacedMarkdown`. O hook de apresentação separa o texto já recebido do que revela a cada passo, respeita movimento reduzido e isola as atualizações no componente de texto. `NativeChatMarkdown` configura `CommentMarkdown` para links de arquivos, menções, imagens, visuais do Orca e blocos de código. O pipeline compartilhado trata Markdown com sanitização. A saída de ferramenta usa outro caminho, que coloca seu conteúdo em `pre` na linha de saída. [Linha do agente][render-assistant-row] · [Componente de texto progressivo][render-paced-markdown] · [Ritmo de revelação][render-paced-text] · [Configuração Markdown][ui-markdown] · [Componente compartilhado de Markdown][ui-comment-markdown] · [Pipeline compartilhado][render-markdown-pipeline] · [Saída da ferramenta][render-tool-output]

Code fences comuns usam `NativeChatCodeBlock`, que oferece cópia e destaque. Para `language-mermaid`, o renderizador de fences encaminha o conteúdo a `CommentMermaidBlock` e `MermaidBlock`. O chat espera o streaming terminar antes de desenhar o SVG. O checkout usa **Pele** para carregar a implementação conforme o tipo de diagrama e aplica **DOMPurify** ao SVG. A interface mantém o código-fonte enquanto o diagrama está pendente e oferece o texto com erro se o desenho falha. [Code fence][ui-code] · [Seleção de Mermaid][render-mermaid-fence] · [Componente de diagrama][render-mermaid-block] · [Loader Pele][render-mermaid-engine] · [Sanitização do SVG][render-mermaid-svg]

### Sequência de ferramenta, aprovação e resultado

Há dois ciclos relacionados. O item `tool-call` descreve a execução que o agente reporta. O item `approval` ou `question` descreve uma interação pendente com o usuário. O prompt pode ser mostrado na área do composer por `NativeChatStructuredPromptCard`, e o transcript pode preservar sua âncora ou renderizar o recibo após a resolução. Uma chamada autorizada pela política do provedor pode aparecer só como atividade. [Projeção de pergunta e recibo][render-question-projection] · [Cartão de prompt][render-prompt-card] · [Resposta a prompts no host][render-prompt-host]

```mermaid
sequenceDiagram
    actor U as Usuário
    participant V as Chat React
    participant H as Host Orca
    participant J as Journal
    participant A as Adaptador
    participant P as Runtime do agente

    opt O provedor pede aprovação ou entrada
        P-->>A: Requisição RPC ou callback do SDK
        A->>J: Registra approval ou question
        J-->>H: Prompt pendente
        H-->>V: Publica prompt e estado acionável
        V-->>U: Mostra o cartão
        U->>V: Escolhe opção ou envia resposta
        V->>H: respondToApproval ou respondToQuestion com itemId e expectedRevision
        H->>A: Valida o prompt e chama answerPrompt
        A->>J: Registra a resolução pelo callback de commit
        A-->>P: Entrega a decisão ao provedor
        H-->>V: Publica a revisão do prompt
    end
    opt O provedor reporta execução da ferramenta
        P-->>A: Chamada e saída ou resultado
        A->>J: Atualiza o item tool-call ou diff
        H-->>V: Publica o item revisado
        V->>V: Associa o resultado e renderiza a linha ou diff
        opt Usuário pede saída integral disponível
            U->>V: Show full output
            V->>H: agentSession.item
            H->>J: Lê o item salvo
            H-->>V: Retorna saída dentro do limite do RPC
        end
    end
```

O diagrama mostra uma ordem possível quando a aprovação precede a execução. A ferramenta pode já ter uma linha de atividade quando o pedido chega. Na reabertura, o histórico pode manter o cartão montado enquanto a UI aguarda a confirmação do host sobre o pedido atual. A UI envia a revisão que estava no cartão e o host verifica se o item continua pendente, se o processo que o criou ainda é o dono e se a resposta corresponde às opções oferecidas. No fluxo aceito, a resolução é registrada antes de o adaptador avisar o provedor. [Estado do cartão][render-prompt-card] · [Envio da decisão][render-prompt-send] · [RPC de respostas][prompt-rpc] · [Validação da revisão][render-prompt-state] · [Commit da resposta][render-prompt-host]

| Conteúdo | Componente e regra observada |
| --- | --- |
| Ferramenta e resultado | `itemBlocks()` projeta a chamada e, quando presente, o resultado na mesma mensagem. `structuredAgentSessionToolCallBlock()` usa o `callId` do provedor ou o próprio `itemId`. `buildNativeChatToolRunRows()` une o resultado à chamada, evitando repetir o resultado como linha própria. Com ID, o resultado só casa com a chamada correspondente. O fallback por ordem é para resultados sem ID. [Projeção de blocos][render-item-blocks] · [Call ID][render-tool-block] · [Pareamento][render-tool-pairing] · [Linhas do grupo][render-tool-run-rows] |
| Resultado longo | `NativeChatToolLine` monta o detalhe ao expandir. Se o transporte cortou a saída e existe `fullOutputItemId`, `NativeChatToolOutput` busca o item por RPC quando solicitado. O host e o storage ainda podem limitar o que volta. [Linha de ferramenta][ui-tool] · [Saída e carregamento][render-tool-output] · [RPC de detalhe][item-rpc] |
| Diff | O grupo identifica blocos de edição e apresenta `NativeChatDiffCard`. A linha do transcript também pode incluir `NativeChatTurnDiffRollup`, um resumo de arquivos do turno. [Seleção da linha de diff][render-tool-run-members] · [Resumo por turno][ui-transcript-row] |
| Raciocínio e atividade | O papel `reasoning` tem linha própria. Trechos de trabalho podem ser agrupados no turno e recolhidos, com acesso ao detalhe. [Seleção por papel][render-message-row] · [Projeção do agrupamento][render-list-project] |
| MCP App | `NativeChatToolRun` monta `NativeChatMcpApps` a partir dos blocos de ferramenta com referência de app. O documento interativo é carregado por item e renderizado no iframe descrito na seção seguinte. [Montagem no grupo][render-tool-mcp] · [Resolução do app][render-mcp-apps] |

### Sequência do chat sobre terminal

A diferença que mais afeta a renderização está no ponto de entrada. O chat estruturado recebe itens revisionados pelo RPC de sessões. A vista apoiada no terminal já recebe `NativeChatMessage` do decoder do arquivo, por transporte próprio. Os dois caminhos se encontram na vista do transcript e compartilham componentes de texto, ferramenta e lista. [Seleção de modo][render-view-entry] · [Leitura do transcript em PTY][render-terminal-live] · [Vista resolvida do terminal][render-terminal-view]

```mermaid
sequenceDiagram
    actor U as Usuário
    participant V as Vista de chat em PTY
    participant P as CLI na PTY
    participant D as Watcher e decoder
    participant T as NativeChatMessageList

    V->>D: Assina transcript da sessão
    D-->>V: Snapshot de NativeChatMessage
    V->>T: Apresenta mensagens
    U->>V: Envia texto pelo composer
    V->>P: Escreve texto e Enter na PTY
    P-->>D: Grava eventos no arquivo da conversa
    D-->>V: Publica mensagens novas ou substituição
    V->>T: Atualiza os slots do transcript
```

## MCP Apps e visuais em HTML

**MCP App.** Quando uma chamada suportada de Codex ou Claude traz uma interface associada, o Orca lê o recurso de UI e liga a referência ao item da ferramenta no journal. O desktop abre o documento em um iframe de origem opaca com sandbox, e o bridge trafega mensagens como `ui/initialize`, `tools/call` e `resources/read`. No fluxo Codex, o Orca pede ao App Server `mcpServer/resource/read` ou `mcpServer/tool/call`. A chamada iniciada no painel exige confirmação quando a ferramenta não se declara somente leitura. No Claude, o encaminhamento usa os controles MCP do SDK e verifica as capacidades anunciadas. O RPC do Orca liga o pedido à sessão e ao item de origem. [Captura e chamada no Codex][codex-mcp-app] · [Captura e chamada no Claude][claude-mcp-app] · [RPC dos painéis][mcp-app-rpc] · [Iframe][mcp-app-frame] · [Bridge da UI][mcp-app-host] · [Especificação de MCP Apps](https://modelcontextprotocol.io/extensions/apps/overview)

**Visual produzido para a conversa.** O Orca reconhece uma diretiva própria de Markdown, por exemplo `::orca-visual{file="chart.html" title="Uso"}`. O parser aceita um nome de arquivo HTML dentro da área reservada para visuais, e a UI carrega um iframe com política de conteúdo. Esse mecanismo acompanha uma mensagem e funciona separadamente da UI de uma ferramenta MCP. Mermaid é ainda outra forma de renderizar conteúdo do texto da resposta. [Diretiva de visual][visual-directive] · [Iframe de visual][visual-frame] · [Mermaid no chat][ui-markdown]

## Quando o chat vem de um terminal

No terminal, a CLI roda em um **pseudoterminal (PTY)**. O backend possui host PTY em Rust e alternativas via `node-pty` conforme o contexto. O renderer cria um terminal xterm.js e exibe o fluxo de saída da CLI. O **chat sobre terminal** mantém essa sessão interativa e monta o transcript a partir dos arquivos de conversa do agente. O watcher localiza o arquivo e lê bytes novos a partir de um offset. Um decoder do Codex entende eventos do arquivo de sessão como `response_item`, chamadas e resultados de função. Um decoder do Claude interpreta envelopes `user` e `assistant`, blocos de conteúdo e patches quando gravados. O compositor envia texto à própria TUI pela PTY, com o envio de Enter separado da colagem. [Backend de PTY][terminal-pty] · [xterm.js][terminal-xterm] · [Assinatura da sessão de terminal][terminal-ipc] · [Leitura incremental][terminal-reader] · [Decoder Codex][terminal-codex] · [Decoder Claude][terminal-claude] · [Envio por PTY][terminal-send]

Para Codex e Claude, o registro limita o chat estruturado a um local de execução nativo para o runtime dono da sessão. Isso inclui um Remote Orca Server pareado que hospede a conversa. WSL e SSH direto usam terminal ou chat apoiado no terminal, sujeitos ao suporte da sessão. Alternar a visualização de uma conversa baseada em terminal mantém aquela PTY. Já **Continue in terminal** a partir de uma conversa estruturada abre outra sessão com uma cópia quando o agente e o host suportam a operação. [Regra de execução nativa][native-location] · [Catálogo dos adaptadores][runtime-catalog] · [Continuidade e hosts suportados][orca-chat-doc] · [Cópia de conversa Codex][codex-copy]

## Persistência e recuperação

O runtime guarda seus registros de conversa em **SQLite**, com WAL no banco de domínio `agent-session-domain.db`. O schema tem registros de sessão, operações, itens, eventos e recibos de envio. Identidade e estado do Orca convivem com os identificadores do provedor, como `threadId` do Codex e `sessionId` e `leafUuid` do Claude. O frontend pode repor o transcript em uma assinatura com snapshot e cursor. O host também oferece consulta por ID de envio quando o cliente perde a resposta de uma operação. A confirmação de aceitação pelo host e a confirmação de entrega pelo agente são estados distintos. Com evidência insuficiente, o produto pode deixar o envio como não confirmado para evitar reenviar a mesma mensagem. [Banco de domínio][journal-db] · [Nomes dos bancos][journal-paths] · [Schema do journal][journal-schema] · [Identidade do provedor][journal-identities] · [Assinatura com cursor][session-subscribe] · [Consulta de envio][send-recorded] · [Comportamento na reconexão][orca-chat-doc]

A retomada pode envolver reanexar um processo que o relay manteve, retomar no provedor a partir do identificador salvo ou apenas restaurar a visualização da conversa. Por isso, um transcript reaparecer e um processo voltar a trabalhar são resultados distintos. A rota concreta depende do provedor, estado do processo, host e configurações. [Relay do Codex][codex-relay] · [Relay do Claude][claude-relay] · [Reconciliação após reinício][restart-reconcile] · [Retomada documentada][orca-chat-doc]

## Relação com o AI DLC Interface

O AI DLC abre novas conversas Codex com o App Server local. Conversas Codex iniciadas por ACP retomam pela rota original. Os demais agentes usam ACP. O helper Go normaliza texto, atividades, anexos, permissões e estados de turno para o chat SwiftUI. O histórico local guarda o transcript em SQLite e usa o identificador da sessão para retomar no provedor. [Seleção de transporte](../internal/agents/chat.go) · [Adaptador Codex](../internal/agents/codex_chat.go) · [Histórico](../apps/macos/AIDLC/Conversations/ChatHistoryStore.swift)

No Orca, cada ferramenta tem identidade no journal. A projeção junta a chamada ao resultado e, ao concluir o turno, move a imagem gerada para a resposta. O SwiftUI aplica o mesmo fluxo à conversa Codex. Enquanto o turno está aberto, a imagem aparece na atividade que a produziu. Ao concluir, ela aparece uma vez junto da resposta. A trilha fica recolhida e a saída do comando está nos detalhes da operação. O limite da saída no AI DLC é 8 KiB por comando. [Pareamento de chamadas do Orca][render-tool-pairing] · [Imagens na resposta do Orca](https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/shared/native-chat/transcript/images/native-chat-generated-image-answers.ts) · [Transcript Swift](../apps/macos/AIDLC/Conversations/ChatTranscript.swift) · [Chat SwiftUI](../apps/macos/AIDLC/Conversations/ChatConversationView.swift)

## Verificação reproduzível

A partir da raiz do AI DLC:

```sh
git -C orca config --get remote.origin.url
git -C orca rev-parse --is-shallow-repository
git -C orca rev-list --count HEAD
git -C orca log -1 --format='%H %cI %s'
git -C orca status --porcelain
```

O clone registra `https://github.com/stablyai/orca.git` como origem. `rev-parse` retornou `true`, `rev-list` retornou `1` e o status do clone estava limpo. A arquitetura e os nomes das rotas foram conferidos no checkout. Os cinco blocos Mermaid geraram SVG usando o Pele da instalação local do Orca, em Chromium headless. Essa checagem cobre os diagramas do documento. Latência, aparência de uma sessão real, compatibilidade com as CLIs instaladas e comportamento autenticado ficaram fora da validação.

[commit]: https://github.com/stablyai/orca/commit/7f3c8e2a6e599b2986adc08bf8079fd635db6651
[package]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/package.json
[runtime-catalog]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/agent-session/installation/structured-agent-runtime-metadata.ts#L178-L224
[runtime-registration]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/agent-session/installation/structured-agent-runtime-registrations.ts#L278-L295
[orca-chat-doc]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/docs/site/content/docs/agents/native-chat.mdx
[native-location]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/shared/execution-host/execution-host.ts#L13-L19
[session-rpc]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/rpc/methods/structured-sessions/structured-agent-session.ts#L116-L143
[session-subscribe]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/rpc/methods/structured-sessions/subscriptions/structured-agent-session-subscribe-method.ts#L25-L89
[mobile-subscribe]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/mobile/src/session/native-chat/agent-session/mobile-structured-transcript-subscription.ts#L23-L45
[journal-sink]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/native-chat/agent-session-wire/journal-ingress/structured-agent-session-event-sink.ts#L228-L285
[journal-types]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/shared/agent-session/journal/agent-session-journal-types.ts#L69-L126
[journal-db]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/native-chat/agent-session-journal/database/journal-domain-database.ts#L131-L168
[journal-paths]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/native-chat/agent-session-journal/database/journal-host-database.ts#L17-L25
[journal-schema]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/native-chat/agent-session-journal/database/journal-domain-schema-001.ts
[journal-identities]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/shared/agent-session/journal/agent-session-journal-identity.ts#L9-L18
[send-recorded]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/rpc/methods/structured-sessions/history/structured-agent-session-send-recorded.ts#L13-L40
[restart-reconcile]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/native-chat/agent-session-wire/recovery/structured-agent-session-restart-reconcile.ts
[prompt-rpc]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/rpc/methods/structured-sessions/conversation/structured-agent-session-prompt-response.ts#L19-L42
[item-rpc]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/rpc/methods/structured-sessions/history/structured-agent-session-item.ts
[mcp-rpc]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/rpc/methods/structured-sessions/catalog/structured-agent-session-mcp.ts
[codex-launch]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/codex/structured/launch/codex-structured-launch-resolution.ts#L217-L280
[codex-connection]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/codex/app-server/codex-app-server-connection.ts
[codex-handshake]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/codex/app-server/codex-app-server-session.ts#L280-L303
[codex-thread]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/codex/structured/threads/codex-structured-thread-open.ts#L110-L154
[codex-relay]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/codex/app-server/codex-app-server-relay.ts#L231
[codex-turn]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/codex/structured/turns/codex-structured-turn-start.ts#L125-L165
[codex-steer]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/codex/structured/turns/codex-structured-turn-steer.ts#L31-L62
[codex-interrupt]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/codex/structured/turns/codex-structured-turn-cancellation.ts#L22-L52
[codex-turn-end]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/codex/structured/turns/codex-structured-turn-end-settlement.ts#L65-L110
[codex-stream-events]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/codex/structured/items/codex-structured-item-stream-events.ts#L1-L14
[codex-journal-items]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/codex/structured/journal/codex-structured-journal-items.ts#L112-L194
[codex-items]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/codex/structured/items/codex-structured-item-translation.ts#L90-L248
[codex-prompts]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/codex/structured/prompts/codex-prompt-registry.ts#L27-L75
[codex-prompt-replies]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/codex/structured/prompts/codex-structured-prompt-replies.ts#L12-L110
[codex-permissions]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/codex/structured/turns/codex-structured-turn-permission.ts#L55-L76
[codex-server-requests]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/codex/structured/prompts/codex-server-request-disposition.ts#L30-L89
[codex-copy]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/codex/codex-conversation-copy.ts#L128-L218
[codex-mcp-app]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/codex/structured/mcp-apps/codex-mcp-apps.ts#L64-L193
[claude-sdk]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/claude/claude-stream-json-connection.ts#L101-L136
[claude-sdk-read]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/claude/claude-stream-json-connection.ts#L211-L232
[claude-options]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/claude/structured/launch/claude-structured-launch-resolution.ts#L63-L73
[claude-relay]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/claude/relay/claude-kept-agent-connection.ts#L106-L175
[claude-blocks]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/claude/structured/journal/claude-streamed-block-identity.ts#L141-L230
[claude-journal]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/claude/structured/journal/claude-message-journaling.ts
[claude-items]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/claude/structured/journal/claude-structured-item-translation.ts#L126-L196
[claude-permissions]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/claude/structured/permissions/claude-structured-inbound-control.ts#L107-L166
[claude-prompts]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/claude/structured/permissions/claude-prompt-registry.ts
[claude-control]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/claude/sdk-transport/claude-agent-sdk-control-requests.ts#L266-L318
[claude-mcp-app]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/claude/structured/mcp-apps/claude-mcp-apps.ts
[acp-schema]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/acp/generated/acp-protocol.generated.ts#L201
[acp-connection]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/acp/process/acp-agent-connection.ts#L86-L161
[acp-runtime]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/acp/protocol/acp-session-runtime.ts#L95-L229
[acp-setup]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/acp/protocol/acp-session-setup.ts#L140-L205
[acp-registry]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/acp/launch/acp-launch-registry.ts#L98-L224
[acp-commands]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/shared/agent-launch/catalog/acp-chat-command-display.ts#L7-L14
[gemini]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/gemini/gemini-acp-launch-spec.ts#L39-L48
[acp-updates]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/acp/timeline/acp-session-update.ts#L132-L249
[acp-permissions]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/acp/requests/acp-structured-permission-handler.ts#L25-L95
[ui-projection]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/native-chat/conversation/projection/structured-agent-session-message-projection.ts
[ui-markdown]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/native-chat/markdown/NativeChatMarkdown.tsx#L309-L403
[ui-comment-markdown]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/comment-markdown/CommentMarkdown.tsx
[ui-code]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/native-chat/markdown/code/NativeChatCodeBlock.tsx#L39-L121
[ui-tool]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/native-chat/tools/lines/NativeChatToolLine.tsx#L35-L103
[ui-fold]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/native-chat/conversation/projection/native-chat-message-list-units.ts#L24-L66
[ui-transcript-row]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/native-chat/messages/rows/NativeChatTranscriptRow.tsx#L190-L270
[ui-virtualization]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/native-chat/viewport/virtualization/use-native-chat-transcript-window.ts#L92-L137
[ui-tool-virtualization]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/native-chat/tools/runs/use-native-chat-tool-run-window.ts#L55-L84
[mcp-app-rpc]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/rpc/methods/structured-sessions/catalog/structured-agent-session-mcp-app.ts#L60-L131
[mcp-app-frame]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/native-chat/mcp-apps/NativeChatMcpAppFrame.tsx#L390-L406
[mcp-app-host]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/native-chat/mcp-apps/mcp-app-host.ts#L124-L178
[visual-directive]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/shared/native-chat/visuals/native-chat-visual-directive.ts#L1-L60
[visual-frame]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/native-chat/media/visuals/NativeChatVisualFrame.tsx#L195-L226
[terminal-pty]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/pty/rust-pty-host/pty-backend.ts#L285-L318
[terminal-xterm]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/lib/pane-manager/pane-dom-creation.ts#L1-L72
[terminal-ipc]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/ipc/native-chat.ts#L187-L245
[terminal-reader]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/native-chat/transcript-watching/transcript-incremental-reader.ts#L51-L97
[terminal-codex]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/native-chat/transcript-decoding/transcript-line-decoders-codex.ts#L40-L140
[terminal-claude]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/native-chat/transcript-decoding/transcript-line-decoders-claude.ts#L79-L170
[terminal-send]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/native-chat/session/terminal/send/native-chat-runtime-send.ts#L27-L102
[render-journal-item]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/shared/agent-session/journal/agent-session-journal-types.ts#L312-L371
[render-project-item]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/shared/agent-session/view/structured-agent-session-projection.ts#L81-L130
[render-message-types]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/shared/native-chat/native-chat-types.ts#L244-L278
[render-slot-types]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/native-chat/conversation/slots/native-chat-transcript-slots.ts#L54-L91
[render-codex-adapter]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/codex/structured/session-lifecycle/codex-structured-session-adapter.ts#L50
[render-claude-adapter]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/claude/structured/claude-structured-session-adapter.ts#L44
[render-subscribers]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/native-chat/agent-session-wire/publication/subscribers/structured-agent-session-subscribers.ts#L27-L45
[render-read-contract]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/native-chat/session/structured/read/structured-agent-session-read-owner-contract.ts#L24-L53
[render-view-entry]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/native-chat/NativeChatView.tsx#L13-L78
[render-structured-view]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/native-chat/NativeChatStructuredSession.tsx#L293-L355
[render-read-hook]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/native-chat/session/structured/read/use-structured-agent-session-read.ts#L13-L58
[render-read-registry]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/native-chat/session/structured/read/structured-agent-session-read-owner-registry.ts#L4-L27
[render-rpc-transport]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/runtime/rpc/subscriptions/runtime-rpc-subscribe.ts#L15-L41
[render-frame-handler]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/shared/agent-session/view/live-read/structured-agent-session-frame-handler.ts#L106-L158
[render-reducer]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/shared/agent-session/view/live-read/structured-agent-session-reducer.ts#L204-L299
[render-transcript-hook]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/native-chat/session/structured/use-structured-agent-session-transcript.ts#L48-L90
[render-item-blocks]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/shared/agent-session/view/structured-agent-session-item-blocks.ts#L18-L125
[render-projection-hook]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/native-chat/conversation/projection/use-native-chat-transcript-projection.ts#L17-L66
[render-list-project]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/native-chat/conversation/projection/native-chat-message-list-projection.ts#L60-L118
[render-slot-builder]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/native-chat/conversation/slots/native-chat-transcript-slots.ts#L119-L258
[render-message-list]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/native-chat/NativeChatMessageList.tsx#L337-L403
[render-transcript-items]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/native-chat/viewport/virtualization/NativeChatTranscriptItems.tsx#L29-L134
[render-message-row]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/native-chat/messages/rows/NativeChatMessageRow.tsx#L357-L413
[render-assistant-row]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/native-chat/messages/rows/NativeChatAssistantMessageRow.tsx#L90-L145
[render-codex-streams]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/codex/structured/items/codex-structured-item-streams.ts#L90-L152
[render-claude-checkpoints]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/claude/structured/journal/claude-streamed-text-checkpoints.ts#L109-L146
[render-live-text-rows]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/native-chat/agent-session-wire/journal-ingress/structured-agent-session-live-text-rows.ts#L28-L82
[render-wire]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/shared/agent-session/agent-session-wire.ts#L149-L207
[render-text-append]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/shared/agent-session/view/live-read/agent-session-text-append.ts#L222-L282
[render-live-read]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/shared/agent-session/view/live-read/structured-agent-session-live-read.ts#L146-L217
[render-ui-coalescer]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/shared/agent-session/view/live-read/structured-agent-session-coalescer.ts#L9-L62
[render-row-origin]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/shared/agent-session/journal/agent-session-journal-position.ts#L5-L18
[render-stream-projection]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/shared/agent-session/view/structured-agent-session-message-stream.ts#L193
[render-history-retention]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/native-chat/viewport/history/use-native-chat-history-retention.ts#L8-L94
[render-paced-markdown]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/native-chat/markdown/NativeChatPacedMarkdown.tsx#L6-L40
[render-paced-text]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/native-chat/markdown/use-native-chat-paced-text.ts#L141-L266
[render-markdown-pipeline]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/shared/markdown/chat-markdown-pipeline.ts#L1-L34
[render-tool-output]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/native-chat/tools/lines/NativeChatToolOutput.tsx#L45-L115
[render-mermaid-fence]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/comment-markdown/comment-markdown-code-renderers.tsx#L114-L142
[render-mermaid-block]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/editor/diagrams/MermaidBlock.tsx#L45-L130
[render-mermaid-engine]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/editor/diagrams/mermaid-renderer.ts#L1-L12
[render-mermaid-svg]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/shared/document-preview/mermaid-diagram.ts#L153-L214
[render-question-projection]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/shared/native-chat/transcript/messages/structured-agent-question-projection.ts#L119-L172
[render-prompt-card]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/native-chat/prompts/NativeChatStructuredPromptCard.tsx#L47-L105
[render-prompt-host]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/native-chat/agent-session-wire/operations/structured-agent-session-turns-prompt.ts#L130-L220
[render-prompt-state]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/native-chat/agent-session-wire/operations/structured-agent-session-prompt-state.ts#L36-L55
[render-prompt-send]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/native-chat/prompts/structured-agent-session-prompt-response.ts#L13-L54
[render-tool-block]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/shared/agent-session/view/messages/structured-agent-session-tool-call-block.ts#L30-L56
[render-tool-pairing]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/shared/native-chat/tools/native-chat-tool-pairing.ts#L1-L32
[render-tool-run-rows]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/native-chat/tools/runs/native-chat-tool-run-rows.ts#L49-L122
[render-tool-run-members]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/native-chat/tools/runs/NativeChatToolRunMemberList.tsx#L49-L102
[render-tool-mcp]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/native-chat/tools/runs/NativeChatToolRun.tsx#L212-L238
[render-mcp-apps]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/native-chat/mcp-apps/NativeChatMcpApps.tsx#L38-L148
[render-terminal-live]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/native-chat/session/terminal/read/use-native-chat-live-session.ts#L124-L231
[render-terminal-view]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/native-chat/NativeChatResolvedView.tsx#L289-L330
