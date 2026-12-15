# SwiftUI, concorrência e bibliotecas

Referências verificadas em dezembro de 2026. O projeto usa modo de linguagem Swift 6, alvo macOS 13 e o ambiente verificado usa Xcode 27.2 com Swift 6.4.2. O modo de linguagem, a versão do compilador e a disponibilidade das APIs na máquina do usuário são decisões distintas. Confirme cada API nova no SDK e compile com o alvo de implantação. [Configuração Xcode do projeto](../../../../apps/macos/AIDLC.xcodeproj/project.pbxproj) · [Modo de linguagem Swift 6](https://www.swift.org/documentation/concurrency/) · [Swift 6.4](https://www.swift.org/blog/swift-6.4-released/)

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

Use valores simples em SwiftUI sempre que a view precisar só de dados para renderizar. Para coleções grandes ou respostas em streaming, limite o estado observado pelo cabeçalho, pelo compositor e por cada linha. Meça causas de invalidação e hitches no Instruments antes de aplicar batching ou memoização. Se agrupar fragmentos frequentes, preserve a ordem e a consolidação final da resposta. [Identidade, dependências e duração do estado](https://developer.apple.com/videos/play/wwdc2021/10022/) · [SwiftUI no Instruments](https://developer.apple.com/videos/play/wwdc2025/306/)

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

Use `async let` ou grupos para trabalho concorrente de escopo conhecido. Uma `Task { }` criada pelo aplicativo é não estruturada e pode herdar o isolamento do ator atual. Em streams e tarefas de vida longa, guarde o handle no dono do efeito e ligue o cancelamento ao encerramento do recurso. Em um subprocesso, coordene leitura de saída, término do processo e descarte de eventos antigos. `async` indica suspensão possível. O executor depende da declaração e dos ajustes do alvo. Nos modos de Swift 6.2 ou posterior com `NonisolatedNonsendingByDefault`, use `@concurrent` quando a função assíncrona precisa executar fora do ator que a chamou. Coloque chamadas bloqueantes em uma fronteira apropriada, como uma fila dedicada para APIs síncronas legadas. [Concorrência do Swift](https://docs.swift.org/latest/documentation/the-swift-programming-language/concurrency/) · [Semântica de isolamento desde o Swift 6.2](https://docs.swift.org/latest/documentation/diagnostics/nonisolated-nonsending-by-default/)

## Disponibilidade e bibliotecas

- No macOS 13, use `@StateObject` para o `ObservableObject` criado pela view e `@ObservedObject` quando essa instância vem de um dono externo. Use `let` para entradas de renderização e `private(set)` em propriedades observáveis que exigem uma transição. [Monitorar dados com ObservableObject](https://developer.apple.com/documentation/swiftui/monitoring-model-data-changes-in-your-app)
- Em uma superfície disponível a partir do macOS 14, use `@Observable` com `@State` no dono, uma referência comum onde basta ler e `@Bindable` onde a escrita direta é permitida. Para manter o macOS 13, delimite a disponibilidade e forneça um caminho que funcione nesse sistema antes de introduzir a nova implementação. [Gerenciar dados no SwiftUI](https://developer.apple.com/documentation/swiftui/managing-model-data-in-your-app)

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
| Estado, efeitos e integração nativa | Comece com SwiftUI, Combine para observação compatível, concorrência Swift e os adaptadores existentes de Foundation e SQLite. Reavalie [Swift Subprocess](https://github.com/swiftlang/swift-subprocess) apenas se houver ganho concreto no adaptador e o release escolhido suportar o alvo. |
| Testar reducer, ViewModel e efeitos | Use as fixtures existentes. Para novos testes de lógica em um target compatível, considere [Swift Testing](https://developer.apple.com/documentation/testing). Para interação com o app, use a regressão existente ou [XCUIAutomation](https://developer.apple.com/documentation/xcuiautomation) quando houver target de UI. |
| Formatação e regras estáticas | [swift-format](https://github.com/swiftlang/swift-format) para formatação e lint de estilo, [SwiftLint](https://github.com/realm/SwiftLint) para regras estáticas existentes e [SwiftSyntax](https://github.com/swiftlang/swift-syntax) para verificações estruturais que precisam distinguir imports, declarações e chamadas. Alinhe a versão de SwiftSyntax à toolchain. |
| Composição de muitos reducers e efeitos | Considere [The Composable Architecture](https://github.com/pointfreeco/swift-composable-architecture) quando a composição e os testes de efeitos justificarem sua adoção. [Perception](https://github.com/pointfreeco/swift-perception) é uma opção quando o backport de Observation trouxer um ganho medido. Verifique plataforma mínima, requisitos do compilador e versão fixada antes de introduzir um pacote. |

Use a clareza no ponto de chamada como critério de nomes e APIs. Prefira tipos com semântica de valor quando não há identidade compartilhada e protocolos onde existe uma fronteira substituível. [Diretrizes de design de APIs Swift](https://www.swift.org/documentation/api-design-guidelines/)
