import Foundation

@MainActor
protocol ACPTransport: AnyObject {
    func start(_ arguments: [String], receive: @escaping (Data) -> Void, ended: @escaping (ACPTransportEnd) -> Void) throws
    func send(_ data: Data) throws
    func close()
}

struct ACPTransportEnd {
    var code: Int32?
    var signal: Int32?
    var unterminatedFrame = false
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
        let ended: (ACPTransportEnd) -> Void
        var buffer = ACPLineBuffer()
        var sawEOF = false
        var exit: ACPTransportEnd?
    }

    private let makeProcess: ([String]) throws -> Process
    private var process: Process?
    private var input: FileHandle?
    private var output: Output?

    init(makeProcess: @escaping ([String]) throws -> Process = AIDLCHelper.process) {
        self.makeProcess = makeProcess
    }

    func start(_ arguments: [String], receive: @escaping (Data) -> Void, ended: @escaping (ACPTransportEnd) -> Void) throws {
        close()
        let child = try makeProcess(arguments)
        let input = Pipe()
        let output = Pipe()
        let stream = output.fileHandleForReading
        child.standardInput = input
        child.standardOutput = output
        child.standardError = FileHandle.nullDevice
        child.terminationHandler = { [weak self] terminated in
            let status = terminated.terminationStatus
            let signaled = terminated.terminationReason == .uncaughtSignal
            DispatchQueue.main.async { [weak self] in
                guard let self, self.output?.handle === stream else { return }
                self.output?.exit = signaled ? .init(signal: status) : .init(code: status)
                self.finishOutput(from: stream)
            }
        }
        try child.run()

        process = child
        self.input = input.fileHandleForWriting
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
            guard output?.handle === handle else { return }
            output?.sawEOF = true
            if output?.exit != nil {
                finishOutput(from: handle)
            } else {
                // Stdout can close just before Foundation delivers termination, or while the child is alive.
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(150)) { [weak self] in
                    self?.finishOutput(from: handle)
                }
            }
            return
        }
        guard let lines = output?.buffer.append(data) else { return }
        for line in lines {
            guard output?.handle === handle else { return }
            output?.receive(line)
        }
    }

    private func finishOutput(from handle: FileHandle) {
        guard let output, output.handle === handle, output.sawEOF else { return }
        self.output = nil
        var result = output.exit ?? ACPTransportEnd()
        result.unterminatedFrame = !output.buffer.pending.isEmpty
        output.ended(result)
    }
}
