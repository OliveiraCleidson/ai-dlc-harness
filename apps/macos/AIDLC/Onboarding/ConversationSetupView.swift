import SwiftUI

struct ConversationSetupView: View {
    let agent: SetupAgent
    @Binding var readReplies: Bool
    @ObservedObject var session: ConversationViewModel
    @ObservedObject var voice: ElevenVoiceSettings
    let onBack: () -> Void
    let onStart: () -> Void
    var onSave: (() -> Void)?

    @State private var showingOptions = false
    @State private var voiceKey = ""
    @State private var voiceError: String?
    @State private var showingVoiceTest = false
    private let accent = Color(red: 0.60, green: 0.22, blue: 0.38)

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 30) {
                        mascot.frame(width: 285, height: 280)
                        details.frame(width: 440, alignment: .leading)
                    }

                    VStack(spacing: 12) {
                        mascot.frame(height: 132)
                        details
                    }
                    .frame(maxWidth: 440)
                }
                .padding(28)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height)
            }
        }
        .sheet(isPresented: $showingVoiceTest) {
            VoiceTestView(agent: agent, session: session, voice: voice)
        }
        .background {
            LinearGradient(colors: [accent.opacity(0.15), Color(nsColor: .windowBackgroundColor)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
                .ignoresSafeArea()
        }
    }

    private var mascot: some View {
        Image("Petala")
            .resizable()
            .scaledToFit()
            .accessibilityHidden(true)
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 19) {
            VStack(alignment: .leading, spacing: 7) {
                Text("Tudo pronto para conversar")
                    .font(AppTypography.pageTitle)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text("Você pode começar com a configuração sugerida.")
                    .font(AppTypography.body)
                    .lineSpacing(AppTypography.readingLineSpacing)
                    .foregroundStyle(AppTypography.secondaryText)
            }

            HStack(spacing: 12) {
                Image("agent-\(agent.rawValue)")
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 22, height: 22)
                    .foregroundStyle(.primary)
                    .frame(width: 42, height: 42)
                    .background(accent.opacity(0.18), in: RoundedRectangle(cornerRadius: 11))
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 4) {
                    Text(agent.name).font(AppTypography.itemTitle)
                    Text("Agente do chat livre").font(AppTypography.detail).foregroundStyle(AppTypography.secondaryText)
                }

                Spacer(minLength: 4)
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .accessibilityLabel("Selecionado")
            }
            .padding(13)
            .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 14))

            DisclosureGroup("Personalizar", isExpanded: $showingOptions) {
                voiceOptions
                    .padding(.top, 9)
            }
            .font(AppTypography.label)

            HStack {
                Button("Trocar agente", action: onBack)
                Spacer()
                if let onSave { Button("Salvar preferência", action: onSave) }
                Button("Começar conversa", action: onStart)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .tint(accent)
                    .keyboardShortcut(.defaultAction)
            }
            .font(AppTypography.label)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var voiceOptions: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Voz").font(AppTypography.itemTitle)
                .accessibilityAddTraits(.isHeader)
            Toggle("Mostrar botão Ouvir com a voz do macOS", isOn: $readReplies)

            Text("Conecte a ElevenLabs para falar com \(agent.name) e ouvir as respostas. A gravação é enviada à ElevenLabs para transcrição.")
                .foregroundStyle(AppTypography.secondaryText)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)

            if voice.hasKey {
                let verified = voice.verifiedAgent == agent
                Label(verified ? "Voz verificada" : "Chave cadastrada",
                      systemImage: verified ? "checkmark.circle.fill" : "key")
                    .foregroundStyle(verified ? Color.primary : AppTypography.secondaryText)
                HStack {
                    Button("Testar conversando") { showingVoiceTest = true }
                        .buttonStyle(.borderedProminent)
                        .tint(accent)
                    Button("Remover chave") {
                        do {
                            try voice.remove()
                            voiceError = nil
                        } catch {
                            voiceError = error.localizedDescription
                        }
                    }
                }
            } else {
                SecureField("Chave da ElevenLabs", text: $voiceKey)
                    .accessibilityIdentifier("elevenlabs-key")
                    .onSubmit(connectVoice)
                Button("Conectar ElevenLabs", action: connectVoice)
                    .disabled(voiceKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            if let voiceError {
                Text(voiceError).foregroundStyle(.primary)
            }
        }
        .font(AppTypography.detail)
    }

    private func connectVoice() {
        let key = voiceKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        do {
            try voice.save(key)
            voiceKey = ""
            voiceError = nil
        } catch {
            voiceError = error.localizedDescription
        }
    }
}
