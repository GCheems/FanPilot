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
    private var connection: NSXPCConnection?

    func request(_ command: HelperCommand, profile: Profile) async -> HelperStatus? {
        guard let connection = makeConnection() else { return nil }
        let status: HelperStatus? = await withCheckedContinuation { continuation in
            let completion = ReplyCompletion(continuation)
            guard let proxy = connection.remoteObjectProxyWithErrorHandler({ _ in
                completion.finish(nil)
            }) as? FanPilotService else {
                completion.finish(nil)
                return
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 3) {
                completion.finish(nil)
            }
            proxy.send(command.rawValue, profile: profile.rawValue) { response in
                completion.finish(HelperStatus.decode(response))
            }
        }
        if status == nil, self.connection === connection { close() }
        return status
    }

    func close() {
        connection?.invalidate()
        connection = nil
    }

    private func makeConnection() -> NSXPCConnection? {
        if let connection { return connection }
        guard let requirement = HelperTrust.requirement(peerID: HelperTrust.helperID) else { return nil }
        let opened = NSXPCConnection(machServiceName: HelperTrust.helperID, options: .privileged)
        opened.remoteObjectInterface = NSXPCInterface(with: FanPilotService.self)
        opened.setCodeSigningRequirement(requirement)
        opened.resume()
        connection = opened
        return opened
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
