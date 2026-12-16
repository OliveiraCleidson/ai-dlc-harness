# SwiftUI, concorrência e bibliotecas

Referências verificadas em dezembro de 2026. O projeto usa modo de linguagem Swift 6, alvo macOS 13 e o ambiente verificado usa Xcode 27.2 com Swift 6.4.2. O modo de linguagem, a versão do compilador e a disponibilidade das APIs na máquina do usuário são decisões distintas. Confirme cada API nova no SDK e compile com o alvo de implantação. [Configuração Xcode do projeto](../../../../apps/macos/AIDLC.xcodeproj/project.pbxproj)

## Componente que recebe estado e mantém interação local

O pai fornece o status e recebe a intenção de reconectar. Expandir os detalhes é uma escolha visual local. A expansão sobrevive às atualizações do componente com a mesma identidade. Use a identidade do contexto para reiniciá-la quando esse for o comportamento desejado. Preserve IDs de linhas durante atualizações e evite gerar um novo UUID no `body`.

```swift
import SwiftUI

struct SessionCardState: Equatable {
    let title: String
    let detail: String
    let canReconnect: Bool
}

enum SessionCardAction {
    case reconnect
}

struct SessionCard: View {
    let state: SessionCardState
    let send: (SessionCardAction) -> Void
    @State private var showsDetails = false

    var body: some View {
        VStack(alignment: .leading) {
            Text(state.title)
            Button(showsDetails ? "Recolher detalhes" : "Mostrar detalhes") {
                showsDetails.toggle()
            }
            if showsDetails {
                Text(state.detail)
            }
            if state.canReconnect {
                Button("Reconectar") { send(.reconnect) }
            }
        }
    }
}
```

Use valores simples em SwiftUI sempre que a view precisar só de dados para renderizar. Para coleções grandes ou respostas em streaming, limite o estado observado pelo cabeçalho, pelo compositor e por cada linha. Meça causas de invalidação e hitches no Instruments antes de aplicar batching ou memoização. Se agrupar fragmentos frequentes, preserve a ordem e a consolidação final da resposta.

Escolha o dono pelo ciclo de vida. A view guarda interações transitórias. A feature guarda seu filtro ou rascunho compartilhado. A cena guarda rota e contexto ativo para que cada janela possa manter sua própria conversa. Um repositório compartilhado hidrata preferências e histórico. Derive valores como `canSend` do estado atual. Se a projeção de uma view fica igual após um evento, evite publicar uma cópia dela para cada fragmento recebido.

## Efeitos e transições da sessão

Modele o estado com valores. O exemplo recebe a identidade da conexão pronta e confirma a tentativa e o provedor solicitados. Na feature real, inclua o contexto da sessão, preserve o ID da conversa durante a retomada e gere uma nova identidade para cada tentativa. Trate falhas e divergências do adaptador como ações próprias. Gere UUIDs e obtenha datas na orquestração do efeito.

```swift
import Foundation

enum SessionProvider: Equatable, Sendable {
    case kiro
    case codex
}

struct SessionAttempt: Equatable, Sendable {
    let id: UUID
    let provider: SessionProvider
}

enum SessionPhase: Equatable, Sendable {
    case idle
    case connecting(SessionAttempt)
    case ready(SessionAttempt)
}

enum SessionAction: Sendable {
    case open(SessionAttempt)
    case didConnect(SessionAttempt)
}

func reduce(_ phase: inout SessionPhase, _ action: SessionAction) {
    switch action {
    case .open(let attempt):
        phase = .connecting(attempt)
    case .didConnect(let attempt):
        guard phase == .connecting(attempt) else { return }
        phase = .ready(attempt)
    }
}
```

Use `async let` ou grupos para trabalho concorrente de escopo conhecido. Uma `Task { }` criada pelo aplicativo é não estruturada e pode herdar o isolamento do ator atual. Em streams e tarefas de vida longa, guarde o handle no dono do efeito e ligue o cancelamento ao encerramento do recurso. Em um subprocesso, coordene leitura de saída, término do processo e descarte de eventos antigos. `async` indica suspensão possível. O executor depende da declaração e dos ajustes do alvo. Nos modos de Swift 6.2 ou posterior com `NonisolatedNonsendingByDefault`, use `@concurrent` quando a função assíncrona precisa executar fora do ator que a chamou. Coloque chamadas bloqueantes em uma fronteira apropriada, como uma fila dedicada para APIs síncronas legadas.

## Diagnosticar streaming e ciclo de vida

1. Reproduza com a mesma sequência de fragmentos, mensagens e ações em duas revisões, no mesmo hardware e configuração de build. Teste a pessoa acompanhando o fim da resposta e lendo acima enquanto edita. Registre texto final, cursor, âncora e latência da edição.
2. Identifique onde o tempo é gasto. Compare o custo de decodificação, projeção, Markdown, layout e rolagem. No Instruments, observe a frequência das atualizações do cabeçalho e do compositor quando só uma linha mudou. Conte também as linhas anteriores recalculadas.
3. Ajuste a menor fronteira demonstrada pela medição. Restrinja a observação da linha ou evite publicar uma projeção equivalente. Antes de introduzir cache, liste as entradas que o invalidam, incluindo tema e contexto dos links quando aplicáveis. Para agrupar fragmentos, teste o último lote em conclusão, erro e cancelamento.
4. Repita a carga após a mudança. Compare as distribuições de latência e os travamentos visíveis. Verifique que a atualização final aparece uma vez e que nenhuma tarefa da sessão anterior publica no novo destino.

Uma tarefa iniciada por `.task(id:)` deve acompanhar a identidade da view quando essa for a duração desejada. Se o trabalho precisar continuar ao alternar abas, atribua-o à sessão ou ao serviço apropriado. Proteja o estado da interface com `@MainActor`, transporte valores `Sendable` entre isolamentos e confira a tentativa após cada suspensão relevante.

Para investigar retenção, repita o ciclo abrir, receber fragmentos, fechar e reabrir. Compare recursos ativos após o encerramento com a linha de base. Inspecione as relações entre tarefa, dono, observador e subprocesso. Cancele tarefas, remova observadores e finalize recursos conforme sua propriedade. Uma captura fraca sozinha não encerra um stream.

## Disponibilidade e bibliotecas

- No macOS 13, use `@StateObject` para o `ObservableObject` criado pela view e `@ObservedObject` quando essa instância vem de um dono externo. Use `let` para entradas de renderização e `private(set)` em propriedades observáveis que exigem uma transição.
- Em uma superfície disponível a partir do macOS 14, use `@Observable` com `@State` no dono, uma referência comum onde basta ler e `@Bindable` onde a escrita direta é permitida. Para manter o macOS 13, delimite a disponibilidade e forneça um caminho que funcione nesse sistema antes de introduzir a nova implementação.

```swift
import Observation
import SwiftUI

@available(macOS 14.0, *)
@MainActor
@Observable
final class SearchFieldModel {
    var query = ""
}

@available(macOS 14.0, *)
struct SearchPanel: View {
    @State private var model = SearchFieldModel()

    var body: some View {
        SearchInput(model: model)
    }
}

@available(macOS 14.0, *)
struct SearchInput: View {
    @Bindable var model: SearchFieldModel

    var body: some View {
        TextField("Buscar", text: $model.query)
    }
}
```

| Necessidade | Escolha |
| --- | --- |
| Estado, efeitos e integração nativa | Use os componentes e adaptadores do projeto. Reavalie bibliotecas para subprocessos só quando houver um ganho verificável e compatibilidade com o alvo. |
| Testar reducer, ViewModel e efeitos | Use as fixtures existentes. Reserve automação gráfica para interações que precisam da janela. |
| Formatação e regras estáticas | Use regras de estilo para formatação. Use análise sintática quando a verificação precisar distinguir imports, declarações e chamadas. |
| Composição de muitos reducers e efeitos | Considere uma biblioteca quando houver ganho mensurável de composição ou compatibilidade. Confira o alvo mínimo e os requisitos do compilador. |

Use a clareza no ponto de chamada como critério de nomes e APIs. Prefira tipos com semântica de valor quando não há identidade compartilhada e protocolos onde existe uma fronteira substituível.

Consulte as [referências de desenvolvimento](../../../../docs/referencias-externas.md#development-toolchain).
