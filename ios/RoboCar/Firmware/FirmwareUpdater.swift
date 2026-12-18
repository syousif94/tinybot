#if targetEnvironment(macCatalyst)
import UIKit
import UniformTypeIdentifiers

/// The Firmware settings page on Mac: finds ESP32 boards on USB, shows the
/// firmware each one runs, and writes the firmware image that comes with the
/// app (or a chosen file) to the selected board.
final class FirmwareUpdater: NSObject, UIDocumentPickerDelegate {
    private enum Installed { case checking, version(String), unknown }

    private var ports: [String] = []
    private var installed: [String: Installed] = [:]
    private var selectedPort: String?
    private var chosenImage: URL?
    private var stage: ESP32Flasher.Stage?
    private var result: (text: String, isError: Bool)?
    private var timer: Timer?
    private var releases: [FirmwareReleases.Release] = []
    private var releaseStatus: String? = "Checking GitHub…"
    private var downloading: String?
    private weak var page: SettingsListController?

    static func makePage() -> SettingsListController {
        let updater = FirmwareUpdater()
        let page = SettingsListController(style: .insetGrouped) { updater.sections() }
        page.title = "Firmware"
        page.navigationItem.largeTitleDisplayMode = .never
        updater.page = page
        updater.scan()
        updater.fetchReleases()
        updater.timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak updater] timer in
            guard let updater, updater.page != nil else { return timer.invalidate() }
            updater.scan()
        }
        return page
    }

    // MARK: - Image

    /// The image built by `esp32/scripts/build-release.sh`, bundled from `esp32/dist`.
    private static let bundledImage: URL? = {
        let folder = Bundle.main.resourceURL?.appendingPathComponent("dist")
        let files = (try? FileManager.default.contentsOfDirectory(at: folder ?? URL(fileURLWithPath: "/nonexistent"), includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.lastPathComponent.hasPrefix("tinybot-esp32-") && $0.pathExtension == "bin" }
            .max { $0.lastPathComponent.compare($1.lastPathComponent, options: .numeric) == .orderedAscending }
    }()

    private var image: URL? { chosenImage ?? Self.bundledImage }

    /// "0.2.0" from "tinybot-esp32-0.2.0.bin".
    private static func version(of url: URL) -> String? {
        FirmwareReleases.version(ofFileNamed: url.lastPathComponent)
    }

    // MARK: - GitHub releases

    private func fetchReleases() {
        var request = URLRequest(url: FirmwareReleases.listURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            let status = (response as? HTTPURLResponse)?.statusCode
            let found = status == 200 ? FirmwareReleases.parse(data ?? Data()) : []
            DispatchQueue.main.async {
                guard let self else { return }
                self.releases = found
                self.releaseStatus = if let error { "Could not reach GitHub: \(error.localizedDescription)" }
                    else if status != 200 { "GitHub answered with error \(status ?? 0). Try again later." }
                    else if found.isEmpty { "No firmware releases yet." }
                    else { nil }
                self.page?.reload()
            }
        }.resume()
    }

    /// Selects a release, downloading it first if it is not on this Mac yet.
    private func use(_ release: FirmwareReleases.Release) {
        guard stage == nil, downloading == nil else { return }
        let file = FirmwareReleases.cachedFile(for: release)
        if FirmwareReleases.isDownloaded(release) {
            chosenImage = file
            result = nil
            page?.reload()
            return
        }
        downloading = release.version
        releaseStatus = nil
        page?.reload()
        URLSession.shared.downloadTask(with: release.url) { [weak self] temporary, response, error in
            var failure = error?.localizedDescription
            if failure == nil {
                do {
                    guard let temporary, (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
                    let bytes = [UInt8](try Data(contentsOf: temporary))
                    guard bytes.count == release.size else { throw URLError(.cannotDecodeContentData) }
                    _ = try ESP32Flasher.flashSize(ofImage: bytes)
                    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try Data(bytes).write(to: file, options: .atomic)
                } catch {
                    failure = error.localizedDescription
                }
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.downloading = nil
                if let failure {
                    self.releaseStatus = "Could not download \(release.version): \(failure)"
                } else if self.stage == nil {
                    self.chosenImage = file
                    self.result = nil
                }
                self.page?.reload()
            }
        }.resume()
    }

    // MARK: - Boards

    private func scan() {
        guard stage == nil else { return }
        let found = ESP32Flasher.serialPorts()
        guard found != ports else { return }
        ports = found
        installed = installed.filter { found.contains($0.key) }
        if selectedPort.map(found.contains) != true { selectedPort = found.first }
        for port in found where installed[port] == nil { checkVersion(port) }
        page?.reload()
    }

    private func checkVersion(_ port: String, after delay: TimeInterval = 0) {
        installed[port] = .checking
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + delay) { [weak self] in
            let version = ESP32Flasher.installedVersion(port: port)
            DispatchQueue.main.async {
                guard let self, self.ports.contains(port), self.stage == nil else { return }
                self.installed[port] = version.map(Installed.version) ?? .unknown
                self.page?.reload()
            }
        }
    }

    // MARK: - Rows

    private func sections() -> [SettingsSection] {
        let flashing = stage != nil
        var boards = ports.map { port in
            let subtitle = switch installed[port] {
            case .version(let version): "TinyBot firmware \(version)"
            case .unknown: "No TinyBot firmware answered"
            default: "Checking…"
            }
            var row = SettingsRow(title: String(port.dropFirst("/dev/cu.".count)), subtitle: subtitle, icon: "cable.connector",
                                  color: port == selectedPort ? .systemGreen : .systemGray, checked: port == selectedPort) { [weak self] in
                guard let self, self.stage == nil else { return }
                self.selectedPort = port
                self.page?.reload()
            }
            row.selectable = !flashing
            return row
        }
        if boards.isEmpty {
            var none = SettingsRow(title: "No Board Found", icon: "cable.connector", color: .systemGray, selectable: false)
            none.disabled = true
            boards = [none]
        }
        var sections = [SettingsSection(header: "Board", rows: boards,
                                        footer: ports.isEmpty ? "Connect the ESP32 board's USB port to this Mac with a data cable." : nil)]

        var firmware: [SettingsRow] = []
        if let image {
            let title = Self.version(of: image).map { "TinyBot firmware \($0)" } ?? image.lastPathComponent
            let fromGitHub = image.deletingLastPathComponent() == FirmwareReleases.cachedFile(for: .init(version: "", fileName: "", url: image, size: 0)).deletingLastPathComponent()
            let source = chosenImage == nil ? "Included with this app" : fromGitHub ? "Downloaded from GitHub" : image.lastPathComponent
            firmware.append(SettingsRow(title: title, subtitle: source,
                                        icon: "memorychip", color: .systemIndigo, selectable: false))
        } else {
            firmware.append(SettingsRow(title: "No Firmware Included", icon: "memorychip", color: .systemGray, selectable: false))
        }
        if !flashing {
            firmware.append(SettingsRow(title: "Choose File…", tint: true) { [weak self] in self?.chooseFile() })
            if chosenImage != nil, Self.bundledImage != nil {
                firmware.append(SettingsRow(title: "Use Included Firmware", tint: true) { [weak self] in
                    self?.chosenImage = nil
                    self?.page?.reload()
                })
            }
        }
        sections.append(SettingsSection(header: "Firmware", rows: firmware))

        let bundledVersion = Self.bundledImage.flatMap { Self.version(of: $0) }
        let sizes = ByteCountFormatter()
        sizes.countStyle = .file
        let releaseRows = releases.prefix(6).map { release in
            let selected = chosenImage == FirmwareReleases.cachedFile(for: release)
            let newer = bundledVersion.map { FirmwareReleases.isVersion(release.version, newerThan: $0) } ?? true
            let date = release.published.map { $0.formatted(date: .abbreviated, time: .omitted) }
            let state = downloading == release.version ? "Downloading…"
                : FirmwareReleases.isDownloaded(release) ? "Downloaded" : sizes.string(fromByteCount: Int64(release.size))
            var row = SettingsRow(title: "TinyBot firmware \(release.version)",
                                  subtitle: [newer ? "Newer than the included firmware" : nil, date, state].compactMap { $0 }.joined(separator: " · "),
                                  icon: "arrow.down.circle.fill", color: newer ? .systemBlue : .systemGray, checked: selected) { [weak self] in self?.use(release) }
            row.selectable = !flashing && downloading == nil
            return row
        }
        let releaseFooter = releaseStatus ?? "Releases of github.com/\(FirmwareReleases.repository). Select one to download and use it."
        if releaseRows.isEmpty {
            var none = SettingsRow(title: releaseStatus == "Checking GitHub…" ? "Checking…" : "None Available", selectable: false)
            none.disabled = true
            sections.append(SettingsSection(header: "From GitHub", rows: [none], footer: releaseStatus == "Checking GitHub…" ? nil : releaseFooter))
        } else {
            sections.append(SettingsSection(header: "From GitHub", rows: Array(releaseRows), footer: releaseFooter))
        }

        let title = switch stage {
        case .connecting: "Connecting…"
        case .erasing: "Erasing…"
        case .writing(let fraction): "Writing… \(Int(fraction * 100))%"
        case .verifying: "Checking…"
        case .restarting: "Restarting…"
        case nil: "Flash Firmware"
        }
        var flash = SettingsRow(title: title, tint: true) { [weak self] in self?.confirmFlash() }
        if flashing || downloading != nil || selectedPort == nil || image == nil {
            flash.disabled = true
            flash.selectable = false
            flash.action = nil
        }
        let footer = flashing ? "Keep the board connected and powered."
            : result?.text ?? "The board's saved Wi-Fi network is kept. Motors and servos stop while the firmware is written."
        sections.append(SettingsSection(rows: [flash], footer: footer))
        return sections
    }

    // MARK: - Choosing a file

    private func chooseFile() {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [UTType(filenameExtension: "bin") ?? .data, .data])
        picker.delegate = self
        page?.present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { return }
        chosenImage = url
        result = nil
        page?.reload()
    }

    // MARK: - Flashing

    private func confirmFlash() {
        guard let port = selectedPort, let image else { return }
        let name = Self.version(of: image).map { "TinyBot firmware \($0)" } ?? image.lastPathComponent
        let alert = UIAlertController(title: "Flash \(name)?",
                                      message: "This replaces the firmware on \(port.dropFirst("/dev/cu.".count)). The motors and servos stop while it is written.",
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Flash", style: .default) { [weak self] _ in self?.flash(image, to: port) })
        page?.present(alert, animated: true)
    }

    private func flash(_ image: URL, to port: String) {
        guard stage == nil else { return }
        stage = .connecting
        result = nil
        page?.reload()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var failure: String?
            do {
                let scoped = image.startAccessingSecurityScopedResource()
                defer { if scoped { image.stopAccessingSecurityScopedResource() } }
                let bytes = [UInt8](try Data(contentsOf: image))
                var lastPercent = -1
                try ESP32Flasher.flash(image: bytes, port: port) { stage in
                    // One update per percent is plenty for the row's title.
                    if case .writing(let fraction) = stage {
                        guard Int(fraction * 100) != lastPercent else { return }
                        lastPercent = Int(fraction * 100)
                    }
                    DispatchQueue.main.async {
                        self?.stage = stage
                        self?.page?.reload()
                    }
                }
            } catch {
                failure = error.localizedDescription
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.stage = nil
                self.result = failure.map { ($0, true) } ?? ("Firmware written and checked. The board has restarted.", false)
                // The new firmware needs a moment to start before it answers.
                self.checkVersion(port, after: 2.5)
                self.page?.reload()
            }
        }
    }
}
#endif
