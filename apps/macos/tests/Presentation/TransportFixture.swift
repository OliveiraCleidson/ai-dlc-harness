import Foundation

@MainActor
final class TransportFixture: ACPTransport {
    private var receivers: [(Data) -> Void] = []
    private var endings: [(String) -> Void] = []
    private(set) var arguments: [[String]] = []
    private(set) var sent: [Data] = []
    private(set) var closes = 0
    var sendError: Error?

    func start(_ arguments: [String], receive: @escaping (Data) -> Void, ended: @escaping (String) -> Void) {
        self.arguments.append(arguments)
        receivers.append(receive)
        endings.append(ended)
    }

    func send(_ data: Data) throws {
        if let sendError { throw sendError }
        sent.append(data)
    }
    func close() { closes += 1 }

    func emit(_ record: String, from attempt: Int) { emit(Data(record.utf8), from: attempt) }
    func emit(_ record: Data, from attempt: Int) { receivers[attempt](record) }
    func end(_ message: String, from attempt: Int) { endings[attempt](message) }
}
