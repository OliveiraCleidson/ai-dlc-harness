# Arquitetura funcional e apresentação

## Escolher a menor separação útil

| Situação | Desenho suficiente | Quando ampliar |
| --- | --- | --- |
| Expandir detalhes da linha | `@State` privado com identidade estável | A expansão precisa sobreviver à recriação da linha ou ser compartilhada |
| Mostrar uma mensagem e copiar código | Valores de apresentação e ação recebida do pai | A mesma ação passa a depender de autorização, destino ou estado de entrega |
| Escolher o que uma conversa pode enviar | Função pura sobre valores da conversa, como em [ComposerPolicy](../../../../apps/macos/AIDLC/Conversations/ComposerPolicy.swift) | Várias ações competem pela mesma transição ou o resultado chega mais tarde |
| Reconectar após queda | Reducer de recuperação, relógio injetado e tarefa no dono da conexão | Outra janela ou sessão precisa compartilhar a própria conexão. Reavaliar o dono do recurso antes de movê-lo |

As responsabilidades abaixo podem coexistir no mesmo arquivo. Extraia uma fronteira quando precisar exercitá-la isoladamente, compartilhá-la entre consumidores ou separar ciclos de vida.

## Seguir uma ação até o efeito

1. **Domínio e política.** Defina a regra que deve continuar verdadeira sem a tela. Por exemplo, um turno que exige revisão não avança por uma mensagem comum. A decisão final de admissão continua no [Harness](../../../../internal/harness/turn.go). O Swift apresenta a restrição informada pelo helper.
2. **Núcleo funcional.** Receba estado, ação e valores externos explícitos. Mude o estado de forma síncrona e descreva o efeito a executar, inclusive a possibilidade de nenhum efeito. Modele fases incompatíveis com `enum`. Reserve um envio antes de suspender quando uma segunda intenção puder duplicá-lo.
3. **Projeção.** Derive texto, seleção, erro e ações disponíveis da fase vigente. Prefira uma função ou propriedade calculada se não houver motivo para armazenar o resultado. Um botão desabilitado ajuda a pessoa. A política ainda precisa recusar a mesma ação vinda de um atalho ou evento atrasado.
4. **View.** Receba apenas os valores que desenha e exponha intenções. A [SessionCard](swiftui-e-exemplos.md#componente-que-recebe-estado-e-mantém-interação-local) mantém a expansão e delega a reconexão. Faça o mesmo componente funcionar com um coletor de ações em um preview sem iniciar processos.
5. **Camada imperativa.** O ViewModel coordena a tarefa. O adaptador traduz o protocolo, lê o relógio, acessa disco ou executa uma operação do sistema. Devolva o resultado ao núcleo junto da identidade que originou a operação. Revalide essa identidade antes de publicar. Mantenha o histórico e os rascunhos persistentes no SQLite existente.

**Sinal para refatorar.** Se uma view lê o relógio, enfileira uma tentativa e grava a sessão dentro do clique, fica difícil provar o que acontece ao clicar novamente. Extraia primeiro a decisão que distingue a primeira ação da repetida. Mantenha a operação externa substituível no ponto em que já é chamada. Evite criar um protocolo por tipo ou um ViewModel por linha.

## Identidade, entrega e recuperação

- Separe preferência de agente e conexão ativa. A preferência fornece o padrão ao abrir novas conversas. Uma aba adicional pode escolher outro agente para o mesmo projeto. Durante a abertura, apresente o destino como pendente. Derive ícone, provedor, modelo e destino do envio de uma projeção coerente.
- Use a identidade da conversa para continuidade, a da tentativa para filtrar entregas assíncronas e a do pedido para correlacionar uma interação dentro do turno. Compare também o projeto e a revisão quando forem relevantes. Nomes visíveis e posições na lista podem se repetir.
- A escrita no transporte e a conclusão do trabalho têm confirmações próprias. Se uma falha deixar a entrega incerta, preserve o estado e ofereça conferência antes de repetir uma ação com efeito externo. Ao reabrir o histórico, apresente o registro sem reexecutá-lo.
- Em dois contextos com o mesmo texto, confirme que o botão da segunda cena chama o destino dela. Ao otimizar com `.equatable()`, teste uma troca de destino sem mudança visual. Evite uma igualdade manual que desconsidere uma mudança necessária ao comportamento.

## Exemplo executável com a política do projeto

[ConversationRecovery](../../../../apps/macos/AIDLC/Conversations/ConversationRecovery.swift) decide quando esperar e quando retomar. Em [ConversationViewModel](../../../../apps/macos/AIDLC/Conversations/ConversationViewModel.swift), `applyRecovery` executa o efeito, gerencia a tarefa e devolve o evento de prazo vencido. Para conferir a regra em isolamento, salve o bloco como `RecoveryExample.swift` em uma pasta temporária e compile junto com `ConversationRecovery.swift` em Swift 6.

```swift
import Foundation

@main
enum RecoveryExample {
    static func main() {
        let a = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let b = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
        let access = ConversationRecovery.Access(
            isProject: true, sessionID: "demo", profileRevision: "r1",
            showingHistory: false, connectionAllowed: true
        )
        let now = Date(timeIntervalSince1970: 0)
        var state = ConversationRecovery(delays: [.seconds(1)], stableInterval: 30)
        let effect = state.reduce(.disconnected(
            attempt: a, at: now, wasOpening: false, access: access
        ))
        precondition(effect == .wait(attempt: a, delay: .seconds(1)))

        var cancelled = state
        let cancel = cancelled.reduce(.cancel)
        let late = cancelled.reduce(.delayElapsed(a))
        precondition(cancel == nil && late == nil)

        let foreign = state.reduce(.delayElapsed(b))
        let first = state.reduce(.delayElapsed(a))
        let duplicate = state.reduce(.delayElapsed(a))
        precondition(foreign == nil && first == .resume && duplicate == nil)
    }
}
```

Este teste prova a decisão de retomar uma única vez. Para provar o cancelamento da tarefa e o destino real do comando, use o transporte de teste de [ConversationRegression](../../../../apps/macos/tests/ConversationRegression.swift).
