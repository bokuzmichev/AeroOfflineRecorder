import SwiftUI
import AppKit
import UserNotifications

@main
enum Entry {
    static func main() {
        let args = CommandLine.arguments
        if args.count > 1, args[1].hasPrefix("--") {
            exit(CLI.run(Array(args.dropFirst())))
        }
        AeroOfflineRecorderApp.main()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        UNUserNotificationCenter.current().delegate = self
        Task { @MainActor in
            if AppState.shared.config.consentAccepted {
                AppState.shared.start()
            }
        }
    }
    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { AppState.shared.stopRecording() }
    }
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        if let path = response.notification.request.content.userInfo["folder"] as? String {
            NSWorkspace.shared.open(URL(fileURLWithPath: path))
        }
        completionHandler()
    }
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }
}

struct AeroPalette {
    static let lime = Color(red: AeroColor.limeR, green: AeroColor.limeG, blue: AeroColor.limeB)
    static let violet = Color(red: AeroColor.violetR, green: AeroColor.violetG, blue: AeroColor.violetB)
}

struct AeroOfflineRecorderApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var state = AppState.shared
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        MenuBarExtra {
            MenuContent().environmentObject(state)
        } label: {
            StatusLabel().environmentObject(state)
        }
        .menuBarExtraStyle(.menu)

        Window("Настройки AeroOfflineRecorder", id: "settings") {
            SettingsView().environmentObject(state)
        }
        .windowResizability(.contentSize)

        Window("AeroOfflineRecorder", id: "onboarding") {
            OnboardingView().environmentObject(state)
        }
        .windowResizability(.contentSize)
        .windowStyle(.hiddenTitleBar)
    }
}

struct StatusLabel: View {
    @EnvironmentObject var state: AppState
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Image(nsImage: state.menuImage)
            .onAppear {
                if state.needsOnboarding {
                    NSApp.activate(ignoringOtherApps: true)
                    openWindow(id: "onboarding")
                }
            }
    }
}

struct MenuContent: View {
    @EnvironmentObject var state: AppState
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text(state.statusLine)
        if let e = state.lastError { Text("⚠︎ " + String(e.prefix(80))) }
        Divider()
        if state.isRecording {
            Button("Остановить запись") { state.userStop() }
        } else {
            Button("Начать запись вручную") { state.startRecording(apps: state.activeApps, manual: true) }
                .disabled(state.needsOnboarding)
        }
        Toggle("Автозапись встреч", isOn: Binding(get: { state.config.autoRecord },
                                                  set: { state.config.autoRecord = $0; state.saveConfig() }))
            .disabled(state.needsOnboarding)
        Divider()
        Button("Открыть последнюю папку") { state.openLastFolder() }.disabled(state.lastFolder == nil)
        if state.pendingCount > 0 {
            Button("Обработать незавершённые (\(state.pendingCount))") { state.retryPending() }
        }
        Button("Папка с записями") { state.openRecordings() }
        Button("Настройки…") {
            NSApp.activate(ignoringOtherApps: true)
            openWindow(id: "settings")
        }
        Divider()
        Button("Выйти") { state.stopRecording(); NSApp.terminate(nil) }
    }
}

struct OnboardingView: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var step = 0
    @State private var downloading = false
    @State private var status = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("AeroOfflineRecorder")
                .font(.system(size: 28, weight: .regular))
            Text("локальная запись и расшифровка звонков")
                .foregroundStyle(.secondary)
            if step == 0 {
                consent
            } else {
                modelStep
            }
        }
        .padding(28)
        .frame(width: 560)
        .tint(AeroPalette.lime)
        .onAppear {
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    private var consent: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Перед началом")
                .font(.headline)
            Text("Приложение записывает звук встреч на этот Mac: ваш микрофон и системный звук (собеседники). Расшифровка делается локально через Whisper. Файлы остаются у вас в папке «Документы / AeroOfflineRecorder». Никуда в облако они сами не отправляются.")
            Text("Если вы записываете разговор, предупредите участников. Ненужные записи удаляйте сами. Ошибки и вопросы — в личку Борису.")
                .font(.callout)
            Text("Это напоминание о хорошей практике, не юридическая консультация.")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Понятно, продолжить") { step = 1 }
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private var modelStep: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Модель Whisper")
                .font(.headline)
            Text("Выберите модель для расшифровки. Она скачивается один раз (нужен интернет), дальше всё работает офлайн. Рекомендуем large-v3-turbo.")
            Picker("Модель", selection: $state.config.model) {
                ForEach(WhisperModel.allCases) { m in
                    Text(m.title + (m.isDownloaded ? " — уже скачана" : "")).tag(m)
                }
            }
            if downloading {
                ProgressView(value: state.downloadProgress)
                Text(status.isEmpty ? "Скачиваю…" : status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let e = state.lastError {
                Text(e).font(.caption).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button(downloading ? "Скачиваю…" : (state.config.model.isDownloaded ? "Готово" : "Скачать и начать")) {
                    finish()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(downloading)
            }
        }
    }

    private func finish() {
        state.saveConfig()
        if state.config.model.isDownloaded {
            state.acceptConsent()
            dismiss()
            return
        }
        downloading = true
        status = "Скачиваю модель…"
        Task {
            await state.downloadSelectedModel()
            downloading = false
            if state.config.model.isDownloaded {
                state.acceptConsent()
                dismiss()
            }
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject var state: AppState
    @State private var extraIds = ""
    @State private var downloading = false

    var body: some View {
        Form {
            Section("Запись") {
                Toggle("Автоматически записывать встречи", isOn: $state.config.autoRecord)
                Toggle("Звонки в браузере (Meet, Teams, Телемост…)", isOn: $state.config.recordBrowsers)
                Toggle("Любое приложение, включившее микрофон", isOn: $state.config.recordAnyApp)
                Stepper("Остановка через \(Int(state.config.graceSeconds)) с после выключения микрофона",
                        value: $state.config.graceSeconds, in: 5...300, step: 5)
                Stepper("Не сохранять записи короче \(Int(state.config.minDurationSeconds)) с",
                        value: $state.config.minDurationSeconds, in: 0...600, step: 15)
                TextField("Доп. приложения (bundle id через запятую)", text: $extraIds)
                Toggle("Запускать при входе в систему", isOn: Binding(get: { state.launchAtLogin },
                                                                      set: { state.launchAtLogin = $0 }))
                Text("Записи сохраняются в «Документы / AeroOfflineRecorder».")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Расшифровка") {
                Picker("Модель Whisper", selection: $state.config.model) {
                    ForEach(WhisperModel.allCases) { m in
                        Text(m.title + (m.isDownloaded ? " — скачана" : "")).tag(m)
                    }
                }
                if downloading {
                    ProgressView(value: state.downloadProgress)
                }
                Button(downloading ? "Скачиваю…" : "Скачать выбранную модель") {
                    downloading = true
                    Task {
                        await state.downloadSelectedModel()
                        downloading = false
                    }
                }.disabled(downloading || state.config.model.isDownloaded)
                Toggle("Отсекать тишину (VAD)", isOn: $state.config.useVAD)
                Toggle("Хранить исходные WAV-дорожки", isOn: $state.config.keepWav)
                Text("Расшифровка только локально, через whisper.cpp внутри приложения.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Сохранить") { save() }.keyboardShortcut(.defaultAction)
            }
        }
        .formStyle(.grouped)
        .frame(width: 560)
        .padding()
        .tint(AeroPalette.violet)
        .onAppear { extraIds = state.config.extraBundleIds.joined(separator: ", ") }
    }

    private func save() {
        state.config.extraBundleIds = extraIds.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        state.saveConfig()
    }
}
