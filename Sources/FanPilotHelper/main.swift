import CSMC
import Darwin
import FanPilotCore
import Foundation

final class ClientSession: NSObject, FanPilotService {
    private let service: FanService
    private let client: UUID
    private let uid: uid_t

    init(service: FanService, client: UUID, uid: uid_t) {
        self.service = service
        self.client = client
        self.uid = uid
    }

    func send(_ command: String, profile: String, reply: @escaping (String) -> Void) {
        reply(service.handle(command, profile: profile, client: client, uid: uid).encoded())
    }
}

final class ListenerDelegate: NSObject, NSXPCListenerDelegate {
    private let service: FanService
    private let requirement: String

    init(service: FanService, requirement: String) {
        self.service = service
        self.requirement = requirement
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        let uid = connection.effectiveUserIdentifier
        guard uid == FanService.consoleUID else { return false }
        let client = UUID()
        connection.setCodeSigningRequirement(requirement)
        connection.exportedInterface = NSXPCInterface(with: FanPilotService.self)
        connection.exportedObject = ClientSession(service: service, client: client, uid: uid)
        connection.invalidationHandler = { [service] in service.disconnect(client) }
        connection.interruptionHandler = { [service] in service.disconnect(client) }
        connection.resume()
        return true
    }
}

guard geteuid() == 0, let requirement = HelperTrust.requirement(peerID: HelperTrust.appID) else {
    exit(EX_NOPERM)
}
umask(0o077)
let service = FanService()
let powerReady = FPObservePower({ context, waking in
    guard let context else { return }
    Unmanaged<FanService>.fromOpaque(context).takeUnretainedValue().powerChanged(waking: waking != 0)
}, Unmanaged.passUnretained(service).toOpaque()) == 0
service.start(powerReady: powerReady)
let delegate = ListenerDelegate(service: service, requirement: requirement)
let listener = NSXPCListener(machServiceName: HelperTrust.helperID)
listener.delegate = delegate
listener.resume()

signal(SIGTERM, SIG_IGN)
let termination = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .global())
termination.setEventHandler {
    service.shutdown()
    exit(EX_OK)
}
termination.resume()
withExtendedLifetime((delegate, listener, termination)) {
    RunLoop.main.run()
}
