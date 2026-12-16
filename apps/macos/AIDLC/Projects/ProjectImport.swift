import AppKit
import SwiftUI

struct ProjectImport {
    struct Preview: Decodable, Sendable {
        enum Kind: String, Decodable, Sendable { case plain, compatible, adopt, ambiguous }

        struct Progress: Decodable, Sendable {
            let phase: String
            let stage: String?
            let status: String?
        }

        struct Evidence: Decodable, Sendable, Identifiable {
            let path: String
            var id: String { path }
        }

        struct Change: Decodable, Sendable, Identifiable {
            let path: String
            let before: String
            var id: String { path }
        }

        struct Candidate: Decodable, Sendable, Identifiable {
            let path: String
            let phase: String
            let stage: String
            var id: String { path }
        }

        struct Git: Decodable, Sendable {
            let root: String
            let branch: String?
            let head: String?
            let suggested: String?
            let dirty: [String]?
            let busy: Bool?
            let conflicts: [String]?
        }

        let folder: String
        let kind: Kind
        let state: Progress
        let evidence: [Evidence]
        let changes: [Change]
        let candidates: [Candidate]
        let git: Git?
        let issue: String?
        let mapping: String?
        let fingerprint: String
        let recovery: Receipt?
    }

    struct Request: Codable, Sendable {
        let id: String
        let fingerprint: String
        var mapping: String?
        let strategy: String
        var branch: String?
        var supersedes: String?
    }

    struct Receipt: Decodable, Sendable {
        let request: Request
        let complete: Bool
        let branch: String?
        let applied: [String]?
        let issue: String?
    }

    struct Analysis: Decodable, Sendable {
        struct Observation: Decodable, Sendable {
            let path: String
            let text: String
        }
        let observations: [Observation]?
        let pending: [String]?
        let plan: Preview?
    }

    enum Operation { case inspect, analyze, apply }
    let id = UUID()
    let folder: URL
    var preview: Preview?
    var analysis: Analysis?
    var operation: Operation? = .inspect
    var error: String?
    var branch = ""
    var createBranch = false
    var keepDirtyBranch = false
    var revisePending = false

    var pending: Receipt? { revisePending ? nil : preview?.recovery }
    var applying: Bool { operation == .apply }
    var canApply: Bool {
        guard let preview, operation == nil else { return false }
        if pending != nil { return true }
        guard preview.kind == .adopt || (revisePending && preview.kind == .compatible) else { return false }
        guard let git = preview.git else { return true }
        guard git.busy != true, (git.conflicts ?? []).isEmpty else { return false }
        if createBranch { return git.suggested != nil && !branch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return git.branch != nil && ((git.dirty ?? []).isEmpty || keepDirtyBranch)
    }

    func request() -> Request? {
        if let pending { return pending.request }
        guard let preview, canApply else { return nil }
        return Request(id: UUID().uuidString, fingerprint: preview.fingerprint, mapping: preview.mapping,
                       strategy: preview.git == nil ? "local" : createBranch ? "branch" : "current",
                       branch: createBranch ? branch.trimmingCharacters(in: .whitespacesAndNewlines) : nil,
                       supersedes: revisePending ? preview.recovery?.request.id : nil)
    }

    mutating func setPreview(_ value: Preview) {
        let continueRevision = revisePending && preview?.recovery?.request.id == value.recovery?.request.id
        preview = value
        branch = value.git?.suggested ?? ""
        createBranch = value.kind == .adopt && value.git?.suggested != nil
        keepDirtyBranch = false
        revisePending = continueRevision
    }
}

struct ProjectImportSheet: View {
    let flow: ProjectImport
    let canAnalyze: Bool
    let openProject: () -> Void
    let selectMapping: (String?) -> Void
    let analyze: () -> Void
    let changeBranch: @MainActor @Sendable (Bool) -> Void
    let renameBranch: @MainActor @Sendable (String) -> Void
    let confirmDirtyBranch: @MainActor @Sendable (Bool) -> Void
    let recheck: () -> Void
    let revisePending: () -> Void
    let apply: () -> Void
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Label("Abrir projeto", systemImage: "folder.badge.plus")
                    .font(AppTypography.sectionTitle)
                    .accessibilityAddTraits(.isHeader)
                Text(flow.folder.path).font(AppTypography.detail).foregroundStyle(.secondary)
                    .lineLimit(2).textSelection(.enabled)
                    .accessibilityIdentifier("project-import-folder")
            }
            .padding(20)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 15) {
                    if let operation = flow.operation {
                        ProgressView(progressTitle(operation))
                            .accessibilityIdentifier("project-import-progress")
                    }
                    if let preview = flow.preview {
                        summary(preview)
                        if let pending = flow.pending {
                            pendingView(pending)
                        } else {
                            details(preview)
                        }
                    }
                    if let analysis = flow.analysis { analysisDetails(analysis) }
                    if let error = flow.error {
                        Label(error, systemImage: "exclamationmark.circle")
                            .textSelection(.enabled)
                            .accessibilityIdentifier("project-import-error")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
            }
            .frame(minHeight: 170, maxHeight: 440)
            Divider()
            HStack {
                Button("Cancelar", action: close)
                    .keyboardShortcut(.cancelAction)
                    .disabled(flow.applying)
                Spacer()
                if flow.operation == nil {
                    if flow.error != nil || flow.preview?.kind == .ambiguous {
                        Button("Atualizar inspeção", action: recheck)
                    }
                    if flow.pending != nil {
                        Button("Retomar importação", action: apply)
                            .buttonStyle(.borderedProminent).disabled(!flow.canApply)
                    } else if flow.preview?.kind == .adopt || (flow.revisePending && flow.preview?.kind == .compatible) {
                        Button("Importar e adaptar", action: apply)
                            .keyboardShortcut(.defaultAction)
                            .buttonStyle(.borderedProminent).disabled(!flow.canApply)
                    } else if let kind = flow.preview?.kind, kind == .plain || kind == .compatible {
                        Button(kind == .plain ? "Abrir pasta" : "Abrir projeto", action: openProject)
                            .keyboardShortcut(.defaultAction)
                            .buttonStyle(.borderedProminent)
                            .accessibilityIdentifier("project-import-open")
                    }
                }
            }
            .padding(16)
        }
        .font(AppTypography.body)
        .frame(width: 530)
        .interactiveDismissDisabled(flow.applying)
    }

    private func progressTitle(_ operation: ProjectImport.Operation) -> String {
        switch operation {
        case .inspect: "Verificando a estrutura da pasta…"
        case .analyze: "Analisando cópias dos documentos…"
        case .apply: "Aplicando a importação confirmada…"
        }
    }

    private func title(_ kind: ProjectImport.Preview.Kind) -> String {
        switch kind {
        case .plain: "Pasta de projeto"
        case .compatible: "Projeto compatível com o AI-DLC"
        case .adopt: "Projeto AI-DLC encontrado"
        case .ambiguous: "Projeto AI-DLC precisa de revisão"
        }
    }

    private func summary(_ preview: ProjectImport.Preview) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title(preview.kind)).font(AppTypography.itemTitle).accessibilityIdentifier("project-import-classification")
            if let stage = preview.state.stage {
                Text([preview.state.phase.capitalized, stage, preview.state.status].compactMap { $0 }.joined(separator: " · "))
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("project-import-historical-stage")
            }
            if let issue = preview.issue { Text(issue).foregroundStyle(.secondary) }
            if preview.kind == .plain { Text("Abra a pasta para navegar no projeto ou preparar o AI-DLC depois.") }
        }
    }

    @ViewBuilder private func details(_ preview: ProjectImport.Preview) -> some View {
        if preview.kind != .plain {
            if !preview.evidence.isEmpty {
                DisclosureGroup("Documentos encontrados") {
                    ForEach(preview.evidence) { item in Text(item.path).font(AppTypography.detail) }
                }
            }
            if !preview.changes.isEmpty {
                DisclosureGroup("Alterações previstas (\(preview.changes.count))") {
                    ForEach(preview.changes) { change in
                        Label(change.path, systemImage: change.before.isEmpty ? "plus" : "pencil.line")
                            .font(AppTypography.detail)
                    }
                }
            }
        }
        if preview.kind == .ambiguous {
            ForEach(preview.candidates) { candidate in
                Button {
                    selectMapping(candidate.path)
                } label: {
                    Label("Usar \(candidate.path) · \(candidate.stage)", systemImage: "doc.text")
                }
                .disabled(flow.operation != nil)
            }
            Button("Analisar com agente", action: analyze).disabled(!canAnalyze || flow.operation != nil)
            if !canAnalyze { Text("A análise assistida requer o Codex disponível no app.").foregroundStyle(.secondary) }
            Button("Mostrar pasta no Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([flow.folder])
            }
        }
        if let git = preview.git {
            VStack(alignment: .leading, spacing: 7) {
                Text(git.branch ?? git.head.map { "Commit destacado \($0.prefix(10))" } ?? "Sem commit inicial")
                    .font(AppTypography.label)
                Text(git.root).font(AppTypography.detail).foregroundStyle(.secondary).textSelection(.enabled)
                if preview.kind == .adopt {
                    if git.busy == true { Text("Conclua a operação Git em andamento para importar.") }
                    if let conflicts = git.conflicts, !conflicts.isEmpty {
                        DisclosureGroup("Destinos com alterações em conflito") {
                            ForEach(conflicts, id: \.self) { Text($0).font(AppTypography.detail) }
                        }
                    }
                    if git.suggested != nil {
                        if git.branch == nil {
                            Text("Confirme uma branch para importar a partir deste commit.")
                        } else {
                            Toggle("Criar uma branch nova", isOn: Binding(get: { flow.createBranch }, set: { changeBranch($0) }))
                        }
                        if flow.createBranch {
                            TextField("Nome da branch", text: Binding(get: { flow.branch }, set: { renameBranch($0) }))
                                .accessibilityIdentifier("project-import-branch")
                        }
                    } else if let dirty = git.dirty, !dirty.isEmpty {
                        Text("O checkout tem alterações locais. Uma branch nova requer um checkout limpo.")
                        Toggle("Usar a branch atual e preservar as alterações locais",
                               isOn: Binding(get: { flow.keepDirtyBranch }, set: { confirmDirtyBranch($0) }))
                        DisclosureGroup("Arquivos com alterações locais") {
                            ForEach(Array(dirty.enumerated()), id: \.offset) { _, item in Text(item).font(AppTypography.detail) }
                        }
                    }
                }
            }
            .disabled(flow.operation != nil)
        }
    }

    private func pendingView(_ receipt: ProjectImport.Receipt) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Label("Importação pendente", systemImage: "clock.arrow.circlepath").font(AppTypography.itemTitle)
            if let branch = receipt.branch { Text("Branch criada · \(branch)") }
            if let issue = receipt.issue { Text(issue) }
            if let applied = receipt.applied, !applied.isEmpty {
                DisclosureGroup("Arquivos aplicados (\(applied.count))") {
                    ForEach(applied, id: \.self) { Text($0).font(AppTypography.detail) }
                }
            }
            Button("Revisar um novo plano", action: revisePending).disabled(flow.operation != nil)
        }
    }

    private func analysisDetails(_ analysis: ProjectImport.Analysis) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Proposta de adaptação").font(AppTypography.itemTitle)
            ForEach(Array((analysis.observations ?? []).enumerated()), id: \.offset) { _, item in
                Text(item.path).font(AppTypography.label)
                Text(item.text)
            }
            ForEach(Array((analysis.pending ?? []).enumerated()), id: \.offset) { _, item in
                Label(item, systemImage: "questionmark.circle")
            }
        }
        .textSelection(.enabled)
        .accessibilityIdentifier("project-import-analysis")
    }
}
