import Darwin
import FanPilotCore
import Foundation

protocol FanRecoveryJournal {
    func prepare() throws
    func load() throws -> FanOwnership?
    func save(_ ownership: FanOwnership) throws
    func clear() throws
    func quarantineCorruptRecord() throws
}

enum RecoveryJournalError: LocalizedError {
    case corruptRecord

    var errorDescription: String? { "风扇接管记录格式损坏" }
}

struct RecoveryJournal: FanRecoveryJournal {
    let directory: URL
    var recordURL: URL { directory.appending(path: "fan-ownership.json") }

    init(directory: URL = URL(fileURLWithPath: "/private/var/db/com.fanpilot.local", isDirectory: true)) {
        self.directory = directory
    }

    func prepare() throws {
        if mkdir(directory.path, 0o700) != 0 && errno != EEXIST { throw error() }
        var details = stat()
        guard lstat(directory.path, &details) == 0, details.st_uid == 0,
              details.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR),
              details.st_mode & 0o077 == 0 else { throw CocoaError(.fileReadNoPermission) }
        try syncDirectory(directory.deletingLastPathComponent())
    }

    func load() throws -> FanOwnership? {
        do {
            return try JSONDecoder().decode(FanOwnership.self, from: Data(contentsOf: recordURL))
        } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
            return nil
        } catch is DecodingError {
            throw RecoveryJournalError.corruptRecord
        }
    }

    func save(_ ownership: FanOwnership) throws {
        let data = try JSONEncoder().encode(ownership)
        let temporary = directory.appending(path: ".fan-ownership-\(UUID().uuidString).tmp")
        let fd = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw error() }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { _ = unlink(temporary.path) }
        try file.write(contentsOf: data)
        try file.synchronize()
        try file.close()
        guard rename(temporary.path, recordURL.path) == 0 else { throw error() }
        try syncDirectory(directory)
    }

    func clear() throws {
        if unlink(recordURL.path) != 0 && errno != ENOENT { throw error() }
        try syncDirectory(directory)
    }

    func quarantineCorruptRecord() throws {
        let quarantine = directory.appending(path: "fan-ownership-corrupt-\(UUID().uuidString).json")
        guard rename(recordURL.path, quarantine.path) == 0 else { throw error() }
        try syncDirectory(directory)
    }

    private func syncDirectory(_ url: URL) throws {
        let fd = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard fd >= 0 else { throw error() }
        defer { close(fd) }
        guard fsync(fd) == 0 else { throw error() }
    }

    private func error() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
}
