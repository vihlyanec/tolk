import Foundation
import Testing
@testable import TaktCore

@MainActor struct CloudDriveSyncTests {
    @Test func exchangesChangesAndReopensBookmark() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let folder = try makeDirectory(in: directory)
        let mac = try Client(directory.appendingPathComponent("mac"))
        let phone = try Client(directory.appendingPathComponent("phone"))
        var first = Snapshot()
        first.items = [Item(title: "Задача с Mac")]
        try mac.database.save(first)

        try mac.sync.connect(to: folder)
        await mac.sync.synchronize()
        try phone.sync.connect(to: folder)
        await phone.sync.synchronize()
        let imported = try phone.database.load()
        #expect(imported.items == first.items)

        let reopened = try Client(directory.appendingPathComponent("phone"))
        #expect(reopened.sync.folderName == folder.lastPathComponent)
        var changed = try reopened.database.load()
        changed.items[0].title = "Задача с iPhone"
        try reopened.database.save(changed)
        await reopened.sync.synchronize()
        await mac.sync.synchronize()
        #expect(try mac.database.load().items.map(\.title) == ["Задача с iPhone"])

        changed = try reopened.database.load()
        changed.items.removeAll()
        try reopened.database.save(changed)
        await reopened.sync.synchronize()
        await mac.sync.synchronize()
        #expect(try mac.database.load().items.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 2)
    }

    @Test func refusesToPublishBeforeLocalSaveSucceeds() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let folder = try makeDirectory(in: directory)
        let client = try Client(directory.appendingPathComponent("mac"))
        var first = Snapshot()
        first.items = [Item(title: "Одна задача")]
        try client.database.save(first)

        client.rejectWrites = true
        try client.sync.connect(to: folder)
        await client.sync.synchronize()
        #expect(client.sync.lastSync == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
        #expect(try client.database.load() == first)

        client.rejectWrites = false
        await client.sync.synchronize()
        #expect(client.sync.lastSync != nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 1)
        #expect(try client.database.load().items == first.items)
    }

    @Test func reconnectRetainsItsReplicaButSwitchingFoldersDoesNotCarryTombstones() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let firstFolder = try makeDirectory(in: directory)
        let secondFolder = try makeDirectory(in: directory)
        let clientDirectory = directory.appendingPathComponent("mac")
        let client = try Client(clientDirectory)
        let secondFolderClient = try Client(directory.appendingPathComponent("phone"))
        var original = Snapshot()
        original.projects = [Project(name: "Общий проект")]
        try client.database.save(original)
        try secondFolderClient.database.save(original)

        try client.sync.connect(to: firstFolder)
        await client.sync.synchronize()
        try secondFolderClient.sync.connect(to: secondFolder)
        await secondFolderClient.sync.synchronize()

        var deleted = try client.database.load()
        deleted.projects.removeAll()
        try client.database.save(deleted)
        await client.sync.synchronize()
        let firstReplicaFiles = try FileManager.default.contentsOfDirectory(atPath: firstFolder.path)
        #expect(firstReplicaFiles.count == 1)

        try client.sync.disconnect()
        let reopened = try Client(clientDirectory)
        #expect(reopened.sync.folderName == nil)
        await reopened.sync.synchronize()
        #expect(reopened.sync.lastSync == nil)
        try reopened.sync.connect(to: firstFolder)
        await reopened.sync.synchronize()
        #expect(try FileManager.default.contentsOfDirectory(atPath: firstFolder.path) == firstReplicaFiles)
        #expect(try reopened.database.load().projects.isEmpty)

        try reopened.sync.connect(to: secondFolder)
        await reopened.sync.synchronize()
        #expect(try reopened.database.load().projects == original.projects)
        await secondFolderClient.sync.synchronize()
        #expect(try secondFolderClient.database.load().projects == original.projects)
    }

    private func makeDirectory(in parent: URL = FileManager.default.temporaryDirectory) throws -> URL {
        let directory = parent.appendingPathComponent("tolk-cloud-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    @MainActor private final class Client {
        let database: Database
        let configuration: URL
        var rejectWrites = false

        lazy var sync = CloudDriveSync(storageURL: configuration, snapshot: { [unowned self] in
            try database.load()
        }, save: { [unowned self] snapshot in
            if rejectWrites { throw TaktError.storage("Тестовая ошибка записи") }
            try database.save(snapshot)
        })

        init(_ directory: URL) throws {
            database = try Database(url: directory.appendingPathComponent("workspace.sqlite"))
            configuration = directory.appendingPathComponent("icloud-drive.json")
        }
    }
}
