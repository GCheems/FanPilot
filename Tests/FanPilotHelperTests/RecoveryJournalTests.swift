import Foundation
import Testing
import FanPilotCore
@testable import FanPilotHelper

struct RecoveryJournalTests {
    @Test func writesReplacesAndQuarantinesRecordsInTheSameDirectory() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let journal = RecoveryJournal(directory: directory)

        #expect(try journal.load() == nil)
        var record = FanOwnership(initialTarget: 1000)
        record.pendingTarget = 1800
        try journal.save(record)
        #expect(try journal.load()?.pendingTarget == 1800)
        record.pendingTarget = nil
        record.lastTarget = 1800
        try journal.save(record)
        #expect(try journal.load()?.lastTarget == 1800)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["fan-ownership.json"])
        try journal.clear()
        #expect(try journal.load() == nil)

        let corrupt = Data("{".utf8)
        try corrupt.write(to: journal.recordURL)
        #expect(throws: RecoveryJournalError.corruptRecord) { try journal.load() }
        try journal.quarantineCorruptRecord()
        #expect(try journal.load() == nil)
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        #expect(files.count == 1)
        let archived = try #require(files.first)
        #expect(archived.lastPathComponent.hasPrefix("fan-ownership-corrupt-"))
        #expect(try Data(contentsOf: archived) == corrupt)
    }
}
