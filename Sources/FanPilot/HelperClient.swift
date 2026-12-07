import FanPilotCore
import Foundation
import os

@MainActor
protocol FanHelperClient {
    func request(_ command: HelperCommand, profile: Profile) async -> HelperStatus?
    func close()
}

extension FanHelperClient {
    func request(_ command: HelperCommand) async -> HelperStatus? {
        await request(command, profile: .balanced)
    }
}

@MainActor
final class HelperClient: FanHelperClient {
    private let openConnection: @MainActor () -> NSXPCConnection?
    private var connection: NSXPCConnection?
    private var connectionID: UUID?
    private var pending: [UUID: ReplyCompletion] = [:]

    init(openConnection: @escaping @MainActor () -> NSXPCConnection? = HelperClient.openPrivilegedConnection) {
        self.openConnection = openConnection
    }

    func request(_ command: HelperCommand, profile: Profile) async -> HelperStatus? {
        guard let connection = makeConnection() else { return nil }
        let requestID = UUID()
        // Status normally just reads state. Writes may wait behind a tick and verify readback.
        let timeout: TimeInterval = command == .status ? 4 : 6
        let status: HelperStatus? = await withCheckedContinuation { continuation in
            let completion = ReplyCompletion(continuation)
            pending[requestID] = completion
            // Foundation invokes both reply callbacks on an XPC queue.
            guard let proxy = connection.remoteObjectProxyWithErrorHandler({ @Sendable _ in
                completion.finish(nil)
            }) as? FanPilotService else {
                completion.finish(nil)
                return
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                completion.finish(nil)
            }
            proxy.send(command.rawValue, profile: profile.rawValue) { @Sendable response in
                completion.finish(HelperStatus.decode(response))
            }
        }
        pending.removeValue(forKey: requestID)
        if status == nil, self.connection === connection { close() }
        return status
    }

    func close() {
        let closed = connection
        connection = nil
        connectionID = nil
        let completions = pending.values
        pending.removeAll()
        closed?.invalidate()
        for completion in completions { completion.finish(nil) }
    }

    private func makeConnection() -> NSXPCConnection? {
        if let connection { return connection }
        guard let opened = openConnection() else { return nil }
        let id = UUID()
        opened.remoteObjectInterface = NSXPCInterface(with: FanPilotService.self)
        let disconnected: @Sendable () -> Void = { [weak self] in
            Task { @MainActor in
                guard let self, self.connectionID == id else { return }
                self.close()
            }
        }
        opened.invalidationHandler = disconnected
        opened.interruptionHandler = disconnected
        connection = opened
        connectionID = id
        opened.resume()
        return opened
    }

    private static func openPrivilegedConnection() -> NSXPCConnection? {
        guard let requirement = HelperTrust.requirement(peerID: HelperTrust.helperID) else { return nil }
        let connection = NSXPCConnection(machServiceName: HelperTrust.helperID, options: .privileged)
        connection.setCodeSigningRequirement(requirement)
        return connection
    }
}

private final class ReplyCompletion: Sendable {
    private let continuation: OSAllocatedUnfairLock<CheckedContinuation<HelperStatus?, Never>?>

    init(_ continuation: CheckedContinuation<HelperStatus?, Never>) {
        self.continuation = OSAllocatedUnfairLock(initialState: continuation)
    }

    func finish(_ status: HelperStatus?) {
        let previous = continuation.withLock { pending in
            let previous = pending
            pending = nil
            return previous
        }
        previous?.resume(returning: status)
    }
}
