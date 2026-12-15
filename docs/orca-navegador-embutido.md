# Navegador embutido do Orca

O Orca usa **Chromium do Electron em um `<webview>`** para renderizar a página dentro do workspace. A barra de endereço, as abas e os controles são componentes do Orca. O agente usa **a CLI `orca`**, que pede ao runtime para agir na página pelo seu `browserPageId`. O runtime resolve esse ID para o `WebContents` vivo da aba. Operações como ler a árvore de acessibilidade e clicar usam o **`agent-browser`**, que se conecta a um **proxy Chrome DevTools Protocol (CDP) por página** mantido pelo Orca. Há também operações implementadas diretamente em Electron ou CDP. [Visão do produto][browser-doc] · [Criação do webview][webview] · [Métodos do runtime][browser-rpc] · [Comandos do driver][core-commands] · [Sessão CDP por página][session]

Análise estática do clone local `orca/`, no commit `7f3c8e2a6e599b2986adc08bf8079fd635db6651`. A investigação cobre o navegador embutido no desktop, com uma nota sobre páginas remotas. Os exemplos representam o fluxo do código. Nenhuma dependência foi instalada e nenhum comando foi enviado a uma aba do usuário.

## Como o navegador entra na interface

1. **O shell hospeda a página.** A janela principal habilita `webviewTag`. O painel do workspace monta `BrowserPagePane` para a página local quando ela pode ser exibida. O Orca mantém os próprios controles da aba no renderer React e aloca um contêiner para a superfície da página. O carregamento é adiado até haver condições de montar o conteúdo. [Janela principal][main-window] · [Painel do workspace][workspace-pane] · [Componente da página][page-pane]
2. **O renderer cria o guest.** `ensureBrowserPageWebview` cria o elemento `<webview>` com a partição resolvida para a aba, aplica seus atributos e o insere no contêiner. Um registro permite reaproveitar a superfície. Mudanças de partição ou de contêiner podem exigir a substituição do guest. [Criação e reaproveitamento][webview] · [Resolução da partição][partition]
3. **O processo principal admite o guest.** Em `will-attach-webview`, o Orca verifica a URL de entrada e a partição, escolhe um preload próprio e força sandbox, isolamento de contexto, segurança web e Node desabilitado na página. Também pode aguardar a inicialização do perfil antes da primeira navegação. Em `did-attach-webview`, instala as políticas do guest, incluindo tratamento de navegação e popups. [Política de attach][attach-policy] · [Política de navegação][navigation-policy] · [Política de popups][popup-policy]
4. **A aba ganha um endereço para automação.** O renderer lê o `webContentsId` e chama `browser:registerGuest` pelo preload. O `BrowserManager` mantém o vínculo entre `browserPageId`, `webContentsId`, workspace, worktree e perfil. Se o mesmo ID de página ganha outro `WebContents`, o runtime aposenta a sessão antiga e pode criar outra no próximo comando. A identidade da aba permanece utilizável enquanto o guest é substituído. [Registro no renderer][renderer-registration] · [Preload][preload] · [Handler de registro e troca de processo][ipc-registration] · [Mapa no BrowserManager][manager-registration]

**Aba e perfil têm escopos diferentes.** O `BrowserWorkspace` registra as páginas que o painel apresenta, a aba ativa e o perfil selecionado. O perfil determina a partição do Electron e, portanto, o armazenamento da sessão, como cookies. Abas resolvidas para a mesma partição usam o mesmo armazenamento do navegador. A partição base é `persist:orca-browser`, com resolução própria para perfis e rotas explícitas. O processo principal aceita partições conhecidas. [Modelo da página e do workspace][page-contract] · [Seleção de partição][partition] · [Partição base][partition-default] · [Perfis do navegador][profiles-doc]

O termo **guest** aqui é a página web executada pelo Chromium do Electron. O modelo React representa o shell e a aba, enquanto o guest executa o documento e recebe os eventos de página. O código também usa `WebContentsView` para hospedar a interface de DevTools acoplada ao painel. A página comum usa o `<webview>`. [Criação do webview][webview] · [DevTools acoplado][devtools]

### Componentes e identidades

```mermaid
classDiagram
    class BrowserPane
    class BrowserPagePane
    class BrowserWorkspace {
        activePageId
        pageIds
        sessionProfileId
        sessionPartition
    }
    class BrowserPage {
        id
        workspaceId
        worktreeId
        url
    }
    class ElectronWebview {
        partition
        getWebContentsId()
    }
    class BrowserManager {
        registerGuest()
        getGuestWebContentsId()
    }
    class RuntimeBrowserCommandTargets {
        resolveBrowserCommandTarget()
    }
    class AgentBrowserBridge {
        snapshot()
        click()
        fill()
    }
    class CdpWsProxy {
        start()
    }
    class WebContents {
        id
        debugger
    }

    BrowserPane *-- BrowserPagePane
    BrowserPane ..> BrowserWorkspace : exibe
    BrowserWorkspace o-- BrowserPage : agrupa por ID
    BrowserPagePane ..> BrowserPage : estado da aba
    BrowserPagePane ..> ElectronWebview : monta
    ElectronWebview --> WebContents : guest
    BrowserManager ..> BrowserPage : registra por ID de página
    BrowserManager --> WebContents : vincula o guest vivo
    RuntimeBrowserCommandTargets ..> AgentBrowserBridge : despacha comando
    AgentBrowserBridge ..> BrowserManager : encontra o alvo
    AgentBrowserBridge o-- CdpWsProxy : sessão por página
    CdpWsProxy --> WebContents : encaminha CDP
```

[Composição do painel][workspace-pane] · [Tipos de página][page-contract] · [Resolução de alvo][runtime-target] · [Bridge][bridge] · [Proxy][proxy]

### Sequência de montagem e registro

```mermaid
sequenceDiagram
    participant UI as Renderer React
    participant E as Electron main
    participant G as Guest Chromium
    participant M as BrowserManager

    UI->>UI: Resolve a partição e cria o webview
    UI->>E: will-attach-webview
    E->>E: Valida URL e partição, fixa preload e sandbox
    E->>G: Cria WebContents do guest
    E->>M: Aplica políticas no did-attach-webview
    G-->>UI: O webview passa a expor seu webContentsId
    UI->>E: browser:registerGuest com ID de página e ID do guest
    E->>M: Registra a associação e libera esperas pela página
    G-->>UI: Eventos de navegação e carregamento
    UI->>UI: Atualiza título, URL e estado do painel
```

[Montagem do guest][webview] · [Callbacks de attach][attach-policy] · [Registro e espera pelo alvo][ipc-registration]

## Como o agente opera a aba

O caminho documentado para Codex, Claude e outros agentes com acesso à ferramenta de shell é **skill `orca-cli` → comando `orca` → método `browser.*` do runtime**. A skill ensina a descobrir a aba, obter referências e interpretar os resultados. A configuração **Agent Browser Use** governa a disponibilidade da automação. O Orca executa os comandos de navegador por RPC próprio, seguido de Electron e CDP. A sessão de conversa segue o adaptador do agente, como ACP para agentes compatíveis. O chat reconhece comandos `orca` de navegador no input de uma ferramenta de shell e dá a eles uma apresentação própria. Ferramentas recebidas via MCP têm outra classificação no transcript. [Configuração do agente][browser-setup] · [Skill e referência de comandos][skill-browser] · [Métodos do runtime][browser-rpc] · [Classificação no chat][chat-category] · [Estudo do chat estruturado](orca-chat-arquitetura.md)

A CLI transforma operações em chamadas tipadas, como `browser.snapshot` e `browser.click`. No desktop local, o transporte da CLI usa socket Unix ou named pipe. O runtime resolve o workspace e o alvo solicitado. Um `--page` identifica a página, enquanto `--worktree` delimita o workspace e permite usar a aba roteada ali. A CLI pode inferir o workspace pelo contexto. Quando um agente de chat local ou um chamador remoto não tem um alvo inferível, a CLI exige escopo suficiente para evitar que a ação caia sobre a aba que a pessoa está usando. Quando houver uma aba restaurada ainda sem guest, o runtime pode materializá-la e aguardar seu registro. [Handlers da CLI][cli-nav] · [Transporte local][cli-transport] · [Escopo na CLI][cli-target] · [Admissão da página][runtime-admission] · [Roteamento no bridge][bridge-target]

### O que o proxy CDP faz

O Orca associa uma sessão do `agent-browser` ao ID da página. Na primeira operação que precisa do driver, cria um `CdpWsProxy` ligado **àquele** `WebContents`. O proxy oferece uma visão de descoberta compatível com CDP para o driver e traduz chamadas para o depurador do guest no Electron. A porta é efêmera em loopback, o endpoint tem token e a admissão valida o pedido. A URL da sessão é passada ao subprocesso via ambiente. Assim, o driver se conecta ao Chromium que já está exibindo a aba do Orca. O manifesto do commit fixa `agent-browser` em `0.45.0`. [Sessão e criação do proxy][session] · [Descoberta CDP][discovery] · [Encaminhamento ao depurador][debugger] · [Admissão em loopback][proxy-guard] · [Execução do helper][helper] · [Dependência do driver][package]

O driver faz o trabalho semântico de comandos como `snapshot` e `click`. O Orca mantém a seleção de página, a sequência de ações e a integração com a janela. Há caminhos próprios para `goto` via `WebContents.loadURL`, `fill` direcionado ao elemento resolvido, `eval` via CDP e captura de página inteira. O comando `exec` oferece passthrough ao driver com validação para manter a operação dentro da página aprovada. [Comandos do bridge][core-commands] · [Preenchimento][fill] · [Captura e avaliação][capture] · [Passthrough][exec]

### Sequência de uma ação

```mermaid
sequenceDiagram
    participant R as Renderer do Orca
    participant A as Agente via shell
    participant CLI as CLI orca
    participant H as Runtime e AgentBrowserBridge
    participant D as agent-browser
    participant P as Proxy CDP da página
    participant W as WebContents do guest

    R->>H: Registra browserPageId, workspace e webContentsId por IPC
    A->>CLI: snapshot --page ID --interactive
    CLI->>H: browser.snapshot
    H->>H: Resolve o alvo e entra na fila da página
    H->>P: Garante sessão para o WebContents atual
    H->>D: Solicita snapshot na sessão da página
    D->>P: Lê a árvore via CDP
    P->>W: Encaminha ao debugger do guest
    W-->>P: Dados da página
    P-->>D: Resposta CDP
    D-->>H: Árvore e referências
    H-->>CLI: Snapshot, refs, URL e ID
    CLI-->>A: Retorna observação da página
    A->>CLI: click --page ID --element @e3
    CLI->>H: browser.click
    H->>D: Executa click na mesma sessão
    D->>P: Resolve e aciona o elemento via CDP
    P->>W: Entrega a ação ao guest
    H-->>CLI: Resultado e efeitos observados
    CLI-->>A: Retorna resultado da ação
    H-->>R: Atualiza URL e título quando necessário
```

[Fila por página e guarda de URL][queue] · [Snapshot e click][core-commands] · [Rota de navegação][runtime-nav] · [Contrato dos efeitos][browser-contract]

## O que o agente recebe e o que a pessoa vê

| Superfície | Resultado |
| --- | --- |
| Snapshot | Árvore de acessibilidade em texto, com referências como `@e3` para a ação seguinte. `--interactive` restringe aos controles, `--selector` e `--depth` reduzem o trecho, e `--delta` permite pedir mudanças de uma leitura anterior da página. Em leituras elegíveis, um complemento de DOM pode listar controles ausentes na árvore com seletores CSS. |
| Captura visual | Screenshot do viewport ou da página inteira. A CLI recebe o resultado e grava a imagem no host onde o comando CLI roda. A captura do viewport pode ter referências anotadas e o caminho desktop ajusta a imagem para pixels CSS. |
| Retorno de ação | Quando aplicável, `effects` informa mudança de URL ou título, novas abas, popups, downloads, erros de console, passkey pendente e diferenças no texto da página. Isso ajuda o agente a decidir quando precisa observar novamente. |
| Interface do Orca | A pessoa pode acompanhar a aba e ver a atividade do agente. O chat agrupa comandos de navegador e pode exibir um botão para revelar a página vinculada àquela execução. A seleção da página roteada para automação e o foco visível da pessoa têm controle próprio. |

[Opções e regras da CLI][skill-browser] · [Contrato de observação][browser-contract] · [Complemento de DOM][dom-fallback] · [Captura visual][capture] · [Cálculo de efeitos][action-effects] · [Cursor do agente][agent-activity] · [Botão de página no chat][chat-button]

O runtime revalida a página quando a ação entra em execução. A fila é organizada por página, de modo que comandos seguidos usam o alvo do mesmo fluxo. Operações com `--expect-url` podem conferir a URL imediatamente antes de agir. Um guest recriado invalida a sessão do driver anterior. A configuração de uso e a política de equipe são aplicadas aos métodos do runtime. A skill orienta o agente a tratar o texto recolhido da página como dados. [Escopo e compatibilidade][cli-target] · [Fila de execução][queue] · [Troca de guest][ipc-registration] · [Política de uso][team-policy] · [Guia da skill][skill-main]

### A pessoa também pode enviar contexto ao agente

O **Design Mode** percorre o caminho inverso. A pessoa seleciona ou anota um elemento da página dentro do Orca. O guest e o processo principal coletam dados do elemento, como DOM, seletor, CSS computado e, conforme o modo, imagem. O renderer monta a anotação e a encaminha ao agente escolhido. É uma forma de apontar qual parte da interface deve entrar na conversa, usando a mesma aba em que o agente pode atuar. [Design Mode][design-doc] · [Preload do guest][guest-preload] · [Payload da seleção][grab-payload] · [Envio de anotação][annotation-send]

### Quando a página está em outro host

O painel seleciona uma implementação de apresentação conforme onde a página roda. Uma página hospedada no desktop pode continuar sendo um guest local. Quando o host remoto é dono do navegador, a interface pode exibir a página via screencast e encaminhar entradas ao dono. O backend Electron do `orca serve` usa uma `BrowserWindow` oculta com `offscreen` para materializar páginas sem renderer desktop. O registro do runtime e os métodos de navegador preservam a identidade e encaminham ao dono que pode executar a ação. Essa extensão reaproveita a abstração de página. [Escolha de superfície][workspace-pane] · [Painel de screencast][remote-pane] · [RPC de screencast][screencast] · [Backend Electron offscreen][offscreen] · [Registro de páginas do runtime][remote-registry]

## O que aproveitar no PoC

- **Uma identidade lógica por aba.** Guardar `browserPageId`, workspace, perfil e o handle atual do motor. O handle pode mudar quando a interface restaura ou recria a página.
- **Uma API de ação sobre a página já aberta.** Começar por listar páginas, observar, clicar, preencher e capturar, com o workspace e a página no contrato. CLI é uma forma de expor essa API a mais de um agente.
- **Uma observação para agir e outra para acompanhar.** Retornar árvore e referências para decidir a próxima ação, screenshot para investigar o visual e efeitos estruturados para acompanhar o que mudou. Vincular cada execução à aba no chat permite que a pessoa reveja a página certa.
- **Um perfil como unidade de sessão.** Deixar explícito qual armazenamento a aba usa. Isso torna previsível quando duas abas compartilham a mesma autenticação.

[Registro de páginas][manager-registration] · [API de navegação][browser-rpc] · [Contratos de resultados][browser-contract] · [Vínculo com o chat][chat-button] · [Partições e perfis][partition]

[browser-doc]: https://orca.dev/docs/browser/overview
[profiles-doc]: https://orca.dev/docs/browser/profiles
[design-doc]: https://orca.dev/docs/browser/design-mode
[main-window]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/window/createMainWindow.ts#L143-L151
[workspace-pane]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/browser-pane/assemble-chrome/browser-workspace-pane.tsx#L138-L233
[page-pane]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/browser-pane/assemble-chrome/browser-page-pane.tsx
[webview]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/browser-pane/host-guest/lifecycle/browser-page-webview.ts#L15-L83
[partition]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/browser-pane/host-guest/browser-page-partition.ts#L6-L40
[attach-policy]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/window/security/main-window-webview-security.ts#L141-L298
[navigation-policy]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/browser/guest-lifecycle/manager/navigation/browser-manager-guest-navigation-policy.ts#L42-L98
[popup-policy]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/browser/guest-lifecycle/manager/popups/browser-manager-guest-popup-policy.ts#L65
[renderer-registration]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/browser-pane/host-guest/lifecycle/browser-page-webview-guest-session.ts#L94-L131
[preload]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/preload/api/browser/browser-bridge-guest-registration-and-downloads.ts
[ipc-registration]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/ipc/browser/browser.ts#L73-L121
[manager-registration]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/browser/guest-lifecycle/manager/registration/browser-manager-registration.ts#L34-L132
[page-contract]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/shared/browser/workspaces/browser-workspace-types.ts#L84-L139
[partition-default]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/shared/browser/browser-session-partition.ts#L1
[devtools]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/browser/guest-lifecycle/devtools/browser-guest-devtools-dock.ts#L19-L24
[browser-setup]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/settings/browser/use/BrowserUsePane.tsx#L90-L137
[skill-main]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/cli/skills/guides/orca-cli.md#L357-L363
[skill-browser]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/cli/skills/guides/orca-cli/references/browser.md#L1-L94
[browser-rpc]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/rpc/methods/browser/browser-core.ts#L42-L105
[cli-nav]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/cli/browser/browser-nav.ts#L31-L69
[cli-transport]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/cli/runtime/connection/transport.ts#L48-L77
[cli-target]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/cli/browser/browser-command-target.ts#L23-L126
[runtime-admission]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/browser/commands/browser-command-targets.ts#L53-L116
[runtime-target]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/browser/commands/browser-command-targets.ts#L178-L238
[runtime-nav]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/browser/commands/browser-navigation.ts#L34-L75
[bridge-target]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/browser/agent-browser/session-routing/agent-browser-bridge-tabs.ts#L226-L277
[bridge]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/browser/agent-browser/agent-browser-bridge.ts#L35
[session]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/browser/agent-browser/session-lifecycle/agent-browser-bridge-lifecycle.ts#L101-L160
[proxy]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/browser/cdp/transport/cdp-ws-proxy.ts#L84-L153
[discovery]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/browser/cdp/transport/cdp-target-discovery.ts#L16-L107
[proxy-guard]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/browser/cdp/transport/cdp-loopback-request-guard.ts#L4-L52
[debugger]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/browser/cdp/debugger/cdp-debugger-channel.ts#L37-L125
[helper]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/browser/agent-browser/helper-process/agent-browser-bridge-execution.ts#L164-L189
[package]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/package.json#L313
[core-commands]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/browser/agent-browser/commands/agent-browser-bridge-core-commands.ts#L34-L175
[fill]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/browser/agent-browser/commands/agent-browser-bridge-core-commands.ts#L281-L301
[capture]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/browser/agent-browser/commands/agent-browser-bridge-capture-commands.ts#L28-L116
[exec]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/browser/agent-browser/agent-browser-bridge.ts#L258-L274
[queue]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/browser/agent-browser/command-queue/agent-browser-bridge-queue.ts#L93-L181
[browser-contract]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/shared/browser/runtime/runtime-browser-contracts.ts#L55-L100
[action-effects]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/browser/agent-browser/command-queue/agent-browser-bridge-action-effects.ts#L52-L88
[dom-fallback]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/browser/agent-browser/observation/agent-browser-snapshot-dom-fallback.ts#L123-L177
[agent-activity]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/browser/guest-lifecycle/page-activity/browser-agent-activity.ts#L217-L265
[chat-category]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/shared/native-chat/tools/native-chat-tool-icon.ts#L111-L144
[chat-button]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/native-chat/tools/runs/NativeChatBrowserPageButton.tsx#L84-L175
[team-policy]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/browser/browser-team-policy.ts#L87-L133
[guest-preload]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/preload/browser-guest.ts
[grab-payload]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/browser/element-grab/browser-grab-payload.ts#L146-L207
[annotation-send]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/browser-pane/annotate/delivery/use-browser-page-annotation-send.ts
[remote-pane]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/browser-pane/stream-remote/remote-browser-page-pane.tsx
[screencast]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/rpc/methods/browser/browser-screencast.ts#L36-L118
[offscreen]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/browser/backends/offscreen-page-window-lifecycle.ts#L176-L200
[remote-registry]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/browser/client-pages/runtime-browser-page-registry.ts
