import Foundation
import SwiftUI
import UniformTypeIdentifiers

struct ProjectCreationDraft {
    let root: URL
    var name = ""
    var customPath: String?

    var displayName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    static func slug(_ name: String) -> String {
        let locale = Locale(identifier: "en_US_POSIX")
        let folded = name.folding(options: [.diacriticInsensitive, .widthInsensitive], locale: locale)
            .lowercased(with: locale)
        let slug = folded.split { !$0.isLetter && !$0.isNumber }.joined(separator: "-")
        return slug.isEmpty ? "projeto" : slug
    }

    var suggestedFolder: URL {
        let slug = Self.slug(displayName)
        for suffix in 1...1_000 {
            let folder = root.appendingPathComponent(suffix == 1 ? slug : "\(slug)-\(suffix)", isDirectory: true)
            if !FileManager.default.fileExists(atPath: folder.path) { return folder }
        }
        return root.appendingPathComponent(slug, isDirectory: true)
    }

    var displayedPath: String { customPath ?? (displayName.isEmpty ? root.path : suggestedFolder.path) }

    var destination: URL? {
        guard !displayName.isEmpty else { return nil }
        guard let customPath else { return suggestedFolder }
        let path = (customPath.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
        guard path.hasPrefix("/"), path != "/", !path.contains("\0") else { return nil }
        let url = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        return url.path == "/" ? nil : url
    }
}

struct ProjectRenameSheet: View {
    let project: ChatHistoryStore.Project
    let save: (String) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @FocusState private var nameFocused: Bool
    @State private var name: String
    @State private var error: String?

    init(project: ChatHistoryStore.Project, save: @escaping (String) throws -> Void) {
        self.project = project
        self.save = save
        _name = State(initialValue: project.name)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Renomear projeto").font(AppTypography.itemTitle)
            TextField("Nome do projeto", text: $name)
                .focused($nameFocused)
                .accessibilityIdentifier("rename-project-name")
            LabeledContent("Pasta atual", value: project.path)
                .font(AppTypography.detail)
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancelar") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Salvar nome") {
                    do { try save(name); dismiss() }
                    catch { self.error = error.localizedDescription }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(22)
        .frame(minWidth: 400, idealWidth: 460)
        .task { nameFocused = true }
    }
}

struct ProjectCreationSheet: View {
    @ObservedObject var model: ProjectWorkspaceModel
    @Environment(\.dismiss) private var dismiss
    @FocusState private var nameFocused: Bool
    @State private var draft: ProjectCreationDraft
    @State private var choosingParent = false

    init(model: ProjectWorkspaceModel) {
        self.model = model
        _draft = State(initialValue: ProjectCreationDraft(root: model.projectRoot))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Novo projeto").font(AppTypography.sectionTitle)
                .accessibilityAddTraits(.isHeader)
            TextField("Nome do projeto", text: $draft.name)
                .focused($nameFocused)
                .disabled(model.state.creatingProject)
                .accessibilityIdentifier("new-project-name")

            VStack(alignment: .leading, spacing: 7) {
                Text("Pasta do projeto").font(AppTypography.label)
                TextField("Caminho", text: Binding(get: { draft.displayedPath }, set: { draft.customPath = $0 }))
                    .accessibilityIdentifier("new-project-path")
                HStack {
                    Button("Escolher pasta pai…") { choosingParent = true }
                    if draft.customPath != nil {
                        Button("Usar caminho sugerido") { draft.customPath = nil }
                    }
                }
                .buttonStyle(.link)
            }
            .disabled(model.state.creatingProject)
            if let error = model.state.projectCreationError {
                Text(error).foregroundStyle(.red).accessibilityIdentifier("new-project-error")
            }
            HStack {
                Spacer()
                if model.state.creatingProject { ProgressView().controlSize(.small) }
                Button("Cancelar") {
                    model.clearProjectCreationError()
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                .disabled(model.state.creatingProject)
                Button("Criar projeto") {
                    guard let folder = draft.destination else { return }
                    let name = draft.displayName
                    draft.customPath = folder.path
                    Task {
                        if await model.createProject(named: name, at: folder) { dismiss() }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(draft.destination == nil || model.state.creatingProject)
                .accessibilityIdentifier("new-project-confirm")
            }
        }
        .padding(22)
        .frame(minWidth: 455, idealWidth: 520)
        .task { nameFocused = true }
        .interactiveDismissDisabled(model.state.creatingProject)
        .fileImporter(isPresented: $choosingParent, allowedContentTypes: [.folder]) { result in
            if let parent = try? result.get() {
                draft = ProjectCreationDraft(root: parent, name: draft.name)
            }
        }
    }
}
