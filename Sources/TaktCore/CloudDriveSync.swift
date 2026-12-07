import Foundation
import Observation

@MainActor @Observable public final class CloudDriveSync {
    public private(set) var folderName: String?
    public private(set) var status = "Папка не выбрана"
    public private(set) var isSyncing = false
    public private(set) var lastSync: Date?

    @ObservationIgnored private let storageURL: URL
    @ObservationIgnored private let snapshot: () throws -> Snapshot
    @ObservationIgnored private let save: (Snapshot) throws -> Void
    @ObservationIgnored private var connection: Connection?
    @ObservationIgnored private var scheduled: Task<Void, Never>?
    @ObservationIgnored private var needsAnotherPass = false
    @ObservationIgnored private var lastExchange: (snapshot: Snapshot, replicas: [CloudWorkspaceReplica])?

    private struct Connection: Codable, Sendable {
        var bookmark: Data
        var folderName: String
        var deviceID: UUID
        var enabled: Bool?

        // A saved connection from an earlier build was always active.
        var isEnabled: Bool { enabled != false }
    }

    public init(storageURL: URL, snapshot: @escaping () throws -> Snapshot, save: @escaping (Snapshot) throws -> Void) {
        self.storageURL = storageURL
        self.snapshot = snapshot
        self.save = save
        guard FileManager.default.fileExists(atPath: storageURL.path) else { return }
        do {
            connection = try JSONDecoder().decode(Connection.self, from: Data(contentsOf: storageURL))
            if let connection, connection.isEnabled {
                folderName = connection.folderName
                status = "Ожидание синхронизации"
            }
        } catch {
            status = "Выберите папку повторно. Не удалось открыть сохранённое подключение."
        }
    }

    public func connect(to url: URL) throws {
        guard !isSyncing else { throw TaktError.storage("Дождитесь завершения синхронизации") }
        let accessing = try Self.beginAccess(to: url)
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        guard try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
            throw TaktError.invalid("Выберите папку в iCloud Drive")
        }
        let bookmark = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
        // Reuse a replica identity only when the previous bookmark still identifies this folder.
        let deviceID = if let connection, Self.refersToSameFolder(url, as: connection) { connection.deviceID } else { UUID() }
        let next = Connection(bookmark: bookmark, folderName: url.lastPathComponent, deviceID: deviceID)
        try FileManager.default.createDirectory(at: storageURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(next).write(to: storageURL, options: .atomic)
        connection = next
        folderName = next.folderName
        lastSync = nil
        lastExchange = nil
        status = "Ожидание синхронизации"
        requestSync()
    }

    public func disconnect() throws {
        guard !isSyncing else { throw TaktError.storage("Дождитесь завершения синхронизации") }
        guard var next = connection, next.isEnabled else { return }
        next.enabled = false
        try JSONEncoder().encode(next).write(to: storageURL, options: .atomic)
        scheduled?.cancel()
        scheduled = nil
        connection = next
        folderName = nil
        lastSync = nil
        lastExchange = nil
        status = "Папка не выбрана"
    }

    public func requestSync() {
        guard connection?.isEnabled == true else { return }
        if isSyncing { needsAnotherPass = true; return }
        scheduled?.cancel()
        scheduled = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(600)) } catch { return }
            self?.scheduled = nil
            await self?.synchronize()
        }
    }

    public func run() async {
        while !Task.isCancelled {
            await synchronize()
            do { try await Task.sleep(for: .seconds(15)) } catch { return }
        }
    }

    public func synchronize() async {
        guard let connection, connection.isEnabled, !isSyncing, !Task.isCancelled else { return }
        scheduled?.cancel()
        scheduled = nil
        isSyncing = true
        defer {
            isSyncing = false
            if needsAnotherPass {
                needsAnotherPass = false
                requestSync()
            }
        }
        do {
            let folder = try Self.resolve(connection)
            let replicas = try await Self.readReplicas(at: folder)
            try Task.checkCancellation()
            // Edits can land while iCloud files are loading. Reconcile against the live database.
            let current = try snapshot()
            if lastExchange?.snapshot != current || lastExchange?.replicas != replicas {
                let result = try await Self.reconcile(current, replicas: replicas, deviceID: connection.deviceID)
                try Task.checkCancellation()
                guard try snapshot() == current else {
                    needsAnotherPass = true
                    status = "Ожидание синхронизации"
                    return
                }
                if current != result.snapshot { try save(result.snapshot) }
                var published = replicas
                if replicas.first(where: { $0.deviceID == connection.deviceID }) != result.replica {
                    try await Self.publish(result.replica, to: folder)
                    published.removeAll { $0.deviceID == connection.deviceID }
                    published.append(result.replica)
                    published.sort { $0.deviceID.uuidString < $1.deviceID.uuidString }
                }
                lastExchange = (result.snapshot, published)
            }
            lastSync = .now
            status = "Обмен с папкой завершён"
        } catch is CancellationError {
            return
        } catch {
            status = error.localizedDescription
        }
    }

    @concurrent private static func reconcile(
        _ snapshot: Snapshot, replicas: [CloudWorkspaceReplica], deviceID: UUID
    ) async throws -> (snapshot: Snapshot, replica: CloudWorkspaceReplica) {
        try CloudWorkspace.reconcile(snapshot, replicas: replicas, deviceID: deviceID)
    }

    private nonisolated static func beginAccess(to url: URL) throws -> Bool {
        let accessing = url.startAccessingSecurityScopedResource()
        #if os(iOS)
        guard accessing else { throw TaktError.storage("Нет доступа к папке. Выберите её в iCloud Drive повторно.") }
        #endif
        return accessing
    }

    private nonisolated static func resolve(_ connection: Connection) throws -> URL {
        var stale = false
        do {
            return try URL(resolvingBookmarkData: connection.bookmark, options: .withoutUI, relativeTo: nil, bookmarkDataIsStale: &stale)
        } catch {
            throw TaktError.storage("Не удалось открыть папку. Выберите её в iCloud Drive повторно.")
        }
    }

    private nonisolated static func refersToSameFolder(_ url: URL, as connection: Connection) -> Bool {
        guard let previous = try? resolve(connection) else { return false }
        return previous.standardizedFileURL == url.standardizedFileURL
    }

    private nonisolated static func fileName(for deviceID: UUID) -> String {
        "tolk-\(deviceID.uuidString.lowercased()).json"
    }

    private nonisolated static func deviceID(for fileName: String) -> UUID? {
        guard fileName.hasPrefix("tolk-"), fileName.hasSuffix(".json") else { return nil }
        return UUID(uuidString: String(fileName.dropFirst(5).dropLast(5)))
    }

    @concurrent private static func readReplicas(at folder: URL) async throws -> [CloudWorkspaceReplica] {
        let accessing = try beginAccess(to: folder)
        defer { if accessing { folder.stopAccessingSecurityScopedResource() } }
        let manager = FileManager.default
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .ubiquitousItemDownloadingStatusKey]
        let urls = try coordinatedRead(folder) { try manager.contentsOfDirectory(at: $0, includingPropertiesForKeys: Array(keys)) }
        var replicas: [CloudWorkspaceReplica] = []
        var downloading = false
        for url in urls {
            try Task.checkCancellation()
            var target = url
            let name = url.lastPathComponent
            if name.hasPrefix("."), name.hasSuffix(".icloud") {
                target = url.deletingLastPathComponent().appendingPathComponent(String(name.dropFirst().dropLast(7)))
            }
            guard let id = deviceID(for: target.lastPathComponent), target.lastPathComponent == fileName(for: id) else { continue }
            let values = try url.resourceValues(forKeys: keys)
            if values.isSymbolicLink == true { throw TaktError.invalid("Файл синхронизации ссылается на другой файл") }
            if target != url || values.ubiquitousItemDownloadingStatus == .notDownloaded {
                try manager.startDownloadingUbiquitousItem(at: target)
                downloading = true
                continue
            }
            guard values.isRegularFile == true else { throw TaktError.invalid("Повреждён файл синхронизации в папке iCloud Drive") }
            let data = try coordinatedRead(url) { try Data(contentsOf: $0) }
            let replica: CloudWorkspaceReplica
            do { replica = try JSONDecoder().decode(CloudWorkspaceReplica.self, from: data) }
            catch { throw TaktError.invalid("Не удалось прочитать файл синхронизации в папке iCloud Drive") }
            guard replica.deviceID == id else { throw TaktError.invalid("Повреждён идентификатор файла синхронизации") }
            replicas.append(replica)
        }
        if downloading { throw TaktError.storage("Ожидаем загрузку файлов из iCloud Drive") }
        return replicas.sorted { $0.deviceID.uuidString < $1.deviceID.uuidString }
    }

    @concurrent private static func publish(_ replica: CloudWorkspaceReplica, to folder: URL) async throws {
        let accessing = try beginAccess(to: folder)
        defer { if accessing { folder.stopAccessingSecurityScopedResource() } }
        let target = folder.appendingPathComponent(fileName(for: replica.deviceID))
        let payload = try JSONEncoder().encode(replica)
        let coordinator = NSFileCoordinator()
        var coordinationError: NSError?
        var result: Result<Void, Error>?
        coordinator.coordinate(writingItemAt: target, options: [], error: &coordinationError) { url in
            result = Result { try payload.write(to: url, options: .atomic) }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw TaktError.storage("Не удалось записать файл синхронизации") }
        try result.get()
    }

    private nonisolated static func coordinatedRead<T>(_ url: URL, read: (URL) throws -> T) throws -> T {
        let coordinator = NSFileCoordinator()
        var coordinationError: NSError?
        var result: Result<T, Error>?
        coordinator.coordinate(readingItemAt: url, options: [], error: &coordinationError) { url in
            result = Result { try read(url) }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw TaktError.storage("Не удалось прочитать папку синхронизации") }
        return try result.get()
    }
}
