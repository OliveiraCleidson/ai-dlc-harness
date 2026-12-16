import Foundation

@MainActor
protocol ACPTransport: AnyObject {
    func start(_ arguments: [String], receive: @escaping (Data) -> Void, ended: @escaping (String) -> Void) throws
    func send(_ data: Data) throws
    func close()
}

struct ACPLineBuffer {
    private(set) var pending = Data()

    mutating func append(_ bytes: Data) -> [Data] {
        pending.append(bytes)
        guard let separator = pending.lastIndex(of: 0x0A) else { return [] }
        let lines = pending[..<separator].split(separator: 0x0A).map { Data($0) }
        pending.removeSubrange(...separator)
        return lines
    }
}

@MainActor
final class ProcessACPTransport: ACPTransport {
    private struct Output {
        let handle: FileHandle
        let receive: (Data) -> Void
        let ended: (String) -> Void
        var buffer = ACPLineBuffer()
    }

    private let makeProcess: ([String]) throws -> Process
    private var process: Process?
    private var input: FileHandle?
    private var output: Output?

    init(makeProcess: @escaping ([String]) throws -> Process = AIDLCHelper.process) {
        self.makeProcess = makeProcess
    }

    func start(_ arguments: [String], receive: @escaping (Data) -> Void, ended: @escaping (String) -> Void) throws {
        close()
        let child = try makeProcess(arguments)
        let input = Pipe()
        let output = Pipe()
        child.standardInput = input
        child.standardOutput = output
        child.standardError = FileHandle.nullDevice
        try child.run()

        process = child
        self.input = input.fileHandleForWriting
        let stream = output.fileHandleForReading
        self.output = Output(handle: stream, receive: receive, ended: ended)
        stream.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil }
            DispatchQueue.main.async { [weak self] in
                self?.forward(data, from: handle)
            }
        }
    }

    func send(_ data: Data) throws {
        guard let input else { throw CocoaError(.fileWriteUnknown) }
        try input.write(contentsOf: data)
    }

    func close() {
        output?.handle.readabilityHandler = nil
        output = nil
        try? input?.close()
        input = nil
        if process?.isRunning == true { process?.terminate() }
        process = nil
    }

    private func forward(_ data: Data, from handle: FileHandle) {
        guard output?.handle === handle else { return }
        if data.isEmpty {
            if let pending = output?.buffer.pending, !pending.isEmpty { output?.receive(pending) }
            if output?.handle === handle { output?.ended("O agente perdeu a conexão.") }
            return
        }
        guard let lines = output?.buffer.append(data) else { return }
        for line in lines {
            guard output?.handle === handle else { return }
            output?.receive(line)
        }
    }
}
