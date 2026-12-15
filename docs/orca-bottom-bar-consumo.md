# Barra inferior do Orca e acompanhamento de consumo

A barra inferior do Orca mostra **quanto da cota já foi usado**, **quando ela renova** e, para alguns logins por chave de API, **quanto o host estima ter gasto hoje**. O menu **Usage** abre os detalhes da máquina selecionada, incluindo janelas por provedor, ações de atualização e acesso às contas. O histórico fica em **Stats**, acessível a partir do mesmo menu. [Documentação de Usage Tracking][usage-doc] · [Composição da barra][bar-surface] · [Menu Usage][usage-area] · [Atalho para Stats][controller-actions]

Análise estática do clone local `orca/`, fixado no commit `7f3c8e2a6e599b2986adc08bf8079fd635db6651`. Os links de código apontam para essa revisão. Os exemplos abaixo usam valores ilustrativos. A análise foi feita sem instalar dependências ou iniciar agentes.

## O que aparece na interface

O app monta a barra no rodapé do shell. Ela tem uma linha de **24 px**. A área de consumo vem antes da faixa rolável de itens como Git blame, recursos da máquina, portas e SSH. Itens de plugins podem aparecer à esquerda ou na faixa à direita. O menu de contexto da barra controla a visibilidade dos itens. [Montagem no shell][app-root] · [Layout e menu de contexto][bar-surface]

```text
Barra               [ Used  Codex 92%  Claude 55%  +2 ] [ ↻ ]     [ Recursos ] [ Portas ] [ SSH ]

Menu Usage          [ Máquina ▾ ]                        [ Opções ] [ ↻ ]
                    Codex           92%     [ detalhes › ]
                    Claude          55%     [ detalhes › ]
                    Outros provedores visíveis na máquina
                    [ Usage details & history → Stats ]
```

A representação omite ícones e espaçamento. Os segmentos ficam dentro do botão que abre o menu. A lista expandida mantém também os provedores recolhidos em `+N` e oferece submenus por provedor. Claude, Codex e Antigravity têm submenus próprios de contas. A atualização geral fica na barra e no menu quando as ações estão disponíveis. A lista pode oferecer atualização por provedor quando sua leitura precisa de nova tentativa. [Gatilho, segmentos e submenus][usage-area] · [Lista e controles do menu][roster] · [Fixture com leituras simuladas][fixture-levels]

| Situação | Como a barra representa |
| --- | --- |
| Cota disponível | Um percentual por provedor no modo **Compact**, com o recorte de maior consumo aplicável. Em **Detailed**, a barra pode mostrar mais janelas e grupos, com rótulos de período e medidores quando cabem. |
| Janela perto do limite | O consumo ordena a lista do mais pressionado ao menos pressionado. Em espaços menores, a barra prioriza preservar segmentos a partir de **80% usados**. No cartão de detalhes, o medidor de saúde fica amarelo a partir de 80% e vermelho a partir de 90%. |
| Saldo ou créditos | Alguns provedores publicam saldo pré-pago, créditos de uso extra ou valor disponível para seguir além da cota. A interface usa a unidade da leitura, como moeda ou créditos. |
| Gasto com API | Em leituras elegíveis por chave, o segmento pode exibir o gasto diário, como `~$2.40`, ou uma contagem de tokens quando falta estimativa monetária. |
| Leitura pendente, indisponível ou com falha | O componente escolhe entre reticências, `--` com descrição ou alerta. Uma atualização pode aproveitar uma leitura anterior que ainda seja válida. |
| Espaço insuficiente | A barra mede cópias invisíveis dos segmentos, tenta três formas de apresentação e recolhe em `+N` os itens que deixam de caber. O recolhimento começa pelo fim da lista, preservando os segmentos prioritários enquanto houver espaço. |

[Segmentos e estados][provider-chip] · [Seleção de janelas][sections] · [Ordem da lista][headlines] · [Cores de saúde][tone] · [Medição e recolhimento][row-width] · [Algoritmo das três formas][collapse]

**Compact** e **Used** são os padrões da revisão. O menu de opções alterna **Compact/Detailed** e **Used/Left**. Uma leitura de 80% usados aparece como 20% em **Left**. A ordenação e os alertas continuam usando a fração consumida. Se várias janelas primárias estão a 100%, o resumo usa o reset válido mais tardio entre as esgotadas, quando disponível. O relógio visual atualiza a contagem regressiva no renderer a partir do timestamp recebido. [Preferências][options] · [Padrão do layout][default-mode] · [Conversão de percentual][percent-display] · [Ordem e cálculo do reset][headlines] · [Relógio dos resets][clock]

## O que cada número mede

| Leitura | Unidade e escopo | Origem |
| --- | --- | --- |
| Cota | Percentual de uma janela da conta, com duração e horário de renovação quando presentes | Provedor, via adaptador de leitura do Orca |
| Saldo e créditos | Moeda ou créditos que o provedor informa. O contrato também distingue créditos que podem ser usados para renovar uma cota | Resposta de conta do provedor |
| Gasto diário | Valor estimado em USD e contagem de tokens do dia local do host, conforme os registros indexados | Armazenamento de uso e cálculo local do Orca |
| Ocupação do contexto | Tokens que ocupam a janela de contexto da sessão atual | Indicador próprio do compositor do chat |
| Histórico | Séries diárias e recortes disponibilizados pelos armazenamentos de uso | Tela **Stats** |

As janelas têm denominadores próprios. Uma cota de cinco horas e uma semanal podem bloquear a mesma conta em momentos diferentes. Somar seus percentuais produziria um número sem unidade comparável. O contrato `RateLimitState` guarda um slot por provedor. Cada `ProviderRateLimits` pode ter janelas de sessão, semana, Fable, mês ou grupos específicos, além de saldo, estado da leitura e metadados sobre a conta e o runtime efetivos. [Contrato compartilhado][rate-types] · [Slots do estado][state-type] · [Indicador de contexto][context-ring] · [Tela Stats][stats-pane]

## Componentes e contratos

O diagrama usa classes para representar os principais componentes, o serviço e os tipos TypeScript. As setas indicam composição ou dependência de dados.

```mermaid
classDiagram
    class StatusBarSurface
    class StatusBarUsageArea
    class StatusBarController {
        useStatusBarController()
    }
    class ProviderSegment
    class UsageRosterPanel
    class RateLimitService
    class RateLimitState
    class ProviderRateLimits {
        provider
        status
        updatedAt
    }
    class RateLimitWindow {
        usedPercent
        windowMinutes
        resetsAt
    }
    class ExtraUsageBalance
    class ProviderApiSpend {
        day
        costUsd
        tokens
        partlyUnpriced
    }
    StatusBarSurface *-- StatusBarUsageArea
    StatusBarSurface ..> StatusBarController
    StatusBarUsageArea *-- ProviderSegment
    StatusBarUsageArea *-- UsageRosterPanel
    StatusBarController ..> RateLimitState : seleciona leitura do host
    RateLimitService ..> RateLimitState : publica
    RateLimitState *-- ProviderRateLimits : por provedor
    ProviderRateLimits *-- RateLimitWindow : janelas
    ProviderRateLimits o-- ExtraUsageBalance : saldo opcional
    ProviderRateLimits o-- ProviderApiSpend : gasto opcional
```

[Componente raiz][status-bar] · [Controlador e filtros][controller] · [Serviço principal][service] · [Tipos das leituras][rate-types]

## Como a cota chega à barra

1. **Codex.** No caminho comum do host, o coletor consulta `account/rateLimits/read` no **Codex App Server** por JSON-RPC. O coletor também usa a API autenticada do Codex em caminhos de fallback ou para complementar metadados. Em determinados caminhos WSL, a leitura HTTP é tentada antes do RPC. A origem e a conta são tratadas pelo coletor e pelo serviço. [Coletor do Codex][codex-fetch] · [Requisição do App Server][codex-probe] · [Política de resultados][result-policy]
2. **Claude.** O coletor consulta o endpoint de uso com a credencial OAuth de Claude Code. O Orca também registra um listener para leituras de uso que chegam do hook da **statusline** de Claude. Essa segunda via pode atualizar as janelas reportadas mesmo com a consulta OAuth periódica desativada, conforme a conta e a validade da leitura. Eventos parciais preservam as janelas que não vieram no evento. [Coletor Claude OAuth][claude-fetch] · [Registro do listener][claude-hook] · [Ingestão de uso em tempo real][claude-live] · [Documentação de Usage Tracking][usage-doc]
3. **Atualização.** A cadência padrão é de **15 minutos**. O agendador considera se a janela está visível, em foco e sem minimizar, ou se há clientes pareados acompanhando. No retorno ao foco, usa uma referência de **5 minutos** para evitar reconsultas recentes. Há leitura inicial para janela visível, atualização explícita, regras por provedor e backoff de falhas. O resultado pode preservar a última leitura válida conforme idade e política de erro. A visibilidade do item também entra na política de alguns provedores. [Constantes e intervalos][poll-times] · [Ciclo da janela][window-lifecycle] · [Agendamento][polling] · [Política por provedor][provider-policy] · [Política de resultados][result-policy]
4. **Entrega ao desktop.** A ponte do renderer assina snapshots e deltas via preload e solicita o snapshot inicial por `rateLimits:get`. O serviço publica atualizações por `rateLimits:update` e `rateLimits:usageUpdate`. A ponte incorpora deltas recebidos durante a carga inicial e dá precedência a um snapshot completo que já tenha chegado por push. O controlador lê a slice do store e monta a lista exibida. [IPC principal][ipc] · [Preload][preload] · [Envelope completo][publication] · [Publicação de deltas][delta] · [Ponte e bootstrap do renderer][bridge] · [Slice do store][slice]

```mermaid
sequenceDiagram
    participant UI as Barra inferior
    participant Store as Store e bridge do renderer
    participant Host as RateLimitService no host
    participant CX as Codex App Server ou API
    participant CL as Claude OAuth ou statusline

    Store->>Host: Assina atualizações e solicita snapshot inicial
    Host-->>Store: Snapshot disponível
    Store-->>UI: Estado inicial do host
    Note over UI,Host: O agendador também pode iniciar a leitura
    UI->>Host: Atualização explícita no host local via preload
    opt Leitura de Codex elegível
        Host->>CX: Lê limites da conta
        CX-->>Host: Janelas e metadados
    end
    opt Leitura de Claude elegível
        Host->>CL: Consulta uso por OAuth
        CL-->>Host: Janelas e metadados
    end
    opt Claude reporta uso pela statusline
        CL-->>Host: Evento de uso recebido pelo hook
    end
    Host-->>Store: Publica snapshot ou delta
    Store-->>UI: Recalcula percentuais, ordem e estados
```

### Máquina exibida e conta consultada

Por padrão, **Usage** segue o host dono das contas do workspace em foco. O seletor pode fixar a máquina local ou um servidor Orca cadastrado. A escolha muda o escopo do painel. Para servidor remoto, o renderer acompanha `accounts.subscribe` e a atualização explícita chama `accounts.list` com `refreshUsage`. Para WSL, a leitura usa o alvo da distribuição. Quando o host está pendente ou sem acesso verificável, o controlador projeta esse estado e, quando possível, conserva a última leitura daquele host com indicação da condição. A seleção do host escolhe uma fonte de leitura para o painel. [Seletor de máquina][host-select] · [Hook de ownership e RPC][owner-hook] · [Estados por host][owner-resolution] · [Inscrição remota][accounts-sub] · [Leitura WSL][wsl-usage]

A conta ativa alimenta o resumo. Os submenus também podem mostrar contas salvas e solicitar leituras específicas de contas inativas. O refresh remoto aplica o resultado ao host e à inscrição que iniciaram a solicitação, protegendo a interface de uma resposta que chegue após a troca de máquina. [Submenus de conta][usage-area] · [IPC de contas inativas][ipc] · [Proteção na troca de host][owner-refresh]

## Como o Orca estima o gasto diário de API

O serviço pode preencher `apiSpend` para **Claude, Codex e OpenCode Go** quando a leitura é identificada como cobrança por chave e o alvo não é WSL. O analytics precisa estar habilitado no host. A chamada usa os totais diários daquele armazenamento de provedor. A interface pode trocar o chip percentual pelo gasto estimado quando esse campo está disponível. Os métodos `getTodayTotals()` consultados pela barra agregam o dia no store do provedor sem receber um filtro de conta ativa ou de workspace. [Elegibilidade e validade diária][spend-policy] · [Seleção de armazenamentos][spend-reader] · [Consultas de analytics][usage-service] · [Totais do Claude][claude-store] · [Totais do Codex][codex-store] · [Totais do OpenCode][opencode-store]

- **Claude** indexa transcripts JSONL dos diretórios de histórico e contabiliza tokens de entrada, saída, leitura e escrita de cache. O cálculo estima custo a partir dos totais por modelo. [Descoberta dos transcripts][claude-discovery] · [Totais do Claude][claude-store]
- **Codex** indexa os JSONL das sessões e interpreta eventos `token_count` que carregam dados de uso. O cálculo precifica os totais do dia. [Descoberta das sessões][codex-discovery] · [Parser de uso][codex-parser] · [Totais do Codex][codex-store]
- **OpenCode Go** usa o armazenamento local SQLite do OpenCode. O Orca lê os valores de custo já registrados pelo OpenCode. [Scanner SQLite][opencode-scanner] · [Totais do OpenCode][opencode-store]

Se o tracking estiver desativado, a leitura retorna sem estimativa. Um atraso ou uma falha transitória pode preservar a leitura do mesmo dia. O formatador mostra `~` em valores estimados e `+` quando parte dos modelos ficou sem preço. Se só houver tokens, o chip usa essa unidade. A cobertura do valor depende do que foi registrado, indexado e precificado naquele host. [Cache e estados da leitura][spend-reader] · [Retenção do valor][spend-policy] · [Formatação do chip][spend-format] · [Fixture de gasto][fixture-spend]

```mermaid
sequenceDiagram
    participant Fetch as Leitura da conta
    participant Limit as RateLimitService
    participant Stats as Analytics do host
    participant Logs as Registros locais do provedor
    participant UI as Chip da barra

    Fetch-->>Limit: Leitura identificada como API key
    Limit->>Limit: Confere provedor, alvo e tracking
    opt Leitura elegível
        Limit->>Stats: Consulta total do dia local
        Stats->>Logs: Atualiza índice de uso quando necessário
        Logs-->>Stats: Tokens e dados de custo
        Stats-->>Limit: ProviderApiSpend
        Limit-->>UI: Publica leitura enriquecida
        UI->>UI: Formata estimativa em USD ou tokens
    end
```

## Como aplicar ao acompanhamento de consumo

Para uma interface de agentes, a barra do Orca oferece três decisões de produto que podem ser reaproveitadas.

1. **A barra responde se a execução pode continuar.** O elemento que merece espaço é a janela que está mais próxima de bloquear a conta. No detalhe, mostrar todas as janelas relevantes, o reset, o estado da leitura e o saldo adicional quando houver.
2. **O painel identifica a origem.** Mostrar host, provedor, conta efetiva e última leitura permite interpretar o mesmo percentual depois de trocar de workspace ou de conta. Tratar leitura pendente, indisponível e antiga como estados explícitos preserva essa interpretação.
3. **O custo tem escopo próprio.** Exibir dia, moeda, escopo da coleta e indicação de estimativa. Uma visão por projeto ou por sessão depende de atribuição nos eventos de uso. O histórico pode ficar numa tela dedicada, enquanto o contexto da conversa segue no compositor.

O desenho funcional para o PoC é uma linha compacta com **provedor, percentual usado ou restante e acesso ao próximo reset**, um popover com **janelas, host e atualização** e um campo de **gasto diário estimado** quando a origem financeira estiver disponível. [Layout e ações][usage-area] · [Tipos de consumo][rate-types] · [Formatador de gasto][spend-format]

[usage-doc]: https://orca.dev/docs/agents/usage-tracking
[app-root]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/app-shell/AppRootSurfaces.tsx#L140-L148
[status-bar]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/status-bar/StatusBar.tsx#L1-L4
[bar-surface]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/status-bar/StatusBarSurface.tsx#L65-L151
[usage-area]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/status-bar/StatusBarUsageArea.tsx#L73-L289
[roster]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/status-bar/usage/UsageRosterPanel.tsx#L214-L375
[fixture-levels]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/status-bar/usage/StatusBarUsageLevels.fixture.tsx#L16-L80
[fixture-spend]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/status-bar/usage/ApiSpend.fixture.tsx#L33-L84
[provider-chip]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/status-bar/usage/StatusBarProviderSegment.tsx#L279-L374
[sections]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/status-bar/composition/status-bar-usage-sections.ts#L181-L236
[headlines]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/status-bar/usage/usage-headline-sections.ts#L37-L173
[tone]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/status-bar/usage/usage-health-tone.ts#L3-L39
[row-width]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/status-bar/composition/use-usage-row-widths.ts
[collapse]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/status-bar/composition/status-bar-usage-collapse.ts#L1-L107
[options]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/status-bar/usage/UsageOptionsMenu.tsx#L118-L166
[default-mode]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/shared/status-bar/status-bar-usage-mode.ts#L1-L7
[percent-display]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/shared/agent-usage/display/usage-percentage-display.ts#L1-L30
[clock]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/status-bar/usage/useResetCountdownClock.ts#L18
[rate-types]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/shared/agent-usage/rate-limits/rate-limit-types.ts#L4-L198
[state-type]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/shared/agent-usage/rate-limits/rate-limit-types.ts#L284-L324
[context-ring]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/native-chat/usage/NativeChatContextUsageRing.tsx#L96
[stats-pane]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/stats/StatsPane.tsx
[controller]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/status-bar/composition/use-status-bar-controller.ts#L38-L205
[controller-actions]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/status-bar/composition/use-status-bar-controller.ts#L216-L244
[service]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/rate-limits/service/rate-limit-service.ts#L41
[codex-fetch]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/rate-limits/providers/codex/codex-fetcher.ts#L145-L249
[codex-probe]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/rate-limits/providers/codex/codex-rpc-rate-limit-probe.ts#L258-L270
[result-policy]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/rate-limits/service/service-result-policy.ts#L196-L290
[claude-fetch]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/rate-limits/providers/claude/claude-active-usage-fetch.ts#L29-L196
[claude-hook]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/providers/accounts/provider-account-services.ts#L209-L211
[claude-live]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/rate-limits/service/service-live-usage.ts#L31-L141
[poll-times]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/rate-limits/service/service-types.ts#L103-L129
[window-lifecycle]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/rate-limits/service/service-window-lifecycle.ts#L35-L60
[polling]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/rate-limits/service/service-polling.ts#L37-L131
[provider-policy]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/providers/accounts/provider-usage-policy.ts#L23-L90
[ipc]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/ipc/rate-limits.ts#L33-L110
[preload]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/preload/api/agent-usage/rate-limits-bridge.ts#L19-L67
[publication]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/rate-limits/service/service-publication.ts#L226-L244
[delta]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/rate-limits/service/account-usage-publication.ts#L73-L100
[bridge]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/hooks/ipc-events/native-app/rate-limit-ipc-bridge.ts#L8-L51
[slice]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/store/slices/usage/rate-limits.ts#L14-L74
[host-select]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/status-bar/usage/use-usage-host-options.ts#L107-L152
[owner-hook]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/status-bar/usage/use-owner-usage-rate-limits.ts#L40-L76
[owner-resolution]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/status-bar/usage/owner-usage-rate-limits.ts#L262-L304
[accounts-sub]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/rpc/methods/accounts/account-subscription-method.ts#L16-L125
[wsl-usage]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/status-bar/usage/use-wsl-owner-usage.ts#L98
[owner-refresh]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/status-bar/usage/use-owner-usage-rate-limits.ts#L173-L201
[spend-policy]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/rate-limits/service/service-result-policy.ts#L128-L193
[spend-reader]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/rate-limits/service/api-spend.ts#L11-L90
[usage-service]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/backend/usage-service.ts#L94-L140
[claude-store]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/claude-usage/store.ts#L125-L138
[codex-store]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/codex-usage/store.ts#L114-L124
[opencode-store]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/opencode-usage/store.ts#L99-L121
[claude-discovery]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/claude-usage/transcript-file-discovery.ts#L7-L42
[codex-discovery]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/codex-usage/codex-session-file-discovery.ts#L28-L62
[codex-parser]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/codex-usage/codex-usage-record-parser.ts#L94-L129
[opencode-scanner]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/opencode-usage/scanner.ts
[spend-format]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/shared/agent-usage/display/api-spend-format.ts#L44-L59
