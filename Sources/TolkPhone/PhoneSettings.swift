import SwiftUI
import UIKit
import UniformTypeIdentifiers
import UserNotifications
import TaktCore

enum PhoneAppearance: String, CaseIterable, Identifiable {
    case system, light, dark

    var id: Self { self }

    var title: String {
        switch self {
        case .system: "Как в iOS"
        case .light: "Светлая"
        case .dark: "Тёмная"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

struct PhoneSettingsView: View {
    let store: PhoneStore
    @Binding var appearance: PhoneAppearance
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var pickingFolder = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                notificationSettings
                reminderDefaults
                cloudSettings
                Section("Интерфейс") {
                    Picker("Тема", selection: $appearance) {
                        ForEach(PhoneAppearance.allCases) { Text($0.title).tag($0) }
                    }
                    Toggle("Тактильный отклик", isOn: Binding(get: { store.hapticsEnabled }, set: { enabled in
                        updatePreferences { $0.completionHapticsEnabled = enabled }
                    }))
                }
            }
            .environment(\.locale, Locale(identifier: "ru_RU"))
            .environment(\.calendar, calendar)
            .environment(\.timeZone, calendar.timeZone)
            .navigationTitle("Настройки")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Готово") { dismiss() } } }
            .sheet(isPresented: $pickingFolder) {
                CloudFolderPicker { url in
                    pickingFolder = false
                    if let url { perform { try sync.connect(to: url) } }
                }
            }
            .alert("Настройки", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("ОК", role: .cancel) { errorMessage = nil }
            } message: { Text(errorMessage ?? "") }
            .task { await store.refreshNotifications() }
        }
    }

    private var notifications: PhoneNotifications { store.notifications }
    private var sync: CloudDriveSync { store.cloud }
    private var preferences: Preferences { store.snapshot.preferences }
    private var calendar: Calendar { Dates.calendar(zone: preferences.timeZone) }

    private var notificationSettings: some View {
        Section {
            LabeledContent("Уведомления на iPhone", value: authorizationText)
            if notifications.authorizationStatus == .notDetermined {
                Button("Разрешить уведомления") {
                    Task { await notifications.requestAuthorization(for: store.snapshot) }
                }
                .accessibilityIdentifier("allowNotifications")
            } else if notifications.authorizationStatus != nil {
                Button("Настройки уведомлений iOS") {
                    if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
                }
            }
            if notifications.isAuthorized {
                if let next = notifications.nextReminder {
                    LabeledContent("Ближайшее напоминание", value: next.formatted(dateAndTime))
                } else {
                    Text("Нет запланированных напоминаний").foregroundStyle(.secondary)
                }
                Button("Отправить тестовое уведомление") { Task { await notifications.sendTest() } }
                    .accessibilityIdentifier("testNotification")
                if notifications.testScheduled {
                    Text("Тестовое уведомление поставлено в очередь iOS.").font(.footnote).foregroundStyle(.secondary)
                }
            }
            if let error = notifications.errorMessage {
                Text(error).font(.footnote).foregroundStyle(.red)
            }
        } header: {
            Text("Уведомления")
        } footer: {
            Text("iPhone напоминает о задачах после их загрузки. Время фонового обмена выбирает iOS. Для срочной задачи с Mac откройте «Толк» на iPhone.")
        }
    }

    private var authorizationText: String {
        switch notifications.authorizationStatus {
        case nil: "Проверяем…"
        case .notDetermined: "Нужно разрешение"
        case .denied: "Выключены в iOS"
        case .provisional: "Доставляются тихо"
        case .authorized, .ephemeral: notifications.alertSetting == .disabled ? "Баннеры выключены" : "Разрешены"
        @unknown default: "Откройте настройки iOS"
        }
    }

    private var reminderDefaults: some View {
        Section {
            Picker("Задачи со временем", selection: timedDefault) {
                Text("Без напоминания").tag(nil as Int?)
                ForEach(timedChoices, id: \.self) { minutes in
                    Text(minutes == 0 ? "В начале задачи" : "За \(minutes) мин.").tag(Optional(minutes))
                }
            }
            Toggle("Задачи на весь день", isOn: allDayDefaultEnabled)
            if allDayDefaultEnabled.wrappedValue {
                DatePicker("Время напоминания", selection: allDayDefaultTime, displayedComponents: .hourAndMinute)
            }
        } header: {
            Text("Напоминания по умолчанию")
        } footer: {
            Text("Эти настройки действуют на iPhone. Напоминания, заданные в самой задаче, синхронизируются с Mac.")
        }
    }

    private var timedChoices: [Int] {
        Array(Set([0, 5, 15, 30, 60] + (preferences.defaultTimedReminderOffsets ?? []))).sorted()
    }

    private var timedDefault: Binding<Int?> {
        Binding(get: { preferences.defaultTimedReminderOffsets?.first }, set: { minutes in
            updatePreferences { $0.defaultTimedReminderOffsets = minutes.map { [$0] } ?? [] }
        })
    }

    private var allDayDefaultEnabled: Binding<Bool> {
        Binding(get: { !(preferences.defaultAllDayReminders ?? []).isEmpty }, set: { enabled in
            updatePreferences { $0.defaultAllDayReminders = enabled ? [AllDayReminder()] : [] }
        })
    }

    private var allDayDefaultTime: Binding<Date> {
        Binding(get: {
            let minute = preferences.defaultAllDayReminders?.first?.minuteOfDay ?? 9 * 60
            return calendar.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: .now) ?? .now
        }, set: { time in
            let minute = calendar.component(.hour, from: time) * 60 + calendar.component(.minute, from: time)
            updatePreferences {
                var rule = $0.defaultAllDayReminders?.first ?? AllDayReminder()
                rule.minuteOfDay = minute
                $0.defaultAllDayReminders = [rule]
            }
        })
    }

    private var cloudSettings: some View {
        Section("iCloud Drive") {
            LabeledContent("Папка", value: sync.folderName ?? "Не выбрана")
            if sync.isSyncing { ProgressView("Синхронизация…") }
            else { Text(sync.status).foregroundStyle(.secondary) }
            if let date = sync.lastSync {
                LabeledContent("Последний обмен", value: date.formatted(dateAndTime))
            }
            Button(sync.folderName == nil ? "Выбрать папку" : "Выбрать папку заново") { pickingFolder = true }
                .disabled(sync.isSyncing)
            if sync.folderName != nil {
                Button("Синхронизировать сейчас") { Task { await store.synchronize() } }
                    .disabled(sync.isSyncing)
                Button("Отключить", role: .destructive) { perform { try sync.disconnect() } }
                    .disabled(sync.isSyncing)
            }
        }
    }

    private var dateAndTime: Date.FormatStyle {
        Date.FormatStyle(date: .abbreviated, time: .shortened, locale: Locale(identifier: "ru_RU"), calendar: calendar, timeZone: calendar.timeZone)
    }

    private func updatePreferences(_ update: (inout Preferences) -> Void) {
        if !store.updatePreferences(update) {
            errorMessage = store.errorMessage
            store.errorMessage = nil
        }
    }

    private func perform(_ action: () throws -> Void) {
        do { try action() } catch { errorMessage = error.localizedDescription }
    }
}

private struct CloudFolderPicker: UIViewControllerRepresentable {
    let didPick: (URL?) -> Void

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder], asCopy: false)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ picker: UIDocumentPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(didPick: didPick) }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let didPick: (URL?) -> Void

        init(didPick: @escaping (URL?) -> Void) { self.didPick = didPick }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            didPick(urls.first)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { didPick(nil) }
    }
}
