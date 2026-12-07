import AppKit
import SwiftUI
import TaktCore

struct CloudDriveSettingsSection: View {
    let sync: CloudDriveSync
    @ViewState private var connectionError: String?

    var body: some View {
        Section("Синхронизация через iCloud Drive") {
            if let folderName = sync.folderName {
                LabeledContent("Папка", value: folderName)
                if let lastSync = sync.lastSync {
                    LabeledContent("Последняя проверка", value: lastSync.formatted(date: .abbreviated, time: .shortened))
                }
                HStack {
                    Button("Синхронизировать") { Task { await sync.synchronize() } }
                    Button("Отключить") { disconnect() }
                }
                .disabled(sync.isSyncing)
            } else {
                Text("Выберите отдельную личную папку в iCloud Drive. Укажите эту же папку в Толке на iPhone для обмена задачами, заметками, проектами и тегами.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("Выбрать папку…") { chooseFolder() }
            }
            Text(sync.isSyncing ? "Проверяем папку…" : connectionError ?? sync.status)
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.title = "Папка синхронизации Толка"
        panel.message = "Выберите или создайте личную папку в iCloud Drive."
        panel.prompt = "Подключить"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try sync.connect(to: url)
            connectionError = nil
        } catch {
            connectionError = error.localizedDescription
        }
    }

    private func disconnect() {
        do {
            try sync.disconnect()
            connectionError = nil
        } catch {
            connectionError = error.localizedDescription
        }
    }
}
