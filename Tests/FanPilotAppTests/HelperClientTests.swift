import FanPilotCore
import Foundation
import Testing
@testable import FanPilot

@MainActor
struct HelperClientTests {
    @Test(arguments: [false, true])
    func handlesRepliesAndErrorsFromTheXPCQueue(acceptsConnection: Bool) async {
        let listener = NSXPCListener.anonymous()
        let service = TestXPCService(acceptsConnection: acceptsConnection)
        listener.delegate = service
        listener.resume()
        let client = HelperClient { NSXPCConnection(listenerEndpoint: listener.endpoint) }
        defer {
            client.close()
            listener.invalidate()
            withExtendedLifetime(service) {}
        }

        let status = await client.request(.status)
        if acceptsConnection {
            #expect(status?.phase == .automatic)
            #expect(status?.automaticConfirmed == true)
        } else {
            #expect(status == nil)
        }
    }
}

private final class TestXPCService: NSObject, NSXPCListenerDelegate, FanPilotService {
    let acceptsConnection: Bool

    init(acceptsConnection: Bool) {
        self.acceptsConnection = acceptsConnection
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        guard acceptsConnection else { return false }
        connection.exportedInterface = NSXPCInterface(with: FanPilotService.self)
        connection.exportedObject = self
        connection.resume()
        return true
    }

    func send(_ command: String, profile: String, reply: @escaping (String) -> Void) {
        reply(HelperStatus(.automatic, automaticConfirmed: true).encoded())
    }
}
