import Foundation

@main
enum PresentationCoreRegression {
    static func main() throws {
        try verifyLayoutStability()
        let markdown = try PresentationScenario.select("markdown")
        guard markdown.map(\.id) == ["markdown.code-long", "markdown.streaming-fence", "markdown.project-link"] else {
            throw PresentationScenario.Invalid(reason: "Unexpected Markdown catalog order")
        }
        for scenario in markdown {
            try PresentationCoreChecks.verify(scenario)
        }
        try verifyInlineQuestionLabel()
        try expectError("duplicate id") {
            try PresentationScenario.validate([markdown[0], markdown[0]])
        }
        try expectError("invalid widths") {
            try PresentationScenario.validate([.init("test.invalid", "Invalid", .markdown, widths: [10])])
        }
        try expectError("No scenarios match") { _ = try PresentationScenario.select("missing") }
        try expectError("code differs") {
            try PresentationCoreChecks.verify(.init("test.changed", "Changed", .markdown,
                                                    markdown[0].source, code: "changed\n"))
        }
        let contexts = ["docs/A": "docs/review.md", "code/B": "code/review.md"]
        for (context, expected) in contexts {
            let blocks = ChatMarkdown.blocks(in: "[Revisão](../review.md)", projectLinks: true, projectDirectory: context)
            let results = blocks.compactMap { block -> String? in
                guard case .prose(let text, _, _, _) = block else { return nil }
                return text.runs.compactMap { $0.link.flatMap(ProjectDocumentLink.init)?.path }.first
            }
            guard results == [expected] else {
                throw PresentationScenario.Invalid(reason: "Project link ignored its context: \(context)")
            }
        }
        print("Presentation core passed")
    }

    private static func verifyInlineQuestionLabel() throws {
        let label = ChatMarkdown.inlineLabel("**Equipe** *interna* lê `CSV` no [guia](https://example.com).")
        var styles: [String: InlinePresentationIntent] = [:]
        for run in label.runs {
            if let style = run.inlinePresentationIntent {
                styles[String(label[run.range].characters)] = style
            }
        }
        guard String(label.characters) == "Equipe interna lê CSV no guia.",
              styles["Equipe"]?.contains(.stronglyEmphasized) == true,
              styles["interna"]?.contains(.emphasized) == true,
              styles["CSV"]?.contains(.code) == true,
              label.runs.allSatisfy({ $0.link == nil }),
              String(ChatMarkdown.inlineLabel(#"Um asterisco literal \*"#).characters) == "Um asterisco literal *" else {
            throw PresentationScenario.Invalid(reason: "Question label lost formatting, text or selection semantics")
        }
    }

    private static func verifyLayoutStability() throws {
        let fractional = CGSize(width: 340, height: 175.5)
        let applied = CGSize(width: 340, height: 176)
        let requested = PresentationLayoutStability.windowSize(for: fractional)
        guard requested.width == applied.width, requested.height == applied.height else {
            throw PresentationScenario.Invalid(reason: "Fractional capture height was not rounded up")
        }
        var stable = PresentationLayoutStability()
        let observations = (0..<3).map { _ in stable.observe(requested: requested, actual: applied) }
        guard observations == [false, false, true] else {
            throw PresentationScenario.Invalid(reason: "Capture did not wait for three matching samples")
        }
        var oscillating = PresentationLayoutStability()
        for height in [176, 177, 176, 177, 176, 177] {
            let current = CGSize(width: 340, height: Double(height))
            guard !oscillating.observe(requested: current, actual: current) else {
                throw PresentationScenario.Invalid(reason: "Oscillating capture was treated as stable")
            }
        }
    }

    static func expectError(_ description: String, _ run: () throws -> Void) throws {
        do {
            try run()
        } catch let error as PresentationScenario.Invalid where error.reason.contains(description) {
            return
        }
        throw PresentationScenario.Invalid(reason: "Expected failure: \(description)")
    }
}
