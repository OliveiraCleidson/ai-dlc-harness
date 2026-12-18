import Foundation

/// A preparation document with the sections its skill asks for. The skills
/// name the contents, not the headings, so a section counts as found when a
/// heading of the document mentions it.
struct PreparationOutline: Sendable, Equatable, Identifiable {
    struct Section: Sendable, Equatable, Identifiable {
        let title: String
        let found: Bool
        var id: String { title }
    }

    enum Status: Sendable, Equatable {
        case absent
        case unreadable(String)
        case read
    }

    let path: String
    let title: String
    let status: Status
    let sections: [Section]
    var id: String { path }

    var missing: Int { sections.filter { !$0.found }.count }

    var summary: String {
        switch status {
        case .absent: return "Ainda não criado."
        case let .unreadable(reason): return "Não foi possível ler: \(reason)"
        case .read:
            switch missing {
            case 0: return "Todas as seções esperadas foram encontradas."
            case 1: return "Falta 1 de \(sections.count) seções."
            default: return "Faltam \(missing) de \(sections.count) seções."
            }
        }
    }

    private struct Expected {
        let title: String
        let terms: [String]
    }

    private struct Document {
        let path: String
        let title: String
        let sections: [Expected]
    }

    /// From the steps of the working-backwards and tech-env skills.
    private static let documents = [
        Document(path: "vision.md", title: "Visão", sections: [
            Expected(title: "Público", terms: ["publico", "audience", "persona", "cliente", "customer"]),
            Expected(title: "Problema", terms: ["problema", "problem"]),
            Expected(title: "Experiência proposta", terms: ["experiencia", "experience", "solucao", "solution"]),
            Expected(title: "Escopo inicial", terms: ["escopo", "scope", "recorte", "mvp"]),
            Expected(title: "Medidas de sucesso", terms: ["sucesso", "success", "metrica", "metric", "medida"]),
            Expected(title: "Decisões em aberto", terms: ["em aberto", "pendente", "duvida", "hipotese", "open question"]),
        ]),
        Document(path: "tech-env.md", title: "Ambiente técnico", sections: [
            Expected(title: "Tecnologias e versões", terms: ["tecnologia", "stack", "linguagem", "versao", "technolog", "language", "version"]),
            Expected(title: "Ambiente de execução", terms: ["execucao", "runtime", "plataforma", "platform", "environment"]),
            Expected(title: "Bibliotecas e serviços", terms: ["biblioteca", "servico", "dependencia", "librar", "service", "dependenc"]),
            Expected(title: "Restrições", terms: ["restric", "constraint", "limite", "limitac"]),
            Expected(title: "Verificação", terms: ["verifica", "teste", "test", "comando", "command", "build"]),
            Expected(title: "Decisões pendentes", terms: ["pendente", "pending", "em aberto", "open"]),
        ]),
    ]

    static let paths = documents.map(\.path)

    /// The outline of a preparation document. `text` is nil when the file
    /// does not exist; `failure` explains a file that could not be read.
    static func outline(path: String, text: String?, failure: String? = nil) -> PreparationOutline? {
        guard let document = documents.first(where: { $0.path == path }) else { return nil }
        let status: Status = failure.map { .unreadable($0) } ?? (text == nil ? .absent : .read)
        let found = status == .read ? headings(text ?? "") : []
        return PreparationOutline(path: path, title: document.title, status: status, sections: document.sections.map { section in
            Section(title: section.title, found: found.contains { heading in section.terms.contains { heading.contains($0) } })
        })
    }

    /// Folded ATX headings outside code fences. The document title does not
    /// count when the document has deeper headings.
    private static func headings(_ text: String) -> [String] {
        var fenced = false
        var found: [(level: Int, text: String)] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") { fenced.toggle(); continue }
            guard !fenced, trimmed.hasPrefix("#") else { continue }
            let level = trimmed.prefix { $0 == "#" }.count
            let rest = trimmed.dropFirst(level)
            guard level <= 6, rest.isEmpty || rest.first == " " else { continue }
            found.append((level, rest.trimmingCharacters(in: .whitespaces)
                .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)))
        }
        let deeper = found.contains { $0.level > 1 }
        return found.filter { !deeper || $0.level > 1 }.map(\.text)
    }
}
