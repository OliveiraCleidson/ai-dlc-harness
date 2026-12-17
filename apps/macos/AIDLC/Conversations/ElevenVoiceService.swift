import Foundation
import Security
import SwiftUI

@MainActor
final class ElevenVoiceSettings: ObservableObject {
    @Published private(set) var hasKey: Bool
    @Published private(set) var verifiedAgent: SetupAgent?

    private let verificationKey = "setup.elevenlabsVerifiedAgent"

    init() {
        hasKey = SecItemCopyMatching(Self.keychainQuery as CFDictionary, nil) == errSecSuccess
        verifiedAgent = hasKey ? UserDefaults.standard.string(forKey: verificationKey)
            .flatMap(SetupAgent.init(rawValue:)) : nil
    }

    func save(_ key: String) throws {
        let query = Self.keychainQuery
        let value = [kSecValueData as String: Data(key.utf8)]
        var status = SecItemUpdate(query as CFDictionary, value as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(value) { _, value in value } as CFDictionary, nil)
        }
        guard status == errSecSuccess else {
            throw VoiceError("Não foi possível guardar a chave nas Chaves do macOS.")
        }
        hasKey = true
        clearVerification()
    }

    func remove() throws {
        let status = SecItemDelete(Self.keychainQuery as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw VoiceError("Não foi possível remover a chave das Chaves do macOS.")
        }
        hasKey = false
        clearVerification()
    }

    func markVerified(for agent: SetupAgent) {
        verifiedAgent = agent
        UserDefaults.standard.set(agent.rawValue, forKey: verificationKey)
    }

    func readKey() throws -> String {
        var query = Self.keychainQuery
        query[kSecReturnData as String] = true
        var value: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &value) == errSecSuccess,
              let data = value as? Data, let key = String(data: data, encoding: .utf8) else {
            throw VoiceError("Não foi possível ler a chave. Reconecte a ElevenLabs em Personalizar.")
        }
        return key
    }

    private func clearVerification() {
        verifiedAgent = nil
        UserDefaults.standard.removeObject(forKey: verificationKey)
    }

    private static var keychainQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "AIDLC") + ".elevenlabs",
            kSecAttrAccount as String: "voice"
        ]
    }
}

struct VoiceError: LocalizedError {
    let message: String
    var errorDescription: String? { message }

    init(_ message: String) {
        self.message = message
    }
}

enum ElevenVoiceService {
    enum Operation: String {
        case transcribe, speak
    }

    struct Request: Encodable {
        let key: String
        var file: String? = nil
        var text: String? = nil
    }

    struct Response: Decodable {
        let text: String?
        let audio: Data?
        let error: String?
    }

    static func convert(_ operation: Operation, request: Request) async throws -> Response {
        try Task.checkCancellation()
        let process = try AIDLCHelper.process(["voice", operation.rawValue])
        let input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let data = try JSONEncoder().encode(request)

        let worker = Task.detached(priority: .userInitiated) {
            try await withTaskCancellationHandler {
                try Task.checkCancellation()
                defer { try? output.fileHandleForReading.close() }
                // Launch and reap the helper on the same worker, including immediate exits.
                try process.run()
                if Task.isCancelled && process.isRunning { process.terminate() }
                do {
                    try input.fileHandleForWriting.write(contentsOf: data)
                    try input.fileHandleForWriting.close()
                } catch {
                    try? input.fileHandleForWriting.close()
                    throw VoiceError("Não foi possível enviar a solicitação ao serviço de voz.")
                }
                let bytes = try output.fileHandleForReading.readToEnd()
                process.waitUntilExit()
                try Task.checkCancellation()
                guard process.terminationStatus == 0, let bytes,
                      let response = try? JSONDecoder().decode(Response.self, from: bytes) else {
                    throw VoiceError("O serviço de voz não retornou uma resposta válida.")
                }
                if let error = response.error { throw VoiceError(error) }
                return response
            } onCancel: {
                if process.isRunning { process.terminate() }
            }
        }
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
    }
}
