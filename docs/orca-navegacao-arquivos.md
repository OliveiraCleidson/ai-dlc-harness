# Navegação e abertura de arquivos no Orca

O Orca tem um **explorador de arquivos no painel Files do workspace**. Ele lista pastas no host que possui os arquivos e abre o item selecionado em um grupo de abas do editor. O **Quick Open** encontra arquivos por nome ou caminho, e a busca de conteúdo abre na ocorrência. Links do chat e do terminal carregam o contexto da sessão para resolver o caminho. Para o agente, **`orca file open`** é o comando que pede ao runtime para abrir a aba. HTML também tem uma ação própria para abrir no navegador embutido. [Explorador de arquivos][explorer-doc] · [Quick Open][quick-doc] · [Seleção na árvore][explorer-handlers] · [CLI de arquivos][cli-file]

Análise estática do clone local `orca/`, no commit `7f3c8e2a6e599b2986adc08bf8079fd635db6651`. Os links de código fixam essa revisão. A investigação foi feita sem instalar dependências e sem abrir ou modificar arquivos pela interface do Orca.

## Entradas da interface

| Entrada | Como o Orca navega |
| --- | --- |
| **Files** | Clicar numa pasta alterna sua expansão. Clicar num arquivo abre o editor. Por padrão, um clique simples pede uma aba de prévia reutilizável. Duplo clique torna a aba permanente. O menu de contexto oferece ações como copiar caminho, renomear, revelar no gerenciador de arquivos e abrir HTML no navegador quando disponível. |
| **Quick Open** | Pesquisa caminhos do workspace ativo, com atalho `Cmd+P` no macOS. Ordena candidatos por qualidade da correspondência e histórico. Aceita posição em sintaxe como `src/App.tsx:42:7` e abre o arquivo no editor com a revelação pendente. O campo **+** na faixa de abas também pesquisa arquivos, junto com abas e outros destinos. |
| **Busca de conteúdo** | Pesquisa ocorrências com o escopo selecionado, inclusive a partir de uma pasta. Selecionar um resultado abre o arquivo e revela a ocorrência. Resultados antigos são descartados quando a consulta ou o host muda. |
| **Chat e terminal** | O resolvedor usa a origem do link, o diretório da sessão, o workspace e seu host. Para um caminho de arquivo, pode abrir no editor e revelar linha e coluna. Um caminho de pasta pode levar ao explorador. O destino de links segue o tipo do alvo, a ação e as preferências. |
| **CLI** | `orca file open` abre arquivo. `orca file diff` abre diff, com opção de staged. `orca file open-changed` usa o status Git para abrir um conjunto de arquivos ou diffs. |

[Painel lateral][sidebar] · [Evento de clique][explorer-handlers] · [Menu de contexto][row-menu] · [Quick Open e campo +][quick-doc] · [Quick Open no renderer][quick-ui] · [Abertura do resultado][quick-navigation] · [Busca de conteúdo][search-open] · [Link do chat][chat-click] · [Roteamento de caminhos do terminal][terminal-route] · [Referência da CLI][cli-doc]

## Como a árvore lê os arquivos

**O host faz parte do endereço.** A árvore carrega o workspace ativo e resolve de quem é a cópia dos arquivos. A operação guarda o dono da leitura, além do caminho e do workspace. Esse vínculo é conferido ao abrir um nó já listado. Ele também permite rejeitar uma ação que foi iniciada numa cópia do workspace e terminou depois que a interface mudou de host. [Resolução do dono da operação][operation-owner] · [Abertura do nó][explorer-handlers]

- **Listagem sob demanda.** O hook `useFileExplorerTree` mantém um cache de diretórios e carrega a raiz e os ramos expandidos. O renderer projeta as linhas expandidas para uma lista virtualizada com TanStack Virtual. Os diretórios vêm primeiro e a ordenação é numérica natural. Sparse checkout pode sugerir uma raiz mais estreita. [Cache da árvore][explorer-tree] · [Projeção e virtualização][explorer-virtual] · [Ordenação][name-sort] · [Escolha de raiz][explorer-root]
- **Transporte.** No desktop, leituras locais passam pelo preload `window.api.fs.readDir` e chegam ao processo principal. A mesma interface carrega a conexão quando o caminho é servido por SSH. Para um servidor Orca pareado, o renderer envia `files.readDir` ao runtime do host. Pastas grandes podem usar cursor e limite quando o host anuncia o suporte. O renderizador pode buscar a próxima página perto do fim da lista. [Cliente de diretórios][dir-client] · [IPC de filesystem][fs-ipc] · [RPC remoto e limite][rpc-list] · [Carregamento por página][dir-listing] · [Carregar mais ao rolar][load-more]
- **Atualizações externas.** Mudanças de disco, inclusive escritas pelo agente, chegam por observação do filesystem. O explorer filtra os eventos pela conexão ou ambiente, reconcilia os diretórios observados e atualiza os ramos relevantes. No servidor pareado, editor e árvore podem compartilhar uma inscrição `files.watch`. [Subscrição da árvore][explorer-watch] · [Reconciliação][watch-bind] · [Watcher remoto compartilhado][runtime-watch]
- **Busca.** O Quick Open pode filtrar um inventário local e pedir nova busca ao host quando necessário. Em runtime remoto usa `files.searchPaths`, com debounce e cancelamento quando muda a consulta ou o workspace. A busca por texto usa uma operação própria, `files.search`. [Listagem do Quick Open][quick-list] · [RPC de caminhos][rpc-search-paths] · [RPC de conteúdo][rpc-search-content]

```mermaid
sequenceDiagram
    participant P as Pessoa
    participant E as FileExplorer
    participant C as Cliente de filesystem do renderer
    participant H as Host dono dos arquivos
    participant S as Store e layout de abas
    participant V as EditorPanel

    P->>E: Expande diretório
    E->>C: Resolve pasta no workspace e host
    C->>H: fs.readDir via IPC ou files.readDir via RPC
    H-->>C: Entradas, com cursor quando paginado
    C-->>E: Armazena no cache e projeta linhas
    P->>E: Seleciona arquivo
    E->>S: openFile com intenção de prévia
    S-->>V: Projeta a aba e ativa painel
    V->>C: Lê conteúdo no host associado à aba
    C->>H: Lê arquivo ou preview
    H-->>V: Conteúdo pelo cliente de filesystem
    V-->>P: Renderiza superfície do tipo de arquivo
```

## Como um caminho vira uma aba

A árvore, o Quick Open e a busca de conteúdo montam um pedido de abertura com caminho, workspace, idioma e opções de foco. O store mantém um registro `OpenFile`, com modo de abertura e proveniência do host quando aplicável. `openFile` aplica a política de reaproveitamento, escolhe o grupo e pede a abertura do item no layout do workspace. Se já existe uma aba compatível, pode ativá-la ou atualizar seus metadados. O painel carrega o conteúdo depois de a aba existir. [Contrato OpenFile][open-file-type] · [Ação de abertura][open-action] · [Reaproveitamento e posição da aba][open-apply] · [Carregador do painel][content-loader]

- **Prévia da aba.** O clique simples pede `preview: true`. A preferência vem ativada por padrão e a substituição fica limitada ao mesmo workspace e grupo. Duplo clique promove a prévia. Isso permite consultar vários arquivos sem acumular uma aba permanente para cada clique. [Intenção de prévia][preview-setting] · [Clique e duplo clique][explorer-handlers] · [Substituição por grupo][open-apply]
- **Superfície de conteúdo.** Código e texto usam Monaco. Markdown pode abrir em modo rico, fonte ou preview. O painel também escolhe leitores especializados, como imagem e CSV paginado. Um pedido com linha e coluna pode deixar o cursor pendente até o editor montar. No Quick Open com posição, Markdown muda para a visualização da fonte. [Superfície de edição][edit-surface] · [Superfície Markdown][markdown-surface] · [Abertura na posição][quick-navigation] · [Fila de posicionamento][position-queue]
- **Identidade do buffer.** O host participa da chave do modelo do editor. Dois arquivos com o mesmo caminho textual em máquinas diferentes mantêm conteúdo e histórico de edição separados. Se um arquivo aberto muda no disco, o editor pode recarregar um buffer limpo ou sinalizar conflito quando existe um rascunho. [Identidade do modelo][model-owner] · [Eventos externos no editor][external-events] · [Documentação do Monaco][monaco-doc]

Aqui, **prévia da aba** descreve a regra de reutilização. **Preview de Markdown, CSV ou HTML** descreve a superfície que mostra o conteúdo. Um clique simples num `.html` na árvore ainda pede o modo de edição. **Open in Orca Browser** é uma ação explícita para visualizar o resultado. [Abertura pelo explorador][explorer-handlers] · [Ação de abrir HTML][row-menu]

```mermaid
classDiagram
    class FileExplorer
    class TreeNode {
        path
        relativePath
        isDirectory
        operationOwner
    }
    class QuickOpen
    class EditorStore {
        openFile()
        openFileForLink()
    }
    class OpenFile {
        id
        filePath
        worktreeId
        runtimeEnvironmentId
        mode
        isPreview
    }
    class EditorPanel
    class RuntimeFileClient
    class RuntimeFileAccess {
        openMobileFile()
    }

    FileExplorer o-- TreeNode : projeta a árvore
    FileExplorer ..> RuntimeFileClient : lista diretórios
    FileExplorer ..> EditorStore : abre arquivo
    QuickOpen ..> EditorStore : abre resultado
    EditorStore o-- OpenFile : mantém abas
    EditorPanel ..> OpenFile : seleciona a superfície
    EditorPanel ..> RuntimeFileClient : lê arquivo
    RuntimeFileAccess ..> OpenFile : solicita aba pelo layout
```

[Modelo do nó][dir-listing] · [Abertura no store][open-action] · [Estado da aba][open-file-type] · [Serviço de abertura][runtime-open]

## Como o agente pede para abrir um arquivo

```bash
orca file open src/App.tsx --worktree active --line 42 --column 7 --json
orca file diff src/App.tsx --worktree active --json
```

O caminho é resolvido no worktree escolhido. A linha e a coluna são indexadas a partir de 1. A CLI chama `files.open` ou `files.openDiff`. O serviço `RuntimeFileAccess` resolve o caminho no host, valida que o alvo existe e é um arquivo no caso de `files.open`, e pede a abertura ao dono do layout. A CLI usa seleção em segundo plano por padrão quando abre no desktop. `--focus` pede para revelar a aba. [Handlers da CLI][cli-file] · [Parâmetros de posição][cli-position] · [RPC de abertura][rpc-open] · [Validação do arquivo][runtime-open] · [Seleção no desktop][renderer-open]

Quando o processo principal é dono do layout, aplica `openEditorTab` e publica o estado. Mesmo sem uma janela, pode registrar a aba no layout e publicar as abas da sessão para clientes. Quando aquele workspace é controlado pela janela, a rota envia `ui:openFileFromMobile` ao renderer dono. O nome do evento é compartilhado com o fluxo mobile. O renderer então chama `store.openFile`, o mesmo usado pelo explorador. Se a operação depende de uma janela e ela está indisponível, a CLI retorna esse erro. [Abertura pelo dono do layout][layout-open] · [Notificação IPC][file-notifier] · [Ponte no renderer][renderer-open] · [Tratamento de indisponibilidade][cli-call]

```mermaid
sequenceDiagram
    participant A as Agente ou script
    participant C as CLI orca
    participant R as RuntimeFileAccess
    participant L as Dono do layout
    participant V as Renderer do Orca
    A->>C: file open com caminho e posição
    C->>R: files.open com worktree e caminho relativo
    R->>R: Resolve no host e verifica o arquivo
    R->>L: Solicita abertura de aba
    alt Layout controlado pelo processo principal
        L->>L: Aplica openEditorTab
        L-->>V: Publica frame e revelação quando houver janela
    else Workspace controlado por uma janela
        L->>V: ui:openFileFromMobile
        V->>V: Abre no store de editor
    end
    V->>V: Revela a posição quando a aba puder ser mostrada
    R-->>C: Resultado da abertura
    C-->>A: Retorna resultado ou erro
```

Um link escrito pelo agente oferece outro caminho. A interface do chat resolve o alvo usando `pathBase` da sessão ou a raiz do workspace e preserva a localização quando ela vem no link. Quando a pessoa aciona o link, o roteador de arquivos escolhe editor, explorador, navegador ou aplicativo do sistema conforme o caso. Assim, o agente pode indicar o arquivo no texto e a pessoa decide quando abrir. [Resolução do link][chat-resolve] · [Ação no chat][chat-click] · [Links no desktop][terminal-route] · [Posicionamento no editor][terminal-editor]

## Quando o arquivo aparece no navegador

Para **HTML local**, o plano de visualização cria uma aba do navegador embutido com URL `file:`, quando a ação está disponível. Para **HTML em um runtime Orca pareado**, a visualização pode ser um documento em sandbox executado no desktop. A aba carrega pelo esquema `orca-preview:`, com uma autorização vinculada ao documento. O HTML e os assets relativos chegam pela conexão de arquivos do workspace, por RPC como `files.readDocPreview`. A visualização de documento tem partição e políticas próprias. Em um SSH direto sem canal de preview compatível, essa ação pode ficar indisponível mesmo com o editor funcionando. [Plano de visualização][browser-plan] · [Abertura da aba de documento][browser-doc-tab] · [Guest de documento][doc-webview] · [Protocolo de preview][doc-protocol] · [Leitura remota dos assets][doc-file-reader] · [Documentação de visualizadores][viewers-doc]

Isso acrescenta ao desenho do [navegador embutido](orca-navegador-embutido.md) duas superfícies para o mesmo arquivo. O editor abre e modifica o código-fonte. O navegador mostra o resultado quando a pessoa pede a visualização. Para o PoC, vale manter **host, workspace e caminho** como identidade de acesso, e tratar **editar, revelar posição, mostrar diff e visualizar no navegador** como intenções de abertura. A árvore, a busca, o chat e a CLI podem compartilhar esse contrato. [Modelo da aba][open-file-type] · [Ação de abertura][open-action] · [Plano de visualização][browser-plan]

[explorer-doc]: https://orca.dev/docs/editing/file-explorer
[quick-doc]: https://orca.dev/docs/model/quick-open
[monaco-doc]: https://orca.dev/docs/editing/monaco
[viewers-doc]: https://orca.dev/docs/editing/viewers
[cli-doc]: https://orca.dev/docs/cli/reference
[sidebar]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/right-sidebar/right-sidebar-panel-content.tsx#L40-L55
[explorer-handlers]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/right-sidebar/file-explorer/mutations/useFileExplorerHandlers.ts#L69-L233
[row-menu]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/right-sidebar/file-explorer/panel/file-explorer-row-context-menu.tsx#L157-L281
[operation-owner]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/right-sidebar/file-explorer/navigation/file-explorer-operation-owner.ts
[explorer-tree]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/right-sidebar/file-explorer/tree/useFileExplorerTree.ts#L47-L111
[explorer-virtual]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/right-sidebar/file-explorer/selection/use-file-explorer-row-scrolling.ts#L80-L101
[explorer-root]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/right-sidebar/file-explorer/navigation/file-explorer-display-root.ts
[name-sort]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/shared/file-listing/file-name-sort.ts#L1-L28
[dir-client]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/runtime/files/reads/runtime-directory-read.ts#L7-L33
[dir-listing]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/right-sidebar/file-explorer/tree/file-explorer-directory-listing.ts#L164-L236
[load-more]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/right-sidebar/file-explorer/tree/use-file-explorer-load-more.ts
[fs-ipc]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/ipc/filesystem/reads/filesystem-read-handlers.ts#L58-L142
[rpc-list]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/rpc/methods/files/files.ts#L205-L226
[explorer-watch]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/right-sidebar/file-explorer/watching/file-explorer-watch-transport.ts#L70-L108
[watch-bind]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/right-sidebar/file-explorer/watching/bind-file-explorer-watch.ts
[runtime-watch]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/runtime/files/watching/runtime-file-watch-client.ts#L91-L149
[quick-ui]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/file-actions/quick-open/QuickOpen.tsx#L73-L173
[quick-list]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/file-actions/quick-open/quick-open-file-list.ts#L125-L281
[quick-navigation]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/file-actions/quick-open/quick-open-file-navigation.ts#L149-L184
[rpc-search-paths]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/rpc/methods/files/files.ts#L55-L79
[rpc-search-content]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/rpc/methods/files/files-search-methods.ts
[search-open]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/right-sidebar/file-explorer/combined-search/use-open-search-match.ts#L12-L61
[chat-click]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/native-chat/links/actions/use-native-chat-file-link-click.ts#L94-L193
[chat-resolve]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/native-chat/links/actions/native-chat-file-link.ts#L24-L86
[terminal-route]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/terminal-pane/links/files/terminal-file-open-routing.ts#L193-L263
[terminal-editor]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/terminal-pane/links/files/terminal-file-link-editor-open.ts#L42-L90
[open-file-type]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/store/slices/editor/types/open-file.ts#L37-L104
[open-action]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/store/slices/editor/opening/open-file-action.ts#L22-L108
[open-apply]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/store/slices/editor/opening/open-file-apply.ts#L126-L205
[preview-setting]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/store/slices/editor/tabs/editor-preview-tab-setting.ts#L5-L16
[content-loader]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/editor/loading/useEditorPanelFileContentLoader.ts#L196-L246
[edit-surface]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/editor/panel/EditorEditFileSurface.tsx
[markdown-surface]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/editor/panel/EditorMarkdownFileSurface.tsx
[position-queue]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/hooks/ipc-events/mobile-driver/runtime-file-position.ts#L29-L65
[model-owner]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/editor/model-lifetime/identity/editor-model-owner.ts#L14-L70
[external-events]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/editor/external-changes/useEditorPanelExternalContentEvents.ts#L80-L156
[cli-file]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/cli/files/file.ts#L135-L228
[cli-position]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/cli/files/file-open-position.ts
[cli-call]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/cli/files/file-open-call.ts#L6-L39
[rpc-open]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/rpc/methods/files/files.ts#L81-L107
[runtime-open]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/files/file-access.ts#L61-L113
[layout-open]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/files/editor-open-through-layout-owner.ts#L26-L106
[file-notifier]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/window/runtime-notifier/process-runtime-notifier.ts#L177-L186
[renderer-open]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/hooks/ipc-events/mobile-driver/mobile-terminal-close-ipc-bridge.ts#L30-L143
[browser-plan]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/lib/browser/documents/file-preview.ts#L40-L118
[browser-doc-tab]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/lib/browser/documents/file-preview.ts#L162-L209
[doc-webview]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/renderer/src/components/browser-pane/workspace-doc/doc-preview-webview-attach.ts#L34-L64
[doc-protocol]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/browser/document-preview/doc-preview-protocol.ts
[doc-file-reader]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/browser/document-preview/doc-preview-file-reader.ts#L135-L169
