import SwiftUI
import AppKit
import UniformTypeIdentifiers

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

    var body: some Scene {
        WindowGroup {
            MainContentView()
                .frame(minWidth: 640, idealWidth: 680, minHeight: 540, idealHeight: 600)
        }
        .windowResizability(.contentMinSize)
    }
}

// MARK: - Main View

private struct MainContentView: View {
    enum Tab: Hashable {
        case extensionSetup
        case inspector
    }

    @State private var selectedTab: Tab = .extensionSetup
    @State private var report: MessageInspector.Report? = nil
    @State private var statusBanner: String? = nil
    @State private var isDropTargeted = false

    private var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.2.0"
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()
            TabView(selection: $selectedTab) {
                extensionSetupTab
                    .tabItem {
                        Label("tab.extension", systemImage: "envelope.badge.shield.half.filled")
                    }
                    .tag(Tab.extensionSetup)

                inspectorTab
                    .tabItem {
                        Label("tab.inspector", systemImage: "wrench.and.screwdriver")
                    }
                    .tag(Tab.inspector)
            }
            .padding(16)
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var headerBar: some View {
        HStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("Mail Filename Fix")
                        .font(.title3.weight(.semibold))
                    Text("v\(appVersion)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.quaternary, in: Capsule())
                }
                Text("app.subtitle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Label("badge.offline", systemImage: "lock.shield")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(.quaternary.opacity(0.6), in: Capsule())
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    // MARK: - Tab 1: Mail Extension Setup

    private var extensionSetupTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // Setup card
                VStack(alignment: .leading, spacing: 12) {
                    Text("setup.title")
                        .font(.headline)

                    VStack(alignment: .leading, spacing: 8) {
                        stepRow(1, "setup.step1")
                        stepRow(2, "setup.step2")
                        stepRow(3, "setup.step3")
                    }

                    HStack(spacing: 10) {
                        Button {
                            openAppleMail()
                        } label: {
                            Label("setup.openMail", systemImage: "envelope")
                        }
                        .buttonStyle(.borderedProminent)

                        Button {
                            exportSampleEML()
                        } label: {
                            Label("setup.exportSample", systemImage: "square.and.arrow.down")
                        }
                        .buttonStyle(.bordered)
                    }
                    .padding(.top, 4)
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(.separator.opacity(0.5), lineWidth: 1)
                )

                // Capabilities grid
                Text("features.title")
                    .font(.headline)
                    .padding(.top, 2)

                VStack(spacing: 10) {
                    featureRow(icon: "doc.text.magnifyingglass", color: .blue, title: "feature.filenames.title", desc: "feature.filenames.desc")
                    featureRow(icon: "shippingbox", color: .orange, title: "feature.tnef.title", desc: "feature.tnef.desc")
                    featureRow(icon: "text.quote", color: .purple, title: "feature.headers.title", desc: "feature.headers.desc")
                    featureRow(icon: "character.book.closed", color: .teal, title: "feature.body.title", desc: "feature.body.desc")
                    featureRow(icon: "checkmark.shield", color: .green, title: "feature.safety.title", desc: "feature.safety.desc")
                }
            }
            .padding(4)
        }
    }

    private func stepRow(_ num: Int, _ key: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(num)")
                .font(.caption.bold().monospacedDigit())
                .frame(width: 20, height: 20)
                .background(Color.accentColor.opacity(0.15), in: Circle())
                .foregroundStyle(Color.accentColor)
            Text(key)
                .font(.callout)
        }
    }

    private func featureRow(icon: String, color: Color, title: LocalizedStringKey, desc: LocalizedStringKey) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(color)
                .frame(width: 28, height: 28)
                .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(desc)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(.separator.opacity(0.45), lineWidth: 1)
        )
    }

    // MARK: - Tab 2: Interactive Inspector & Repair Utility

    private var inspectorTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Drop zone & controls
            VStack(spacing: 10) {
                HStack(spacing: 12) {
                    Image(systemName: "arrow.down.doc")
                        .font(.title2)
                        .foregroundStyle(isDropTargeted ? Color.accentColor : .secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("inspector.dropTitle")
                            .font(.subheadline.weight(.semibold))
                        Text("inspector.dropSubtitle")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("inspector.openFile") {
                        openFilePanel()
                    }
                    .buttonStyle(.borderedProminent)
                }

                Divider()

                HStack(spacing: 8) {
                    Text("inspector.trySamples")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    ForEach(MessageInspector.Sample.allCases) { sample in
                        Button {
                            runSample(sample)
                        } label: {
                            Text(LocalizedStringKey("sample.\(sample.rawValue)"))
                                .font(.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    Spacer()
                }
            }
            .padding(14)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isDropTargeted ? Color.accentColor.opacity(0.08) : Color(nsColor: .controlBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(
                        isDropTargeted ? Color.accentColor : Color.secondary.opacity(0.25),
                        style: StrokeStyle(lineWidth: isDropTargeted ? 2 : 1, dash: isDropTargeted ? [] : [5, 3])
                    )
            )
            .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
                handleDrop(providers)
            }

            if let banner = statusBanner {
                Text(banner)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let report {
                reportView(report)
            } else {
                Spacer()
            }
        }
    }

    private func reportView(_ report: MessageInspector.Report) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                // Summary bar
                HStack(spacing: 10) {
                    Image(systemName: summaryIcon(report))
                        .foregroundStyle(summaryColor(report))
                        .font(.title3)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(report.sourceName)
                            .font(.subheadline.weight(.semibold))
                        summarySubtitle(report)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Text(String(format: "%.2f ms • %@", report.elapsedMs, ByteCountFormatter.string(fromByteCount: Int64(report.originalSize), countStyle: .file)))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .padding(12)
                .background(summaryColor(report).opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                // Action buttons
                if report.fixedData != nil || !report.attachments.isEmpty {
                    HStack(spacing: 10) {
                        if let fixedData = report.fixedData {
                            Button {
                                saveFixedEML(fixedData, suggestedName: fixedFileName(from: report.sourceName))
                            } label: {
                                Label("report.saveFixed", systemImage: "square.and.arrow.down")
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                        if !report.attachments.isEmpty {
                            Button {
                                extractAllAttachments(report.attachments)
                            } label: {
                                Label("report.extractAll", systemImage: "folder.badge.plus")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                        Spacer()
                    }
                }

                // Findings list
                if !report.findings.isEmpty {
                    VStack(spacing: 8) {
                        ForEach(report.findings) { finding in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(LocalizedStringKey("kind.\(finding.kind.rawValue)"))
                                        .font(.caption2.weight(.semibold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(kindColor(finding.kind).opacity(0.15), in: Capsule())
                                        .foregroundStyle(kindColor(finding.kind))
                                    Text(finding.field)
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                }

                                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 8, verticalSpacing: 4) {
                                    GridRow {
                                        Text("report.before")
                                            .font(.caption2.weight(.medium))
                                            .foregroundStyle(.secondary)
                                        Text(finding.before)
                                            .font(.caption.monospaced())
                                            .foregroundStyle(.red.opacity(0.85))
                                            .textSelection(.enabled)
                                            .lineLimit(3)
                                    }
                                    GridRow {
                                        Text("report.after")
                                            .font(.caption2.weight(.medium))
                                            .foregroundStyle(.secondary)
                                        Text(finding.after)
                                            .font(.caption.monospaced().weight(.medium))
                                            .foregroundStyle(.green)
                                            .textSelection(.enabled)
                                            .lineLimit(3)
                                    }
                                }
                            }
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(.separator.opacity(0.4), lineWidth: 1)
                            )
                        }
                    }
                }

                // Extracted attachments
                if !report.attachments.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(String(format: NSLocalizedString("report.attachments", comment: ""), report.attachments.count))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        ForEach(report.attachments) { att in
                            HStack {
                                Image(systemName: "paperclip")
                                    .foregroundStyle(.secondary)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(att.filename)
                                        .font(.caption.weight(.medium))
                                        .textSelection(.enabled)
                                    Text("\(att.mimeType) • \(ByteCountFormatter.string(fromByteCount: Int64(att.data.count), countStyle: .file))")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("report.saveOne") {
                                    saveSingleAttachment(att)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        }
                    }
                }
            }
            .padding(2)
        }
    }

    // MARK: - Actions & Helpers

    private func summaryIcon(_ r: MessageInspector.Report) -> String {
        if r.isProtectedSigned { return "lock.fill" }
        if r.wasFixed { return "checkmark.circle.fill" }
        return "checkmark.seal"
    }

    private func summaryColor(_ r: MessageInspector.Report) -> Color {
        if r.isProtectedSigned { return .orange }
        if r.wasFixed { return .green }
        return .blue
    }

    private func summarySubtitle(_ r: MessageInspector.Report) -> Text {
        if r.isProtectedSigned {
            return Text("report.signed")
        }
        if r.isStandaloneTNEF && !r.attachments.isEmpty {
            return Text(String(format: NSLocalizedString("report.tnefUnpacked", comment: ""), r.attachments.count))
        }
        if !r.findings.isEmpty {
            return Text(String(format: NSLocalizedString("report.repairedCount", comment: ""), r.findings.count))
        }
        return Text("report.clean")
    }

    private func kindColor(_ k: MessageInspector.ChangeKind) -> Color {
        switch k {
        case .filename: return .blue
        case .header: return .purple
        case .bodyCharset: return .teal
        case .tnef: return .orange
        }
    }

    private func openAppleMail() {
        if let mailURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.mail") {
            NSWorkspace.shared.openApplication(
                at: mailURL,
                configuration: NSWorkspace.OpenConfiguration()
            )
        }
    }

    private func runSample(_ sample: MessageInspector.Sample) {
        statusBanner = nil
        let data = sample.makeData()
        report = MessageInspector.inspect(data: data, sourceName: sample.filename)
    }

    private func exportSampleEML() {
        let sample = MessageInspector.Sample.brokenFilenames
        saveFixedEML(sample.makeData(), suggestedName: sample.filename)
    }

    private func openFilePanel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            loadFile(url)
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) else {
            return false
        }
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            guard let data = item as? Data,
                  let url = URL(dataRepresentation: data, relativeTo: nil) else { return }
            DispatchQueue.main.async {
                loadFile(url)
            }
        }
        return true
    }

    private func loadFile(_ url: URL) {
        statusBanner = nil
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else {
            statusBanner = NSLocalizedString("report.errorRead", comment: "")
            return
        }
        report = MessageInspector.inspect(data: data, sourceName: url.lastPathComponent)
    }

    private func fixedFileName(from original: String) -> String {
        let ns = original as NSString
        let ext = ns.pathExtension.isEmpty ? "eml" : ns.pathExtension
        let stem = ns.deletingPathExtension
        return "\(stem)-fixed.\(ext)"
    }

    private func saveFixedEML(_ data: Data, suggestedName: String) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = suggestedName
        if panel.runModal() == .OK, let url = panel.url {
            try? data.write(to: url, options: .atomic)
            statusBanner = NSLocalizedString("report.savedSuccess", comment: "")
        }
    }

    private func saveSingleAttachment(_ att: MessageInspector.ExtractedAttachment) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = att.filename
        if panel.runModal() == .OK, let url = panel.url {
            try? att.data.write(to: url, options: .atomic)
            statusBanner = NSLocalizedString("report.savedSuccess", comment: "")
        }
    }

    private func extractAllAttachments(_ attachments: [MessageInspector.ExtractedAttachment]) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let dir = panel.url {
            for att in attachments {
                let target = dir.appendingPathComponent(att.filename)
                try? att.data.write(to: target, options: .atomic)
            }
            statusBanner = NSLocalizedString("report.savedSuccess", comment: "")
        }
    }
}
