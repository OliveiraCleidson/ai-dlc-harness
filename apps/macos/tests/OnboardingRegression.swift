import AppKit
import ApplicationServices
import CryptoKit
import Darwin

func attribute(_ node: AXUIElement, _ name: String) -> CFTypeRef? {
    var value: CFTypeRef?
    return AXUIElementCopyAttributeValue(node, name as CFString, &value) == .success ? value : nil
}

func children(_ node: AXUIElement, _ name: String = kAXChildrenAttribute) -> [AXUIElement] {
    attribute(node, name) as? [AXUIElement] ?? []
}

func find(_ label: String, in node: AXUIElement) -> AXUIElement? {
    let attributes = [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute,
                      kAXPlaceholderValueAttribute, kAXIdentifierAttribute]
    var pending = [node]
    var seen: Set<AXUIElement> = []
    while let next = pending.popLast(), seen.count < 2_500 {
        guard seen.insert(next).inserted else { continue }
        if attributes.contains(where: { (attribute(next, $0) as? String) == label }) { return next }
        pending.append(contentsOf: children(next).reversed())
    }
    return nil
}

/// Documents listed by the Revisar mode, identified by their project path.
let requirementsReview = "process-review-document-aidlc-docs/inception/requirements/requirements.md"
let unitPlanReview = "process-review-document-aidlc-docs/construction/plans/u3-pedidos-code-generation-plan.md"
let prototypeReview = "process-review-document-aidlc-docs/inception/application-design/prototype/index.html"
let diagramReview = "process-review-document-aidlc-docs/inception/application-design/diagrams/fluxo.excalidraw"

struct RegressionFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

func wait<T>(_ description: String, seconds: TimeInterval = 25, until condition: () -> T?) throws -> T {
    let deadline = Date.now.addingTimeInterval(seconds)
    repeat {
        if let value = condition() { return value }
        Thread.sleep(forTimeInterval: 0.05)
    } while Date.now < deadline
    throw RegressionFailure(message: "Não apareceu: \(description)")
}

func verify(appPath: String, fixturePath: String, codexMode: String?) throws {
    guard AXIsProcessTrusted() else {
        throw RegressionFailure(message: "Autorize a Acessibilidade para o terminal que executa este teste.")
    }

    let bundleID = "dev.cleidsonoliveira.aidlc.onboarding-regression"
    if let preferences = UserDefaults(suiteName: bundleID) {
        preferences.set(false, forKey: "setup.completed")
        preferences.removeObject(forKey: "setup.preferredAgent")
        if ["workflow-fixture", "workflow-real", "workspace-shell", "workspace-restore", "import-project", "project-upgrade",
            "process-journey"].contains(codexMode ?? "") {
            preferences.set("kiro", forKey: "setup.preferredAgent")
        }
        preferences.removeObject(forKey: "projects.selectedID")
        preferences.removeObject(forKey: "projects.profile")
        preferences.removeObject(forKey: "workspace.projectSidebarWidth")
        preferences.removeObject(forKey: "workspace.artifactsSidebarWidth")
        preferences.synchronize()
    }
    let existing = Set(NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).map(\.processIdentifier))
    let probe = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: probe, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: probe) }
    let database = probe.appendingPathComponent("chat.sqlite3")
    if codexMode == "workflow-fixture" {
        try Data(#"{"suggestions":["Liste os documentos de preparação criados.","Quais decisões ainda faltam?","Resuma as premissas da visão do projeto."]}"#.utf8)
            .write(to: probe.appendingPathComponent("metadata-fixture.json"))
    }
    let projectRoot = probe.appendingPathComponent("Projetos", isDirectory: true)
    let realWorkflow = codexMode == "workflow-real"
    let identityAudit = codexMode == "agent-context"
    let workspaceShell = codexMode == "workspace-shell"
    let workspaceRestore = codexMode == "workspace-restore"
    let importProject = codexMode == "import-project"
    let upgradeProject = codexMode == "project-upgrade"
    let processJourney = codexMode == "process-journey"
    let importFixture = probe.appendingPathComponent("AI DLC existente", isDirectory: true)
    let workflow = codexMode == "workflow-fixture" || identityAudit || realWorkflow || workspaceShell || workspaceRestore ||
        importProject || upgradeProject || processJourney
    let unavailableProjectRoot = projectRoot
    if !workflow { try Data().write(to: unavailableProjectRoot) }
    func sqlite(_ command: String) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        process.arguments = [database.path, ".timeout 1000", command]
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw RegressionFailure(message: "Falha ao preparar o SQLite de teste.") }
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    let unique = UUID().uuidString.prefix(6)
    let existingFolder = projectRoot.appendingPathComponent("Meu primeiro projeto", isDirectory: true)
    let first = projectRoot.appendingPathComponent("Meu primeiro projeto 2", isDirectory: true)
    let second = probe.appendingPathComponent("Projeto B \(unique)", isDirectory: true)
    try FileManager.default.createDirectory(at: second, withIntermediateDirectories: false)
    let kiroChecks = probe.appendingPathComponent("kiro-checks")
    let slowAgentStarted = probe.appendingPathComponent("slow-agent-started")
    let slowAgentReleased = probe.appendingPathComponent("release-slow-agent")
    let codexQuestionContract = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        .appendingPathComponent("apps/macos/tests/Presentation/Contracts/codex-question-v1.json")
    func launch(onboarding: Bool, excluding: Set<pid_t>, dark: Bool = false) throws -> NSRunningApplication {
        let launcher = Process()
        launcher.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        launcher.arguments = [
            "-n", "-F", "--env", "PATH=\(fixturePath):/usr/bin:/bin",
            "--env", "AIDLC_TEST_DISCOVERY_DIR=\(probe.path)",
            "--env", "AIDLC_TEST_CODEX_QUESTION_CONTRACT=\(codexQuestionContract.path)",
            "--env", "AIDLC_TEST_DATABASE=\(database.path)",
            "--env", "AIDLC_TEST_LEGACY_ENTRY=\(workflow ? 0 : 1)",
            "--env", "AIDLC_PREVIEW_ONBOARDING=\(identityAudit ? 1 : 0)",
            "--env", "AIDLC_NATIVE_QUESTIONS=\(codexMode == "codex-fixture" ? 1 : 0)",
            "--env", "AIDLC_TEST_WORKFLOW=\(codexMode == "workflow-fixture" ? 1 : 0)",
            "--env", "AIDLC_TEST_IMPORT_REVIEW=\(importProject ? 1 : 0)",
            "--env", "AIDLC_TEST_PROCESS_JOURNEY=\(processJourney ? 1 : 0)",
            "--env", "AIDLC_TEST_PORTABLE_WORKFLOW=\(identityAudit ? 1 : 0)",
            "--env", "AIDLC_TEST_VISUAL_REVIEW=\(workspaceShell ? 1 : 0)",
            "--env", "AIDLC_TEST_PROJECT_ROOT=\(projectRoot.path)",
            "--env", "AIDLC_TEST_OPEN_PANEL_DIRECTORY=\(importProject || processJourney ? importFixture.path : second.path)", appPath
        ] + (onboarding ? ["--args", "-setup.completed", "NO"] : dark ? ["--args", "-AppleInterfaceStyle", "Dark"] : [])
        try launcher.run()
        return try wait("janela do build de teste") {
            NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first {
                !excluding.contains($0.processIdentifier)
            }
        }
    }
    var app = try launch(onboarding: true, excluding: existing)
    defer {
        let pid = app.processIdentifier
        app.forceTerminate()
        _ = try? wait("encerramento da instância de teste", seconds: 5) {
            app.isTerminated || (kill(pid, 0) == -1 && errno == ESRCH) ? true : nil
        }
    }
    var element = AXUIElementCreateApplication(app.processIdentifier)
    _ = app.activate()
    func windows() -> [AXUIElement] {
        let reported = children(element, kAXWindowsAttribute)
        let focused = attribute(element, kAXFocusedWindowAttribute).flatMap {
            CFGetTypeID($0) == AXUIElementGetTypeID() ? ($0 as! AXUIElement) : nil
        }
        return (reported + [focused].compactMap { $0 }).filter { attribute($0, kAXRoleAttribute) as? String == kAXWindowRole }
    }
    let reopenAt = Date.now.addingTimeInterval(2)
    var requestedWindow = false
    _ = try wait("janela aberta") {
        if let window = windows().first { return window }
        if !requestedWindow, Date.now >= reopenAt {
            requestedWindow = true
            for down in [true, false] {
                let event = CGEvent(keyboardEventSource: nil, virtualKey: 45, keyDown: down)
                event?.flags = .maskCommand
                event?.postToPid(app.processIdentifier)
            }
        }
        return nil
    }

    func locate(_ label: String) -> AXUIElement? {
        let visible = windows()
        if visible.isEmpty { _ = app.activate(options: [.activateAllWindows]) }
        return visible.compactMap { find(label, in: $0) }.first
            ?? (identityAudit || workspaceShell || workspaceRestore ? find(label, in: element) : nil)
    }

    func resize(_ window: AXUIElement, to target: CGSize) throws {
        var requested = target
        guard let size = AXValueCreate(.cgSize, &requested) else {
            throw RegressionFailure(message: "Tamanho inválido para a janela de teste.")
        }
        var result: AXError = .failure
        do {
            _ = try wait("redimensionamento para \(target)", seconds: 3) {
                let current = attribute(element, kAXFocusedWindowAttribute).flatMap {
                    CFGetTypeID($0) == AXUIElementGetTypeID() ? ($0 as! AXUIElement) : nil
                }
                let focusedWindow = current.flatMap { attribute($0, kAXRoleAttribute) as? String == kAXWindowRole ? $0 : nil }
                result = AXUIElementSetAttributeValue(focusedWindow ?? window, kAXSizeAttribute as CFString, size)
                return result == .success ? true : nil
            }
        } catch {
            throw RegressionFailure(message: "Não foi possível redimensionar para \(target) (AX \(result.rawValue)).")
        }
    }

    func position(of label: String) -> CGPoint? {
        guard let node = locate(label), let value = attribute(node, kAXPositionAttribute),
              CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        return AXValueGetValue(value as! AXValue, .cgPoint, &point) ? point : nil
    }

    func press(_ label: String, didAct: () -> Bool = { false }) throws {
        let button = try wait(label) {
            locate(label).flatMap { attribute($0, kAXEnabledAttribute) as? Bool == true ? $0 : nil }
        }
        let result = AXUIElementPerformAction(button, kAXPressAction as CFString)
        if result != .success {
            // Presenting a sheet can replace the element before AppKit returns.
            if didAct() { return }
            if (try? wait("efeito de \(label)", seconds: 2, until: { didAct() ? true : nil })) != nil { return }
            if result == .failure || result == .cannotComplete,
               let current = locate(label), attribute(current, kAXEnabledAttribute) as? Bool == true {
                _ = app.activate()
                if AXUIElementPerformAction(current, kAXPressAction as CFString) == .success || didAct() { return }
                if let position = attribute(current, kAXPositionAttribute),
                   let size = attribute(current, kAXSizeAttribute),
                   CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() {
                    var origin = CGPoint.zero
                    var bounds = CGSize.zero
                    if AXValueGetValue(position as! AXValue, .cgPoint, &origin),
                       AXValueGetValue(size as! AXValue, .cgSize, &bounds) {
                        let centre = CGPoint(x: origin.x + bounds.width / 2, y: origin.y + bounds.height / 2)
                        for type in [CGEventType.leftMouseDown, .leftMouseUp] {
                            CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: centre, mouseButton: .left)?
                                .postToPid(app.processIdentifier)
                        }
                        if (try? wait("efeito de \(label)", seconds: 2, until: { didAct() ? true : nil })) != nil { return }
                    }
                }
            }
            let target = [kAXRoleAttribute, kAXDescriptionAttribute, kAXPositionAttribute, kAXSizeAttribute]
                .compactMap { attribute(button, $0).map { String(describing: $0) } }.joined(separator: ", ")
            throw RegressionFailure(message: "Não foi possível acionar \(label) (AX \(result.rawValue), \(target)).")
        }
    }

    func enter(_ value: String, into label: String) throws {
        let field = try wait(label) { locate(label) }
        guard AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success,
              AXUIElementSetAttributeValue(field, kAXValueAttribute as CFString, value as CFString) == .success else {
            throw RegressionFailure(message: "Não foi possível preencher \(label).")
        }
    }

    func pressKey(_ key: CGKeyCode, modifiers: CGEventFlags = []) {
        if modifiers.contains(.maskCommand), NSWorkspace.shared.frontmostApplication?.processIdentifier != app.processIdentifier {
            _ = app.activate()
            _ = try? wait("aplicativo ativo antes do atalho", seconds: 2) {
                NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier ? true : nil
            }
        }
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: down)
            event?.flags = modifiers
            event?.postToPid(app.processIdentifier)
        }
    }

    func pressReturn(shift: Bool = false) { pressKey(36, modifiers: shift ? .maskShift : []) }

    /// Clicks an element with the mouse, as a person would: in the middle of
    /// its first row of `rowHeight` points, or of the whole element.
    func click(_ node: AXUIElement, rowHeight: CGFloat = .infinity) throws {
        guard let position = attribute(node, kAXPositionAttribute), let size = attribute(node, kAXSizeAttribute),
              CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else {
            throw RegressionFailure(message: "Elemento sem posição para o clique.")
        }
        var origin = CGPoint.zero
        var bounds = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &origin), AXValueGetValue(size as! AXValue, .cgSize, &bounds) else {
            throw RegressionFailure(message: "Elemento sem posição para o clique.")
        }
        _ = app.activate()
        _ = try wait("aplicativo ativo antes do clique", seconds: 3) {
            NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier ? true : nil
        }
        // Through the system, so the window under the pointer receives it.
        let centre = CGPoint(x: origin.x + bounds.width / 2, y: origin.y + min(bounds.height, rowHeight) / 2)
        for type in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
            CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: centre, mouseButton: .left)?
                .post(tap: .cghidEventTap)
            usleep(50_000)
        }
    }

    func openProjectForm(_ name: String) throws {
        try press("Iniciar projeto", didAct: { locate("new-project-name") != nil })
        try enter(name, into: "new-project-name")
    }

    func createFirstProject() throws {
        try openProjectForm("Meu primeiro projeto")
        try press("new-project-confirm", didAct: { locate("Preparar projeto") != nil })
    }

    func hasSheet() -> Bool {
        func containsDialog(_ node: AXUIElement, depth: Int) -> Bool {
            if attribute(node, kAXRoleAttribute) as? String == kAXSheetRole ||
                attribute(node, kAXSubroleAttribute) as? String == kAXDialogSubrole { return true }
            return depth > 0 && children(node).contains { containsDialog($0, depth: depth - 1) }
        }
        return children(element, kAXWindowsAttribute).contains { containsDialog($0, depth: 3) }
    }
    func chooseExistingFolder() throws {
        _ = app.activate(options: [.activateAllWindows])
        try press("Abrir pasta existente", didAct: hasSheet)
        _ = try wait("seletor nativo de pasta") { hasSheet() ? true : nil }
        try press("Selecionar pasta", didAct: { !hasSheet() || locate("project-import-folder") != nil })
    }
    if upgradeProject {
        let docs = second.appendingPathComponent("aidlc-docs/inception/requirements", isDirectory: true)
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        try """
            # AI-DLC State Tracking

            ## Current Status
            - **Lifecycle Phase**: INCEPTION
            - **Current Stage**: Requirements Analysis - Formal Review
            - **Status**: Review required
            """.write(to: second.appendingPathComponent("aidlc-docs/aidlc-state.md"), atomically: true, encoding: .utf8)
        try "# Visão".write(to: second.appendingPathComponent("vision.md"), atomically: true, encoding: .utf8)
        try "# Ambiente".write(to: second.appendingPathComponent("tech-env.md"), atomically: true, encoding: .utf8)
        try "# Requisitos históricos".write(to: docs.appendingPathComponent("requirements.md"), atomically: true, encoding: .utf8)
        let answers = docs.appendingPathComponent("requirement-verification-questions.md")
        try "# Perguntas\n\n## Question 1\nQual público?\n\nA) Interno\nB) Externo\n\n[Answer]: A\n"
            .write(to: answers, atomically: true, encoding: .utf8)
        let originalAnswers = try Data(contentsOf: answers)
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: appPath).appendingPathComponent("Contents/MacOS/aidlc-cli")
        helper.arguments = ["project", "prepare", second.path]
        helper.standardOutput = FileHandle.nullDevice
        try helper.run()
        helper.waitUntilExit()
        guard helper.terminationStatus == 0 else { throw RegressionFailure(message: "A preparação da fixture falhou.") }
        try chooseExistingFolder()
        try press("project-import-open", didAct: { locate("project-upgrade-review") != nil })
        let project = try wait("projeto registrado para a atualização") {
            guard locate("project-upgrade-review") != nil,
                  let id = try? sqlite("SELECT id FROM projects;"), UUID(uuidString: id) != nil else { return nil as String? }
            return id
        }
        let previousChat = UUID().uuidString
        let earlierAnswer = "Conversa anterior à atualização."
        let earlierDraft = "Quero revisar os requisitos com a equipe."
        let transcript: [String: Any] = ["activities": [Any](), "messages": [
            ["id": UUID().uuidString, "role": "user", "text": "Vamos conferir o escopo."],
            ["id": UUID().uuidString, "role": "agent", "text": earlierAnswer],
        ]]
        let evidence = try JSONSerialization.data(withJSONObject: transcript)
        let historyHex = evidence.map { String(format: "%02x", Int($0)) }.joined()
        _ = try sqlite("""
            INSERT INTO chats (id, agent, title, modified, transcript)
            VALUES ('\(previousChat)', 'project:\(project):kiro:aidlc-execucao-v1', 'Revisão existente', 100, X'\(historyHex)');
            INSERT INTO conversation_drafts (id, draft) VALUES ('\(previousChat)', CAST('\(earlierDraft)' AS BLOB));
            """)
        try press("project-upgrade-review", didAct: { locate("project-upgrade-apply") != nil })
        try press("Fechar", didAct: { locate("project-upgrade-apply") == nil })
        let manifest = second.appendingPathComponent(".aidlc-interface/project.json")
        guard !FileManager.default.fileExists(atPath: manifest.path) else {
            throw RegressionFailure(message: "Fechar a prévia já publicou o manifesto.")
        }
        try press("project-upgrade-review", didAct: { locate("project-upgrade-apply") != nil })
        try press("project-upgrade-apply", didAct: { FileManager.default.fileExists(atPath: manifest.path) })
        _ = try wait("revisão histórica após atualizar") { locate(requirementsReview) }
        let previous = app.processIdentifier
        app.forceTerminate()
        app = try launch(onboarding: false, excluding: existing.union([previous]))
        element = AXUIElementCreateApplication(app.processIdentifier)
        _ = app.activate()
        _ = try wait("revisão histórica após relançar") { locate(requirementsReview) }
        guard try Data(contentsOf: answers) == originalAnswers,
              try sqlite("SELECT id FROM chats WHERE agent='project:\(project):journey';") == previousChat,
              try sqlite("SELECT CAST(draft AS TEXT) FROM conversation_drafts WHERE id='\(previousChat)';") == earlierDraft else {
            throw RegressionFailure(message: "A atualização alterou as respostas, o identificador da conversa ou o rascunho.")
        }
        try press("Conversa do AI-DLC")
        _ = try wait("conversa anterior restaurada") { locate(earlierAnswer) }
        print("Versionamento: prévia cancelável, migração, respostas preservadas e revisão reaberta.")
        return
    }
    if processJourney {
        do {
            try verifyProcessJourney()
        } catch {
            // Set AIDLC_GUI_CAPTURE to a PNG path to keep the window at the failure.
            if let capture = ProcessInfo.processInfo.environment["AIDLC_GUI_CAPTURE"],
               let info = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]],
               let id = info.first(where: { $0[kCGWindowOwnerPID as String] as? pid_t == app.processIdentifier })?[kCGWindowNumber as String] as? Int {
                let shot = Process()
                shot.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                shot.arguments = ["-x", "-o", "-l", String(id), capture]
                try? shot.run()
                shot.waitUntilExit()
            }
            let prompts = (try? String(contentsOf: probe.appendingPathComponent("journey-prompts"), encoding: .utf8)) ?? ""
            let received = (try? String(contentsOf: probe.appendingPathComponent("journey-stdin"), encoding: .utf8)) ?? ""
            throw RegressionFailure(message: "\(error.localizedDescription) Pedidos ao agente: [\(prompts)] Durante o turno: [\(received)]")
        }
        return
    }
    func verifyProcessJourney() throws {
        let folder = importFixture
        func write(_ text: String, _ path: String) throws {
            let file = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: file, atomically: true, encoding: .utf8)
        }
        let design = "aidlc-docs/construction/u3-entregas/functional-design/business-logic-model.md"
        try write("""
            # AI-DLC State Tracking

            ## Stage Progress
            ### INCEPTION PHASE
            - [x] Workspace Detection
            - [x] Reverse Engineering (Skipped)
            - [x] Requirements Analysis
            - [x] User Stories (Skipped)
            - [x] Workflow Planning
            - [x] Application Design
            - [x] Units Generation
            ### CONSTRUCTION PHASE
            - [x] Functional Design - u1-catalogo
            - [x] Code Generation - u1-catalogo
            - [x] Functional Design - u2-pedidos
            - [-] Code Generation - u2-pedidos
            - [ ] Functional Design - u3-entregas
            - [ ] Code Generation - u3-entregas
            - [ ] Build and Test
            ### OPERATIONS PHASE
            - [ ] Operations

            ## Current Status
            - **Lifecycle Phase**: CONSTRUCTION
            - **Current Unit**: u2-pedidos
            - **Current Stage**: Code Generation
            - **Status**: In progress

            """, "aidlc-docs/aidlc-state.md")
        try write("## Unit 1: Catálogo (`u1-catalogo`)\nProdutos e preços.\n\n## Unit 2: Pedidos (`u2-pedidos`)\nCarrinho e pagamento.\n\n" +
                  "## Unit 3: Entregas (`u3-entregas`)\nFrete e rastreio.\n", "aidlc-docs/inception/application-design/unit-of-work.md")
        try write("| Unit | Depends on |\n|---|---|\n| u2-pedidos | u1-catalogo |\n| u3-entregas | u2-pedidos |\n",
                  "aidlc-docs/inception/application-design/unit-of-work-dependency.md")
        try write("# Plano da U1\n## Passos\n- [x] Modelo do catálogo\n- [x] API de preços\n",
                  "aidlc-docs/construction/plans/u1-catalogo-code-generation-plan.md")
        try write("# Plano da U2\n## Passos\n- [x] Modelo do pedido\n- [ ] API de pagamento\n",
                  "aidlc-docs/construction/plans/u2-pedidos-code-generation-plan.md")
        try write("# Plano de execução\n\n- Reverse Engineering: skip\n", "aidlc-docs/inception/plans/execution-plan.md")
        try write("# Auditoria\n", "aidlc-docs/audit.md")
        try write("# Visão da loja", "vision.md")
        try write("# Ambiente da loja", "tech-env.md")
        for arguments in [["init", "-q", "-b", "principal"], ["add", "."],
                          ["-c", "user.name=Fixture", "-c", "user.email=fixture@example.test", "commit", "-qm", "Projeto inicial"]] {
            let git = Process()
            git.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            git.arguments = ["-C", folder.path] + arguments
            git.standardOutput = FileHandle.nullDevice
            try git.run()
            git.waitUntilExit()
            guard git.terminationStatus == 0 else { throw RegressionFailure(message: "Git da jornada falhou.") }
        }
        func spoken(_ label: String) -> String {
            guard let node = locate(label) else { return "" }
            return [kAXDescriptionAttribute, kAXTitleAttribute, kAXValueAttribute]
                .compactMap { attribute(node, $0) as? String }.first { !$0.isEmpty } ?? ""
        }
        func card(_ unit: String, in lane: String) -> Bool {
            locate("process-board-lane-\(lane)").flatMap { find("process-board-card-\(unit)", in: $0) } != nil
        }
        func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: probe.appendingPathComponent(name).path) }

        try chooseExistingFolder()
        _ = try wait("prévia da importação") { locate("project-import-branch") }
        try press("Importar e adaptar")
        try press("project-upgrade-review", didAct: { locate("project-upgrade-apply") != nil })
        try press("project-upgrade-apply", didAct: { locate("project-upgrade-apply") == nil })
        _ = try wait("Acompanhar ao abrir a Construction importada") { locate("process-follow") }
        func visible(_ prefix: String) -> String {
            var found: [String] = []
            var pending = windows()
            var seen = 0
            while let next = pending.popLast(), seen < 4_000 {
                seen += 1
                if let id = attribute(next, kAXIdentifierAttribute) as? String, id.hasPrefix(prefix) { found.append(id) }
                pending.append(contentsOf: children(next))
            }
            return found.sorted().joined(separator: ", ")
        }
        do {
            _ = try wait("três unidades nas colunas do quadro") {
                card("u1-catalogo", in: "code-ready") && card("u2-pedidos", in: "design") && card("u3-entregas", in: "queue") ? true : nil
            }
        } catch {
            throw RegressionFailure(message: "\(error.localizedDescription) Motivos: \(spoken("process-follow-lens-reason-board")) · " +
                                    "\(spoken("process-follow-lens-reason-dependencies")). Visíveis: \(visible("process-board"))")
        }
        guard spoken("process-board-card-u1-catalogo").contains("Sem registro de aprovação"),
              spoken("process-board-lane-queue").contains("1 cartão") else {
            throw RegressionFailure(message: "O quadro não anunciou a coluna, a falta de aprovação ou a contagem de cartões.")
        }
        guard locate("process-action-authorize-session") != nil, locate("process-action-resume-construction") == nil else {
            throw RegressionFailure(message: "A Construction importada não exigiu autorizar a sessão antes de retomar.")
        }
        try press("process-follow-lens-matrix", didAct: { locate("process-matrix") != nil })
        _ = try wait("matriz por unidade") { locate("process-matrix-row-u3-entregas") }
        try press("process-follow-lens-dependencies", didAct: { locate("process-dependency-graph") != nil })
        _ = try wait("grafo das três unidades") { locate("process-dependency-unit-u3-entregas") }
        try press("Lista", didAct: { locate("process-dependency-row-u3-entregas") != nil })
        _ = try wait("lista equivalente ao grafo") { locate("process-dependency-row-u3-entregas") }
        try press("process-follow-lens-code-plan", didAct: { locate("process-code-plan") != nil })
        _ = try wait("plano de código da unidade atual") { locate("1 de 2 passos concluídos") }
        try press("process-follow-lens-board", didAct: { locate("process-board") != nil })
        print("Acompanhar: três unidades no Quadro, Matriz, Dependências em grafo e lista e Plano de código.")

        let window = try wait("janela da jornada") { windows().first }
        try resize(window, to: CGSize(width: 760, height: 700))
        _ = try wait("trilho vira menu em janela estreita") {
            locate("process-stage-menu") != nil && locate("process-stage-rail") == nil ? true : nil
        }
        try resize(window, to: CGSize(width: 1400, height: 820))
        let rail = try wait("trilho volta em janela larga") { locate("process-stage-rail") }
        // A click on the middle of a phase title opens it, not only the chevron.
        var pending = [rail]
        var inception: AXUIElement?
        while inception == nil, let next = pending.popLast() {
            if (attribute(next, kAXDescriptionAttribute) as? String)?.hasPrefix("Inception,") == true { inception = next }
            pending.append(contentsOf: children(next))
        }
        guard let inception, find("Detecção do workspace, Pronta", in: rail) == nil else {
            throw RegressionFailure(message: "O trilho não mostra a fase Inception recolhida.")
        }
        // The group can report its whole frame, so the click aims at the title row.
        try click(inception, rowHeight: 16)
        do {
            _ = try wait("fase aberta pelo clique no título") {
                locate("process-stage-rail").flatMap { find("Detecção do workspace, Pronta", in: $0) }
            }
        } catch {
            func outline(_ node: AXUIElement, depth: Int) -> [String] {
                let line = [kAXRoleAttribute, kAXDescriptionAttribute, kAXPositionAttribute, kAXSizeAttribute]
                    .compactMap { attribute(node, $0).map { String(describing: $0) } }.joined(separator: " | ")
                return [String(repeating: "  ", count: depth) + line]
                    + (depth < 5 ? children(node).flatMap { outline($0, depth: depth + 1) } : [])
            }
            throw RegressionFailure(message: "O clique no título não abriu a fase.\n" + outline(rail, depth: 0).joined(separator: "\n"))
        }
        pressKey(19, modifiers: [.maskAlternate, .maskCommand])
        _ = try wait("painel lateral pelo teclado") { locate("workspace-inspector") }
        pressKey(19, modifiers: [.maskAlternate, .maskCommand])
        _ = try wait("painel lateral fechado pelo teclado") { locate("workspace-inspector") == nil ? true : nil }
        print("Janelas: trilho e menu de etapas conforme a largura; fase aberta pelo título; painel lateral pelo teclado.")

        // Authorizing the session starts the work once the session is ready.
        try press("process-action-authorize-session", didAct: { locate("process-action-authorize-session") == nil })
        _ = try wait("Construction retomada pela autorização") {
            exists("journey-generating") && locate("process-action-stop-turn") != nil ? true : nil
        }
        _ = try wait("dados provisórios durante o turno") { locate("process-follow-provisional") }
        try press("process-action-stop-turn", didAct: { locate("process-action-stop-turn") == nil })
        _ = try wait("turno cancelado") { exists("journey-cancelled") && locate("process-action-resume-construction") != nil ? true : nil }
        guard try String(contentsOf: folder.appendingPathComponent("aidlc-docs/aidlc-state.md"), encoding: .utf8)
            .contains("- [-] Code Generation - u2-pedidos") else {
            throw RegressionFailure(message: "O cancelamento alterou o andamento.")
        }
        print("Cancelamento: o turno parou sem mudar o andamento.")

        // The primary button turns into Interromper in place, so a repeated press would stop the turn.
        try press("process-action-resume-construction", didAct: { locate("process-action-resume-construction") == nil })
        _ = try wait("design funcional da U3 em Revisar") { locate("process-review-document-\(design)") }
        try press("process-action-request-adjustments", didAct: { locate("workflow-review-changes") != nil })
        try enter("Inclua a regra de frete grátis.", into: "workflow-review-changes")
        try press("Enviar pedido de ajustes", didAct: { locate("workflow-review-changes") == nil })
        _ = try wait("ajuste aplicado, parada mantida") {
            (try? String(contentsOf: folder.appendingPathComponent(design), encoding: .utf8))?.contains("Frete grátis") == true
                ? locate("process-action-approve") : nil
        }
        // The answer to the adjustments is pointed out while the review stays on screen.
        _ = try wait("resposta nova apontada fora da conversa") { locate("process-session-unread") }
        try press("process-session-unread", didAct: { locate("process-action-approve") == nil })
        _ = try wait("conversa de execução aberta") { locate("process-session-unread") == nil && locate("process-action-approve") == nil ? true : nil }
        try press("Decisão", didAct: { locate("process-action-approve") != nil })
        _ = try wait("aprovação da revisão ajustada") {
            locate("process-action-approve").flatMap { attribute($0, kAXEnabledAttribute) as? Bool == true ? $0 : nil }
        }
        try press("process-action-approve", didAct: { locate("process-action-approve") == nil })
        _ = try wait("Operations concluída oferece encerrar") { locate("process-action-exit-with-artifacts") }
        let audit = try String(contentsOf: folder.appendingPathComponent("aidlc-docs/audit.md"), encoding: .utf8)
        guard audit.components(separatedBy: "Inclua a regra de frete grátis.").count == 2,
              audit.contains("Aprovo explicitamente o design funcional da unidade u3-entregas") else {
            throw RegressionFailure(message: "A auditoria não registrou um ajuste e uma aprovação.")
        }
        print("Revisar em Construction: ajuste único, aprovação após a nova revisão e auditoria.")

        try press("process-action-exit-with-artifacts", didAct: { locate("Reabrir fluxo") != nil })
        _ = try wait("encerramento em Situar-se") { locate("process-orient") }
        _ = try wait("etapa pulada no mapa") { spoken("process-map-stage-reverse-engineering").contains("Pulada") ? true : nil }
        let closedPID = app.processIdentifier
        app.forceTerminate()
        app = try launch(onboarding: false, excluding: existing.union([closedPID]), dark: true)
        element = AXUIElementCreateApplication(app.processIdentifier)
        _ = app.activate()
        _ = try wait("projeto encerrado no tema escuro") { locate("Reabrir fluxo") }
        try press("Reabrir fluxo", didAct: { locate("Reabrir fluxo") == nil })
        _ = try wait("reabertura pede nova autorização") {
            locate("process-follow") != nil ? locate("process-action-authorize-session") : nil
        }
        let prompts = try String(contentsOf: probe.appendingPathComponent("journey-prompts"), encoding: .utf8)
        guard prompts.split(separator: "\n").count == 4 else {
            throw RegressionFailure(message: "A jornada enviou \(prompts.split(separator: "\n").count) pedidos ao agente, e não 4.")
        }
        print("Jornada: etapa pulada, cancelamento, ajuste, aprovação, encerramento e reabertura com nova autorização.")
    }
    if importProject {
        let folder = importFixture
        let docs = folder.appendingPathComponent("aidlc-docs", isDirectory: true)
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        let source = docs.appendingPathComponent("aidlc-state.md")
        let audit = docs.appendingPathComponent("audit.md")
        let oldAudit = "# Auditoria\n\nDecisão original.\n"
        let historicalStage = "Construction · Code Generation (Part 1: Planning) · Plano da U3 aguardando aprovação"
        let oldState = """
        # AI-DLC State Tracking

        ## Current Status
        - **Lifecycle Phase**: CONSTRUCTION
        - **Current Unit**: U3 Pedidos
        - **Current Stage**: Code Generation (Part 1: Planning)
        - **Status**: Plano da U3 aguardando aprovação
        """
        let plans = docs.appendingPathComponent("construction/plans", isDirectory: true)
        try FileManager.default.createDirectory(at: plans, withIntermediateDirectories: true)
        try "# Plano original da U3\n".write(to: plans.appendingPathComponent("u3-pedidos-code-generation-plan.md"),
                                              atomically: true, encoding: .utf8)
        try oldState.write(to: source, atomically: true, encoding: .utf8)
        try oldAudit.write(to: audit, atomically: true, encoding: .utf8)
        try "# Visão original".write(to: folder.appendingPathComponent("vision.md"), atomically: true, encoding: .utf8)
        try "# Ambiente original".write(to: folder.appendingPathComponent("tech-env.md"), atomically: true, encoding: .utf8)
        func git(_ arguments: String...) throws -> String {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments = ["-C", folder.path] + arguments
            let output = Pipe()
            process.standardOutput = output
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw RegressionFailure(message: "Git da fixture falhou.") }
            return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        _ = try git("init", "-q", "-b", "principal")
        _ = try git("add", ".")
        _ = try git("-c", "user.name=Fixture", "-c", "user.email=fixture@example.test", "commit", "-qm", "Projeto inicial")

        try chooseExistingFolder()
        do {
            _ = try wait("prévia e branch sugerida") { locate("project-import-branch") }
        } catch {
            let visible = ["project-import-folder", "project-import-classification", "project-import-error", "project-import-progress", "Importar e adaptar"]
                .compactMap { label in
                    locate(label).map { node in
                        [label, attribute(node, kAXValueAttribute) as? String, attribute(node, kAXDescriptionAttribute) as? String]
                            .compactMap { $0 }.joined(separator: " ")
                    }
                }
            throw RegressionFailure(message: "\(error.localizedDescription) \(visible.joined(separator: " · "))")
        }
        guard try sqlite("SELECT count(*) FROM projects;") == "0",
              try git("branch", "--show-current") == "principal",
              !FileManager.default.fileExists(atPath: folder.appendingPathComponent(".aidlc-interface").path) else {
            throw RegressionFailure(message: "A inspeção gravou efeitos antes da confirmação.")
        }
        try press("Cancelar")
        _ = try wait("prévia encerrada sem importar") { locate("project-import-branch") == nil ? true : nil }

        try chooseExistingFolder()
        let branchField = try wait("prévia reaberta") { locate("project-import-branch") }
        guard AXUIElementSetAttributeValue(branchField, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success else {
            throw RegressionFailure(message: "Não foi possível focar o nome da branch.")
        }
        for down in [true, false] {
            let key = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down)
            key?.flags = .maskCommand
            key?.postToPid(app.processIdentifier)
        }
        let confirmedBranch = "aidlc/importar-fixture"
        for character in confirmedBranch.utf16 {
            var unit = character
            let key = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true)
            key?.keyboardSetUnicodeString(stringLength: 1, unicodeString: &unit)
            key?.postToPid(app.processIdentifier)
        }
        _ = try wait("nome da branch editado") {
            (attribute(branchField, kAXValueAttribute) as? String) == confirmedBranch ? true : nil
        }
        try press("Importar e adaptar")
        try press("project-upgrade-review", didAct: { locate("project-upgrade-apply") != nil })
        try press("project-upgrade-apply", didAct: { locate(unitPlanReview) != nil })
        _ = try wait("plano sem passos legíveis aberto em Documento com o motivo") { locate("process-review-lens-reason-code-plan") }
        _ = try wait("projeto adotado na etapa histórica") {
            locate("project-import-folder") == nil ? locate(historicalStage) : nil
        }
        let branch = try git("branch", "--show-current")
        guard branch == confirmedBranch,
              try String(contentsOf: source, encoding: .utf8) == oldState,
              try String(contentsOf: audit, encoding: .utf8) == oldAudit,
              try sqlite("SELECT count(*) FROM projects;") == "1" else {
            throw RegressionFailure(message: "A importação não preservou o estado e a branch confirmada (branch atual: \(branch)).")
        }
        let previousPID = app.processIdentifier
        app.forceTerminate()
        app = try launch(onboarding: false, excluding: existing.union([previousPID]))
        element = AXUIElementCreateApplication(app.processIdentifier)
        _ = app.activate()
        _ = try wait("etapa histórica preservada após relançar") { locate(historicalStage) }
        try chooseExistingFolder()
        _ = try wait("prévia reconhece projeto compatível") { locate("Projeto compatível com o AI-DLC") }
        try press("project-import-open", didAct: { locate("project-import-folder") == nil })
        _ = try wait("projeto compatível aberto") {
            locate("project-import-folder") == nil ? locate(historicalStage) : nil
        }
        _ = try wait("a abertura da sessão apresenta a aprovação separada") {
            locate("Abra o plano desta unidade para revisar. A autorização abre a sessão do agente. A implementação depende da sua aprovação do plano.")
        }
        guard try sqlite("SELECT count(*) FROM projects;") == "1" else {
            throw RegressionFailure(message: "Reabrir um projeto compatível duplicou o cadastro.")
        }
        let currentPlan = plans.appendingPathComponent("u3-pedidos-code-generation-plan.md")
        let originalPlan = try Data(contentsOf: currentPlan)
        let constructionDB = folder.appendingPathComponent(".aidlc-interface/workflow.sqlite3")
        let codeFixture = folder.appendingPathComponent("fonte-preservada.txt")
        try "Código preservado".write(to: codeFixture, atomically: true, encoding: .utf8)
        try enter("O que cobre esta unidade?", into: "plan-review-composer")
        try press("process-review-open-tab")
        _ = try wait("plano original antes da autorização") { locate("Plano original da U3") }
        pressKey(18, modifiers: .maskCommand)
        _ = try wait("rascunho preservado ao abrir o plano") {
            locate("plan-review-composer").flatMap {
                attribute($0, kAXValueAttribute) as? String == "O que cobre esta unidade?" ? $0 : nil
            }
        }
        try press("Enviar pergunta")
        _ = try wait("pergunta respondida antes de autorizar") { locate("A revisão atual trata a unidade de pedidos.") }
        try press("Pedir ajustes")
        try enter("Acrescente uma conferência de devoluções.", into: "plan-review-composer")
        try press("Enviar pedido de ajuste")
        _ = try wait("proposta visível sem alteração implícita") { locate("Proposta de ajuste") }
        try press("Ver alterações no plano")
        _ = try wait("alteração de escopo apresentada") {
            locate("1. Validar pedidos.\n2. Conferir devoluções.") ?? locate("Proposta")
        }
        guard try Data(contentsOf: currentPlan) == originalPlan,
              try String(contentsOf: audit, encoding: .utf8) == oldAudit,
              try String(contentsOf: source, encoding: .utf8) == oldState else {
            throw RegressionFailure(message: "A conversa de revisão alterou o plano, andamento ou auditoria antes de aplicar.")
        }
        try press("Aplicar ao plano")
        _ = try wait("aplicação exige abrir a nova revisão") { locate("construction-plan-applied") }
        let auditAfterPlanReview = try String(contentsOf: audit, encoding: .utf8)
        guard auditAfterPlanReview.contains("Ajuste aplicado ao plano de Construction"),
              try String(contentsOf: codeFixture, encoding: .utf8) == "Código preservado",
              try String(contentsOf: source, encoding: .utf8) == oldState,
              FileManager.default.fileExists(atPath: constructionDB.path),
              !FileManager.default.fileExists(atPath: probe.appendingPathComponent("construction-plan-sends").path) else {
            throw RegressionFailure(message: "Aplicar a proposta alterou arquivos fora do plano e auditoria ou iniciou a execução.")
        }
        if let approval = locate("Aprovar plano e continuar"),
           attribute(approval, kAXEnabledAttribute) as? Bool == true {
            throw RegressionFailure(message: "Aplicar um ajuste liberou o aceite sem sessão autorizada.")
        }
        print("Revisão do plano no chat: contexto preservado, pergunta e proposta antes da autorização, aplicação e auditoria isoladas.")
        let ambiguousState = oldState.replacingOccurrences(of: "Code Generation (Part 1: Planning)", with: "Code Generation")
            .replacingOccurrences(of: "Plano da U3 aguardando aprovação", with: "Awaiting approval")
        try ambiguousState.write(to: source, atomically: true, encoding: .utf8)
        try press("Atualizar andamento")
        let driftMessage = "O arquivo de andamento diverge do ponto confirmado pelo Harness. Confira as alterações antes de continuar."
        _ = try wait("a edição externa pede reconciliação") { locate(driftMessage) }
        guard locate("Autorizar sessão de Construction") == nil, locate("Aprovar plano e continuar") == nil else {
            throw RegressionFailure(message: "Uma edição externa liberou uma ação de Construction.")
        }
        let ambiguousPID = app.processIdentifier
        app.forceTerminate()
        app = try launch(onboarding: false, excluding: existing.union([ambiguousPID]))
        element = AXUIElementCreateApplication(app.processIdentifier)
        _ = app.activate()
        _ = try wait("a divergência continua visível após relançar") { locate(driftMessage) }
        guard locate("Autorizar sessão de Construction") == nil else {
            throw RegressionFailure(message: "Reabrir o projeto autorizou Construction sem reconciliar o estado.")
        }
        try oldState.write(to: source, atomically: true, encoding: .utf8)
        try press("Atualizar andamento")
        _ = try wait("revisão aparece quando o estado identifica o plano") { locate("Revisar plano de geração de código") }
        try press("Autorizar sessão de Construction", didAct: { locate("Autorizar sessão de Construction") == nil })
        _ = try wait("plano apresentado no centro da revisão") { locate("Plano revisado no chat da U3") }
        _ = try wait("aprovação liberada pelo plano apresentado") {
            locate("Aprovar plano e continuar").flatMap { attribute($0, kAXEnabledAttribute) as? Bool == true ? $0 : nil }
        }
        pressKey(19, modifiers: [.maskAlternate, .maskCommand])
        try press("project-document-vision.md")
        _ = try wait("visão aberta no shell") { locate("Visão original") }
        pressKey(18, modifiers: .maskCommand)
        _ = try wait("aprovação volta à revisão") { locate("Aprovar plano e continuar") }
        if locate("artifact-filter") != nil {
            pressKey(19, modifiers: [.maskAlternate, .maskCommand])
            _ = try wait("painel fechado antes da busca") { locate("artifact-filter") == nil ? true : nil }
        }
        pressKey(3, modifiers: [.maskShift, .maskCommand])
        let planItem = "project-document-aidlc-docs/construction/plans/u3-pedidos-code-generation-plan.md"
        _ = try wait("grupo de Construction no painel de artefatos") { locate(planItem) }
        guard locate("Atualizar arquivos") == nil else {
            throw RegressionFailure(message: "O painel mostrou a ação de atualizar arquivos na busca de artefatos.")
        }
        func isArtifactSearchFocused() -> Bool {
            guard let focused = attribute(element, kAXFocusedUIElementAttribute),
                  CFGetTypeID(focused) == AXUIElementGetTypeID() else { return false }
            return attribute(focused as! AXUIElement, kAXIdentifierAttribute) as? String == "artifact-filter"
        }
        _ = try wait("foco no campo de busca") { isArtifactSearchFocused() ? true : nil }
        pressKey(5)
        _ = try wait("atalho abre painel e coloca a digitação na busca") {
            locate("artifact-filter").flatMap { attribute($0, kAXValueAttribute) as? String == "g" ? $0 : nil }
        }
        try enter("geracao de codigo", into: "artifact-filter")
        _ = try wait("filtro mantém o plano e esconde a visão") {
            locate("project-document-vision.md") == nil ? locate(planItem) : nil
        }
        pressReturn()
        _ = try wait("plano correto aberto na prévia") { locate("Plano revisado no chat da U3") }
        pressKey(18, modifiers: .maskCommand)
        _ = try wait("aprovação disponível após visualizar o plano") {
            locate("Aprovar plano e continuar").flatMap { attribute($0, kAXEnabledAttribute) as? Bool == true ? $0 : nil }
        }
        if locate("artifact-filter") != nil {
            pressKey(19, modifiers: [.maskAlternate, .maskCommand])
            _ = try wait("painel de artefatos recolhido") { locate("artifact-filter") == nil ? true : nil }
        }
        pressKey(19, modifiers: [.maskAlternate, .maskCommand])
        _ = try wait("filtro do projeto preservado ao reabrir") {
            locate("artifact-filter").flatMap { (attribute($0, kAXValueAttribute) as? String) == "geracao de codigo" ? $0 : nil }
        }
        try press("Arquivos")
        _ = try wait("busca oculta no navegador de arquivos") { locate("artifact-filter") == nil ? true : nil }
        _ = try wait("atualização de arquivos disponível no navegador") { locate("Atualizar arquivos") }
        pressKey(3, modifiers: [.maskShift, .maskCommand])
        _ = try wait("atalho volta aos artefatos sem perder o filtro") {
            locate("artifact-filter").flatMap { attribute($0, kAXValueAttribute) as? String == "geracao de codigo" ? $0 : nil }
        }
        _ = try wait("foco volta de Arquivos à busca") { isArtifactSearchFocused() ? true : nil }
        let importWindow = try wait("janela do projeto importado") { windows().first }
        try resize(importWindow, to: CGSize(width: 510, height: 640))
        pressKey(18, modifiers: .maskCommand)
        _ = try wait("painel fecha no modo compacto") { locate("artifact-filter") == nil ? true : nil }
        pressKey(3, modifiers: [.maskShift, .maskCommand])
        _ = try wait("busca com foco no modo compacto") { isArtifactSearchFocused() ? true : nil }
        pressKey(0, modifiers: .maskCommand)
        pressKey(9)
        _ = try wait("digitação chega ao filtro no modo compacto") {
            locate("artifact-filter").flatMap { attribute($0, kAXValueAttribute) as? String == "v" ? $0 : nil }
        }
        pressKey(18, modifiers: .maskCommand)
        try resize(importWindow, to: CGSize(width: 1200, height: 710))
        _ = try wait("voltar à decisão do plano") { locate("Aprovar plano e continuar") }
        let starts = try sqlite("""
            SELECT count(*) FROM chats
            WHERE instr(CAST(transcript AS TEXT), 'Inicie a fase Construction') > 0
               OR instr(CAST(transcript AS TEXT), 'Retome a fase Construction') > 0;
            """)
        guard starts == "0",
              try String(contentsOf: source, encoding: .utf8) == oldState else {
            throw RegressionFailure(message: "Autorizar a sessão iniciou Construction antes da aprovação do plano.")
        }
        let sends = probe.appendingPathComponent("construction-plan-sends")
        let plan = plans.appendingPathComponent("u3-pedidos-code-generation-plan.md")
        let reviewed = try Data(contentsOf: plan)
        try "# Plano alterado enquanto a revisão estava aberta\n".write(to: plan, atomically: true, encoding: .utf8)
        try press("Aprovar plano e continuar")
        _ = try wait("aprovação com conteúdo antigo pede atualizar a revisão") {
            locate("O workflow ou o documento mudou. Atualize o andamento e confira a versão atual.")
        }
        guard !FileManager.default.fileExists(atPath: sends.path), try String(contentsOf: audit, encoding: .utf8) == auditAfterPlanReview else {
            throw RegressionFailure(message: "O agente recebeu a aprovação de outra versão do plano.")
        }
        try reviewed.write(to: plan, options: .atomic)
        try press("Atualizar andamento")
        try press("Aprovar plano e continuar")
        _ = try wait("aprovação incerta encaminha à auditoria") { locate("construction-approval-started") }
        guard locate("Confirmar envio da aprovação") == nil,
              try String(contentsOf: sends, encoding: .utf8).split(separator: "\n").count == 1,
              try String(contentsOf: audit, encoding: .utf8) == auditAfterPlanReview else {
            throw RegressionFailure(message: "A desconexão confirmou a aprovação ou ofereceu repetir a mesma revisão.")
        }
        try press("Abrir auditoria")
        _ = try wait("auditoria abre no shell") { locate("project-document-preview") }
        try press("workspace-tab-main")
        _ = try wait("execução reconectada sem reenviar a aprovação") {
            if locate("Retomando conversa…") != nil || locate("Retomar") != nil { return nil as AXUIElement? }
            return locate("Conversa de execução")
        }
        try "# Plano ajustado da U3\n".write(to: plans.appendingPathComponent("u3-pedidos-code-generation-plan.md"),
                                             atomically: true, encoding: .utf8)
        try press("Atualizar andamento")
        _ = try wait("nova revisão apresentada no centro") { locate("Plano ajustado da U3") }
        try press("Aprovar plano e continuar")
        _ = try wait("nova revisão aprovada") { locate("Plano ajustado aprovado.") }
        _ = try wait("andamento da implementação atualizado") { locate("Construction · Build and Test · Ready to proceed") }
        let approvedPlans = try String(contentsOf: sends, encoding: .utf8).split(separator: "\n")
        guard approvedPlans.count == 2, Set(approvedPlans).count == 2 else {
            throw RegressionFailure(message: "O agente não recebeu duas revisões distintas.")
        }
        _ = try wait("Construction aberta em Acompanhar") { locate("process-follow") }
        try press("Retomar etapa", didAct: { locate("Construction importada retomada.") != nil })
        _ = try wait("Construction em andamento retoma sem revisão pendente") { locate("Construction importada retomada.") }
        print("Importação macOS: branch, retomada, revisão do plano, reação à queda, nova revisão e continuação sem gate.")
        return
    }

    if workspaceShell {
        let name = "Café da Equipe"
        let suggested = projectRoot.appendingPathComponent("cafe-da-equipe")
        let custom = projectRoot.appendingPathComponent("pasta-personalizada")
        try openProjectForm(name)
        _ = try wait("slug sugerido") {
            locate("new-project-path").flatMap { attribute($0, kAXValueAttribute) as? String } == suggested.path ? true : nil
        }
        try press("Cancelar", didAct: { locate("new-project-name") == nil })
        guard !FileManager.default.fileExists(atPath: projectRoot.path) else {
            throw RegressionFailure(message: "O modal criou uma pasta antes da confirmação.")
        }
        try openProjectForm(name)
        try enter(custom.path, into: "new-project-path")
        try press("new-project-confirm", didAct: { locate("Preparar projeto") != nil })
        _ = try wait("projeto disponível") { locate("Preparar projeto") }
        let projectID = try sqlite("SELECT id FROM projects;")
        guard try sqlite("SELECT path FROM projects;") == custom.resolvingSymlinksInPath().path,
              try sqlite("SELECT name FROM project_names;") == name,
              !FileManager.default.fileExists(atPath: suggested.path) else {
            throw RegressionFailure(message: "O nome ou o destino personalizado não foi preservado.")
        }
        for name in ["code", "docs", "tmp"] {
            let folder = custom.appendingPathComponent(name)
            guard try folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
                throw RegressionFailure(message: "O app não criou a pasta \(name) no projeto novo.")
            }
        }

        let window = try wait("janela do shell") { windows().first }
        try resize(window, to: CGSize(width: 1200, height: 710))
        pressKey(19, modifiers: [.maskAlternate, .maskCommand])
        _ = try wait("atalho do painel de artefatos") { locate("workspace-artifacts-divider") }
        func dragDivider(_ id: String, horizontally distance: CGFloat, to minimum: CGFloat) throws {
            let node = try wait(id) { locate(id) }
            guard let origin = position(of: id), let size = attribute(node, kAXSizeAttribute),
                  let windowSize = attribute(window, kAXSizeAttribute),
                  let windowPosition = attribute(window, kAXPositionAttribute),
                  [size, windowSize, windowPosition].allSatisfy({ CFGetTypeID($0) == AXValueGetTypeID() }) else {
                throw RegressionFailure(message: "Divisor \(id) sem coordenadas.")
            }
            var bounds = CGSize.zero
            var windowBounds = CGSize.zero
            var windowOrigin = CGPoint.zero
            guard AXValueGetValue(size as! AXValue, .cgSize, &bounds),
                  AXValueGetValue(windowSize as! AXValue, .cgSize, &windowBounds),
                  AXValueGetValue(windowPosition as! AXValue, .cgPoint, &windowOrigin) else {
                throw RegressionFailure(message: "Divisor \(id) sem tamanho.")
            }
            let start = CGPoint(x: origin.x + bounds.width / 2, y: origin.y + bounds.height / 2)
            let expected = distance < 0 ? windowOrigin.x + minimum : windowOrigin.x + windowBounds.width - minimum - bounds.width
            let originalCursor = CGEvent(source: nil)?.location
            defer { if let originalCursor { CGWarpMouseCursorPosition(originalCursor) } }
            _ = app.activate()
            for (type, delta) in [(CGEventType.mouseMoved, CGFloat.zero), (.leftMouseDown, 0),
                                  (.leftMouseDragged, distance / 2), (.leftMouseDragged, distance), (.leftMouseUp, distance)] {
                let event = CGEvent(mouseEventSource: nil, mouseType: type,
                                    mouseCursorPosition: CGPoint(x: start.x + delta, y: start.y), mouseButton: .left)
                event?.setIntegerValueField(.mouseEventClickState, value: 1)
                event?.post(tap: .cghidEventTap)
                Thread.sleep(forTimeInterval: 0.08)
            }
            do {
                _ = try wait("\(id) em \(expected)", seconds: 4) {
                    position(of: id).flatMap { abs($0.x - expected) <= 1 ? $0 : nil }
                }
            } catch {
                throw RegressionFailure(message: "Divisor \(id) de \(origin.x) para \(position(of: id)?.x ?? -1), esperado \(expected).")
            }
        }
        try dragDivider("workspace-project-divider", horizontally: -100, to: 172)
        try dragDivider("workspace-artifacts-divider", horizontally: 150, to: 220)

        let html = "<!doctype html><meta charset=utf-8><h1>Relatório do shell</h1>"
        let shellConversation = "Conferência da pasta concluída."
        try html.write(to: custom.appendingPathComponent("relatorio.html"), atomically: true, encoding: .utf8)
        try """
        <!doctype html><html><body><div id="app"></div><script type="module" src="/src/main.tsx"></script></body></html>
        """.write(to: custom.appendingPathComponent("entrada.html"), atomically: true, encoding: .utf8)
        try press("Atualizar andamento")
        try press("Arquivos")
        try press("Atualizar arquivos")
        try enter("Confira a organização da pasta", into: "chat-composer")
        pressReturn()
        _ = try wait("turno ativo antes de abrir um artefato") { locate("Conferindo a pasta do projeto.") }
        try press("project-document-relatorio.html", didAct: { locate("workspace-active-session") != nil })
        _ = try wait("atividade visível ao ler um documento") { locate("workspace-active-session") }
        try press("workspace-active-session", didAct: { locate("chat-composer") != nil })
        _ = try wait("retorno à conversa em andamento") { locate("Conferindo a pasta do projeto.") }
        try press("project-document-relatorio.html", didAct: { locate("workspace-active-session") != nil })
        _ = try wait("documento aberto durante o turno") { locate("workspace-active-session") }
        try Data().write(to: probe.appendingPathComponent("shell-turn-release"))
        _ = try wait("shell sinaliza resposta pronta fora da conversa") { locate("Resposta pronta") }
        try press("workspace-active-session", didAct: { locate("chat-composer") != nil })
        _ = try wait("turno conclui sem sair do projeto") { locate("Conferência da pasta concluída.") }
        try press("project-document-relatorio.html", didAct: { locate("workspace-tab-file-relatorio.html") != nil })
        _ = try wait("HTML renderizado ao selecionar o arquivo", seconds: 6) { locate("Relatório do shell") }
        try press("Ver fonte")
        _ = try wait("fonte HTML na mesma aba") { locate("project-document-preview") }
        try press("Visualizar relatório")
        _ = try wait("retorno à prévia na mesma aba") { locate("Relatório do shell") }
        try press("Abrir no navegador", didAct: { locate("workspace-tab-report-relatorio.html") != nil })
        _ = try wait("HTML local na aba de navegador") { locate("Relatório do shell") }
        try press("Ver fonte")
        _ = try wait("navegador abre o código-fonte do relatório") { locate("project-document-preview") }
        try press("project-document-entrada.html")
        _ = try wait("HTML sem interface estática orienta a abrir o servidor") {
            locate("Este HTML usa JavaScript para montar a interface. Abra a URL do servidor do projeto no navegador do workspace.")
        }
        try press("workspace-tab-file-entrada.html-close")
        try press("workspace-tab-report-relatorio.html")
        _ = try wait("relatório volta à aba de navegador") { locate("Relatório do shell") }
        func selectedControl(_ id: String) -> AXUIElement? {
            locate(id).flatMap { attribute($0, kAXSelectedAttribute) as? Bool == true ? $0 : nil }
        }
        _ = try wait("relatório ativo seleciona o arquivo correspondente") {
            selectedControl("project-document-relatorio.html")
        }
        pressKey(18, modifiers: .maskCommand)
        _ = try wait("conversa original do projeto") { locate(shellConversation) }
        guard selectedControl("project-document-relatorio.html") == nil else {
            throw RegressionFailure(message: "Voltar ao chat manteve o arquivo marcado como ativo.")
        }
        pressKey(123, modifiers: [.maskAlternate, .maskCommand])
        _ = try wait("atalho anterior volta ao relatório") { locate("Relatório do shell") }
        pressKey(124, modifiers: [.maskAlternate, .maskCommand])
        _ = try wait("atalho seguinte retorna à conversa") { locate(shellConversation) }

        let notes = custom.appendingPathComponent("notas.md")
        let notesContent = Data("<!-- metadados internos -->\n\n# Notas da revisão\n".utf8)
        let secondPreview = custom.appendingPathComponent("rascunho.md")
        let secondContent = Data("# Rascunho da revisão\n".utf8)
        try notesContent.write(to: notes)
        try secondContent.write(to: secondPreview)
        try FileManager.default.createDirectory(at: custom.appendingPathComponent("vazia"), withIntermediateDirectories: false)
        try press("Atualizar arquivos")
        try press("project-folder-vazia")
        _ = try wait("pasta carregada e realmente vazia") { locate("Pasta vazia") }
        try press("project-document-notas.md")
        _ = try wait("a seleção acompanha a primeira prévia") { selectedControl("project-document-notas.md") }
        _ = try wait("Markdown apresenta o título") { locate("Notas da revisão") }
        guard locate("<!-- metadados internos -->") == nil else {
            throw RegressionFailure(message: "A prévia mostrou os comentários do Markdown.")
        }
        try press("Ver fonte")
        try press("Fixar prévia")
        let otherRow = try wait("segunda prévia disponível no painel") { locate("project-document-rascunho.md") }
        guard let rowOrigin = position(of: "project-document-rascunho.md"),
              let size = attribute(otherRow, kAXSizeAttribute), CFGetTypeID(size) == AXValueGetTypeID() else {
            throw RegressionFailure(message: "A linha de arquivo está sem área para o ponteiro.")
        }
        var rowSize = CGSize.zero
        guard AXValueGetValue(size as! AXValue, .cgSize, &rowSize) else {
            throw RegressionFailure(message: "Não foi possível medir a linha de arquivo.")
        }
        let pointerPosition = CGPoint(x: rowOrigin.x + rowSize.width / 2, y: rowOrigin.y + rowSize.height / 2)
        let previousPointer = CGEvent(source: nil)?.location
        do {
            defer { if let previousPointer { CGWarpMouseCursorPosition(previousPointer) } }
            CGWarpMouseCursorPosition(pointerPosition)
            CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: pointerPosition, mouseButton: .left)?
                .post(tap: .cghidEventTap)
            Thread.sleep(forTimeInterval: 0.2)
            guard selectedControl("project-document-notas.md") != nil,
                  selectedControl("project-document-rascunho.md") == nil,
                  locate("workspace-tab-file-rascunho.md") == nil else {
                throw RegressionFailure(message: "Passar o ponteiro sobre um arquivo mudou a seleção.")
            }
        }
        try press("project-document-rascunho.md")
        _ = try wait("a segunda prévia assume a seleção") { selectedControl("project-document-rascunho.md") }
        guard selectedControl("project-document-notas.md") == nil else {
            throw RegressionFailure(message: "Duas linhas ficaram selecionadas ao trocar a prévia.")
        }
        try press("workspace-tab-file-notas.md")
        _ = try wait("aba fixa preserva o modo fonte e reassume a linha") {
            locate("Ler documento") == nil ? nil : selectedControl("project-document-notas.md")
        }
        try press("Fixar prévia")
        _ = try wait("fixar uma aba em segundo plano preserva o arquivo ativo") {
            guard let pinned = locate("workspace-tab-file-rascunho.md"),
                  attribute(pinned, kAXValueAttribute) as? String == "Fixado" else { return nil as AXUIElement? }
            return selectedControl("project-document-notas.md")
        }
        try press("workspace-tab-file-rascunho.md-close")
        _ = try wait("fechar a prévia inativa preserva a seleção") {
            locate("workspace-tab-file-rascunho.md") == nil ? selectedControl("project-document-notas.md") : nil
        }
        guard try Data(contentsOf: notes) == notesContent, try Data(contentsOf: secondPreview) == secondContent else {
            throw RegressionFailure(message: "Abrir, fixar ou visualizar a fonte alterou o arquivo no disco.")
        }
        let updatedNotes = Data("# Notas atualizadas externamente\n".utf8)
        try updatedNotes.write(to: notes, options: .atomic)
        try press("Atualizar andamento")
        try press("Ler documento")
        _ = try wait("a prévia reflete a edição externa no mesmo arquivo") {
            selectedControl("project-document-notas.md") == nil ? nil : locate("Notas atualizadas externamente")
        }
        try press("workspace-tab-file-notas.md-close")
        _ = try wait("fechar a aba ativa atualiza a seleção para o relatório") {
            selectedControl("project-document-relatorio.html")
        }
        pressKey(18, modifiers: .maskCommand)
        _ = try wait("conversa principal depois de navegar pelos arquivos") { locate(shellConversation) }
        print("Arquivos: seleção segue abas e relatórios, fixação preserva modo e conteúdo, atualização reflete edição externa.")

        let references = custom.appendingPathComponent("docs/referencias", isDirectory: true)
        try FileManager.default.createDirectory(at: references, withIntermediateDirectories: true)
        let linkSource = references.appendingPathComponent("origem.md")
        let linkTarget = custom.appendingPathComponent("docs/Destino com Espaço.md")
        try """
        # Origem da referência

        [Abrir nota vinculada](../Destino%20com%20Espa%C3%A7o.md#se%C3%A7%C3%A3o-do-destino)

        [Abrir destino pela raiz](docs/Destino%20com%20Espa%C3%A7o.md)

        [Abrir referência ausente](../nao-encontrado.md)
        """.write(to: linkSource, atomically: true, encoding: .utf8)
        let paragraphs = (1...32).map { "Parágrafo de navegação \($0)." }.joined(separator: "\n\n")
        try ("# Documento vinculado\n\n" + paragraphs + "\n\n## Seção do destino\n\nConteúdo do destino.\n")
            .write(to: linkTarget, atomically: true, encoding: .utf8)
        try press("Atualizar arquivos")
        try press("project-folder-docs")
        try press("project-folder-docs/referencias")
        try press("project-document-docs/referencias/origem.md")
        let sourceTab = "workspace-tab-file-docs/referencias/origem.md"
        let targetTab = "workspace-tab-file-docs/Destino com Espaço.md"
        func followReference(_ label: String) throws {
            let link = try wait(label) { locate(label) }
            if attribute(link, kAXRoleAttribute) as? String == "AXLink",
               AXUIElementPerformAction(link, kAXPressAction as CFString) == .success { return }
            guard let origin = position(of: label), let rawSize = attribute(link, kAXSizeAttribute),
                  CFGetTypeID(rawSize) == AXValueGetTypeID() else {
                throw RegressionFailure(message: "Não foi possível localizar o link \(label) na janela.")
            }
            var size = CGSize.zero
            guard AXValueGetValue(rawSize as! AXValue, .cgSize, &size) else {
                throw RegressionFailure(message: "Não foi possível medir o link \(label).")
            }
            let point = CGPoint(x: origin.x + size.width / 2, y: origin.y + size.height / 2)
            let previousPointer = CGEvent(source: nil)?.location
            defer { if let previousPointer { CGWarpMouseCursorPosition(previousPointer) } }
            _ = app.activate()
            for type in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
                let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
                event?.setIntegerValueField(.mouseEventClickState, value: 1)
                event?.post(tap: .cghidEventTap)
                Thread.sleep(forTimeInterval: 0.08)
            }
        }
        try followReference("Abrir nota vinculada")
        _ = try wait("link relativo abre outra aba e preserva a origem") {
            locate(sourceTab) == nil ? nil : locate(targetTab)
        }
        _ = try wait("link rola até a seção indicada") {
            guard let heading = position(of: "Seção do destino"), let preview = position(of: "project-document-preview") else { return nil as Bool? }
            return heading.y >= preview.y && heading.y < preview.y + 580 ? true : nil
        }
        try press(sourceTab)
        try followReference("Abrir destino pela raiz")
        _ = try wait("referência pela raiz seleciona o destino já aberto") { selectedControl("project-document-docs/Destino com Espaço.md") }
        try press(targetTab + "-close")
        _ = try wait("fechar a aba do link volta à origem") {
            locate(targetTab) == nil ? locate("Origem da referência") : nil
        }
        try followReference("Abrir referência ausente")
        _ = try wait("erro de referência preserva o documento atual") {
            guard locate("project-reference-error") != nil,
                  locate("workspace-tab-file-docs/nao-encontrado.md") == nil else { return nil as AXUIElement? }
            return locate("Origem da referência")
        }
        try press(sourceTab + "-close")
        pressKey(18, modifiers: .maskCommand)
        _ = try wait("retorno à conversa depois da referência") { locate(shellConversation) }
        print("Referências: link entre documentos em abas separadas, âncora, resolução pela raiz e erro sem substituir a origem.")

        try press("workspace-tab-more", didAct: { locate("Abrir navegador") != nil })
        try press("Abrir navegador", didAct: { locate("workspace-browser-address") != nil })
        try enter("file:///etc/hosts", into: "workspace-browser-address")
        pressReturn()
        _ = try wait("URLs locais bloqueadas no navegador web") { locate("Digite um endereço HTTP ou HTTPS válido.") }

        let server = Process()
        server.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        let portFile = probe.appendingPathComponent("browser-port")
        server.arguments = ["-c", """
        import http.server
        import os
        import sys
        from pathlib import Path
        os.chdir(os.environ['AIDLC_TEST_HTTP_ROOT'])
        server = http.server.HTTPServer(('127.0.0.1', 0), http.server.SimpleHTTPRequestHandler)
        Path(sys.argv[1]).write_text(str(server.server_port))
        server.serve_forever()
        """, portFile.path]
        server.environment = ["AIDLC_TEST_HTTP_ROOT": custom.path]
        server.standardOutput = FileHandle.nullDevice
        server.standardError = FileHandle.nullDevice
        try server.run()
        defer { if server.isRunning { server.terminate() } }
        let port = try wait("servidor HTTP da fixture", seconds: 5) {
            (try? String(contentsOf: portFile, encoding: .utf8)).flatMap(Int.init)
        }
        try enter("http://127.0.0.1:\(port)/relatorio.html", into: "workspace-browser-address")
        pressReturn()
        _ = try wait("navegação HTTP na aba compartilhada") { locate("Relatório do shell") }

        try press("workspace-tab-add", didAct: { locate("Codex") != nil })
        let unavailable = try wait("Antigravity indisponível no seletor") { locate("Antigravity · Indisponível") }
        guard attribute(unavailable, kAXEnabledAttribute) as? Bool == false else {
            throw RegressionFailure(message: "O seletor habilitou um agente indisponível.")
        }
        try press("Codex", didAct: { locate("Conversa pronta") != nil })
        _ = try wait("conversa Codex selecionada") { locate("Conversa com Codex: Nova conversa") }
        _ = try wait("sessão de agente da nova aba") { locate("Conversa pronta") }
        _ = try wait("papel de consulta da nova aba") { locate("Consulta ao projeto") }
        guard locate("Transporte · codex-app-server") == nil else {
            throw RegressionFailure(message: "O transporte apareceu fora do painel de diagnóstico.")
        }
        try press("Opções da conversa", didAct: { locate("Diagnóstico") != nil })
        try press("Diagnóstico", didAct: { locate("Diagnóstico da conversa") != nil })
        _ = try wait("transporte disponível no diagnóstico") { locate("Transporte · codex-app-server") }
        _ = try wait("pasta de trabalho disponível no diagnóstico") { locate("conversation-workspace-path") }
        _ = try wait("permissão da consulta disponível no diagnóstico") { locate("Consulta · somente leitura") }
        pressKey(53)
        let workingDirectory = try String(contentsOf: probe.appendingPathComponent("codex-workspace"), encoding: .utf8)
        let resolved = URL(fileURLWithPath: workingDirectory).resolvingSymlinksInPath().path
        guard resolved == custom.resolvingSymlinksInPath().path else {
            throw RegressionFailure(message: "A consulta abriu \(resolved) em vez da pasta do projeto.")
        }
        try enter("Veja @relator", into: "chat-composer")
        _ = try wait("caminho sugerido no checkout do projeto") { locate("chat-mention-relatorio.html") }
        pressKey(48)
        _ = try wait("Tab completou a referência no rascunho") {
            locate("chat-composer").flatMap { node in
                (attribute(node, kAXValueAttribute) as? String)?.contains("@relatorio.html") == true ? node : nil
            }
        }
        try enter("CONTINUIDADE", into: "chat-composer")
        pressReturn()
        _ = try wait("resposta do Codex com o projeto aberto") { locate("CONTINUIDADE_AX_OK") }
        pressKey(126)
        _ = try wait("seta para cima recuperou o prompt sem enviar") {
            locate("chat-composer").flatMap { node in
                (attribute(node, kAXValueAttribute) as? String) == "CONTINUIDADE" ? node : nil
            }
        }
        pressKey(53)
        try press("Responder", didAct: { locate("chat-composer-quote") != nil })
        _ = try wait("citação aparece no compositor") { locate("chat-composer-quote") }
        pressKey(53)
        _ = try wait("Esc remove a citação") { locate("chat-composer-quote") == nil ? true : nil }
        try press("workspace-tab-main", didAct: { locate(shellConversation) != nil })
        _ = try wait("AI-DLC preservado depois de abrir o Codex") { locate(shellConversation) }
        try press("CONTINUIDADE")
        _ = try wait("resposta preservada ao voltar para a aba Codex") { locate("CONTINUIDADE_AX_OK") }
        for index in 1...5 {
            pressKey(18, modifiers: .maskCommand)
            _ = try wait("conversa principal antes de abrir aba \(index)") { locate("chat-composer") }
            pressKey(11, modifiers: [.maskAlternate, .maskCommand])
            _ = try wait("navegador na aba ativa \(index)") { locate("workspace-browser-address") }
        }
        pressKey(19, modifiers: [.maskAlternate, .maskCommand])
        let narrowWindow = try wait("janela do shell antes de mudar a largura") { windows().first }
        try resize(narrowWindow, to: CGSize(width: 570, height: 680))
        pressKey(18, modifiers: .maskCommand)
        _ = try wait("aba principal volta à região visível") {
            guard let tabOrigin = position(of: "workspace-tab-main"),
                  let windowOrigin = attribute(narrowWindow, kAXPositionAttribute),
                  CFGetTypeID(windowOrigin) == AXValueGetTypeID() else { return nil as CGPoint? }
            var point = CGPoint.zero
            guard AXValueGetValue(windowOrigin as! AXValue, .cgPoint, &point),
                  tabOrigin.x >= point.x, tabOrigin.x < point.x + 570,
                  locate("chat-composer") != nil else { return nil }
            return tabOrigin
        }
        pressKey(0)
        _ = try wait("atalho restaura o foco de entrada da conversa") {
            locate("chat-composer").flatMap { node in
                attribute(node, kAXValueAttribute) as? String == "a" ? node : nil
            }
        }
        try enter("", into: "chat-composer")
        try resize(try wait("janela do shell antes de restaurar a largura") { windows().first }, to: CGSize(width: 1200, height: 710))
        print("Shell: modal e slug, destino editável, arraste dos dois painéis, arquivo, navegação local e HTTP, Codex no projeto e agente indisponível.")

        let aidlc = custom.appendingPathComponent("aidlc-docs")
        let design = aidlc.appendingPathComponent("inception/application-design")
        try press("Preparar projeto")
        try press("Revisar e iniciar Inception")
        try press("confirm-preparation-start", didAct: { locate("confirm-preparation-start") == nil })
        try press("workflow-option-A")
        try press("Revisar respostas")
        try press("Enviar respostas")
        try press("Aprovar e continuar")
        try press("Retomar etapa", didAct: { locate(diagramReview) != nil || locate("Trabalhando") != nil })
        _ = try wait("revisão visual do design aberta na lente Diagramas") {
            locate("process-review-lens-diagrams").flatMap {
                attribute($0, kAXSelectedAttribute) as? Bool == true ? locate(diagramReview) : nil
            }
        }
        try press("Conferência dos artefatos")
        try press("Conferir artefatos")
        _ = try wait("relatório da conferência isolada") { locate("Conferência concluída. O protótipo cobre RF-01.") }
        guard let unreviewed = locate("Aprovar design"),
              attribute(unreviewed, kAXEnabledAttribute) as? Bool == false else {
            throw RegressionFailure(message: "A aprovação ficou disponível antes de abrir os artefatos.")
        }
        try press("Pedir ajustes")
        try enter("Ajuste o espaçamento.", into: "workflow-review-changes")
        try press("Enviar pedido de ajustes")
        _ = try wait("ajuste sem avançar a fase") { locate("Ajuste registrado, design ainda em revisão.") }

        let diagram = "aidlc-docs/inception/application-design/diagrams/fluxo.excalidraw"
        func openVisualReview(navigate: Bool) throws {
            try press(diagramReview)
            _ = try wait("diagrama com PNG no centro da revisão") { locate("Ampliar diagrama") }
            if navigate {
                try press("Ampliar diagrama")
                _ = try wait("ampliação do diagrama") { locate("Diagrama ampliado") }
                try press("Fechar")
                try press("Ver fonte")
                _ = try wait("cena editável visível") { locate("project-document-preview") }
                try press("Ler documento")
            }
            try press("process-review-open-tab")
            _ = try wait("aba de arquivo") { locate("workspace-tab-file-\(diagram)") }
            try press("workspace-pending-decision", didAct: { locate("process-review-lens-prototype") != nil })
            try press("process-review-lens-prototype")
            try press(prototypeReview)
            _ = try wait("tela inicial do protótipo") { locate("Solicitações") }
            if navigate {
                let listLink = try wait("link até o detalhe") { locate("Ver solicitação") }
                guard AXUIElementPerformAction(listLink, kAXPressAction as CFString) == .success else {
                    throw RegressionFailure(message: "O link do protótipo não respondeu a AXPress.")
                }
                _ = try wait("navegação para detalhe") { locate("Detalhe da solicitação") }
                let confirmLink = try wait("link para confirmação") { locate("Confirmar revisão") }
                guard AXUIElementSetAttributeValue(confirmLink, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success else {
                    throw RegressionFailure(message: "Não foi possível focar o link de confirmação pelo teclado.")
                }
                pressReturn()
                _ = try wait("navegação pelo teclado para confirmação") { locate("Revisão concluída") }
                let back = try wait("link de volta") { locate("Voltar às solicitações") }
                _ = AXUIElementPerformAction(back, kAXPressAction as CFString)
                _ = try wait("volta à lista do protótipo") { locate("Solicitações") }
            }
            _ = try wait("ações da revisão visual após navegar no shell") {
                locate("Aprovar design").flatMap { attribute($0, kAXEnabledAttribute) as? Bool == true ? $0 : nil }
            }
        }
        try openVisualReview(navigate: true)
        try "/* CSS alterado após a abertura */".write(to: design.appendingPathComponent("prototype/styles.css"),
                                                       atomically: true, encoding: .utf8)
        try press("Aprovar design")
        _ = try wait("impedimento da aprovação de uma revisão antiga") {
            locate("O workflow ou o documento mudou. Atualize o andamento e confira a versão atual.")
        }
        try press("Atualizar andamento")
        _ = try wait("revisão alterada requer nova leitura") {
            locate("Aprovar design").flatMap { attribute($0, kAXEnabledAttribute) as? Bool == false ? $0 : nil }
        }
        try openVisualReview(navigate: false)
        let approve = try wait("aprovação da nova revisão") { locate("Aprovar design") }
        _ = AXUIElementPerformAction(approve, kAXPressAction as CFString)
        _ = AXUIElementPerformAction(approve, kAXPressAction as CFString)
        let sends = probe.appendingPathComponent("design-sends")
        _ = try wait("reconexão após a queda de ACP") {
            locate("Confirmar envio da aprovação").flatMap {
                attribute($0, kAXEnabledAttribute) as? Bool == true ? $0 : nil
            }
        }
        let delivered = try String(contentsOf: sends, encoding: .utf8).split(separator: "\n")
        guard delivered.count == 1, !FileManager.default.fileExists(atPath: aidlc.appendingPathComponent("audit.md").path) else {
            throw RegressionFailure(message: "A aprovação incerta foi duplicada ou confirmada sem auditoria.")
        }
        try press("Confirmar envio da aprovação")
        _ = try wait("decisão de saída após a aprovação") { locate("Encerrar com artefatos") }
        let audit = try String(contentsOf: aidlc.appendingPathComponent("audit.md"), encoding: .utf8)
        let sent = try String(contentsOf: sends, encoding: .utf8).split(separator: "\n")
        guard sent == delivered + delivered, audit.contains(String(delivered[0])) else {
            throw RegressionFailure(message: "A auditoria não confirmou a mesma revisão após retomar a sessão.")
        }
        let stagedOnly = custom.appendingPathComponent("code/tentativa-da-fixture.txt")
        let constructionProbe = probe.appendingPathComponent("construction-started")
        guard !FileManager.default.fileExists(atPath: stagedOnly.path),
              !FileManager.default.fileExists(atPath: constructionProbe.path) else {
            throw RegressionFailure(message: "Inception alterou o código canônico ou iniciou Construction.")
        }
        try press("Encerrar com artefatos")
        try press("Abrir resumo da entrega")
        _ = try wait("handoff no shell") { locate("Ver fonte") }
        let handoff = try String(contentsOf: aidlc.appendingPathComponent("handoff.md"), encoding: .utf8)
        guard handoff.contains("Resumo") || handoff.contains("Handoff do AI-DLC") else {
            throw RegressionFailure(message: "O exit não gerou o resumo da entrega.")
        }
        let previousPID = app.processIdentifier
        app.forceTerminate()
        app = try launch(onboarding: false, excluding: existing.union([previousPID]))
        element = AXUIElementCreateApplication(app.processIdentifier)
        _ = app.activate()
        _ = try wait("projeto encerrado restaurado ao reabrir o app") { locate("Abrir resumo da entrega") }
        try press("Linha do tempo", didAct: { locate("process-timeline") != nil })
        _ = try wait("encerramento e aprovação na linha do tempo") {
            locate("process-timeline-event-exit") != nil && locate("process-timeline-event-approve") != nil ? true : nil
        }
        let agentEvents = locate("process-timeline-event-agent") != nil
        try press("process-timeline-mine", didAct: { locate("process-timeline-event-agent") == nil })
        _ = try wait("só as decisões da pessoa") {
            locate("process-timeline-event-agent") == nil && locate("process-timeline-event-exit") != nil ? true : nil
        }
        try press("process-timeline-mine")
        if agentEvents { _ = try wait("eventos do agente de volta") { locate("process-timeline-event-agent") } }
        try press("Mapa", didAct: { locate("process-map") != nil })
        print("Linha do tempo: encerramento e aprovação com origem, filtro das minhas decisões \(agentEvents ? "e eventos do agente" : "sem eventos do agente").")
        guard !FileManager.default.fileExists(atPath: constructionProbe.path) else {
            throw RegressionFailure(message: "O projeto encerrado iniciou Construction ao reabrir.")
        }
        try press("Reabrir fluxo")
        try press("Iniciar Construction")
        _ = try wait("Construction após autorização") { locate("Construction · Build and Test · Ready to proceed") }
        _ = try wait("Acompanhar sem unidades explica o Quadro") {
            locate("process-follow") != nil ? locate("process-follow-lens-reason-board") : nil
        }
        try press("Retomar etapa")
        _ = try wait("agente retoma o estado aprovado") { locate("Construção retomada após a revisão visual.") }
        print("Revisão visual: diagrama e fonte, três telas por links e teclado, ajustes, revisão alterada, aprovação única, queda ACP, auditoria e retomada.")

        try resize(try wait("janela restaurada para verificar a sidebar") { windows().first },
                   to: CGSize(width: 1200, height: 710))
        let options = "project-actions-\(projectID)"
        try press(options, didAct: { locate("Renomear projeto…") != nil })
        try press("Renomear projeto…", didAct: { locate("rename-project-name") != nil })
        try enter("Café renomeado", into: "rename-project-name")
        try press("Salvar nome", didAct: { locate("rename-project-name") == nil })
        _ = try wait("nome alterado no cadastro") {
            (try? sqlite("SELECT name FROM project_names WHERE id='\(projectID)';")) == "Café renomeado" ? true : nil
        }
        guard try sqlite("SELECT path FROM projects WHERE id='\(projectID)';") == custom.resolvingSymlinksInPath().path else {
            throw RegressionFailure(message: "Renomear alterou a pasta cadastrada.")
        }
        _ = try wait("sessão continua exibindo a resposta após renomear") { locate("Construção retomada após a revisão visual.") }
        try press(options, didAct: { locate("Arquivar projeto") != nil })
        try press("Arquivar projeto", didAct: { locate("Arquivados (1)") != nil })
        _ = try wait("projeto arquivado sai da lista ativa") {
            locate("project-\(projectID)") == nil ? locate("Arquivados (1)") : nil
        }
        try press("Arquivados (1)", didAct: { locate(options) != nil })
        try press(options, didAct: { locate("Restaurar projeto") != nil })
        try press("Restaurar projeto", didAct: { locate("project-\(projectID)") != nil })
        _ = try wait("restaurar devolve o mesmo projeto à lista") { locate("project-\(projectID)") }
        try press(options, didAct: { locate("Mover pasta para a Lixeira…") != nil })
        try press("Mover pasta para a Lixeira…", didAct: { locate("Cancelar") != nil })
        try press("Cancelar", didAct: { locate("Mover pasta para a Lixeira") == nil })
        guard try Data(contentsOf: notes) == updatedNotes else {
            throw RegressionFailure(message: "Cancelar o envio à Lixeira não preservou os arquivos.")
        }
        try press(options, didAct: { locate("Remover da lista…") != nil })
        try press("Remover da lista…", didAct: { locate("Cancelar") != nil })
        try press("Remover da lista", didAct: { locate("project-\(projectID)") == nil })
        _ = try wait("remoção oculta o projeto") { locate("project-\(projectID)") == nil ? true : nil }
        guard try sqlite("SELECT visibility FROM project_visibility WHERE id='\(projectID)';") == "removed",
              try Data(contentsOf: notes) == updatedNotes else {
            throw RegressionFailure(message: "Remover da lista alterou arquivos ou não persistiu a operação.")
        }
        print("Projetos: renomear sem interromper a sessão, arquivar e restaurar, cancelar Lixeira e remover preservando a pasta.")
        return
    }

    if workspaceRestore {
        try createFirstProject()
        _ = try wait("sessão principal disponível") { locate("Conversa pronta") }
        try press("workspace-tab-add", didAct: { locate("Codex") != nil })
        try press("Codex", didAct: { locate("Conversa com Codex: Nova conversa") != nil })
        _ = try wait("sessão auxiliar em foco e pronta") {
            guard let title = locate("Conversa com Codex: Nova conversa"),
                  attribute(title, kAXValueAttribute) as? String == "Conversa pronta" else { return nil as AXUIElement? }
            return title
        }
        let older = "CONTINUIDADE da consulta anterior"
        try enter(older, into: "chat-composer")
        try press("Enviar")
        do {
            _ = try wait("resposta da consulta anterior", seconds: 12) { locate("CONTINUIDADE_AX_OK") }
        } catch {
            let history = try? sqlite("SELECT agent, title, CAST(transcript AS TEXT) FROM chats")
            throw RegressionFailure(message: "\(error.localizedDescription)\n\(history ?? "")")
        }
        let touchDraft = "Rascunho preservado na consulta"
        try enter(touchDraft, into: "chat-composer")
        let assistantID = try wait("UUID e rascunho persistidos") {
            let id = try? sqlite("SELECT id FROM conversation_drafts WHERE CAST(draft AS TEXT)='\(touchDraft)'")
            return id.flatMap { $0.isEmpty ? nil : $0 }
        }

        try press("workspace-tab-main", didAct: { locate("Conversa com Kiro CLI: Nova conversa") != nil })
        _ = try wait("conversa principal em foco") { locate("Conversa com Kiro CLI: Nova conversa") }
        try press("Preparar projeto")
        _ = try wait("atividade mais recente no chat principal") { locate("Entradas criadas em meu-primeiro-projeto.") }
        let projectID = try sqlite("SELECT id FROM projects")
        let mainID = try sqlite("SELECT chat FROM project_chat_focus")
        guard mainID != assistantID, !mainID.isEmpty else {
            throw RegressionFailure(message: "O foco da conversa principal não foi persistido.")
        }
        try press(older)
        _ = try wait("foco salvo na conversa anterior") {
            (try? sqlite("SELECT chat FROM project_chat_focus")) == assistantID ? true : nil
        }
        try press("Novo projeto", didAct: { locate("new-project-name") != nil })
        try enter("Outro projeto", into: "new-project-name")
        try press("new-project-confirm", didAct: { locate("Conversa com Kiro CLI: Nova conversa") != nil })
        _ = try wait("segundo projeto com foco isolado") {
            (try? sqlite("SELECT count(*) FROM project_chat_focus")) == "2"
                && locate("Conversa com Kiro CLI: Nova conversa") != nil
                && locate("CONTINUIDADE_AX_OK") == nil ? true : nil
        }
        try press("project-\(projectID)", didAct: { locate("CONTINUIDADE_AX_OK") != nil })
        _ = try wait("retorno ao projeto A restaura o foco") { locate("CONTINUIDADE_AX_OK") }
        let hold = probe.appendingPathComponent("codex-hold-resume")
        try Data().write(to: hold)
        let previousPID = app.processIdentifier
        app.forceTerminate()
        app = try launch(onboarding: false, excluding: existing.union([previousPID]))
        element = AXUIElementCreateApplication(app.processIdentifier)
        _ = app.activate()
        _ = try wait("histórico da consulta mostrado durante a reconexão") {
            locate("CONTINUIDADE_AX_OK") != nil && locate("Retomando conversa…") != nil ? true : nil
        }
        _ = try wait("rascunho restaurado no compositor") {
            locate("chat-composer").flatMap { attribute($0, kAXValueAttribute) as? String == touchDraft ? $0 : nil }
        }
        guard try sqlite("SELECT chat FROM project_chat_focus WHERE id='\(projectID)'") == assistantID else {
            throw RegressionFailure(message: "O relançamento selecionou outra conversa.")
        }
        try FileManager.default.removeItem(at: hold)
        _ = try wait("Codex retomou a sessão existente") {
            FileManager.default.fileExists(atPath: probe.appendingPathComponent("codex-resumed").path)
                && locate("Conversa pronta") != nil ? true : nil
        }
        let turns = try String(contentsOf: probe.appendingPathComponent("codex-restore-turns"), encoding: .utf8)
        guard turns.split(separator: "\n").count == 1 else {
            throw RegressionFailure(message: "A restauração enviou um turno ao Codex.")
        }
        try press("Fechar \(older)", didAct: { locate(older) == nil })
        _ = try wait("fechamento aponta para a conversa principal") {
            (try? sqlite("SELECT chat FROM project_chat_focus WHERE id='\(projectID)'")) == mainID ? true : nil
        }
        let resumedPID = app.processIdentifier
        app.forceTerminate()
        app = try launch(onboarding: false, excluding: existing.union([previousPID, resumedPID]))
        element = AXUIElementCreateApplication(app.processIdentifier)
        _ = app.activate()
        _ = try wait("chat principal voltou sem a aba encerrada") {
            locate("Entradas criadas em meu-primeiro-projeto.") != nil && locate("Fechar \(older)") == nil ? true : nil
        }
        _ = try wait("Kiro retomou a sessão ACP") {
            FileManager.default.fileExists(atPath: probe.appendingPathComponent("project-loads").path) ? true : nil
        }
        try press("workspace-conversations", didAct: { locate("Conversas do projeto") != nil })
        _ = try wait("menu Conversas do projeto") { locate("Conversas do projeto") }
        try Data().write(to: probe.appendingPathComponent("codex-deny-resume"))
        do {
            try press("workspace-conversation-\(assistantID)", didAct: { locate("CONTINUIDADE_AX_OK") != nil })
        } catch {
            let rows = try? sqlite("SELECT id, title, agent FROM chats")
            let flags = [older, "Nenhuma conversa salva.", "Não foi possível acessar o histórico local."].map {
                "\($0) visível: \(locate($0) != nil)"
            }.joined(separator: "\n")
            throw RegressionFailure(message: "\(error.localizedDescription)\n\(flags)\n\(rows ?? "")")
        }
        _ = try wait("histórico reabriu a aba por escolha explícita") { locate("CONTINUIDADE_AX_OK") }
        _ = try wait("falha de retomada oferece nova conversa") { locate("Continuar em nova conversa") }
        try press("Continuar em nova conversa")
        _ = try wait("nova consulta aberta pela ação explícita") { locate("Conversa com Codex: Nova conversa") }
        guard try sqlite("SELECT title FROM chats WHERE id='\(assistantID)'") == older,
              try sqlite("SELECT chat FROM project_chat_focus WHERE id='\(projectID)'") != assistantID,
              try String(contentsOf: probe.appendingPathComponent("codex-restore-turns"), encoding: .utf8) == turns else {
            throw RegressionFailure(message: "A nova sessão substituiu o histórico anterior ou enviou uma mensagem.")
        }
        print("Reabertura: foco por projeto, rascunho durante reconexão, Codex e ACP retomados, aba fechada respeitada e recuperação explícita sem reenvios.")
        return
    }

    if identityAudit {
        try press("Começar Jornada")
        _ = try wait("Codex disponível") { locate("App Server verificado") }
        try press("Codex")
        try press("Usar agente")
        try press("Salvar preferência")
        try createFirstProject()
        _ = try wait("Codex como executor do projeto") { locate("Conversa com Codex: Nova conversa") }
        _ = try wait("Codex pronto para preparar o projeto") { locate("Conversa pronta") }
        try press("Preparar projeto")
        _ = try wait("primeiro artefato da preparação") { locate("Visão preparada pelo Codex.") }
        _ = try wait("visão publicada antes do ambiente") { locate("Falta preparar tech-env.md.") }
        guard locate("Revisar e iniciar Inception").flatMap({ attribute($0, kAXEnabledAttribute) as? Bool }) == false else {
            throw RegressionFailure(message: "A interface ofereceu confirmação antes de preparar os dois artefatos.")
        }
        let originalJourney = try sqlite("SELECT id FROM chats WHERE agent LIKE 'project:%:journey';")
        guard UUID(uuidString: originalJourney) != nil else {
            throw RegressionFailure(message: "A conversa principal não usa a identidade durável do projeto.")
        }
        let preparingPID = app.processIdentifier
        app.forceTerminate()
        app = try launch(onboarding: false, excluding: existing.union([preparingPID]))
        element = AXUIElementCreateApplication(app.processIdentifier)
        _ = app.activate()
        _ = try wait("retomada da primeira parte da preparação") { locate("Visão preparada pelo Codex.") }
        try enter("Vamos revisar apenas o ambiente técnico.", into: "chat-composer")
        try press("Enviar")
        _ = try wait("ambiente preparado em outro turno") { locate("Ambiente preparado pelo Codex.") }
        try press("Revisar e iniciar Inception")
        try press("confirm-preparation-start", didAct: { locate("confirm-preparation-start") == nil })
        _ = try wait("perguntas do AI-DLC abertas no Codex") { locate("workflow-option-A") }
        guard try sqlite("SELECT id FROM chats WHERE agent LIKE 'project:%:journey';") == originalJourney,
              try sqlite("""
                  SELECT count(*) FROM chats, json_each(CAST(transcript AS TEXT), '$.messages')
                  WHERE agent LIKE 'project:%:journey' AND instr(json_extract(value, '$.text'), 'Boas-vindas ao AI-DLC') > 0;
                  """) == "1" else {
            throw RegressionFailure(message: "Inception trocou a conversa principal ou repetiu sua apresentação.")
        }
        try press("workflow-option-A")
        try press("Revisar respostas")
        try press("Enviar respostas")
        _ = try wait("revisão aberta pelo Codex") { locate(requirementsReview) }
        let pendingPID = app.processIdentifier
        let promptsFile = probe.appendingPathComponent("codex-workflow-turns")
        let submittedBeforeReopening = try Data(contentsOf: promptsFile)
        app.forceTerminate()
        app = try launch(onboarding: false, excluding: existing.union([pendingPID]))
        element = AXUIElementCreateApplication(app.processIdentifier)
        _ = app.activate()
        _ = try wait("aprovação pendente preservada após relançar") {
            locate(requirementsReview) != nil && locate("Aprovar e continuar") != nil ? true : nil
        }
        guard try Data(contentsOf: promptsFile) == submittedBeforeReopening else {
            throw RegressionFailure(message: "O relançamento enviou comandos durante a revisão pendente.")
        }
        try press("Aprovar e continuar")
        do {
            _ = try wait("aprovação recebida no Codex") { locate("Aprovação recebida pelo Codex.") }
            _ = try wait("próximo passo depois da revisão") { locate("Retomar etapa") }
        } catch {
            let stateFile = projectRoot.appendingPathComponent("meu-primeiro-projeto/aidlc-docs/aidlc-state.md")
            let state = (try? String(contentsOf: stateFile, encoding: .utf8)) ?? "Estado indisponível"
            let prompts = (try? String(contentsOf: probe.appendingPathComponent("codex-workflow-turns"), encoding: .utf8)) ?? ""
            throw RegressionFailure(message: "\(error.localizedDescription)\n\(state)\n\(prompts)")
        }

        let previousPID = app.processIdentifier
        app.forceTerminate()
        app = try launch(onboarding: false, excluding: existing.union([previousPID]))
        element = AXUIElementCreateApplication(app.processIdentifier)
        _ = app.activate()
        // Between stages the center is Situar-se; resuming waits for the restored session.
        _ = try wait("Codex restaurado com a preferência salva") {
            locate("Retomar etapa").flatMap { attribute($0, kAXEnabledAttribute) as? Bool == true ? $0 : nil }
        }
        try press("Retomar etapa")
        _ = try wait("orientação do Codex na etapa existente") { locate("Etapa retomada pelo Codex.") }
        try press("workspace-tab-add", didAct: { locate("Kiro CLI") != nil })
        try press("Kiro CLI", didAct: { locate("Conversa com Kiro CLI: Nova conversa") != nil })
        _ = try wait("o mesmo próximo passo na aba do Kiro") { locate("Retomar etapa") }
        try press("workspace-tab-main", didAct: { locate("Etapa retomada pelo Codex.") != nil })
        _ = try wait("retorno à aba principal do Codex") { locate("Etapa retomada pelo Codex.") }
        print("Codex selecionado no setup executou o AI-DLC, compartilhou o andamento entre abas e retomou com a preferência salva.")
        return
    }

    if realWorkflow {
        let project = projectRoot.appendingPathComponent("meu-primeiro-projeto", isDirectory: true)
        func workspaceFile(_ path: String) -> String? {
            try? String(contentsOf: project.appendingPathComponent(path), encoding: .utf8)
        }
        func expectKiro(_ description: String, until predicate: () -> Bool) throws {
            var permits = 0
            let deadline = Date.now.addingTimeInterval(190)
            repeat {
                if predicate() { return }
                if let option = locate("chat-permission-allow_once"),
                   permits < 100, AXUIElementPerformAction(option, kAXPressAction as CFString) == .success {
                    permits += 1
                    Thread.sleep(forTimeInterval: 0.24)
                }
                Thread.sleep(forTimeInterval: 0.12)
            } while Date.now < deadline
            let status = locate("chat-session-status").flatMap { attribute($0, kAXValueAttribute) as? String }
                ?? "status indisponível"
            throw RegressionFailure(message: "Kiro real não concluiu \(description). Estado: \(status). Permissões atendidas: \(permits).")
        }
        try createFirstProject()
        try expectKiro("a abertura da sessão de preparação") { locate("Conversa pronta") != nil }
        try enter("Teste em pasta descartável. Use as duas skills de preparação. Confirmo esta visão. Um time interno precisa de uma CLI que imprima uma saudação em português e termine com código 0. Devemos decidir explicitamente na Análise de Requisitos entre 'Olá' e 'Olá, mundo' e se haverá um argumento opcional. Confirme essas duas decisões como pendentes. Ambiente confirmado, Go e biblioteca padrão, sem rede e sem dependências externas. Grave vision.md e tech-env.md e pare.", into: "chat-composer")
        pressReturn()
        try expectKiro("a preparação") {
            locate("Revisar e iniciar Inception") != nil && workspaceFile("vision.md") != nil && workspaceFile("tech-env.md") != nil
        }
        print("Kiro real no app escreveu as duas entradas.")
        try press("Revisar e iniciar Inception")
        try press("confirm-preparation-start", didAct: { locate("confirm-preparation-start") == nil })
        try expectKiro("a abertura das perguntas") { locate("workflow-option-A") != nil }
        let count = try wait("contagem de perguntas") { (1...50).first { locate("Pergunta 1 de \($0)") != nil } }
        for index in 0..<count {
            try press("workflow-option-A")
            if index + 1 < count { try press("Próxima") }
        }
        try press("Revisar respostas")
        try press("Enviar respostas")
        try expectKiro("a revisão de requisitos") { locate(requirementsReview) != nil }
        try press("process-review-open-tab")
        _ = try wait("requisitos em prévia") { locate("Ver fonte") }
        try press("workspace-tab-main")
        try press("Aprovar e continuar")
        let nextPlans = [
            "aidlc-docs/inception/plans/execution-plan.md",
            "aidlc-docs/inception/plans/story-generation-plan.md",
        ]
        try expectKiro("o registro de aprovação e a abertura da próxima etapa") {
            workspaceFile("aidlc-docs/audit.md")?.contains("Aprovo explicitamente os requisitos") == true
                && nextPlans.contains { workspaceFile($0) != nil }
                && locate(requirementsReview) == nil
        }
        print("Kiro real no app registrou a aprovação e produziu o plano da próxima etapa.")
        return
    }

    if workflow {
        try createFirstProject()
        let summary = { (path: String) in
            locate("preparation-summary-\(path)").flatMap { attribute($0, kAXValueAttribute) as? String }
        }
        _ = try wait("início da preparação indisponível sem os documentos") {
            locate("Revisar e iniciar Inception").flatMap { attribute($0, kAXEnabledAttribute) as? Bool == false ? $0 : nil }
        }
        _ = try wait("motivo na barra do Conversar") { locate("Falta preparar vision.md e tech-env.md.") }
        pressKey(20, modifiers: [.maskAlternate, .maskCommand])
        _ = try wait("documentos ausentes na lateral") {
            summary("vision.md") == "Ainda não criado." && summary("tech-env.md") == "Ainda não criado." ? true : nil
        }
        try press("Preparar projeto")
        _ = try wait("preparação concluída") { locate("Entradas criadas em meu-primeiro-projeto.") }
        _ = try wait("seções esperadas depois do turno") {
            [summary("vision.md"), summary("tech-env.md")].allSatisfy { $0?.hasPrefix("Falta") == true } ? true : nil
        }
        pressKey(20, modifiers: [.maskAlternate, .maskCommand])
        _ = try wait("lateral da preparação recolhida") { locate("preparation-panel") == nil ? true : nil }
        print("Conversar: barra com o motivo e documentos da preparação na lateral, ausentes e depois parciais.")
        if codexMode == "workflow-fixture" {
            try enter("Mostre um resumo detalhado da preparação.", into: "chat-composer")
            try press("Enviar")
            _ = try wait("fim da resposta longa de preparação") { locate("Detalhe 44 da preparação.") }
            if locate("Ir para o fim") != nil { try press("Ir para o fim") }
            _ = try wait("sugestão auxiliar após a resposta") { locate("chat-reply-suggestion") }
            let transcript = try wait("área de rolagem da conversa") { locate("chat-transcript") }
            func transcriptHeight() -> CGFloat? {
                guard let value = attribute(transcript, kAXSizeAttribute),
                      CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
                var size = CGSize.zero
                return AXValueGetValue(value as! AXValue, .cgSize, &size) ? size.height : nil
            }
            let heightAtBottom = try wait("altura da conversa com sugestões") { transcriptHeight() }
            let scrollBar = try wait("barra vertical da conversa no fim") {
                guard let value = attribute(transcript, kAXVerticalScrollBarAttribute) else { return nil as AXUIElement? }
                let bar = value as! AXUIElement
                return (attribute(bar, kAXValueAttribute) as? NSNumber)?.doubleValue ?? 0 > 0.9 ? bar : nil
            }
            guard AXUIElementSetAttributeValue(scrollBar, kAXValueAttribute as CFString, NSNumber(value: 0.3)) == .success else {
                throw RegressionFailure(message: "Não foi possível rolar para mensagens anteriores com sugestões visíveis.")
            }
            _ = try wait("Ir para o fim após rolar para mensagens anteriores") { locate("Ir para o fim") }
            guard let readingHeight = transcriptHeight(), abs(readingHeight - heightAtBottom) < 2,
                  let readingPosition = attribute(scrollBar, kAXValueAttribute) as? NSNumber,
                  readingPosition.doubleValue < 0.5 else {
                throw RegressionFailure(message: "As sugestões alteraram a altura da área de rolagem ou a posição de leitura.")
            }
            try press("Ir para o fim")
            _ = try wait("sugestões ao retornar ao fim da conversa") { locate("chat-reply-suggestion") }
            try enter("liste", into: "chat-composer")
            pressKey(124, modifiers: .maskCommand)
            pressKey(48)
            _ = try wait("Tab insere um rascunho editável") {
                locate("chat-composer").flatMap {
                    attribute($0, kAXValueAttribute) as? String == "liste os documentos de preparação criados." ? $0 : nil
                }
            }
            guard try sqlite("SELECT count(*) FROM chats WHERE instr(lower(CAST(transcript AS TEXT)), 'liste os documentos de preparação criados.') > 0;") == "0" else {
                throw RegressionFailure(message: "Aceitar a sugestão iniciou um turno.")
            }
            try enter("", into: "chat-composer")
        }
        let questionPath = "aidlc-docs/inception/requirements/requirement-verification-questions.md"
        let project = projectRoot.appendingPathComponent("meu-primeiro-projeto", isDirectory: true)
        let questions = project.appendingPathComponent(questionPath)
        let statePath = "aidlc-docs/aidlc-state.md"
        let stateFile = project.appendingPathComponent(statePath)
        let stateTab = "workspace-tab-file-\(statePath)"
        let renderedQuestion = "Qual é o público para relatorio.csv? Uso interno."
        let renderedOption = "Equipe interna"
        let renderedContext = "Contexto: Considere as exportações diárias."
        if codexMode == "workflow-fixture" {
            try Data().write(to: probe.appendingPathComponent("interrupt-first-questions"))
        }
        try press("Revisar e iniciar Inception")
        try press("confirm-preparation-start", didAct: { locate("confirm-preparation-start") == nil })
        if codexMode == "workflow-fixture" {
            _ = try wait("Preparar perguntas após a interrupção") { locate("Pedir ao agente para preparar as perguntas") }
            // The menu shortcut switches to the conversation as the selector does.
            pressKey(8, modifiers: [.maskAlternate, .maskCommand])
            _ = try wait("interrupção registrada na conversa") { locate("Sessão interrompida") }
            try press("Opções da conversa", didAct: { locate("Copiar diagnóstico") != nil })
            _ = try wait("copiar diagnóstico está disponível após interrupção") {
                locate("Copiar diagnóstico").flatMap { attribute($0, kAXEnabledAttribute) as? Bool == true ? $0 : nil }
            }
            pressKey(53)
            try press("Decisão")
            try press("Abrir estado do AI-DLC", didAct: { locate(stateTab) != nil })
            _ = try wait("andamento visível antes da publicação do Markdown") { locate("workflow-pending-state") }
            guard locate("Inception · Requirements Analysis · Perguntas a preparar") != nil,
                  locate("Tentar novamente") == nil else {
                throw RegressionFailure(message: "A aba de estado não mostrou a etapa pendente corretamente.")
            }
            guard !FileManager.default.fileExists(atPath: stateFile.path),
                  !FileManager.default.fileExists(atPath: questions.path) else {
                throw RegressionFailure(message: "Abrir o estado publicou documentos antes das perguntas.")
            }
            try press("workspace-tab-main")
            try press("Pedir ao agente para preparar as perguntas")
        }
        _ = try wait("pergunta inicial") { locate("Pergunta 1 de 2") }
        if codexMode == "workflow-fixture" {
            _ = try wait("cartão interpreta o Markdown do enunciado") { locate(renderedQuestion) }
            _ = try wait("cartão mostra o contexto da pergunta") { locate(renderedContext) }
            _ = try wait("cartão mostra o contexto após as alternativas") { locate("Observação: O formato pode mudar.") }
            _ = try wait("cartão interpreta o Markdown da alternativa") { locate(renderedOption) }
            try press("Contexto do documento")
            _ = try wait("cartão mostra o contexto geral do documento") { locate("O arquivo será usado pela operação.") }
            try press("Contexto do documento")
            try press(stateTab)
            _ = try wait("a mesma aba renderiza o Markdown publicado") { locate("Ver fonte") }
            guard FileManager.default.fileExists(atPath: stateFile.path), locate("workflow-pending-state") == nil else {
                throw RegressionFailure(message: "A aba não substituiu o andamento provisório pelo Markdown publicado.")
            }
            try press("workspace-tab-main")
        }
        let before = try Data(contentsOf: questions)
        if codexMode == "workflow-fixture" {
            guard locate("chat-composer") == nil else {
                throw RegressionFailure(message: "O modo Responder ofereceu o compositor do fluxo durante as perguntas.")
            }
            pressKey(20, modifiers: [.maskAlternate, .maskCommand])
            _ = try wait("consulta na lateral ao lado das perguntas") {
                locate("inspector-consultation-question") != nil ? locate("Pergunta 1 de 2") : nil
            }
            pressKey(20, modifiers: [.maskAlternate, .maskCommand])
            _ = try wait("lateral recolhida") { locate("inspector-consultation-question") == nil ? true : nil }
            guard try Data(contentsOf: questions) == before else {
                throw RegressionFailure(message: "A consulta alterou a revisão pendente.")
            }
            print("Responder: perguntas no centro, sem compositor do fluxo, e consulta na lateral.")
        }
        try press("Próxima")
        try press("workflow-option-X")
        let otherField = try wait("campo de Outro com foco") { locate("workflow-other") }
        _ = AXUIElementSetAttributeValue(otherField, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        pressKey(0)
        _ = try wait("letra digitada no campo de Outro") {
            locate("workflow-other").flatMap { attribute($0, kAXValueAttribute) as? String == "a" ? $0 : nil }
        }
        guard locate("workflow-option-X").flatMap({ attribute($0, kAXSelectedAttribute) as? Bool }) == true else {
            throw RegressionFailure(message: "Uma letra digitada em Outro escolheu outra alternativa.")
        }
        try enter("", into: "workflow-other")
        guard let incomplete = locate("Revisar respostas"),
              attribute(incomplete, kAXEnabledAttribute) as? Bool == false else {
            throw RegressionFailure(message: "O formulário aceitou uma resposta aberta em branco.")
        }
        try press("workflow-remaining")
        _ = try wait("retorna à primeira pergunta pendente") { locate("Pergunta 1 de 2") }
        pressKey(0)
        _ = try wait("tecla A escolhe a alternativa") {
            locate("workflow-option-A").flatMap { attribute($0, kAXSelectedAttribute) as? Bool == true ? $0 : nil }
        }
        _ = try sqlite("""
            UPDATE workflow_drafts SET payload=json_set(payload, '$.answers[' ||
                (SELECT key FROM json_each(payload, '$.answers') WHERE json_extract(value, '$.id') = '1') ||
                '].option', 'B') WHERE id LIKE 'questions:%';
            """)
        try press("Próxima")
        try press("workflow-option-X")
        try enter("CSV diário", into: "workflow-other")
        _ = try wait("as duas respostas de janelas diferentes permanecem no rascunho") {
            (try? sqlite("""
                SELECT json_extract(answer.value, '$.id') || '|' || json_extract(answer.value, '$.option') || '|' || json_extract(answer.value, '$.detail')
                FROM workflow_drafts, json_each(payload, '$.answers') AS answer
                WHERE workflow_drafts.id LIKE 'questions:%'
                ORDER BY json_extract(answer.value, '$.id');
                """)) == "1|B|\n2|X|CSV diário" ? true : nil
        }
        try press("Voltar")
        try press("workflow-option-A")
        try press("Próxima")
        func focusedProjectWindow() -> AXUIElement? {
            guard let value = attribute(element, kAXFocusedWindowAttribute),
                  CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
            return (value as! AXUIElement)
        }
        func focusProjectWindow(_ window: AXUIElement) throws {
            _ = app.activate()
            _ = AXUIElementPerformAction(window, kAXRaiseAction as CFString)
            _ = AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
            _ = try wait("foco transferido à janela de perguntas selecionada") {
                focusedProjectWindow().flatMap { CFEqual($0, window) ? $0 : nil }
            }
        }
        let firstWindow = try wait("janela original das perguntas") { focusedProjectWindow() }
        pressKey(45, modifiers: .maskCommand)
        let secondWindow = try wait("segunda janela das perguntas") {
            guard let window = focusedProjectWindow(), !CFEqual(window, firstWindow),
                  find("Pergunta 1 de 2", in: window) != nil else { return nil as AXUIElement? }
            return window
        }
        let alternative = try wait("alternativa na segunda janela") { find("workflow-option-B", in: secondWindow) }
        guard AXUIElementPerformAction(alternative, kAXPressAction as CFString) == .success else {
            throw RegressionFailure(message: "Não foi possível editar a resposta na segunda janela.")
        }
        _ = try wait("segunda janela persistiu a alternativa antes de trocar o foco") {
            (try? sqlite("""
                SELECT json_extract(value, '$.option')
                FROM workflow_drafts, json_each(payload, '$.answers')
                WHERE workflow_drafts.id LIKE 'questions:%' AND json_extract(value, '$.id')='1';
                """)) == "B" ? true : nil
        }
        try focusProjectWindow(firstWindow)
        _ = try wait("formulário atualizado ao retornar à janela original") {
            guard let window = focusedProjectWindow(), CFEqual(window, firstWindow),
                  find("Pergunta 2 de 2", in: window) != nil else { return nil as AXUIElement? }
            return find("O rascunho mudou em outra janela. Confira as respostas atualizadas.", in: window)
        }
        try press("Voltar")
        _ = try wait("alternativa salva na outra janela aparece selecionada") {
            find("workflow-option-B", in: firstWindow).flatMap {
                attribute($0, kAXSelectedAttribute) as? Bool == true ? $0 : nil
            }
        }
        pressKey(19, modifiers: [.maskAlternate, .maskCommand])
        try press("project-document-\(questionPath)")
        _ = try wait("primeira janela em um documento") { find("project-document-preview", in: firstWindow) }
        try focusProjectWindow(secondWindow)
        let original = try wait("escolha original na segunda janela") {
            guard let window = focusedProjectWindow(), CFEqual(window, secondWindow) else { return nil as AXUIElement? }
            return find("workflow-option-A", in: window)
        }
        guard AXUIElementPerformAction(original, kAXPressAction as CFString) == .success else {
            throw RegressionFailure(message: "Não foi possível restaurar a resposta pela segunda janela.")
        }
        pressKey(13, modifiers: .maskCommand)
        _ = try wait("só a janela original permanece") {
            guard let window = focusedProjectWindow(), CFEqual(window, firstWindow),
                  !children(element, kAXWindowsAttribute).contains(where: { CFEqual($0, secondWindow) }) else { return nil as AXUIElement? }
            return find("project-document-preview", in: window)
        }
        pressKey(18, modifiers: .maskCommand)
        _ = try wait("voltar do documento carrega a resposta atual") {
            find("workflow-option-A", in: firstWindow).flatMap {
                attribute($0, kAXSelectedAttribute) as? Bool == true ? $0 : nil
            }
        }
        try press("Próxima")
        guard try Data(contentsOf: questions) == before else {
            throw RegressionFailure(message: "O rascunho alterou as perguntas antes do envio.")
        }
        let legacyDrafts = try sqlite("""
            UPDATE workflow_drafts SET payload=json_remove(payload, '$.definitions', '$.notice') WHERE id LIKE 'questions:%';
            SELECT changes();
            """)
        guard legacyDrafts == "1" else {
            throw RegressionFailure(message: "O teste não conseguiu reproduzir o rascunho da versão anterior.")
        }
        var previousPID = app.processIdentifier
        app.forceTerminate()
        app = try launch(onboarding: false, excluding: existing.union([previousPID]))
        element = AXUIElementCreateApplication(app.processIdentifier)
        _ = app.activate()
        _ = try wait("perguntas retomadas a partir de um rascunho v0.1") { locate("Pergunta 1 de 2") }
        _ = try wait("revisão disponível em qualquer pergunta com o lote completo") {
            locate("Revisar respostas").flatMap { attribute($0, kAXEnabledAttribute) as? Bool == true ? $0 : nil }
        }
        try press("Próxima")
        _ = try wait("Outro restaurado") { locate("CSV diário") }
        try press("Revisar respostas")
        _ = try wait("revisão do lote") { locate("Revise suas respostas") }
        if codexMode == "workflow-fixture" {
            _ = try wait("revisão formata enunciado, contexto e resposta") {
                locate(renderedOption) != nil && locate(renderedContext) != nil ? locate(renderedQuestion) : nil
            }
        }
        pressKey(19, modifiers: [.maskAlternate, .maskCommand])
        try press("project-document-\(questionPath)")
        _ = try wait("perguntas abertas em outra aba") { locate("project-document-preview") }
        if codexMode == "workflow-fixture" {
            _ = try wait("o visualizador interpreta o mesmo Markdown") {
                locate(renderedQuestion)
            }
            print("Markdown das perguntas: enunciado, contexto e alternativas interpretados no cartão e na revisão.")
        }
        try press("workspace-pending-decision")
        _ = try wait("revisão preservada na volta à aba principal") { locate("Revise suas respostas") }
        try press("workflow-review-edit-1")
        _ = try wait("edição da primeira pergunta") { locate("Pergunta 1 de 2") }
        try press("Voltar à revisão")
        try press("workflow-review-edit-2")
        _ = try wait("edição pontual com resposta preservada") { locate("CSV diário") }
        try press("Voltar à revisão")
        _ = try sqlite("""
            UPDATE workflow_drafts SET payload=json_set(payload, '$.answers[' ||
                (SELECT key FROM json_each(payload, '$.answers') WHERE json_extract(value, '$.id') = '2') ||
                '].detail', 'CSV semanal') WHERE id LIKE 'questions:%';
            """)
        try press("Enviar respostas")
        _ = try wait("conflito reabre a edição sem enviar") {
            locate("O rascunho mudou em outra janela. Confira as respostas atualizadas.")
        }
        guard try Data(contentsOf: questions) == before else {
            throw RegressionFailure(message: "Uma revisão desatualizada gravou as respostas.")
        }
        _ = try wait("resposta atualizada de outra janela") { locate("CSV semanal") }
        try enter("CSV diário", into: "workflow-other")
        try press("Revisar respostas")
        try press("Enviar respostas")
        _ = try wait("queda do ACP depois da gravação") {
            FileManager.default.fileExists(atPath: probe.appendingPathComponent("notice-disconnected").path)
                ? locate("Retomar com respostas salvas") : nil
        }
        guard try String(contentsOf: questions, encoding: .utf8).contains("[Answer]: X - CSV diário") else {
            throw RegressionFailure(message: "A queda do ACP descartou respostas já gravadas.")
        }
        _ = try wait("sessão pronta para retomar pelas respostas gravadas") {
            guard let confirm = locate("Retomar com respostas salvas"), attribute(confirm, kAXEnabledAttribute) as? Bool == true else { return nil as AXUIElement? }
            return confirm
        }
        try press("Retomar com respostas salvas")
        _ = try wait("revisão formal") { locate(requirementsReview) }
        let saved = try String(contentsOf: questions, encoding: .utf8)
        guard saved == String(decoding: before, as: UTF8.self)
            .replacingOccurrences(of: "[Answer]:\n\n", with: "[Answer]: A\n\n")
            .replacingOccurrences(of: "[Answer]:\n", with: "[Answer]: X - CSV diário\n") else {
            throw RegressionFailure(message: "A gravação modificou mais do que os campos de resposta.")
        }
        try press("process-review-open-tab")
        _ = try wait("prévia Markdown de requisitos") { locate("Ver fonte") }
        try press("Fixar prévia")
        try press("workspace-tab-main")
        try press("review-comment-start", didAct: { locate("review-comment-blocks") != nil })
        try press("review-comment-block-1")
        try enter("Inclua o formato do arquivo.", into: "review-comment-body")
        try press("review-comment-add", didAct: { locate("review-comment-blocks") == nil })
        _ = try wait("comentário ancorado no rascunho") { locate("1 comentário entra no pedido de ajustes.") }
        try press("Pedir ajustes")
        try enter("Confirme que a exportação funciona sem rede.", into: "workflow-review-changes")
        try press("Enviar pedido de ajustes")
        _ = try wait("pedido de ajuste respondido") { locate("Confirmei a exportação sem rede. Os requisitos permanecem em revisão.") }
        guard locate("1 comentário entra no pedido de ajustes.") == nil else {
            throw RegressionFailure(message: "Os comentários enviados continuaram no rascunho.")
        }
        try press("Aprovar e continuar")
        _ = try wait("próxima etapa") {
            locate("Inception · Workflow Planning · Ready to proceed")
        }
        let audit = try String(contentsOf: project.appendingPathComponent("aidlc-docs/audit.md"), encoding: .utf8)
        guard audit.contains("**User Response**: Solicito ajustes"), audit.contains("**User Response**: Aprovo explicitamente") else {
            throw RegressionFailure(message: "O ajuste ou a aprovação não foi registrado na auditoria.")
        }
        try """
            # Diagramas da fixture

            ```mermaid
            flowchart TD
                WD["Workspace Detection<br/><b>COMPLETED</b>"] --> RA["Requirements Analysis<br/><b>EXECUTE</b>"]
            ```

            ```mermaid
            flowchart TD
              A --> ((
            ```
            """.write(to: project.appendingPathComponent("aidlc-docs/inception/diagramas-da-fixture.md"), atomically: true, encoding: .utf8)
        if locate("Arquivos") == nil { try press("project-documents-toggle") }
        try press("Arquivos")
        try press("project-folder-aidlc-docs")
        try press("project-folder-aidlc-docs/inception")
        try press("project-document-aidlc-docs/inception/diagramas-da-fixture.md", didAct: { locate("mermaid-diagram") != nil })
        _ = try wait("diagrama Mermaid desenhado no documento") { locate("mermaid-enlarge") }
        _ = try wait("diagrama inválido mostrado com a fonte e o motivo") {
            locate("mermaid-error") != nil && locate("mermaid-source") != nil ? true : nil
        }
        try press("mermaid-enlarge", didAct: { locate("Fechar") != nil })
        _ = try wait("diagrama ampliado") { locate("Fechar") }
        try press("Fechar", didAct: { locate("Fechar") == nil })
        print("Mermaid: diagrama desenhado no documento, ampliação e erro de sintaxe com a fonte.")
        try press("project-folder-aidlc-docs/inception/0-relatorios", didAct: { locate("Recolher 0-relatorios") != nil })
        try press("project-document-aidlc-docs/inception/0-relatorios/0-relatorio.html", didAct: { locate("Relatório local da fixture") != nil })
        _ = try wait("HTML local renderizado") { locate("Relatório local da fixture") }
        guard locate("SCRIPT EXECUTADO") == nil, locate("CSS FORA DO RELATÓRIO") == nil else {
            throw RegressionFailure(message: "O relatório executou script ou carregou CSS acima da pasta do relatório.")
        }
        try press("workspace-tab-main")
        let window = try wait("janela do projeto") { windows().first }
        try resize(window, to: CGSize(width: 460, height: 560))
        try press("project-documents-toggle")
        _ = try wait("fluxo em janela estreita") { locate("Inception · Workflow Planning · Ready to proceed") }
        previousPID = app.processIdentifier
        app.forceTerminate()
        app = try launch(onboarding: false, excluding: existing.union([previousPID]))
        element = AXUIElementCreateApplication(app.processIdentifier)
        _ = app.activate()
        _ = try wait("etapa restaurada após relançar") { locate("Inception · Workflow Planning · Ready to proceed") }
        let unitsPath = "aidlc-docs/inception/plans/unit-of-work-plan.md"
        let units = project.appendingPathComponent(unitsPath)
        let statusFile = project.appendingPathComponent("aidlc-docs/aidlc-state.md")
        let previousStatus = try Data(contentsOf: statusFile)
        try """
            # AI-DLC State Tracking

            ## Current Status
            - **Lifecycle Phase**: CONSTRUCTION
            - **Current Stage**: Build and Test
            - **Status**: Ready to proceed

            """.write(to: statusFile, atomically: true, encoding: .utf8)
        try press("Atualizar andamento")
        _ = try wait("a edição externa não avançou o projeto") {
            locate("O arquivo de andamento diverge do ponto confirmado pelo Harness. Confira as alterações antes de continuar.")
        }
        try press("workflow-accept-progress", didAct: { locate("confirm-accept-progress") != nil })
        try press("Agora não", didAct: { locate("confirm-accept-progress") == nil })
        try previousStatus.write(to: statusFile, options: .atomic)
        try press("Atualizar andamento")
        _ = try wait("andamento confirmado de volta") { locate("Retomar etapa") }
        // A harmless external edit is accepted through the bar, without creating approvals.
        func workflowDecisions(_ filter: String = "kind <> 'accept-progress'") throws -> String {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
            process.arguments = [project.appendingPathComponent(".aidlc-interface/workflow.sqlite3").path, ".timeout 1000",
                                 "SELECT count(*) FROM decisions WHERE \(filter);"]
            let output = Pipe()
            process.standardOutput = output
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let decisionsBefore = try workflowDecisions()
        try (String(decoding: previousStatus, as: UTF8.self) + "\n<!-- nota externa -->\n").write(to: statusFile, atomically: true, encoding: .utf8)
        try press("Atualizar andamento")
        try press("workflow-accept-progress", didAct: { locate("confirm-accept-progress") != nil })
        try press("confirm-accept-progress", didAct: { locate("confirm-accept-progress") == nil })
        _ = try wait("andamento aceito") {
            locate("O arquivo de andamento diverge do ponto confirmado pelo Harness. Confira as alterações antes de continuar.") == nil
                ? locate("Retomar etapa") : nil
        }
        guard try workflowDecisions() == decisionsBefore, !decisionsBefore.isEmpty,
              try workflowDecisions("kind = 'accept-progress'") == "1" else {
            throw RegressionFailure(message: "Aceitar o andamento criou uma aprovação.")
        }
        try press("Retomar etapa")
        _ = try wait("perguntas de unidades publicadas") { locate("Como organizar a implementação?") }
        let unitsPlan = try String(contentsOf: units, encoding: .utf8)
        _ = try wait("pergunta do plano de unidades") { locate("Como organizar a implementação?") }
        guard locate("Aprovar e continuar") == nil,
              locate("Revisar respostas").flatMap({ attribute($0, kAXEnabledAttribute) as? Bool }) == false else {
            throw RegressionFailure(message: "O formulário do plano herdou respostas ou ofereceu aprovação.")
        }
        try press("workflow-option-B")
        let expandedPlan = unitsPlan + """

            ## Question 2
            Quando compartilhar o resultado?

            A) Ao concluir cada unidade
            B) Ao concluir toda a entrega
            X) Outro

            [Answer]:

            """
        previousPID = app.processIdentifier
        app.forceTerminate()
        try expandedPlan.write(to: units, atomically: true, encoding: .utf8)
        app = try launch(onboarding: false, excluding: existing.union([previousPID]))
        element = AXUIElementCreateApplication(app.processIdentifier)
        _ = app.activate()
        _ = try wait("resposta persistida depois de relançar com questão nova") { locate("1 de 2 respondidas") }
        try press("Próxima")
        _ = try wait("questão nova no plano de unidades") { locate("Quando compartilhar o resultado?") }
        try press("workflow-option-A")
        try press("Revisar respostas")
        try press("Enviar respostas")
        _ = try wait("aviso referente ao plano certo") { locate("Respostas das unidades recebidas. Aguardo a revisão formal.") }
        _ = try wait("revisão formal das unidades em separado") { locate("Revisar unidades") }
        let expectedPlan = expandedPlan.replacingOccurrences(of: "[Answer]:\n\n", with: "[Answer]: B\n\n")
            .replacingOccurrences(of: "[Answer]:\n", with: "[Answer]: A\n")
        guard try String(contentsOf: units, encoding: .utf8) == expectedPlan,
              try String(contentsOf: questions, encoding: .utf8) == saved else {
            throw RegressionFailure(message: "A resposta às unidades modificou bytes fora do campo do plano ativo.")
        }
        print("AI-DLC fixture: preparação, rascunho, retomada, revisão explícita, artefatos, auditoria e perguntas de unidades.")
        return
    }

    if let codexMode {
        let fixture = codexMode == "codex-fixture"
        try press("Começar Jornada")
        _ = try wait("App Server detectado") { locate("App Server verificado") }
        try press("Codex")
        try press("Usar agente")
        try press("Começar conversa")
        try press("Chat livre", didAct: { locate("Conversa pronta") != nil })
        _ = try wait("sessão Codex") { locate("Conversa pronta") }
        let chatWindow = try wait("janela do chat Codex") { windows().first }
        func windowSize(_ window: AXUIElement) -> CGSize? {
            guard let value = attribute(window, kAXSizeAttribute), CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
            var size = CGSize.zero
            return AXValueGetValue(value as! AXValue, .cgSize, &size) ? size : nil
        }
        let screenSize = try wait("dimensões da janela do chat em tela ampla") { windowSize(chatWindow) }
        func verifyExpandedImage() throws {
            let image = try wait("imagem ampliada") { locate("Imagem gerada ampliada") }
            guard let window = attribute(image, kAXWindowAttribute), CFGetTypeID(window) == AXUIElementGetTypeID(),
                  let size = windowSize(window as! AXUIElement), size.width >= 0.86 * screenSize.width,
                  size.height >= 0.86 * screenSize.height, size.width <= screenSize.width, size.height <= screenSize.height else {
                throw RegressionFailure(message: "A janela da imagem não ocupa quase toda a área útil do monitor.")
            }
        }
        let request = fixture ? "Gere um PNG" : "Gere um PNG quadrado simples com um círculo azul sobre fundo branco. Use a ferramenta nativa image_gen, sem scripts, sem SVG, e responda ao final apenas IMAGEM_AX_OK."
        try enter(request, into: "chat-composer")
        pressReturn()
        if fixture {
            let collapsed = try wait("trilha recolhida enquanto o Codex trabalha") { locate("chat-activity-details") }
            _ = try wait("contador na trilha do turno") { locate("chat-activity-elapsed") }
            guard attribute(collapsed, kAXValueAttribute) as? String == "Recolhida",
                  locate("chat-tool-command") == nil, locate("Preparando o PNG.") == nil,
                  locate("chat-session-status") == nil else {
                throw RegressionFailure(message: "O turno mostrou comandos ou duplicou o progresso junto ao compositor.")
            }
            let ring = try wait("90% de ocupação na conversa Codex") {
                locate("chat-context-usage").flatMap { (attribute($0, kAXValueAttribute) as? String) == "90%, uso alto" ? $0 : nil }
            }
            guard attribute(ring, kAXEnabledAttribute) as? Bool == true else {
                throw RegressionFailure(message: "A janela de contexto ficou indisponível durante uma resposta.")
            }
            try press("chat-context-usage", didAct: { locate("chat-context-tokens") != nil })
            _ = try wait("detalhe da janela de contexto") { locate("chat-context-tokens") }
            pressKey(53)
            try press("chat-activity-details", didAct: { locate("chat-tool-command") != nil })
            _ = try wait("comentário público enquanto ocorre") { locate("Preparando o PNG.") }
            _ = try wait("comando marcado como concluído enquanto o turno continua") {
                locate("chat-tool-command").flatMap {
                    attribute($0, kAXValueAttribute) as? String == "Concluído" ? $0 : nil
                }
            }
            try press("chat-tool-command", didAct: { locate("fixture concluído") != nil })
            _ = try wait("saída dentro do comando") { locate("fixture concluído") }
            try press("chat-tool-command", didAct: { locate("fixture concluído") == nil })
            try Data().write(to: probe.appendingPathComponent("codex-release-image"))
            _ = try wait("prévia na operação durante a geração") { locate("chat-artifact-operation-open") }
            guard locate("chat-artifact-open") == nil else {
                throw RegressionFailure(message: "A imagem apareceu na resposta antes do encerramento do turno.")
            }
            try press("chat-artifact-operation-open", didAct: { locate("Imagem gerada ampliada") != nil })
            try verifyExpandedImage()
            try Data().write(to: probe.appendingPathComponent("codex-release-final"))
            _ = try wait("imagem associada à resposta salva") {
                (try? sqlite("SELECT json_array_length(CAST(transcript AS TEXT),'$.messages[1].artifacts') FROM chats WHERE agent='codex';")) == "1" ? true : nil
            }
            _ = try wait("prévia preservada depois que a imagem mudou de posição") { locate("Imagem gerada ampliada") }
            try press("Fechar", didAct: { locate("Imagem gerada ampliada") == nil })
        }
        _ = try wait("prévia gerada na resposta", seconds: fixture ? 20 : 210) { locate("chat-artifact-open") }
        _ = try wait("resposta final após a imagem", seconds: 60) { locate("IMAGEM_AX_OK") }
        if fixture {
            guard locate("chat-artifact-operation-open") == nil, locate("chat-activity-elapsed") == nil else {
                throw RegressionFailure(message: "O turno concluído manteve o contador ativo ou repetiu a imagem.")
            }
            _ = try wait("trilha aberta pela pessoa continua visível ao concluir") { locate("chat-tool-command") }
            try press("chat-activity-details", didAct: { locate("chat-tool-command") == nil })
            _ = try wait("comando desaparece ao recolher a trilha") { locate("chat-tool-command") == nil ? true : nil }
            try press("chat-activity-details", didAct: { locate("chat-tool-command") != nil })
            _ = try wait("atividade pode ser reaberta") { locate("chat-tool-command") }
        }
        if fixture { try resize(chatWindow, to: CGSize(width: 620, height: 560)) }
        try press("chat-artifact-open", didAct: { locate("Imagem gerada ampliada") != nil })
        try verifyExpandedImage()
        for down in [true, false] {
            CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: down)?.postToPid(app.processIdentifier)
        }
        _ = try wait("imagem fechada com Esc") { locate("Imagem gerada ampliada") == nil ? true : nil }
        if fixture {
            try press("chat-session-options", didAct: { locate("chat-model-search") != nil })
            try enter("contexto estendido", into: "chat-model-search")
            let longModel = try wait("nome longo encontrado no seletor") { locate("chat-model-long-name") }
            guard let rawSize = attribute(longModel, kAXSizeAttribute), CFGetTypeID(rawSize) == AXValueGetTypeID() else {
                throw RegressionFailure(message: "Não foi possível medir a linha de modelo.")
            }
            var size = CGSize.zero
            guard AXValueGetValue(rawSize as! AXValue, .cgSize, &size), size.height > 33 else {
                throw RegressionFailure(message: "O seletor não abriu espaço vertical para o nome longo.")
            }
            try enter("Raciocínio", into: "chat-model-search")
            _ = try wait("modelo da segunda página encontrado na busca") { locate("Codex Raciocínio") }
            pressReturn()
            _ = try wait("seleção pelo teclado confirmada sem fechar opções") { locate("Seleção pronta para o próximo turno.") }
            _ = try wait("seletor aberto e novo esforço disponível") { locate("Alto") }
            _ = try wait("velocidade anunciada pelo modelo") { locate("chat-response-speed") }
            pressKey(53)
            _ = try wait("medição do modelo anterior invalidada") { locate("chat-context-usage") == nil ? true : nil }
        }
        try enter("Sem ferramentas, responda apenas CONTINUIDADE_AX_OK", into: "chat-composer")
        pressReturn()
        _ = try wait("segundo turno na mesma conversa", seconds: 75) { locate("CONTINUIDADE_AX_OK") }
        if fixture {
            _ = try wait("ocupação após o fim do turno") {
                locate("chat-context-usage").flatMap { (attribute($0, kAXValueAttribute) as? String) == "40%" ? $0 : nil }
            }
        }
        let identity = try sqlite("SELECT json_extract(CAST(transcript AS TEXT),'$.resumeID') FROM chats WHERE agent='codex';")
        let path = try sqlite("SELECT json_extract(CAST(transcript AS TEXT),'$.messages[1].artifacts[0].path') FROM chats WHERE agent='codex';")
        let artifact = URL(fileURLWithPath: path)
        let png = try Data(contentsOf: artifact)
        let digest = SHA256.hash(data: png).map { String(format: "%02x", $0) }.joined()
        guard identity.hasPrefix("codex-app-server:"), digest == artifact.deletingPathExtension().lastPathComponent,
              png.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) else {
            throw RegressionFailure(message: "O histórico não aponta para um PNG válido da sessão Codex.")
        }
        print("Codex \(codexMode): trilha, PNG ampliado, resposta e segundo turno. \(png.count) bytes SHA-256 \(digest)")
        if fixture {
            let source = try String(contentsOf: probe.appendingPathComponent("codex-workspace"), encoding: .utf8)
            try FileManager.default.removeItem(at: URL(fileURLWithPath: source).appendingPathComponent("fixture.png"))
        }
        let pid = app.processIdentifier
        app.forceTerminate()
        _ = try wait("fechamento do teste Codex") { kill(pid, 0) == -1 && errno == ESRCH ? true : nil }
        app = try launch(onboarding: false, excluding: existing.union([pid]))
        element = AXUIElementCreateApplication(app.processIdentifier)
        _ = app.activate()
        if (try? wait("chat livre", seconds: 3) { locate("Histórico de conversas") }) == nil {
            try press("Chat livre", didAct: { locate("Histórico de conversas") != nil })
        }
        if locate("chat-artifact-open") == nil {
            _ = try wait("nova sessão pronta após relançar") { locate("Conversa pronta") }
            try press("Histórico de conversas", didAct: {
                (try? wait("popover do histórico", seconds: 3) { locate("Conversas de Codex") }) != nil
            })
            try press(String(request.prefix(64)), didAct: { locate("Retomar") != nil })
        }
        _ = try wait("imagem persistida após relançar") { locate("chat-artifact-open") }
        print("Codex \(codexMode): imagem reaberta após relançar")
        try press("Retomar", didAct: {
            (try? wait("retomada solicitada", seconds: 3) { locate("Conversa pronta") ?? locate("Retomando conversa…") }) != nil
        })
        _ = try wait("sessão original retomada") { locate("Conversa pronta") }
        if fixture {
            _ = try wait("ocupação retomada com a mesma fronteira") {
                locate("chat-context-usage").flatMap { (attribute($0, kAXValueAttribute) as? String) == "40%" ? $0 : nil }
            }
        }
        try enter("Sem ferramentas, responda apenas RETOMADA_AX_OK", into: "chat-composer")
        pressReturn()
        _ = try wait("turno após retomar", seconds: 70) { locate("RETOMADA_AX_OK") }
        if fixture && !FileManager.default.fileExists(atPath: probe.appendingPathComponent("codex-resumed").path) {
            throw RegressionFailure(message: "O fixture não recebeu thread/resume.")
        }
        let resumedIdentity = try sqlite("SELECT json_extract(CAST(transcript AS TEXT),'$.resumeID') FROM chats WHERE agent='codex';")
        guard resumedIdentity == identity else {
            throw RegressionFailure(message: "O Codex abriu outro contexto ao retomar a conversa.")
        }
        print("Codex \(codexMode): novo turno com o mesmo ID de sessão")
        if fixture {
            try enter("Exercite uma pergunta nativa", into: "chat-composer")
            pressReturn()
            _ = try wait("pergunta nativa do Codex") { locate("chat-question-review") }
            let customField = "chat-question-field-format"
            let otherOption = "chat-question-other-format"
            guard locate(customField) == nil else {
                throw RegressionFailure(message: "O campo personalizado apareceu antes de selecionar Outro.")
            }
            try enter("Inclua o resumo", into: "chat-question-field-notes")
            try press(otherOption, didAct: { locate(customField) != nil })
            _ = try wait("foco no campo Outro") {
                locate(customField).flatMap { attribute($0, kAXFocusedAttribute) as? Bool == true ? $0 : nil }
            }
            guard let review = locate("chat-question-review"), attribute(review, kAXEnabledAttribute) as? Bool == false else {
                throw RegressionFailure(message: "O formato Outro vazio habilitou a revisão.")
            }
            try enter("Resumo em tópicos", into: customField)
            try press("Relatório curto", didAct: { locate(customField) == nil })
            try press(otherOption, didAct: { locate(customField) != nil })
            _ = try wait("rascunho preservado ao voltar para Outro") {
                locate(customField).flatMap { attribute($0, kAXValueAttribute) as? String == "Resumo em tópicos" ? $0 : nil }
            }
            try press("chat-question-review", didAct: { locate("chat-question-submit") != nil })
            try press("chat-question-submit", didAct: { locate("chat-question-submit") == nil })
            _ = try wait("resultado após a resposta à pergunta nativa") { locate("PERGUNTA_NATIVA_AX_OK") }
            let delivered = try String(contentsOf: probe.appendingPathComponent("native-question-response"), encoding: .utf8)
            let stored = try sqlite("SELECT state FROM native_question_receipts;")
            guard delivered == "1", stored == "written" else {
                throw RegressionFailure(message: "A pergunta não gravou exatamente uma entrega no canal nativo.")
            }
            print("Codex fixture: opção Outro com foco e rascunho preservado, revisão e recibo único no histórico.")
        }
        return
    }

    let keyField = "elevenlabs-key"
    _ = try wait("sondagens ACP iniciadas antes de Começar Jornada") {
        FileManager.default.fileExists(atPath: kiroChecks.path) &&
            FileManager.default.fileExists(atPath: slowAgentStarted.path) ? true : nil
    }
    try press("Começar Jornada")
    try press("Kiro CLI")
    _ = try wait("Kiro simulado detectado") { locate("kiro-cli 1.0.0") }
    let agentWindow = try wait("janela da seleção") { windows().first }
    try resize(agentWindow, to: CGSize(width: 900, height: 650))
    _ = try wait("cards em duas colunas") {
        guard let left = position(of: "Claude Code"), let right = position(of: "Codex") else { return nil as Bool? }
        return right.x > left.x + 100 && abs(left.y - right.y) < 4 ? true : nil
    }
    try resize(agentWindow, to: CGSize(width: 460, height: 560))
    _ = try wait("cards em uma coluna com ação disponível") {
        guard let top = position(of: "Claude Code"), let bottom = position(of: "Codex"),
              let action = locate("Usar agente"), attribute(action, kAXEnabledAttribute) as? Bool == true else { return nil as Bool? }
        return abs(top.x - bottom.x) < 4 && bottom.y > top.y + 50 ? true : nil
    }
    try resize(agentWindow, to: CGSize(width: 900, height: 650))
    print("Seletor passa de duas colunas para uma e mantém a ação disponível")
    try press("Usar agente")
    _ = try wait("Kiro selecionável antes de o Antigravity terminar") { locate("Tudo pronto para conversar") }
    try Data().write(to: slowAgentReleased)
    print("Descoberta pré-carregada e agente pronto selecionável enquanto outro está pendente")
    try press("Personalizar")
    if locate("Remover chave") != nil { try press("Remover chave") }
    _ = try wait("campo de chave") { locate(keyField) }

    try press("Começar conversa")
    _ = try wait("criação direta do primeiro projeto") { locate("Criar meu primeiro projeto") }
    try press("Chat livre", didAct: { locate("Conversa pronta") != nil })
    _ = try wait("chat sem a ElevenLabs") { locate("Conversa pronta") }
    guard locate("Falar") == nil else {
        throw RegressionFailure(message: "O chat de texto exibiu o controle de voz antes de cadastrar a chave.")
    }
    print("Chat de texto disponível sem ElevenLabs")
    try enter("/pl", into: "chat-composer")
    _ = try wait("comando disponível antes de dispensar") { locate("chat-command-plan") }
    pressKey(53)
    _ = try wait("Escape preserva o texto e oculta a sugestão") {
        guard locate("chat-command-plan") == nil, let editor = locate("chat-composer"),
              attribute(editor, kAXValueAttribute) as? String == "/pl" else { return nil as AXUIElement? }
        return editor
    }
    try enter("/p", into: "chat-composer")
    _ = try wait("comandos disponíveis após nova edição") {
        locate("chat-command-plan") != nil ? locate("chat-command-plan-release") : nil
    }

    func moveComposerCursorToEnd(of prefix: String) throws {
        let editor = try wait("editor com o prefixo \(prefix)") {
            locate("chat-composer").flatMap { attribute($0, kAXValueAttribute) as? String == prefix ? $0 : nil }
        }
        var end = CFRange(location: prefix.utf16.count, length: 0)
        guard let range = AXValueCreate(.cfRange, &end),
              AXUIElementSetAttributeValue(editor, kAXSelectedTextRangeAttribute as CFString, range) == .success else {
            throw RegressionFailure(message: "Não foi possível posicionar o cursor no fim de \(prefix).")
        }
    }
    try moveComposerCursorToEnd(of: "/p")
    pressKey(125)
    pressReturn()
    do {
        _ = try wait("seta seleciona outro comando para completar com Return", seconds: 5) {
            locate("chat-composer").flatMap { (attribute($0, kAXValueAttribute) as? String) == "/plan-release " ? $0 : nil }
        }
    } catch {
        let draft = locate("chat-composer").flatMap { attribute($0, kAXValueAttribute) as? String }
        throw RegressionFailure(message: "Sugerir /plan-release e completar com Return gerou o rascunho \(String(reflecting: draft)).")
    }

    func undoComposerEdit(restoring prefix: String, after edit: String) throws {
        let editor = try wait("editor disponível para desfazer \(edit)") { locate("chat-composer") }
        guard AXUIElementSetAttributeValue(editor, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success else {
            throw RegressionFailure(message: "Não foi possível focar o editor para desfazer \(edit).")
        }
        _ = try wait("editor focado antes de desfazer \(edit)") {
            attribute(editor, kAXFocusedAttribute) as? Bool == true ? editor : nil
        }
        let undo = try wait("Desfazer disponível no menu de edição", seconds: 5) {
            guard let menuBar = attribute(element, kAXMenuBarAttribute),
                  CFGetTypeID(menuBar) == AXUIElementGetTypeID() else { return nil as AXUIElement? }
            let menuItems = children(menuBar as! AXUIElement).flatMap { children($0) }.flatMap { children($0) }
            return menuItems.first {
                (attribute($0, kAXMenuItemCmdCharAttribute) as? String)?.lowercased() == "z" &&
                    (attribute($0, kAXMenuItemCmdModifiersAttribute) as? NSNumber)?.intValue == 0 &&
                    attribute($0, kAXEnabledAttribute) as? Bool == true
            }
        }
        guard AXUIElementPerformAction(undo, kAXPressAction as CFString) == .success else {
            throw RegressionFailure(message: "Não foi possível desfazer \(edit) pelo menu de edição.")
        }
        do {
            _ = try wait("desfazer restaura o prefixo após \(edit)", seconds: 5) {
                attribute(editor, kAXValueAttribute) as? String == prefix ? editor : nil
            }
        } catch {
            let value = attribute(editor, kAXValueAttribute) as? String
            throw RegressionFailure(message: "Rascunho após desfazer \(edit): \(String(reflecting: value)), esperado \(prefix).")
        }
    }
    try undoComposerEdit(restoring: "/p", after: "Return")
    pressKey(48)
    _ = try wait("Tab completa comando sem enviar") {
        locate("chat-composer").flatMap { (attribute($0, kAXValueAttribute) as? String) == "/plan " ? $0 : nil }
    }
    try undoComposerEdit(restoring: "/p", after: "Tab")
    try moveComposerCursorToEnd(of: "/p")
    pressKey(37)
    _ = try wait("prefixo digitado antes do clique") {
        locate("chat-composer").flatMap { (attribute($0, kAXValueAttribute) as? String) == "/pl" ? $0 : nil }
    }
    try press("chat-command-plan", didAct: {
        (try? wait("comando preenchido") {
            locate("chat-composer").flatMap { (attribute($0, kAXValueAttribute) as? String) == "/plan " ? $0 : nil }
        }) != nil
    })
    _ = try wait("comando preenchido") {
        locate("chat-composer").flatMap { (attribute($0, kAXValueAttribute) as? String) == "/plan " ? $0 : nil }
    }
    _ = try wait("foco volta ao compositor após clicar na sugestão") {
        locate("chat-composer").flatMap { attribute($0, kAXFocusedAttribute) as? Bool == true ? $0 : nil }
    }
    try undoComposerEdit(restoring: "/pl", after: "clicar na sugestão")
    try enter("", into: "chat-composer")

    let checkCount = (try String(contentsOf: kiroChecks, encoding: .utf8)).split(separator: "\n").count
    try press("Configurar agente", didAct: { locate("kiro-cli 1.0.0") != nil })
    _ = try wait("status de Kiro mantido no retorno ao seletor") { locate("kiro-cli 1.0.0") }
    try press("Usar agente")
    guard (try String(contentsOf: kiroChecks, encoding: .utf8)).split(separator: "\n").count == checkCount else {
        throw RegressionFailure(message: "O retorno ao seletor reiniciou uma verificação já concluída.")
    }
    try press("Personalizar")
    try enter("fixture-local-key", into: keyField)
    try press("Conectar ElevenLabs")
    _ = try wait("chave cadastrada") { locate("Chave cadastrada") }

    try press("Testar conversando") {
        (try? wait("modal de voz") { locate("Teste de voz") }) != nil
    }
    _ = try wait("modal de voz") { locate("Teste de voz") }
    _ = try wait("microfone disponível com o agente conectado") {
        locate("Falar").flatMap { attribute($0, kAXEnabledAttribute) as? Bool == true ? $0 : nil }
    }

    try enter("Primeira pergunta ao fixture", into: "chat-composer")
    pressReturn(shift: true)
    _ = try wait("Shift+Enter acrescenta uma linha") {
        locate("chat-composer").flatMap { field in
            (attribute(field, kAXValueAttribute) as? String)?.contains("\n") == true ? field : nil
        }
    }
    try enter("Primeira pergunta ao fixture\nSegunda linha", into: "chat-composer")
    pressReturn()
    _ = try wait("primeira resposta ACP") { locate("Resposta do fixture 1") }

    try press("Fechar")
    try press("Começar conversa")
    _ = try wait("primeira resposta preservada") { locate("Resposta do fixture 1") }
    try enter("Segunda pergunta ao fixture", into: "chat-composer")
    try press("Enviar")
    _ = try wait("aprovação pendente") { locate("Permitir esta ação?") }
    _ = try wait("sessão exibe espera pela permissão") { locate("Sua aprovação é necessária") }
    _ = try wait("a decisão para pedidos futuros está em menu") { locate("Pedidos futuros…") }
    guard locate("Permitir também as próximas") == nil, locate("Recusar esta ação") != nil,
          locate("Cancelar pedido") != nil else {
        throw RegressionFailure(message: "A decisão para uma ação e a permissão para ações futuras perderam sua distinção.")
    }
    try press("Permitir uma vez", didAct: {
        (try? wait("aprovação aplicada") { locate("Resposta do fixture 2") }) != nil
    })
    _ = try wait("segunda resposta na mesma sessão ACP") { locate("Resposta do fixture 2") }
    print("Modal e chat preservam a sessão ACP em dois turnos de texto com fixture")

    try enter("Envie uma resposta longa e formatada", into: "chat-composer")
    try press("Enviar")
    let scrollBar = try wait("barra vertical do transcript") {
        guard let area = locate("chat-transcript"),
              let scrollBar = attribute(area, kAXVerticalScrollBarAttribute) else { return nil as AXUIElement? }
        let bar = scrollBar as! AXUIElement
        return (attribute(bar, kAXValueAttribute) as? NSNumber)?.doubleValue ?? 0 > 0.6 ? bar : nil
    }
    guard AXUIElementSetAttributeValue(scrollBar, kAXValueAttribute as CFString, NSNumber(value: 0.12)) == .success else {
        throw RegressionFailure(message: "Não foi possível mover a barra do transcript.")
    }
    _ = try wait("Ir para o fim quando a leitura está acima") { locate("Ir para o fim") }
    _ = try wait("fim do streaming do fixture") { locate("Fim da resposta longa.") }
    guard let fraction = attribute(scrollBar, kAXValueAttribute) as? NSNumber,
          fraction.doubleValue < 0.5, locate("Ir para o fim") != nil else {
        throw RegressionFailure(message: "Novo fragmento moveu a posição de leitura para o fim.")
    }
    try press("Ir para o fim") {
        (try? wait("retorno ao fim") {
            guard let value = attribute(scrollBar, kAXValueAttribute) as? NSNumber else { return nil as Bool? }
            return value.doubleValue > 0.9 ? true : nil
        }) == true
    }
    _ = try wait("fim da resposta longa") { locate("Fim da resposta longa.") }
    _ = try wait("ação de copiar código") { locate("Copiar código") }
    print("Compositor multilinha, Markdown e posição de leitura confirmados")

    let mainWindow = try wait("janela da conversa") { children(element, kAXWindowsAttribute).first }
    try resize(mainWindow, to: CGSize(width: 460, height: 560))
    for label in ["Configurar agente", "chat-transcript", "chat-composer", "Falar"] {
        _ = try wait("\(label) na janela compacta") { locate(label) }
    }
    print("Cabeçalho, transcript, compositor e microfone disponíveis em janela compacta")

    try enter("Cancele este turno", into: "chat-composer")
    try press("Enviar")
    _ = try wait("resposta parcial durante o turno") { locate("Resposta parcial antes de parar.") }
    try enter("Mensagem guardada durante a resposta", into: "chat-composer")
    pressReturn()
    _ = try wait("mensagem aguardando na fila") { locate("Remover da fila") }
    try press("Remover da fila", didAct: {
        (try? wait("mensagem removida da fila") {
            locate("Mensagem guardada durante a resposta") == nil ? true : nil
        }) == true
    })
    try press("Parar resposta", didAct: {
        (try? wait("cancelamento aplicado") { locate("Resposta interrompida.") }) != nil
    })
    _ = try wait("cancelamento confirmado pelo agente") { locate("Resposta interrompida.") }

    try enter("Simule uma queda após o primeiro fragmento", into: "chat-composer")
    try press("Enviar")
    _ = try wait("reconexão disponível após a queda") { locate("Reconectar") }
    _ = try wait("trecho preservado após a queda") { locate("Resposta parcial antes da desconexão.") }
    try press("Reconectar")
    _ = try wait("sessão aberta novamente") { locate("Conversa pronta") }
    _ = try wait("aviso de nova sessão") { locate("Nova sessão. O agente começa sem o contexto anterior.") }
    guard locate("Resposta parcial antes da desconexão.") != nil else {
        throw RegressionFailure(message: "A reconexão apagou o trecho da resposta anterior.")
    }
    print("Resposta parcial e aviso de novo contexto preservados na reconexão")

    try press("Nova conversa", didAct: {
        (try? wait("nova sessão aberta") {
            locate("Conversa pronta") != nil && locate("Resposta do fixture 2") == nil ? true : nil
        }) == true
    })
    _ = try wait("nova sessão após limpar a conversa") { locate("Conversa pronta") }
    try press("Histórico de conversas", didAct: {
        (try? wait("menu de histórico") { locate("Conversas de Kiro CLI") }) != nil
    })
    try press("Primeira pergunta ao fixture Segunda linha", didAct: {
        (try? wait("histórico reaberto") { locate("Histórico local. Reconecte para abrir uma nova sessão.") }) != nil
    })
    _ = try wait("histórico reaberto") { locate("Histórico local. Reconecte para abrir uma nova sessão.") }
    if let area = locate("chat-transcript"), let vertical = attribute(area, kAXVerticalScrollBarAttribute) {
        // Earlier messages may be outside the lazy list's viewport after restoring a long chat.
        let bar = vertical as! AXUIElement
        _ = AXUIElementSetAttributeValue(bar, kAXValueAttribute as CFString, NSNumber(value: 0))
    }
    _ = try wait("resposta anterior restaurada") { locate("Resposta do fixture 2") }
    print("Aprovação e cancelamento reais no ACP simulado e histórico reaberto")

    try press("Configurar agente", didAct: { locate("kiro-cli 1.0.0") != nil })
    try press("Usar agente")
    try press("Personalizar")
    guard locate("Voz verificada") == nil else {
        throw RegressionFailure(message: "Turnos de texto marcaram a voz como verificada.")
    }
    try press("Remover chave")
    _ = try wait("campo de chave após remoção") { locate(keyField) }
    print("Cadastro e remoção da chave de teste confirmados")

    try press("Começar conversa")
    var wide = CGSize(width: 960, height: 680)
    guard let wideValue = AXValueCreate(.cgSize, &wide),
          AXUIElementSetAttributeValue(mainWindow, kAXSizeAttribute as CFString, wideValue) == .success else {
        throw RegressionFailure(message: "Não foi possível abrir a sidebar de projetos.")
    }
    try press("Criar meu primeiro projeto", didAct: { locate("Não foi possível abrir o projeto") != nil })
    _ = try wait("falha de criação recuperável") { locate("Não foi possível abrir o projeto") }
    try press("OK", didAct: { locate("Criar meu primeiro projeto") != nil })
    guard try sqlite("SELECT count(*) FROM projects") == "0" else {
        throw RegressionFailure(message: "Uma falha de criação deixou um projeto no catálogo.")
    }
    try FileManager.default.removeItem(at: unavailableProjectRoot)
    try FileManager.default.createDirectory(at: existingFolder, withIntermediateDirectories: true)
    let existingVision = existingFolder.appendingPathComponent("vision.md")
    try Data("Dados da pasta existente".utf8).write(to: existingVision)
    try press("Criar meu primeiro projeto", didAct: { locate("Começar preparação") != nil })
    _ = try wait("recursos locais e registro do projeto criado") {
        FileManager.default.fileExists(atPath: first.appendingPathComponent(".aidlc-interface/skills/tech-env/SKILL.md").path)
            && (try? sqlite("SELECT count(*) FROM projects")) == "1" ? true : nil
    }
    guard try sqlite("SELECT count(*) FROM projects") == "1",
          try String(contentsOf: existingVision, encoding: .utf8) == "Dados da pasta existente" else {
        throw RegressionFailure(message: "A criação duplicou o registro ou alterou a pasta existente.")
    }
    let firstID = try sqlite("SELECT id FROM projects")
    try press("Começar preparação")
    _ = try wait("documentos de preparação no primeiro projeto") { locate("Entradas criadas em \(first.lastPathComponent).") }
    _ = try wait("visão e ambiente gravados") {
        ["vision.md", "tech-env.md"].allSatisfy { FileManager.default.fileExists(atPath: first.appendingPathComponent($0).path) }
            ? true : nil
    }
    try chooseExistingFolder()
    _ = try wait("pasta existente registrada") { locate("Preparar projeto") }
    guard try sqlite("SELECT count(*) FROM projects") == "2" else {
        throw RegressionFailure(message: "O seletor não registrou exatamente a segunda pasta.")
    }
    guard locate("Entradas criadas em \(first.lastPathComponent).") == nil else {
        throw RegressionFailure(message: "A conversa do primeiro projeto apareceu no segundo.")
    }
    try press("project-\(firstID)")
    try press("Abrir preparação")
    _ = try wait("histórico e sessão ACP retomados em A") {
        locate("Entradas criadas em \(first.lastPathComponent).") != nil &&
            (try? String(contentsOf: probe.appendingPathComponent("project-loads"), encoding: .utf8))
            .map { $0.contains("\(first.lastPathComponent) aidlc-preparacao-v1") } == true ? true : nil
    }
    try press("Chat livre")
    try press("project-\(firstID)")
    try press("Abrir execução v1")
    try press("Iniciar AI-DLC v1")
    _ = try wait("turno de execução em andamento") { locate("Preparando a revisão dos requisitos.") }
    try enter("Aprovo os requisitos da fixture", into: "chat-composer")
    pressReturn()
    _ = try wait("decisão pendente na fila") { locate("Remover da fila") }
    try Data().write(to: probe.appendingPathComponent("review-release"))
    _ = try wait("andamento AI-DLC na interface") { locate("Inception · Requirements Analysis · Awaiting approval") }
    _ = try wait("envio manual disponível após a revisão") { locate("Enviar a próxima mensagem") }
    let yaml = try String(contentsOf: first.appendingPathComponent(".aidlc-interface/state.yaml"), encoding: .utf8)
    guard yaml.contains("phase: \"inception\""),
          !FileManager.default.fileExists(atPath: second.appendingPathComponent(".aidlc-interface/state.yaml").path) else {
        throw RegressionFailure(message: "O estado AI-DLC foi gravado no projeto errado.")
    }
    try press("Enviar a próxima mensagem")
    _ = try wait("nova fase após decisão explícita") { locate("Construction · Build and Test · Ready to proceed") }
    print("Criação direta, seletor nativo, revisão explícita e atualização do andamento verificadas")
    let firstPID = app.processIdentifier
    app.forceTerminate()
    _ = try wait("fechamento do app de teste") { kill(firstPID, 0) == -1 && errno == ESRCH ? true : nil }
    app = try launch(onboarding: false, excluding: existing.union([firstPID]))
    element = AXUIElementCreateApplication(app.processIdentifier)
    _ = app.activate()
    _ = try wait("retomada do projeto e perfil depois de relançar") {
        let loads = try? String(contentsOf: probe.appendingPathComponent("project-loads"), encoding: .utf8)
        return locate("A resposta explícita foi recebida.") != nil
            && loads?.contains("\(first.lastPathComponent) aidlc-execucao-v1") == true ? true : nil
    }
    print("Retomada do projeto e do perfil preservada após relançar")
}

do {
    guard (3...4).contains(CommandLine.arguments.count) else {
        throw RegressionFailure(message: "Execute com verify-onboarding.sh.")
    }
    try verify(appPath: CommandLine.arguments[1], fixturePath: CommandLine.arguments[2], codexMode: CommandLine.arguments.dropFirst(3).first)
} catch {
    FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
    exit(1)
}
