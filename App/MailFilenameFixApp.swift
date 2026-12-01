import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

@main
struct MailFilenameFixApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    private var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }

    var body: some Scene {
        WindowGroup {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Mail Filename Fix")
                        .font(.title2).bold()
                    Spacer()
                    if !appVersion.isEmpty {
                        Text("v\(appVersion)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Text("""
                Приложение-контейнер для расширения Apple Mail, которое на лету исправляет \
                ошибки кодировок и вложений во входящих письмах:
                • имена вложений (RFC 2231, «????.pdf», кракозябры, разорванные длинные имена);
                • вложения Outlook winmail.dat (распаковка в обычные файлы);
                • битые темы и имена отправителей, а также неверные кодировки текста писем.
                """)
                .fixedSize(horizontal: false, vertical: true)

                Divider()

                Text("""
                Включение:
                1. Откройте Почта → Настройки → Расширения.
                2. Включите «Filename Fix».
                3. Перезапустите Почту.

                Приложение должно оставаться в папке «Программы».
                """)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

                HStack {
                    Button("Открыть Почту") {
                        if let mailURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.mail") {
                            NSWorkspace.shared.openApplication(
                                at: mailURL,
                                configuration: NSWorkspace.OpenConfiguration()
                            )
                        }
                    }
                    .buttonStyle(.borderedProminent)

                    Spacer()

                    Button("Закрыть") {
                        NSApp.terminate(nil)
                    }
                }
            }
            .padding(24)
            .frame(width: 480)
        }
        .windowResizability(.contentSize)
    }
}
