import SwiftUI

struct JourneyView: View {
    @StateObject private var model = JourneyModel()

    var body: some View {
        JourneyContent(model: model, discovery: model.discovery)
            .task { await model.start() }
            .onDisappear { model.stop() }
    }
}

private struct JourneyContent: View {
    @ObservedObject var model: JourneyModel
    @ObservedObject var discovery: AgentDiscovery

    var body: some View {
        Group {
            switch model.state.route {
            case .workspace:
                ProjectWorkspace(model: model.workspace, session: model.conversation, tabs: model.workspace.tabs,
                                 availability: discovery.availability, voice: model.voice,
                                 readReplies: model.state.readReplies, waitingForAgents: model.state.waitingForAgents,
                                 onVerifyAgent: { discovery.start(force: true) },
                                 onConfigure: { model.send(.requestAgents) },
                                 onFreeChat: { model.send(.openFreeChat) })
            case .welcome:
                WelcomeView(startedAt: model.startedAt, checkingAgents: discovery.isChecking,
                            waitingForAgents: model.state.waitingForAgents, onStart: { model.send(.requestAgents) })
            case .agents:
                AgentSetupView(discovery: discovery, selectedAgent: model.state.candidate,
                               onChoose: { model.send(.chooseAgent($0)) }, onBack: {
                    model.send(.cancel)
                }, onSelect: { model.send(.review($0)) })
            case .review(let agent):
                ConversationSetupView(agent: agent, readReplies: Binding(
                    get: { model.state.readRepliesDraft },
                    set: { model.send(.editReadReplies($0)) }
                ), session: model.voiceTestConversation, voice: model.voice, onBack: {
                    model.send(.cancel)
                }, onStart: { model.send(.confirm(openConversation: true)) },
                   onSave: model.workspace.legacyEntry ? nil : { model.send(.confirm(openConversation: false)) })
            }
        }
        .frame(minWidth: 420, minHeight: 460)
    }
}

private struct WelcomeView: View {
    let startedAt: Date
    let checkingAgents: Bool
    let waitingForAgents: Bool
    let onStart: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    @State private var introFinished = false

    private let accent = Color(red: 0.60, green: 0.22, blue: 0.38)

    var body: some View {
        GeometryReader { geometry in
            TimelineView(.animation(minimumInterval: 1.0 / 60, paused: reduceMotion || (introFinished && scenePhase != .active))) { context in
                let elapsed = context.date.timeIntervalSince(startedAt)
                let entry = WelcomeEntrance(elapsed: introFinished ? max(elapsed, WelcomeEntrance.duration) : elapsed)
                let reveal = reduceMotion ? 1 : entry.reveal
                let pose = reduceMotion ? PetalaPose() : entry.pose(from: 12 - Double(geometry.size.width) / 2)

                VStack(spacing: 0) {
                    PetalaFrame(image: Image("Petala"), pose: pose)
                        .accessibilityHidden(true)

                    ZStack(alignment: .top) {
                        if reveal < 1 {
                            HStack(spacing: 9) {
                                ProgressView()
                                    .controlSize(.small)
                                    .accessibilityHidden(true)
                                Text(checkingAgents ? "Identificando agentes…" : "Preparando a aplicação…")
                                    .font(AppTypography.detail)
                                    .foregroundStyle(AppTypography.secondaryText)
                            }
                            .padding(.top, 27)
                            .opacity(1 - reveal)
                            .accessibilityHidden(reveal > 0)
                        }

                        welcomeContent
                            .opacity(reveal)
                            .offset(y: 10 * (1 - reveal))
                            .disabled(reveal < 1)
                            .accessibilityHidden(reveal < 1)
                    }
                    .frame(height: 156, alignment: .top)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background {
            RadialGradient(
                colors: [Color(red: 0.95, green: 0.65, blue: 0.72).opacity(colorScheme == .dark ? 0.16 : 0.36),
                         Color(nsColor: .windowBackgroundColor)],
                center: .init(x: 0.5, y: 0.34), startRadius: 20, endRadius: 335
            )
            .ignoresSafeArea()
        }
        .clipped()
        .task {
            let remaining = WelcomeEntrance.duration - Date.now.timeIntervalSince(startedAt)
            if !reduceMotion, remaining > 0 {
                do {
                    try await Task.sleep(for: .seconds(remaining))
                } catch {
                    return
                }
            }
            introFinished = true
        }
    }

    private var welcomeContent: some View {
        VStack(spacing: 10) {
            Text("Bem Vindo")
                .font(AppTypography.welcome)
                .accessibilityAddTraits(.isHeader)

            Text("Vamos primeiro configurar sua aplicação.")
                .font(AppTypography.body)
                .lineSpacing(AppTypography.readingLineSpacing)
                .foregroundStyle(AppTypography.secondaryText)
                .multilineTextAlignment(.center)

            Button(action: onStart) {
                if waitingForAgents {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small).accessibilityHidden(true)
                        Text("Identificando agentes…")
                    }
                } else {
                    Text("Começar Jornada")
                }
            }
            .font(AppTypography.label)
            .disabled(waitingForAgents)
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .tint(accent)
            .keyboardShortcut(.defaultAction)
            .padding(.top, 11)
        }
        .padding(.horizontal, 20)
    }
}
