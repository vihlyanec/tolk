import Foundation
import Observation
import Security

@MainActor @Observable final class PhoneUpdater {
    private(set) var status = "Готово к подключению iPhone."
    private(set) var isChecking = false
    var enabled: Bool {
        didSet {
            guard enabled != oldValue else { return }
            defaults.set(enabled, forKey: Self.preferenceKey)
            if enabled { start() }
            else { stop(); status = "Автообновление iPhone выключено." }
        }
    }

    private static let preferenceKey = "iphoneAutomaticUpdates"
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let bundleURL: URL
    @ObservationIgnored private let helper: URL
    @ObservationIgnored private let stateDirectory: URL
    @ObservationIgnored private var monitor: Task<Void, Never>?
    @ObservationIgnored private var verification: Task<Void, Never>?
    @ObservationIgnored private var process: Process?

    init?(bundle: Bundle = .main, dataDirectory: URL, defaults: UserDefaults = .standard) {
        guard let resources = bundle.resourceURL?.appendingPathComponent("iPhoneUpdate", isDirectory: true) else { return nil }
        let helper = resources.appendingPathComponent("install.py")
        guard FileManager.default.fileExists(atPath: helper.path),
              FileManager.default.fileExists(atPath: resources.appendingPathComponent("manifest.json").path) else { return nil }
        bundleURL = bundle.bundleURL
        self.helper = helper
        self.defaults = defaults
        stateDirectory = dataDirectory.appendingPathComponent("iPhoneUpdate", isDirectory: true)
        enabled = defaults.bool(forKey: Self.preferenceKey)
    }

    func start() {
        guard enabled, monitor == nil else { return }
        check()
        monitor = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
                self?.check()
            }
        }
    }

    func stop() {
        monitor?.cancel()
        monitor = nil
        verification?.cancel()
        verification = nil
        if let process, process.isRunning { process.terminate() }
        process = nil
        isChecking = false
    }

    func check(manual: Bool = false) {
        guard enabled, !isChecking else { return }
        isChecking = true
        let bundleURL = bundleURL
        verification = Task { [weak self] in
            let valid = await Self.hasValidSignature(bundleURL)
            guard let self, !Task.isCancelled else { return }
            self.verification = nil
            guard valid else {
                self.isChecking = false
                self.status = "Не прошла проверка подписи «Толка» для Mac."
                return
            }
            self.runInstaller(manual: manual)
        }
    }

    private func runInstaller(manual: Bool) {
        let task = Process()
        let output = Pipe()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        task.arguments = [helper.path, "--state-dir", stateDirectory.path] + (manual ? ["--manual"] : [])
        task.standardOutput = output
        task.standardError = FileHandle.nullDevice
        task.terminationHandler = { [weak self] completed in
            let data = output.fileHandleForReading.readDataToEndOfFile()
            let message = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            Task { @MainActor [weak self] in
                guard let self, self.process === completed else { return }
                self.process = nil
                self.isChecking = false
                self.status = completed.terminationStatus == 0 && !message.isEmpty
                    ? message : "Не удалось запустить помощник обновления. Проверьте установку Xcode."
            }
        }
        do {
            try task.run()
            process = task
        } catch {
            isChecking = false
            status = "Не удалось запустить помощник обновления. Проверьте установку Xcode."
        }
    }

    @concurrent nonisolated private static func hasValidSignature(_ bundleURL: URL) async -> Bool {
        var running: SecCode?
        var runningStatic: SecStaticCode?
        var requirement: SecRequirement?
        var code: SecStaticCode?
        guard SecCodeCopySelf([], &running) == errSecSuccess, let running,
              SecCodeCopyStaticCode(running, [], &runningStatic) == errSecSuccess, let runningStatic,
              SecCodeCopyDesignatedRequirement(runningStatic, [], &requirement) == errSecSuccess, let requirement,
              SecStaticCodeCreateWithPath(bundleURL as CFURL, [], &code) == errSecSuccess, let code else { return false }
        let flags = SecCSFlags(rawValue: UInt32(kSecCSStrictValidate | kSecCSCheckNestedCode))
        return SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess
    }
}
