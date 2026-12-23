#if targetEnvironment(macCatalyst)
import SwiftUI
import UIKit

extension MacUpdater {
    /// The row that opens the Software Update page. The Settings screens reload it on `macUpdaterChanged`.
    func settingsRow(open: @escaping (UIViewController) -> Void) -> SettingsRow {
        let (detail, color): (String?, UIColor) = switch state {
        case .unavailable: ("Off", .systemGray)
        case .idle: (lastChecked == nil ? nil : "Up to Date", .systemGray)
        case .checking: ("Checking…", .systemGray)
        case .downloading: ("Downloading…", .systemBlue)
        case .ready: ("Ready to Install", .systemGreen)
        case .failed: ("Couldn't Update", .systemOrange)
        }
        return SettingsRow(title: "Software Update", detail: detail, icon: "arrow.triangle.2.circlepath", color: color) {
            let page = UIHostingController(rootView: MacUpdateView())
            page.title = "Software Update"
            page.navigationItem.largeTitleDisplayMode = .never
            open(page)
        }
    }
}

#if DEBUG
extension MacUpdater {
    /// Writes a screenshot of the page in each state, at the Settings window's size.
    static func runPageChecks(in window: UIWindow) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("UpdatePageChecks")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let navigation = UINavigationController()
        window.overrideUserInterfaceStyle = .dark
        window.rootViewController = navigation
        shared.settingsRow { navigation.setViewControllers([$0], animated: false) }.action?()
        let new = MacReleases.Version(number: "1.0", build: "202612230554")
        let states: [(String, State, Double, Date?)] = [
            ("1-not-checked", .idle, 0, nil), ("2-up-to-date", .idle, 0, Date()), ("3-checking", .checking, 0, nil),
            ("4-downloading", .downloading(new), 0.6, Date()), ("5-ready", .ready(new), 0, Date()),
            ("6-failed", .failed("GitHub answered with error 403. Try again later."), 0, Date()),
            ("7-unavailable", .unavailable("Move TinyBot to the Applications folder and open it from there to get updates."), 0, nil)
        ]
        for (name, state, progress, checked) in states {
            shared.simulate(state, progress: progress, lastChecked: checked)
            try await Task.sleep(for: .seconds(1))
            let bounds = CGRect(x: 0, y: 0, width: 620, height: 560)
            navigation.view.frame = bounds
            navigation.view.layoutIfNeeded()
            let image = UIGraphicsImageRenderer(bounds: bounds).image { _ in navigation.view.drawHierarchy(in: bounds, afterScreenUpdates: true) }
            try image.pngData()?.write(to: folder.appendingPathComponent(name + ".png"))
        }
        print("UPDATE_PAGE_CHECKS_COMPLETE \(folder.path)")
    }
}
#endif

/// How this copy stands against the newest release, around the app's icon, with the one thing to do next.
private struct MacUpdateView: View {
    private let updater = MacUpdater.shared
    @State private var automatic = MacUpdater.automatic

    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                VStack(spacing: 20) {
                    icon
                    VStack(spacing: 6) {
                        Text(title).font(.title2.bold())
                        Text(detail).font(.subheadline).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .multilineTextAlignment(.center)
                    action.frame(minHeight: 50)
                }
                if !unavailable { options }
            }
            .frame(maxWidth: 440)
            .padding(.horizontal, 24)
            .padding(.vertical, 36)
            .frame(maxWidth: .infinity)
            .animation(.smooth, value: updater.state)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(Color(uiColor: .systemGroupedBackground))
    }

    private var icon: some View {
        Image("BrandIcon").resizable().scaledToFit()
            .frame(width: 96, height: 96)
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(alignment: .bottomTrailing) {
                if let badge {
                    Image(systemName: badge.symbol)
                        .font(.system(size: 28, weight: .semibold))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, badge.color)
                        .background(Circle().fill(Color(uiColor: .systemGroupedBackground)).padding(-3))
                        .offset(x: 9, y: 9)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .accessibilityHidden(true)
    }

    private var badge: (symbol: String, color: Color)? {
        switch updater.state {
        case .idle: updater.lastChecked == nil ? nil : ("checkmark.circle.fill", .green)
        case .checking: nil
        case .downloading, .ready: ("arrow.down.circle.fill", .blue)
        case .failed: ("exclamationmark.circle.fill", .orange)
        case .unavailable: ("minus.circle.fill", .gray)
        }
    }

    private var unavailable: Bool {
        if case .unavailable = updater.state { true } else { false }
    }

    private var title: String {
        switch updater.state {
        case .unavailable: "Updates are off for this copy"
        case .idle: updater.lastChecked == nil ? "TinyBot \(updater.version.number)" : "TinyBot is up to date"
        case .checking: "Checking for updates…"
        case .downloading: "Downloading update…"
        case .ready: "An update is ready"
        case .failed: "TinyBot couldn't update"
        }
    }

    private var detail: String {
        switch updater.state {
        case .unavailable(let why), .failed(let why): why
        case .idle, .checking: describe(updater.version)
        case .downloading(let version): describe(version)
        case .ready(let version): describe(version) + "\nIt's installed when you quit, or you can restart now."
        }
    }

    /// The date tells releases apart: the version number rarely changes.
    private func describe(_ version: MacReleases.Version) -> String {
        guard let date = version.date else { return "Version \(version.name)" }
        return "Version \(version.number) · \(date.formatted(date: .abbreviated, time: .shortened))"
    }

    @ViewBuilder private var action: some View {
        switch updater.state {
        case .unavailable:
            EmptyView()
        case .checking:
            ProgressView()
        case .downloading:
            ProgressView(value: updater.progress).frame(maxWidth: 260)
                .accessibilityLabel("Download")
        case .ready:
            Button("Restart to Update") { updater.restartToUpdate() }
                .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.large)
        case .idle, .failed:
            Button(updater.state == .idle ? "Check for Updates" : "Try Again") { Task { await updater.check() } }
                .buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.large)
        }
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Update Automatically", isOn: $automatic)
                .padding(.horizontal, 16).padding(.vertical, 11)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: .rect(cornerRadius: 16, style: .continuous))
                .onChange(of: automatic) { _, on in
                    MacUpdater.automatic = on
                    if on { Task { await updater.check() } }
                }
            Group {
                Text("Updates come from TinyBot's releases on GitHub and must be signed by its developer.")
                if let checked = updater.lastChecked {
                    Text("Last checked \(checked.formatted(date: .abbreviated, time: .shortened)).")
                }
            }
            .font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 16)
        }
    }
}
#endif
