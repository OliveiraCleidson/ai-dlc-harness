import AVFoundation
import SwiftUI

@MainActor
final class VoiceTurn: NSObject, ObservableObject, AVAudioPlayerDelegate {
    enum Phase: Equatable {
        case idle, authorizing, recording, transcribing, waiting(UUID), synthesizing, playing

        var title: String {
            switch self {
            case .idle, .waiting: ""
            case .authorizing: "Aguardando acesso ao microfone…"
            case .recording: "Gravando · até 30 segundos"
            case .transcribing: "Transcrevendo com a ElevenLabs…"
            case .synthesizing: "Gerando áudio com a ElevenLabs…"
            case .playing: "Reproduzindo a resposta…"
            }
        }
    }

    @Published private(set) var phase = Phase.idle
    @Published private(set) var error: String?

    private var recorder: AVAudioRecorder?
    private var recording: URL?
    private var recordingAttempt: UUID?
    private var player: AVAudioPlayer?
    private var pendingAnswer: String?
    private var work: Task<Void, Never>?
    private var limit: Task<Void, Never>?
    private var onPlayback: (() -> Void)?

    var canRetryRecording: Bool { phase == .idle && recording != nil }
    var canRetryAudio: Bool { phase == .idle && pendingAnswer != nil }

    func start(using settings: ElevenVoiceSettings, session: ConversationViewModel) {
        guard phase == .idle, let attempt = session.readyAttempt else { return }
        reset()
        recordingAttempt = attempt
        phase = .authorizing
        work = Task {
            let allowed = await AVCaptureDevice.requestAccess(for: .audio)
            guard !Task.isCancelled else { return }
            guard session.readyAttempt == attempt else { reset(); return }
            guard allowed else {
                showError("Permita o acesso em Ajustes do Sistema → Privacidade e Segurança → Microfone, ou digite sua mensagem.")
                return
            }

            do {
                let directory = FileManager.default.temporaryDirectory
                    .appendingPathComponent("aidlc-voice-\(UUID().uuidString)", isDirectory: true)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                        attributes: [.posixPermissions: 0o700])
                let file = directory.appendingPathComponent("gravacao.m4a")
                recording = file
                let recorder = try AVAudioRecorder(url: file, settings: [
                    AVFormatIDKey: kAudioFormatMPEG4AAC,
                    AVSampleRateKey: 24_000,
                    AVNumberOfChannelsKey: 1
                ])
                guard recorder.record() else { throw VoiceError("Não foi possível iniciar a gravação.") }
                self.recorder = recorder
                phase = .recording
                limit = Task {
                    try? await Task.sleep(for: .seconds(30))
                    guard !Task.isCancelled else { return }
                    stopAndSend(using: settings, session: session)
                }
            } catch {
                removeRecording()
                showError("Não foi possível iniciar a gravação. Verifique seu microfone.")
            }
        }
    }

    func stopAndSend(using settings: ElevenVoiceSettings, session: ConversationViewModel) {
        guard let recorder, phase == .recording else { return }
        limit?.cancel()
        limit = nil
        let duration = recorder.currentTime
        recorder.stop()
        self.recorder = nil
        guard duration >= 0.25 else {
            removeRecording()
            showError("A gravação foi muito curta. Fale antes de parar.")
            return
        }
        transcribe(using: settings, session: session)
    }

    func transcribe(using settings: ElevenVoiceSettings, session: ConversationViewModel) {
        guard let recording, let attempt = recordingAttempt, session.readyAttempt == attempt else {
            showError("Reconecte o agente para enviar a gravação.")
            return
        }
        phase = .transcribing
        error = nil
        work = Task {
            do {
                let response = try await ElevenVoiceService.convert(.transcribe, request: .init(
                    key: try settings.readKey(), file: recording.path
                ))
                try Task.checkCancellation()
                guard session.readyAttempt == attempt else {
                    removeRecording()
                    showError("A sessão mudou. Grave novamente para a conversa atual.")
                    return
                }
                guard let text = response.text, !text.isEmpty else {
                    throw VoiceError("A transcrição está vazia. Grave novamente ou digite sua mensagem.")
                }
                if session.requiresExplicitSend || session.pendingOption != nil {
                    session.appendVoiceDraft(text)
                    removeRecording()
                    phase = .idle
                    return
                }
                guard session.status == .ready else {
                    showError("Reconecte o agente para enviar a gravação.")
                    return
                }
                if let id = session.send(text, userInitiated: true) {
                    removeRecording()
                    phase = .waiting(id)
                } else if session.status == .closed {
                    removeRecording()
                    showError("A conexão foi interrompida durante o envio. Confira o chat antes de enviar novamente.")
                } else {
                    showError(session.detail)
                }
            } catch {
                guard !Task.isCancelled else { return }
                showError(error.localizedDescription)
            }
        }
    }

    func receive(_ turn: ConversationViewModel.CompletedTurn, using settings: ElevenVoiceSettings, agent: SetupAgent) {
        guard phase == .waiting(turn.id) else { return }
        if turn.cancelled || turn.failed {
            reset()
            return
        }
        guard !turn.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            showError("O agente encerrou o turno sem texto para reproduzir.")
            return
        }
        pendingAnswer = turn.text
        retryAudio(using: settings, agent: agent)
    }

    func retryAudio(using settings: ElevenVoiceSettings, agent: SetupAgent) {
        guard let pendingAnswer else { return }
        phase = .synthesizing
        error = nil
        work = Task {
            do {
                let response = try await ElevenVoiceService.convert(.speak, request: .init(
                    key: try settings.readKey(), text: pendingAnswer
                ))
                try Task.checkCancellation()
                guard let audio = response.audio, let player = try? AVAudioPlayer(data: audio) else {
                    throw VoiceError("Não foi possível ler o áudio da resposta.")
                }
                player.delegate = self
                self.player = player
                onPlayback = { settings.markVerified(for: agent) }
                guard player.play() else { throw VoiceError("Não foi possível reproduzir a resposta.") }
                phase = .playing
            } catch {
                guard !Task.isCancelled else { return }
                player = nil
                onPlayback = nil
                showError(error.localizedDescription)
            }
        }
    }

    func sessionClosed() {
        if case .waiting = phase {
            showError("A conexão foi interrompida. Confira a conversa antes de enviar novamente.")
        }
    }

    func reset() {
        work?.cancel()
        work = nil
        limit?.cancel()
        limit = nil
        recorder?.stop()
        recorder = nil
        player?.stop()
        player = nil
        onPlayback = nil
        pendingAnswer = nil
        removeRecording()
        error = nil
        phase = .idle
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let playerID = ObjectIdentifier(player)
        Task { @MainActor in
            guard let player = self.player, ObjectIdentifier(player) == playerID else { return }
            self.player = nil
            if flag {
                onPlayback?()
                pendingAnswer = nil
                phase = .idle
            } else {
                showError("A reprodução foi interrompida. Você pode tentar o áudio novamente.")
            }
            onPlayback = nil
        }
    }

    private func removeRecording() {
        if let recording {
            try? FileManager.default.removeItem(at: recording.deletingLastPathComponent())
        }
        recording = nil
        recordingAttempt = nil
    }

    private func showError(_ message: String) {
        phase = .idle
        error = message
    }
}

struct VoiceTurnControls: View {
    let agent: SetupAgent
    @ObservedObject var session: ConversationViewModel
    @ObservedObject var settings: ElevenVoiceSettings
    @ObservedObject var turn: VoiceTurn

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 10) {
                switch turn.phase {
                case .idle:
                    if turn.canRetryRecording {
                        Button("Tentar transcrição novamente") { turn.transcribe(using: settings, session: session) }
                            .disabled(session.status != .ready)
                    }
                    if turn.canRetryAudio {
                        Button("Tentar áudio novamente") {
                            turn.retryAudio(using: settings, agent: agent)
                        }
                        .disabled(session.status == .waiting)
                    }
                case .recording:
                    Button(session.requiresExplicitSend ? "Parar e revisar" : "Parar e enviar") {
                        turn.stopAndSend(using: settings, session: session)
                    }
                    Button("Cancelar") { turn.reset() }
                case .authorizing, .transcribing, .synthesizing:
                    ProgressView().controlSize(.small)
                    Button("Cancelar") { turn.reset() }
                case .waiting:
                    EmptyView()
                case .playing:
                    Button("Parar áudio") { turn.reset() }
                }
                if !turn.phase.title.isEmpty {
                    Text(turn.phase.title).font(AppTypography.detail).foregroundStyle(AppTypography.secondaryText)
                }
            }
            if let error = turn.error {
                Text(error).font(AppTypography.detail)
                    .textSelection(.enabled)
            }
        }
        .onReceive(session.$completedTurn) { completed in
            if let completed { turn.receive(completed, using: settings, agent: agent) }
        }
        .onReceive(session.statusChanges) { status in
            if status == .closed { turn.sessionClosed() }
        }
    }
}
