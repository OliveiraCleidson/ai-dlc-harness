import Foundation
import os

enum AIDLCHelper {
    enum Failure: Error {
        case missingExecutable
        case unsuccessfulExit
    }

    static func process(_ arguments: [String]) throws -> Process {
        guard let executable = Bundle.main.url(forAuxiliaryExecutable: "aidlc-cli") else {
            throw Failure.missingExecutable
        }

        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        return process
    }

    static func run(_ arguments: [String] = []) throws -> Data {
        let process = try process(arguments)
        let output = Pipe()
        process.standardOutput = output

        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        guard process.terminationReason == .exit, process.terminationStatus == 0 else {
            throw Failure.unsuccessfulExit
        }
        return data
    }

    struct ProjectRequestFailure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static func projectRequest<Value: Decodable>(_ type: Value.Type, _ command: String, workspace: String,
                                                  _ parameters: [String] = [], payload: Data? = nil) async throws -> Value {
        let cancellable = ["render-diagram", "review-inception", "inspect-import", "analyze-import",
                           "review-construction-plan", "search-files", "preview", "inspect-upgrade", "analyze-upgrade",
                           "overview"].contains(command)
        return try await request(type, arguments: ["project", command, workspace] + parameters, payload: payload, cancellable: cancellable)
    }

    static func request<Value: Decodable>(_ type: Value.Type, arguments: [String],
                                           payload: Data? = nil, cancellable: Bool = false) async throws -> Value {
        let process = try process(arguments)
        let request = Task.detached(priority: .utility) {
            try Task.checkCancellation()
            let output = Pipe()
            let diagnostics = Pipe()
            process.standardOutput = output
            process.standardError = diagnostics
            let input = payload.map { _ in Pipe() }
            if let input { process.standardInput = input }
            try process.run()
            if Task.isCancelled && cancellable && process.isRunning { process.terminate() }

            // Drain stderr concurrently so diagnostics cannot block the helper's JSON response.
            let errorBytes = OSAllocatedUnfairLock(initialState: Data())
            let errorDrain = DispatchGroup()
            errorDrain.enter()
            DispatchQueue.global(qos: .utility).async {
                let data = diagnostics.fileHandleForReading.readDataToEndOfFile()
                errorBytes.withLock { $0 = data }
                errorDrain.leave()
            }
            if let input, let payload {
                defer { try? input.fileHandleForWriting.close() }
                try input.fileHandleForWriting.write(contentsOf: payload)
            }
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            await withCheckedContinuation { continuation in
                errorDrain.notify(queue: .global(qos: .utility)) { continuation.resume() }
            }
            guard process.terminationStatus == 0 else {
                let stderr = errorBytes.withLock { String(decoding: $0, as: UTF8.self) }
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let message = stderr.isEmpty
                    ? String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) : stderr
                throw ProjectRequestFailure(message: message)
            }
            return data
        }
        let data = try await withTaskCancellationHandler {
            try await request.value
        } onCancel: {
            if cancellable {
                request.cancel()
                if process.isRunning { process.terminate() }
            }
        }
        try Task.checkCancellation()
        return try JSONDecoder().decode(type, from: data)
    }
}
