# AI DLC Interface

Monorepo do AI DLC Interface. O aplicativo macOS usa SwiftUI em `apps/macos`. A lógica compartilhada fica em `internal` e é acessada pela CLI em `cmd/aidlc`.

## Rodar no Xcode

Para compilar, use Xcode 16 ou mais recente e Go 1.27 ou mais recente. O aplicativo compilado roda a partir do macOS 13 e inclui a CLI Go dentro do `.app`.

Da raiz do repositório, abra o projeto.

```sh
open apps/macos/AIDLC.xcodeproj
```

Selecione o destino **My Mac** e pressione **⌘R**. Na primeira abertura, escolha **Iniciar projeto** ou **Abrir pasta existente**. Ao relançar, o **AI DLC** reabre o projeto selecionado.

O chat oferece anexos de texto, microfone e o modo e modelo anunciados pelo agente. Use **Enter** para enviar e **Shift+Enter** para quebrar linha. Abra o resumo de atividade para ver as ferramentas que o agente usou. Pedidos de permissão aparecem junto ao compositor.

As conversas ficam no histórico SQLite local. Reabrir uma conversa restaura o transcript. **Retomar** recupera o contexto nos agentes que oferecem essa capacidade por ACP. **Abrir nova sessão** mantém a conversa visível e inicia um contexto novo. Enquanto o agente trabalha, Enter coloca a próxima mensagem na fila. Digite **/** para ver os comandos anunciados pelo agente. As respostas em Markdown oferecem cópia de blocos de código. Quando estiver lendo uma mensagem anterior, use **Ir para o fim** para voltar à resposta mais recente.

Abra **Movimentos da Pétala** pelo menu **Janela** para experimentar **Flutuar**, **Cumprimentar**, **Espiar** e **Comemorar**. O botão **Reproduzir** repete a ação selecionada. A janela também exibe o **Hello World** retornado pela CLI Go.

## Escolher o agente

Em **Ajustes → Ajustes de conexão e voz**, o app mostra as CLIs instaladas e valida ACP com `initialize` por JSON-RPC. O selo **ACP verificado** indica que o agente respondeu ao protocolo. **Salvar preferência** define o agente padrão da aba AI-DLC e das novas conversas livres. **Começar conversa** abre o chat livre com o agente selecionado. Você pode usar outro agente em uma aba aberta pelo **+** sem alterar a preferência.

| Agente | Meio de conexão |
| --- | --- |
| Claude Code | `claude-agent-acp`, pelo [adaptador do Claude Agent SDK](https://github.com/agentclientprotocol/claude-agent-acp) |
| Codex | Codex App Server quando disponível, com [codex-acp](https://github.com/agentclientprotocol/codex-acp) para sessões ACP |
| Antigravity | `agy acp`, a partir da CLI 1.5.0, conforme o [changelog do Antigravity](https://antigravity.google/docs/changelog/?tab=cli) |
| Kiro CLI | `kiro-cli acp`, conforme a [documentação do Kiro](https://kiro.dev/docs/cli/acp/) |

**Instalar ACP** baixa o adaptador com npm para `~/Library/Application Support/AI DLC/acp` e verifica novamente. Para uma CLI ausente ou antiga, o card abre o guia do fornecedor. Os logos vêm do [ACP Registry](https://github.com/agentclientprotocol/registry).

## Trabalhar em um projeto AI-DLC

1. Em **Iniciar projeto**, informe o nome e confirme ou edite a pasta sugerida, por exemplo `~/AI-DLC/Projetos/meu-primeiro-projeto`. Para cadastrar uma pasta já criada, escolha **Abrir pasta existente**.
2. Em **Preparar projeto**, converse com o agente escolhido para criar ou revisar `vision.md` e `tech-env.md`. O estado salvo orienta a próxima ação, como **Continuar AI-DLC**, **Retomar etapa** ou revisar requisitos.
3. Responda às perguntas de requisitos no cartão do chat e revise o lote antes de enviá-lo. Abra os requisitos, peça ajustes ou aprove explicitamente. O cabeçalho acompanha `aidlc-docs/aidlc-state.md` e o app atualiza a projeção `.aidlc-interface/state.yaml`.
4. Abra **Artefatos** para consultar os documentos do workflow ou **Arquivos** para navegar pela pasta. Os documentos abrem em abas. Você pode fixar uma prévia, abrir um relatório HTML com **Visualizar relatório** e arrastar os divisores para ajustar a largura dos painéis.
5. Use **+** para abrir uma conversa com um agente disponível na pasta do projeto. Use **… → Abrir navegador** para navegar em outra aba.

Projetos novos recebem `code/` para código, testes e build, `docs/` para documentação de entrega e `tmp/` para arquivos temporários ignorados pelo Git. A raiz continua sendo o workspace do agente. O AI-DLC grava em `aidlc-docs/`, e a preparação usa `vision.md` e `tech-env.md` na raiz. Ao cadastrar um projeto existente, o app respeita a organização que ele já usa.

### Importar um AI-DLC existente

Em **Abrir pasta existente**, confira a etapa detectada, os documentos encontrados e os arquivos previstos. Em um Git limpo, **Importar e adaptar** sugere uma nova branch local e mostra a raiz Git, inclusive ao selecionar uma subpasta. A branch e os recursos do harness só são criados depois de confirmar. A pasta mantém seu código, seus documentos e suas decisões históricas.

Quando o estado estiver ambíguo, você pode escolher um documento reconhecido ou usar **Analisar com agente** para pedir uma proposta ao Codex em uma cópia de leitura. A proposta volta para a mesma confirmação. Se uma aplicação parar, **Retomar importação** usa o recibo da tentativa. Projetos já em Construction abrem no andamento registrado e aguardam autorização para implementar.

O aplicativo distribui as regras AWS AI-DLC v1.0.1 sob MIT-0 e skills próprias para preparação e design visual. O Kiro usa perfis nativos em uma configuração exclusiva do AI-DLC. Os outros agentes recebem as instruções do perfil em cada turno, na pasta do projeto. Se o Kiro solicitar autenticação nessa configuração, siga o comando que aparece junto ao chat e reconecte. [Proveniência dos recursos](internal/workflow/assets/aws-source.json) · [Licença das regras](internal/workflow/assets/aws/LICENSE)

### Revisar o design da aplicação

Em **Workflow Planning**, o agente avalia os requisitos e mantém a visualização Mermaid. **Application Design** usa Excalidraw para decisões técnicas que se beneficiam de um diagrama e HTML/CSS de baixa fidelidade para jornadas de interface. Os dois formatos são preferenciais quando aplicáveis. O agente salva os arquivos em `aidlc-docs/inception/application-design/`.

O cartão **Revisar design** abre o diagrama em uma aba com ampliação e acesso à fonte. **Abrir protótipo** abre a jornada navegável em outra aba do projeto. Depois de consultar os artefatos, você pode pedir ajustes ou aprovar a revisão atual. Mudanças nos arquivos exigem uma nova leitura. Projetos preparados antes dessa adição podem usar **Atualizar skills do AI-DLC**.

A prévia em PNG usa o executável `excalidraw` no PATH. A versão 1.4.0 foi verificada com Node.js 24 e Chrome. Instale o CLI oficial para habilitar a prévia. A cena original também pode ser aberta pela opção **Ver fonte**. [Instalação do Excalidraw CLI](https://plus.excalidraw.com/docs/cli)

### Encerrar com artefatos ou iniciar Construction

Depois de concluir as etapas aplicáveis de Inception, use **Encerrar com artefatos** para guardar `aidlc-docs/handoff.md` com a revisão, os documentos, a auditoria e o ponto de retomada. O projeto reabre no resumo. Use **Reabrir fluxo** para voltar à decisão e **Iniciar Construction** para autorizar a implementação da revisão atual.

O agente do projeto trabalha em uma cópia durante a preparação e Inception. O helper publica na pasta original as entradas, os artefatos de Inception, o andamento e a auditoria. Em **Conferência dos artefatos**, o Codex pode revisar uma cópia de leitura enquanto o agente escolhido continua responsável pelo AI-DLC. Mudanças na revisão mantêm os resultados anteriores identificados pelo conteúdo que analisaram.

### Testar o chat ACP

No build **Debug**, selecione um agente com ACP verificado e clique em **Testar ACP**. O modal abre uma sessão em uma pasta temporária e recebe as respostas de texto em streaming. Se a CLI exigir login, autentique-se nela e use **Reconectar** no modal. [Sessões ACP](https://agentclientprotocol.com/protocol/v1/session-setup) · [Mensagens ACP](https://agentclientprotocol.com/protocol/v1/prompt-turn)

### Testar uma conversa por voz

Escolha o agente, abra **Personalizar → Voz** e cadastre uma chave da ElevenLabs com acesso à transcrição e à síntese. Em **Testar conversando**, clique em **Falar**, autorize o microfone e termine com **Parar e enviar**. A transcrição entra no chat e a resposta toca depois que o agente conclui o turno. O setup mostra **Voz verificada** após a reprodução.

## Estado do app macOS

A janela coordena a navegação em `JourneyModel` e a seleção de projetos em `ProjectWorkspaceModel`. As views enviam intenções e observam esses modelos. `ConversationViewModel` mantém o contexto da conversa e a identidade de cada tentativa de conexão. `ProcessACPTransport` executa o helper, que confirma agente e transporte ao abrir a sessão. Eventos de tentativas encerradas são descartados antes de alterar o chat.

O andamento do AI-DLC continua vindo dos arquivos do projeto pelo helper Go. O SQLite preserva as chaves do histórico por agente, projeto e perfil. A regressão de identidade na rota principal roda com `apps/macos/tests/verify-onboarding.sh --agent-context`.

## Testes de regressão

```sh
go test -race ./...
apps/macos/tests/verify-lifecycle.sh
apps/macos/tests/verify-import.sh
apps/macos/tests/verify-onboarding.sh
```

O teste de interface requer acesso de Acessibilidade para o terminal. Use `apps/macos/tests/verify-onboarding.sh --workspace-shell` para testar criação de projeto, painéis e abas. Use `--workflow-fixture` para testar a jornada do AI-DLC com uma fixture ou `--workflow-real` para exercitar o Kiro autenticado em um projeto descartável. Para conferir o microfone e o áudio da ElevenLabs, siga o roteiro de voz no app.

Use `apps/macos/tests/verify-onboarding.sh --import-project` para exercitar o seletor, o cancelamento da prévia, a branch confirmada e a retomada após relançar o app.

## Rodar pelo terminal

```sh
xcodebuild -project apps/macos/AIDLC.xcodeproj -scheme AIDLC -configuration Debug \
  -destination 'generic/platform=macOS' -derivedDataPath .build/xcode build
open .build/xcode/Build/Products/Debug/AIDLC.app
```

## Rodar só a CLI

Com Go instalado, execute na raiz do repositório.

```sh
go run ./cmd/aidlc
```

No Mac, gere os executáveis para Linux e Windows em x86-64 com estes comandos.

```sh
mkdir -p .build/cli
GOOS=linux GOARCH=amd64 CGO_ENABLED=0 go build -o .build/cli/aidlc-linux-amd64 ./cmd/aidlc
GOOS=windows GOARCH=amd64 CGO_ENABLED=0 go build -o .build/cli/aidlc-windows-amd64.exe ./cmd/aidlc
```
