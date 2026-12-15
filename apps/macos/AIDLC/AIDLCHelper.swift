import Foundation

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
}
