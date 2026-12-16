import Foundation

@MainActor
final class PresentationReplay {
    struct Frame: Codable, Equatable {
        let step: String
        let connection: String
        let messages: [String]
        let writes: Int
        let attempts: Int
    }

    static let steps = [
        "Pronto", "Enviar", "Receber trecho", "Perder conexão", "Reconectar",
        "Retomar", "Descartar evento antigo", "Aguardar nova mensagem",
    ]
    private static let ready = #"{"kind":"ready","provider":"codex","transport":"codex-app-server","resumeId":"codex-app-server:lab"}"#
    private let transport = TransportFixture()
    let model: ConversationViewModel
    private(set) var frames: [Frame] = []

    init() {
        model = ConversationViewModel(transport: transport, recoveryDelays: [.seconds(30)],
                                      recoveryClock: { Date(timeIntervalSince1970: 42) })
        model.activate(.free(.codex))
    }

    func advance() throws {
        let index = frames.count
        guard Self.steps.indices.contains(index) else { return }
        switch index {
        case 0: transport.emit(Self.ready, from: 0)
        case 1: _ = model.send("Mostre o resumo", userInitiated: true)
        case 2: transport.emit(#"{"kind":"text","text":"Resposta parcial"}"#, from: 0)
        case 3: transport.end("Queda sintética", from: 0)
        case 4: model.reconnect()
        case 5:
            guard transport.arguments.count == 2 else {
                throw PresentationScenario.Invalid(reason: "Replay did not start a second attempt")
            }
            transport.emit(Self.ready, from: 1)
        case 6: transport.emit(#"{"kind":"text","text":"ANTIGO"}"#, from: 0)
        default: break
        }
        let frame = Frame(step: Self.steps[index], connection: String(describing: model.status),
                          messages: model.transcript.messages.map(\.text),
                          writes: transport.sent.count, attempts: transport.arguments.count)
        frames.append(frame)
        let expectedStatuses = ["ready", "waiting", "waiting", "closed", "opening", "ready", "ready", "ready"]
        guard frame.connection == expectedStatuses[index],
              frame.writes == (index == 0 ? 0 : 1),
              frame.attempts == (index < 4 ? 1 : 2),
              !frame.messages.contains(where: { $0.contains("ANTIGO") }),
              index < 2 || frame.messages.contains("Resposta parcial") else {
            throw PresentationScenario.Invalid(reason: "Replay diverged at \(frame.step): \(frame)")
        }
    }

    static func run(to count: Int = steps.count) throws -> PresentationReplay {
        guard (0...steps.count).contains(count) else {
            throw PresentationScenario.Invalid(reason: "Replay step must be in 0...\(steps.count)")
        }
        let replay = PresentationReplay()
        for _ in 0..<count { try replay.advance() }
        return replay
    }

    static func verify() throws -> [Frame] {
        let continuous = try run().frames
        for count in 0...steps.count {
            let rebuilt = try run(to: count)
            guard rebuilt.frames == Array(continuous.prefix(count)) else {
                throw PresentationScenario.Invalid(reason: "Replay rebuild diverged at step \(count)")
            }
            if count < steps.count {
                try rebuilt.advance()
                guard rebuilt.frames.last == continuous[count] else {
                    throw PresentationScenario.Invalid(reason: "Replay step diverged at step \(count + 1)")
                }
            }
        }
        return continuous
    }
}
