import Darwin
import FanPilotCore
import Foundation

protocol FanRecoveryJournal {
    func prepare() throws
    func load() throws -> FanOwnership?
    func save(_ ownership: FanOwnership) throws
    func clear() throws
}

struct RecoveryJournal: FanRecoveryJournal {
    let directory = URL(fileURLWithPath: "/private/var/db/com.fanpilot.local", isDirectory: true)
    var recordURL: URL { directory.appending(path: "fan-ownership.json") }

    func prepare() throws {
        if mkdir(directory.path, 0o700) != 0 && errno != EEXIST { throw error() }
        var details = stat()
        guard lstat(directory.path, &details) == 0, details.st_uid == 0,
              details.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR),
              details.st_mode & 0o077 == 0 else { throw CocoaError(.fileReadNoPermission) }
    }

    func load() throws -> FanOwnership? {
        do {
            return try JSONDecoder().decode(FanOwnership.self, from: Data(contentsOf: recordURL))
        } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
            return nil
        }
    }

    func save(_ ownership: FanOwnership) throws {
        try JSONEncoder().encode(ownership).write(to: recordURL, options: .atomic)
        let file = try FileHandle(forWritingTo: recordURL)
        defer { try? file.close() }
        try file.synchronize()
        try syncDirectory()
    }

    func clear() throws {
        if unlink(recordURL.path) != 0 && errno != ENOENT { throw error() }
        try syncDirectory()
    }

    private func syncDirectory() throws {
        let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard fd >= 0 else { throw error() }
        defer { close(fd) }
        guard fsync(fd) == 0 else { throw error() }
    }

    private func error() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
}
