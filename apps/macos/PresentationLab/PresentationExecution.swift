import AppKit
import ApplicationServices
import CryptoKit
import Darwin
import ImageIO
import SwiftUI
import WebKit

@MainActor
enum PresentationExecution {
    struct Profile: Codable, Equatable {
        let scenario: String
        let width: Int
        let theme: String
        var filename: String { "\(scenario)-\(width)-\(theme).png" }
        var dark: Bool { theme == "dark" }
    }

    struct Capture: Codable {
        let profile: Profile
        let inputSHA256: String
        let heightPoints: Int
        let widthPixels: Int
        let heightPixels: Int
        let scale: Double
        let file: String
        let effects: [LabIntents.Entry]
    }

    struct RunReport: Encodable {
        let version = 1
        let runID: String
        let command: String
        let reproduction: String
        let revision: String?
        let dirtyTree: Bool?
        let xcode: String?
        let status: String
        let os: String
        let architecture: String
        let locale = "pt_BR"
        let timeZone = "UTC"
        let font = "macOS system font"
        let durationMilliseconds: Double
        let cases: [String]
        let captures: [Capture]
        let diagnostic: String?
    }

    private struct ReviewedReference: Decodable {
        let profile: Profile
        let os: String
        let architecture: String
        let xcode: String
        let scale: Double
        let pngSHA256: String
        let reviewedBy: String
    }

    private static var architecture: String {
        #if arch(arm64)
        "arm64"
        #else
        "x86_64"
        #endif
    }

    struct Failure: LocalizedError {
        let reason: String
        let code: Int32
        var errorDescription: String? { reason }

        static func input(_ reason: String) -> Failure { .init(reason: reason, code: 2) }
        static func regression(_ reason: String) -> Failure { .init(reason: reason, code: 1) }
        static func environment(_ reason: String) -> Failure { .init(reason: reason, code: 3) }
        static func timeout(_ reason: String) -> Failure { .init(reason: reason, code: 4) }
    }

    private static let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    private static let executions = root.appendingPathComponent(".build/presentation", isDirectory: true)
    private static let references = root.appendingPathComponent("apps/macos/tests/Presentation/References", isDirectory: true)
    private static let maxCaptureCount = 32
    private static let maxRenderingProfiles = 128
    private static let maxPixels = 8_000_000
    private static let maxRunBytes = 64 * 1024 * 1024
    private static let suites = ["core", "rendering", "visual", "interaction", "replay", "performance"]

    struct Options {
        let positional: [String]
        let values: [String: String]
        let json: Bool

        init(_ args: [String], flags: Set<String>, maxPositionals: Int) throws {
            guard args.count <= 16, args.allSatisfy({ $0.utf8.count <= 128 }) else {
                throw Failure.input("Too many arguments or an oversized argument")
            }
            var values: [String: String] = [:]
            var positional: [String] = []
            var json = false
            var index = 0
            while index < args.count {
                let arg = args[index]
                index += 1
                if arg == "--json" {
                    guard !json else { throw Failure.input("Duplicate --json") }
                    json = true
                } else if arg.hasPrefix("--") {
                    guard flags.contains(arg), values[arg] == nil, args.indices.contains(index),
                          !args[index].hasPrefix("--") else { throw Failure.input("Invalid option: \(arg)") }
                    values[arg] = args[index]
                    index += 1
                } else {
                    positional.append(arg)
                }
            }
            guard positional.count <= maxPositionals else { throw Failure.input("Unexpected positional argument") }
            self.positional = positional
            self.values = values
            self.json = json
        }
    }

    static func previewProfile(_ args: [String]) throws -> Profile {
        let options = try Options(args, flags: ["--width", "--theme"], maxPositionals: 1)
        let (cases, profiles) = try prepare(options, defaultID: "markdown.code-long", defaultTheme: "light", defaultWidth: 340)
        guard cases.count == 1, profiles.count == 1 else { throw Failure.input("Preview requires one scenario and profile") }
        return profiles[0]
    }

    static func run(_ args: [String]) -> Int32 {
        do {
            switch args.first {
            case "list":
                let options = try Options(Array(args.dropFirst()), flags: [], maxPositionals: 1)
                let cases = try select(options.positional.first)
                if options.json { try printJSON(cases) }
                else { for item in cases { print("\(item.id)\t\(item.title)") } }
            case "capture":
                let options = try Options(Array(args.dropFirst()), flags: ["--width", "--theme"], maxPositionals: 1)
                let (cases, profiles) = try prepare(options, defaultID: "markdown", defaultTheme: "both")
                return try report("capture", cases: cases, json: options.json) { directory, output in
                    try captureProfiles(profiles, cases: cases, in: directory, output: &output)
                }
            case "replay":
                let options = try Options(Array(args.dropFirst()), flags: ["--step"], maxPositionals: 1)
                guard options.positional.first == nil ||
                    ["transcript.interrupted", "connection-interrupted"].contains(options.positional[0]) else {
                    throw Failure.input("No replay for \(options.positional[0])")
                }
                let countText = options.values["--step"] ?? String(PresentationReplay.steps.count)
                guard let count = Int(countText), (0...PresentationReplay.steps.count).contains(count) else {
                    throw Failure.input("Invalid replay step")
                }
                let frames = try PresentationReplay.run(to: count).frames
                if options.json { try printJSON(frames) }
                else { for frame in frames { print("\(frame.step) · \(frame.connection) · \(frame.writes) write(s)") } }
            case "test":
                var arguments = Array(args.dropFirst())
                if let visual = arguments.firstIndex(of: "--visual") {
                    arguments.replaceSubrange(visual...visual, with: ["--suite", "visual"])
                }
                let options = try Options(arguments, flags: ["--suite", "--width", "--theme"], maxPositionals: 1)
                return try test(options)
            case "diff":
                let options = try Options(Array(args.dropFirst()), flags: ["--width", "--theme"], maxPositionals: 3)
                return try diff(options)
            case "help", "--help":
                print("""
                aidlc-ui list [scenario|family] [--json]
                aidlc-ui preview [scenario] [--width 340|680] [--theme light|dark]
                aidlc-ui capture [scenario|family] [--width 340|680] [--theme light|dark|both] [--json]
                aidlc-ui replay [transcript.interrupted] [--step 0…8] [--json]
                aidlc-ui test --suite \(suites.joined(separator: "|")) [scenario|family] [--json]
                aidlc-ui diff <reference-run|baseline> <candidate-run> <scenario> [--width 340|680] [--theme light|dark] [--json]
                """)
            default: throw Failure.input("Unknown command. Run scripts/aidlc-ui help.")
            }
            return 0
        } catch {
            let failure = error as? Failure
            if args.contains("--json") {
                try? printJSON(["status": "error", "diagnostic": error.localizedDescription])
            } else {
                FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
            }
            return failure?.code ?? 1
        }
    }

    static func select(_ filter: String?) throws -> [PresentationScenario] {
        do { return try PresentationScenario.select(filter) }
        catch { throw Failure.input(error.localizedDescription) }
    }

    static func prepare(_ options: Options, defaultID: String?, defaultTheme: String, defaultWidth: Int? = nil,
                        maxProfiles: Int = maxCaptureCount)
        throws -> ([PresentationScenario], [Profile]) {
        let cases = try select(options.positional.first ?? defaultID)
        let theme = options.values["--theme"] ?? defaultTheme
        guard ["light", "dark", "both"].contains(theme) else { throw Failure.input("Invalid theme: \(theme)") }
        let themes = theme == "both" ? ["light", "dark"] : [theme]
        var width = defaultWidth
        if let value = options.values["--width"] {
            guard let parsed = Int(value), (300...960).contains(parsed) else { throw Failure.input("Invalid width: \(value)") }
            width = parsed
        }
        let profiles = try cases.flatMap { item in
            if let width, !item.widths.contains(width) {
                throw Failure.input("Width \(width) is unavailable for \(item.id)")
            }
            return (width.map { [$0] } ?? item.widths).flatMap { points in
                themes.map { Profile(scenario: item.id, width: points, theme: $0) }
            }
        }
        guard profiles.count <= maxProfiles else {
            throw Failure.input("Choose a narrower filter (maximum \(maxProfiles) profiles per run)")
        }
        return (cases, profiles)
    }

    private static func test(_ options: Options) throws -> Int32 {
        guard let suite = options.values["--suite"], suites.contains(suite) else {
            throw Failure.input("Choose a suite: \(suites.joined(separator: ", "))")
        }
        let supported = switch suite {
        case "replay": "transcript.interrupted"
        case "performance": "transcript.composed"
        case "visual": "markdown.code-long"
        default: "markdown"
        }
        let cases: [PresentationScenario]
        let profiles: [Profile]
        if suite == "rendering" || suite == "visual" {
            (cases, profiles) = try prepare(options, defaultID: suite == "rendering" ? nil : supported,
                                            defaultTheme: "both",
                                            maxProfiles: suite == "rendering" ? maxRenderingProfiles : maxCaptureCount)
        } else if suite == "interaction" {
            cases = try select(options.positional.first).filter { $0.interaction != nil }
            guard !cases.isEmpty else { throw Failure.input("The selection has no interaction checks") }
            profiles = []
        } else {
            cases = try select(options.positional.first ?? supported)
            profiles = []
        }
        if suite == "core", cases.contains(where: { $0.surface != .markdown }) {
            throw Failure.input("Core currently covers the Markdown family")
        }
        if ["replay", "performance"].contains(suite), cases.map(\.id) != [supported] {
            throw Failure.input("The \(suite) suite covers \(supported)")
        }
        return try report("test --suite \(suite)", cases: cases, json: options.json) { directory, output in
            switch suite {
            case "core":
                try cases.forEach(PresentationCoreChecks.verify)
            case "replay":
                try writeJSON(PresentationReplay.verify(), to: directory.appendingPathComponent("replay.json"))
            case "rendering":
                try captureProfiles(profiles, cases: cases, in: directory, output: &output)
            case "visual":
                try captureProfiles(profiles, cases: cases, in: directory, output: &output)
                for candidate in output {
                    let reference = try reviewedReference(for: candidate)
                    try compare(reference: reference, candidate: directory.appendingPathComponent(candidate.file),
                                result: directory.appendingPathComponent("diff-" + candidate.file))
                }
            case "interaction":
                for scenario in cases {
                    switch scenario.interaction {
                    case .composer: try verifyComposerInteraction(scenario)
                    case .question: try verifyQuestionInteraction(scenario)
                    case .toolApp: try verifyToolAppInteraction()
                    case nil: throw Failure.input("No interaction check for \(scenario.id)")
                    }
                }
            case "performance":
                try writeJSON(measureStreaming(), to: directory.appendingPathComponent("performance.json"))
            default: break
            }
        }
    }

    private static func report(_ command: String, cases: [PresentationScenario], json: Bool,
                               execute: (URL, inout [Capture]) throws -> Void) throws -> Int32 {
        let id = UUID().uuidString.lowercased()
        let directory = executions.appendingPathComponent(id, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let clock = ContinuousClock()
        let start = clock.now
        var captures: [Capture] = []
        var error: Error?
        do { try execute(directory, &captures) } catch let executionError { error = executionError }
        let elapsed = start.duration(to: clock.now).components
        let ms = Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15
        let code = error.map { ($0 as? Failure)?.code ?? 1 } ?? 0
        let status = [0: "passed", 1: "regression", 2: "invalid", 3: "infrastructure", 4: "timeout"][Int(code)] ?? "error"
        let env = ProcessInfo.processInfo.environment
        let reproduction = (["scripts/aidlc-ui"] + CommandLine.arguments.dropFirst()).map { argument in
            "'" + argument.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
        }.joined(separator: " ")
        let result = RunReport(runID: id, command: command, reproduction: reproduction,
                               revision: env["AIDLC_LAB_REVISION"], dirtyTree: env["AIDLC_LAB_DIRTY"].map { $0 == "1" },
                               xcode: env["AIDLC_LAB_XCODE"]?.trimmingCharacters(in: .whitespacesAndNewlines), status: status,
                               os: ProcessInfo.processInfo.operatingSystemVersionString, architecture: architecture,
                               durationMilliseconds: ms, cases: cases.map(\.id), captures: captures,
                               diagnostic: error?.localizedDescription)
        let manifest = directory.appendingPathComponent("result.json")
        try writeJSON(result, to: manifest)
        if json { try printJSON(result) }
        else {
            print("\(result.status) · \(result.cases.count) scenario(s) · \(result.captures.count) capture(s)")
            if let diagnostic = result.diagnostic { print(diagnostic) }
            print(".build/presentation/\(id)/result.json")
        }
        return code
    }

    private static func graphicalApplication(_ policy: NSApplication.ActivationPolicy) throws -> NSApplication {
        guard CGSessionCopyCurrentDictionary() != nil, !NSScreen.screens.isEmpty else {
            throw Failure.environment("A logged-in macOS graphical session is required")
        }
        let app = NSApplication.shared
        guard app.setActivationPolicy(policy) else { throw Failure.environment("Cannot prepare AppKit") }
        app.finishLaunching()
        return app
    }

    private static func captureProfiles(_ profiles: [Profile], cases: [PresentationScenario], in directory: URL,
                                        output: inout [Capture]) throws {
        _ = try graphicalApplication(.prohibited)
        let deadline = ContinuousClock.now + .seconds(20)
        var totalBytes = 0
        let byID = Dictionary(uniqueKeysWithValues: cases.map { ($0.id, $0) })
        for profile in profiles {
            guard ContinuousClock.now < deadline else { throw Failure.timeout("Capture timed out at \(profile.filename)") }
            guard let scenario = byID[profile.scenario] else { throw Failure.input("Unknown profile") }
            try PresentationCoreChecks.verify(scenario)
            let (capture, png) = try capture(profile, scenario: scenario)
            totalBytes += png.count
            guard totalBytes <= maxRunBytes else { throw Failure.environment("Capture output exceeded 64 MiB") }
            try png.write(to: directory.appendingPathComponent(profile.filename), options: .atomic)
            output.append(capture)
        }
    }

    private static func capture(_ profile: Profile, scenario: PresentationScenario) throws -> (Capture, Data) {
        let input: Data
        if scenario.id == "question.codex-fixture" {
            guard let contract = LabCodexQuestionContract.shared else {
                throw Failure.environment("Codex question contract is missing or invalid")
            }
            input = try jsonData(contract.request)
        } else {
            input = Data(scenario.source.utf8)
        }
        let intents = LabIntents()
        let host = NSHostingView(rootView: LabSurface(scenario: scenario, source: scenario.source, dark: profile.dark,
                                                      intents: intents)
            .frame(width: CGFloat(profile.width))
            .fixedSize(horizontal: false, vertical: true)
            .transaction { $0.disablesAnimations = true })
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: profile.width, height: 400),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.appearance = NSAppearance(named: profile.dark ? .darkAqua : .aqua)
        host.appearance = window.appearance
        window.contentView = host
        var stability = PresentationLayoutStability()
        var stable = false
        for _ in 0..<40 {
            let size = host.fittingSize
            guard size.width == CGFloat(profile.width), (1...1600).contains(size.height) else {
                throw Failure.regression("\(profile.filename): invalid size \(size)")
            }
            // AppKit applies integral content heights to this window, including on a Retina display.
            let requested = PresentationLayoutStability.windowSize(for: size)
            window.setContentSize(requested)
            host.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02))
            stable = stability.observe(requested: requested, actual: host.bounds.size)
            if stable { break }
        }
        guard stable else { throw Failure.timeout("\(profile.filename): layout did not stabilize") }
        let pixels = host.bounds.width * host.bounds.height * pow(window.backingScaleFactor, 2)
        guard pixels <= CGFloat(maxPixels), let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
            throw Failure.environment("\(profile.filename): cannot allocate capture")
        }
        host.cacheDisplay(in: host.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else {
            throw Failure.environment("\(profile.filename): PNG encoding failed")
        }
        if let expected = scenario.expectedCode {
            let views = descendants(of: host)
            if scenario.id == "markdown.code-long" {
                let scrollers = views.compactMap { $0 as? NSScrollView }
                guard scrollers.contains(where: { scroll in
                    guard let document = scroll.documentView else { return false }
                    return scroll.documentVisibleRect.width > 0 && document.frame.width > scroll.contentSize.width
                }) else { throw Failure.regression("\(profile.filename): long code has no horizontal scroll range") }
            }
            let buttons = views.compactMap { $0 as? NSButton }
            guard buttons.count == 1, let button = buttons.first, button.isEnabled else {
                throw Failure.regression("\(profile.filename): expected one enabled Copy code button, found \(buttons.count)")
            }
            guard intents.entries.isEmpty else {
                throw Failure.regression("\(profile.filename): render emitted an action before a click")
            }
            button.performClick(nil)
            guard intents.entries.count == 1, intents.entries.first?.kind == "copy", intents.entries.first?.value == expected else {
                throw Failure.regression("\(profile.filename): copied code differs from the expected bytes")
            }
        }
        let hash = SHA256.hash(data: input).map { String(format: "%02x", $0) }.joined()
        return (.init(profile: profile, inputSHA256: hash, heightPoints: Int(host.bounds.height),
                      widthPixels: rep.pixelsWide, heightPixels: rep.pixelsHigh, scale: window.backingScaleFactor,
                      file: profile.filename, effects: intents.entries), png)
    }

    private static func descendants(of view: NSView) -> [NSView] {
        var stack = [view]
        var views: [NSView] = []
        while let current = stack.popLast(), views.count < 512 {
            views.append(current)
            stack.append(contentsOf: current.subviews)
        }
        return views
    }

    private static func verifyComposerInteraction(_ scenario: PresentationScenario) throws {
        let app = try graphicalApplication(.accessory)
        let intents = LabIntents()
        let host = NSHostingView(rootView: LabSurface(scenario: scenario, source: scenario.source, dark: false, intents: intents))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 220),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.15))
        guard let editor = descendants(of: host).compactMap({ $0 as? NSTextView }).first,
              editor.string == scenario.source,
              editor.isAccessibilityElement(), editor.accessibilityRole() == .textArea,
              window.makeFirstResponder(editor), window.firstResponder === editor else {
            throw Failure.regression("Composer is not a focused, accessible text area with its original draft")
        }
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.shift],
                                           timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                           context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
                                           isARepeat: false, keyCode: 36) else {
            throw Failure.environment("Could not construct keyboard event")
        }
        editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
        app.postEvent(event, atStart: true)
        guard let posted = app.nextEvent(matching: [.keyDown], until: Date(timeIntervalSinceNow: 0.5),
                                         inMode: .default, dequeue: true), posted.windowNumber == window.windowNumber else {
            throw Failure.environment("Could not dispatch a key event to the synthetic window")
        }
        window.sendEvent(posted)
        guard editor.string == scenario.source + "\n", intents.entries.isEmpty else {
            throw Failure.regression("Shift+Return must edit the composer without sending (\(editor.string.utf8.count) bytes, \(intents.entries.count) actions)")
        }
    }

    private static func verifyQuestionInteraction(_ scenario: PresentationScenario) throws {
        guard AXIsProcessTrusted() else { throw Failure.environment("Accessibility access is required for question interaction") }
        guard let bundleID = Bundle.main.bundleIdentifier else { throw Failure.environment("Lab bundle unavailable") }
        let existing = Set(NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).map(\.processIdentifier))
        let launcher = Process()
        launcher.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        launcher.arguments = ["-n", "-F", Bundle.main.bundlePath, "--args", "--preview", scenario.id,
                              "--width", "340", "--theme", "light"]
        launcher.standardOutput = FileHandle.nullDevice
        launcher.standardError = FileHandle.nullDevice
        try launcher.run()
        let launchDeadline = ContinuousClock.now + .seconds(5)
        var launched: NSRunningApplication?
        repeat {
            launched = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first {
                !existing.contains($0.processIdentifier)
            }
            if launched != nil { break }
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
        } while ContinuousClock.now < launchDeadline
        guard let child = launched else { throw Failure.environment("Could not launch the question preview") }
        defer { _ = child.terminate() }

        let app = AXUIElementCreateApplication(child.processIdentifier)
        func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
            var value: CFTypeRef?
            return AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success ? value : nil
        }
        func find(_ label: String) -> AXUIElement? {
            var nodes = attribute(app, kAXWindowsAttribute) as? [AXUIElement] ?? []
            for _ in 0..<512 {
                guard let node = nodes.popLast() else { break }
                let keys = [kAXIdentifierAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute]
                if keys.contains(where: { attribute(node, $0) as? String == label }) { return node }
                nodes.append(contentsOf: attribute(node, kAXChildrenAttribute) as? [AXUIElement] ?? [])
            }
            return nil
        }
        func waitFor(_ expected: String, until condition: () -> Bool) throws {
            let deadline = ContinuousClock.now + .seconds(5)
            repeat {
                guard !child.isTerminated else { throw Failure.environment("Question preview exited early") }
                if condition() { return }
                RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
            } while ContinuousClock.now < deadline
            throw Failure.regression("\(scenario.id): " + expected)
        }
        func press(_ label: String) throws {
            guard let node = find(label), AXUIElementPerformAction(node, kAXPressAction as CFString) == .success else {
                throw Failure.regression("\(scenario.id): could not press " + label)
            }
        }
        func enter(_ value: String, into label: String) throws {
            guard let node = find(label),
                  AXUIElementSetAttributeValue(node, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success,
                  AXUIElementSetAttributeValue(node, kAXValueAttribute as CFString, value as CFString) == .success else {
                throw Failure.regression("\(scenario.id): could not fill " + label)
            }
        }
        let optionalNote = scenario.id == "question.multiple"
        let noteField = optionalNote ? "chat-question-field-comment" : "chat-question-field-notes"
        try waitFor("question preview did not expose its controls") {
            _ = child.activate(options: [.activateAllWindows])
            return find("chat-question-review") != nil && find(noteField) != nil
        }
        try press("chat-question-other-format")
        try waitFor("Other did not reveal a custom field with the expected note visibility") {
            (find(noteField) == nil) == optionalNote && find("chat-question-field-format") != nil
        }
        try waitFor("review was not disabled with an empty custom answer") {
            guard let review = find("chat-question-review") else { return false }
            return attribute(review, kAXEnabledAttribute) as? Bool == false
        }
        try press("chat-question-option-format-Relatório curto")
        try waitFor("review did not reflect whether the empty note is required") {
            guard let review = find("chat-question-review") else { return false }
            return find(noteField) != nil && attribute(review, kAXEnabledAttribute) as? Bool == optionalNote
        }
        let expected: ChatQuestionResponse
        if optionalNote {
            expected = .init(version: 1, id: "lab-question", turn: "lab-turn", values: ["format": "Relatório curto"])
        } else {
            guard let fixture = LabCodexQuestionContract.shared,
                  let format = fixture.response.values["format"], let notes = fixture.response.values["notes"] else {
                throw Failure.environment("Codex question contract is missing its expected answers")
            }
            expected = fixture.response
            try press("chat-question-other-format")
            try waitFor("custom input did not reopen") { find("chat-question-field-format") != nil }
            try enter(format, into: "chat-question-field-format")
            try enter(notes, into: noteField)
            try waitFor("complete answer did not enable review") {
                guard let review = find("chat-question-review") else { return false }
                return attribute(review, kAXEnabledAttribute) as? Bool == true
            }
        }
        try press("chat-question-review")
        try waitFor("review did not expose the confirmation action") { find("chat-question-submit") != nil }
        guard find("lab-intent-0-kind") == nil else {
            throw Failure.regression("\(scenario.id): review sent a response before confirmation")
        }
        try press("chat-question-submit")
        try waitFor("confirmation did not expose the recorded question response") {
            find("lab-intent-0-value") != nil
        }
        guard let entry = find("lab-intent-0-value"), find("question-response") != nil, find("lab-intent-1-kind") == nil,
              [kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute].contains(where: { key in
                  guard let json = attribute(entry, key) as? String else { return false }
                  return (try? JSONDecoder().decode(ChatQuestionResponse.self, from: Data(json.utf8))) == expected
              }) else {
            throw Failure.regression("\(scenario.id): expected exactly one question response with the submitted values")
        }
    }

    private static func verifyToolAppInteraction() throws {
        _ = try graphicalApplication(.prohibited)
        let html = """
        <script>
        const invoke = (id, name) => parent.postMessage({jsonrpc:'2.0', id, method:'tools/call', params:{name, arguments:{}}}, '*');
        addEventListener('message', event => {
          if (event.source !== parent) return;
          if (event.data.id === 1) parent.postMessage({jsonrpc:'2.0', method:'ui/notifications/initialized'}, '*');
          if (event.data.params?.content?.[0]?.text === 'Probe result') invoke(2, 'forbidden');
          if (event.data.id === 2 && event.data.error?.code === -32601) invoke(3, 'inspect');
          if (event.data.id === 3 && event.data.result?.content?.[0]?.text === 'Allowed result') {
            document.body.dataset.result = 'verified';
            invoke(4, 'inspect');
          }
        });
        parent.postMessage({jsonrpc:'2.0', id:1, method:'ui/initialize', params:{protocolVersion:'2026-01-26', appInfo:{name:'Lab', version:'1'}}}, '*');
        </script>
        """
        let tool = ChatToolApp(invocation: UUID(), resourceURI: URL(string: "ui://lab/probe")!,
                               html: html, fallback: "Probe result")
        var count = 0
        let coordinator = ChatToolAppWebView.Coordinator(tool: tool) {
            count += 1
            return "Allowed result"
        }
        let web = coordinator.makeView()
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 420, height: 240),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = web
        defer { window.close() }
        let deadline = ContinuousClock.now + .seconds(5)
        while count == 0, ContinuousClock.now < deadline {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
        }
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.15))
        coordinator.close()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
        guard count == 1 else {
            throw Failure.regression("Tool app did not complete its scoped handshake and one allowed call")
        }
    }

    private struct StreamingMeasurement: Codable {
        let completedTurns: Int
        let fragments: Int
        let samplesMilliseconds: [Double]
        let medianMilliseconds: Double
        let peakResidentBytes: Int
    }

    private static func measureStreaming() throws -> StreamingMeasurement {
        let clock = ContinuousClock()
        let sampleCount = 5
        let turnCount = 200
        let fragments = 1_000
        let chunk = "trecho sintético\n"
        var samples: [Double] = []
        for pass in 0...sampleCount {
            var transcript = ChatTranscript()
            for index in 0..<turnCount {
                _ = transcript.begin("Turno sintético \(index)")
                transcript.receiveText("Resposta \(index)")
                _ = transcript.finish()
            }
            _ = transcript.begin("Resumo sintético")
            let start = clock.now
            for _ in 0..<fragments { transcript.receiveText(chunk, itemID: "lab-stream") }
            guard transcript.latestAnswer == String(repeating: chunk, count: fragments),
                  transcript.messages.count == turnCount * 2 + 2 else {
                throw Failure.regression("Streaming performance load lost text")
            }
            let elapsed = start.duration(to: clock.now).components
            if pass > 0 { samples.append(Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15) }
        }
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return StreamingMeasurement(completedTurns: turnCount, fragments: fragments, samplesMilliseconds: samples,
                                    medianMilliseconds: samples.sorted()[samples.count / 2], peakResidentBytes: usage.ru_maxrss)
    }

    private static func diff(_ options: Options) throws -> Int32 {
        guard options.positional.count == 3, let candidateID = UUID(uuidString: options.positional[1]) else {
            throw Failure.input("Diff requires a reference run, a candidate UUID and a scenario")
        }
        let referenceRoot: URL
        if options.positional[0] == "baseline" {
            referenceRoot = references
        } else if let id = UUID(uuidString: options.positional[0]) {
            referenceRoot = executions.appendingPathComponent(id.uuidString.lowercased())
        } else {
            throw Failure.input("Invalid reference run")
        }
        let profileOptions = options.positional.suffix(1) + options.values.keys.sorted().flatMap { [$0, options.values[$0]!] }
        let profile = try previewProfile(Array(profileOptions))
        let candidate = executions.appendingPathComponent(candidateID.uuidString.lowercased())
        return try report("diff", cases: select(profile.scenario), json: options.json) { directory, _ in
            try compare(reference: referenceRoot.appendingPathComponent(profile.filename),
                        candidate: candidate.appendingPathComponent(profile.filename),
                        result: directory.appendingPathComponent("diff-" + profile.filename))
        }
    }

    private static func reviewedReference(for candidate: Capture) throws -> URL {
        let png = references.appendingPathComponent(candidate.file)
        let sidecar = png.deletingPathExtension().appendingPathExtension("json")
        guard let data = try? Data(contentsOf: sidecar), data.count <= 16_384,
              let review = try? JSONDecoder().decode(ReviewedReference.self, from: data),
              !review.reviewedBy.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw Failure.environment("Reviewed baseline unavailable for \(candidate.file)")
        }
        let xcode = ProcessInfo.processInfo.environment["AIDLC_LAB_XCODE"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard review.profile == candidate.profile, review.architecture == architecture, review.scale == candidate.scale,
              review.os == ProcessInfo.processInfo.operatingSystemVersionString, review.xcode == xcode else {
            throw Failure.environment("Reviewed baseline profile differs for \(candidate.file)")
        }
        guard let size = try? png.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= maxRunBytes,
              let bytes = try? Data(contentsOf: png),
              SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined() == review.pngSHA256 else {
            throw Failure.environment("Reviewed baseline digest differs for \(candidate.file)")
        }
        return png
    }

    private static func compare(reference: URL, candidate: URL, result: URL) throws {
        let directory = result.deletingLastPathComponent()
        let stem = result.deletingPathExtension().lastPathComponent
        let files = try [reference, candidate].enumerated().map { index, url -> NSBitmapImageRep in
            guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= maxRunBytes,
                  let data = try? Data(contentsOf: url),
                  let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let metadata = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = metadata[kCGImagePropertyPixelWidth] as? Int,
                  let height = metadata[kCGImagePropertyPixelHeight] as? Int,
                  width > 0, height > 0, width <= maxPixels / height,
                  let image = NSBitmapImageRep(data: data) else {
                throw Failure.environment("Missing or invalid capture: \(url.lastPathComponent)")
            }
            try data.write(to: directory.appendingPathComponent(
                stem + (index == 0 ? "-reference.png" : "-candidate.png")), options: .atomic)
            return image
        }
        let width = max(files[0].pixelsWide, files[1].pixelsWide)
        let height = max(files[0].pixelsHigh, files[1].pixelsHigh)
        guard width <= maxPixels / height else { throw Failure.environment("Diff exceeds pixel budget") }
        guard let mask = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                          bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                          bytesPerRow: 0, bitsPerPixel: 0), let pixels = mask.bitmapData else {
            throw Failure.environment("Cannot allocate difference image")
        }
        var different = 0
        for y in 0..<height {
            for x in 0..<width {
                let left = x < files[0].pixelsWide && y < files[0].pixelsHigh ? files[0].colorAt(x: x, y: y) : nil
                let right = x < files[1].pixelsWide && y < files[1].pixelsHigh ? files[1].colorAt(x: x, y: y) : nil
                let differs = left != right
                if differs { different += 1 }
                let offset = y * mask.bytesPerRow + x * 4
                pixels[offset] = differs ? 240 : 26
                pixels[offset + 1] = differs ? 48 : 26
                pixels[offset + 2] = differs ? 91 : 26
                pixels[offset + 3] = 255
            }
        }
        try mask.representation(using: .png, properties: [:])?.write(to: result, options: .atomic)
        try writeJSON(["differentPixels": different, "referenceWidth": files[0].pixelsWide,
                       "referenceHeight": files[0].pixelsHigh, "candidateWidth": files[1].pixelsWide,
                       "candidateHeight": files[1].pixelsHigh],
                      to: directory.appendingPathComponent(stem + ".json"))
        let gallery = """
        <!doctype html><html lang="en"><meta charset="utf-8"><title>Presentation comparison</title>
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src 'self'; style-src 'unsafe-inline'">
        <style>body{font:16px system-ui;margin:2rem;color-scheme:light dark} main{display:flex;gap:1rem;flex-wrap:wrap}
        figure{margin:0;max-width:100%} img{display:block;max-width:100%;width:\(width / 2)px;height:auto} figcaption{margin:.5rem 0}</style>
        <h1>\(different) different pixels</h1><main>
        <figure><figcaption>Reference · \(files[0].pixelsWide) × \(files[0].pixelsHigh)</figcaption><img alt="Reference" src="\(stem)-reference.png"></figure>
        <figure><figcaption>Candidate · \(files[1].pixelsWide) × \(files[1].pixelsHigh)</figcaption><img alt="Candidate" src="\(stem)-candidate.png"></figure>
        <figure><figcaption>Difference</figcaption><img alt="Difference mask" src="\(result.lastPathComponent)"></figure>
        </main></html>
        """
        try gallery.write(to: directory.appendingPathComponent(stem + ".html"), atomically: true, encoding: .utf8)
        guard different == 0 else { throw Failure.regression("\(candidate.lastPathComponent): \(different) different pixels") }
    }

    private static func jsonData(_ value: some Encodable) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }
    private static func printJSON(_ value: some Encodable) throws {
        print(String(decoding: try jsonData(value), as: UTF8.self))
    }
    private static func writeJSON(_ value: some Encodable, to url: URL) throws {
        try jsonData(value).write(to: url, options: .atomic)
    }
}
