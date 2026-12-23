#if targetEnvironment(macCatalyst)
import Foundation
import os
import Security
import UIKit

extension Notification.Name {
    static let macUpdaterChanged = Notification.Name("macUpdaterChanged")
}

/// Keeps the Mac app current: finds the newest Mac release on GitHub (`MacReleases`), downloads its zip,
/// checks that it is this app signed with Developer ID by the same team, and keeps it in
/// Application Support/TinyBot/Updates. The staged app takes this one's place as the app quits, so the
/// next launch is the new version. It never quits a running app on its own, as that would drop the robot.
///
/// The app is Mac Catalyst, so there is no AppKit or `Process` here: tools run through `posix_spawn`,
/// alerts are UIKit's and quitting goes through `NSApplication` by name.
///
/// Only a Developer ID copy in a folder it can write to updates itself; a development build or a copy run
/// straight from the disk image says why it can't. Launch arguments for testing: `-updateFeed <url>`
/// (another release list, whose zip may be anywhere), `-updateBuild <n>` (pretend to be build n) and
/// `-updateRestart` (restart into the update as soon as it is ready).
final class MacUpdater {
    static let shared = MacUpdater()

    enum State: Equatable {
        /// This copy can't update itself; the text says why.
        case unavailable(String)
        case idle
        case checking
        case downloading(String)
        /// Downloaded and checked; goes in when the app quits.
        case ready(String)
        case failed(String)
    }

    /// Each change is logged (Console, or `log stream --predicate 'subsystem == "me.syousif.RoboCar"'`).
    private(set) var state: State = .idle {
        didSet {
            guard state != oldValue else { return }
            Self.log.notice("update: \(String(describing: self.state), privacy: .public)")
            NotificationCenter.default.post(name: .macUpdaterChanged, object: nil)
        }
    }
    private static let log = Logger(subsystem: "me.syousif.RoboCar", category: "MacUpdater")
    private(set) var lastChecked: Date?
    let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
    let build: String

    private let bundleURL = Bundle.main.bundleURL
    private let bundleID = Bundle.main.bundleIdentifier ?? ""
    private let team: String?
    private let feed: URL
    private let feedOverridden: Bool
    private var staged: URL?
    private var relaunch = false
    private var started = false

    private static let errorKey = "updateInstallError"
    nonisolated private static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("TinyBot/Updates", isDirectory: true)
    }

    nonisolated private struct Failure: LocalizedError { let message: String; var errorDescription: String? { message } }

    private init() {
        let args = CommandLine.arguments
        func arg(_ name: String) -> String? {
            guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
            return args[i + 1]
        }
        build = arg("-updateBuild") ?? Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
        let other = arg("-updateFeed").flatMap(URL.init(string:))
        feed = other ?? MacReleases.listURL
        feedOverridden = other != nil
        team = Self.developerIDTeam()
    }

    /// Look for new releases and install them on quit (Settings ▸ Software Update). On unless turned off.
    static var automatic: Bool {
        get { UserDefaults.standard.object(forKey: "autoUpdate") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "autoUpdate") }
    }

    var label: String { build.isEmpty ? version : "\(version) (\(build))" }
    var canCheck: Bool {
        switch state { case .unavailable, .checking, .downloading: false; default: true }
    }

    /// Called once at launch: clears out what an earlier update left, picks up one that was downloaded
    /// but never went in, and starts checking (now and every six hours) when updates are on.
    func start() {
        guard !started else { return }
        started = true
        if let why = unavailableReason() { state = .unavailable(why); return }
        // AppKit posts its own notification under Catalyst too; whichever comes first installs.
        for name in [UIApplication.willTerminateNotification, Notification.Name("NSApplicationWillTerminateNotification")] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { MacUpdater.shared.installOnQuit() }
            }
        }
        let d = UserDefaults.standard
        let failedLastTime = d.string(forKey: Self.errorKey)
        if let failedLastTime {
            d.removeObject(forKey: Self.errorKey)
            state = .failed(failedLastTime)
        }
        Task {
            await adoptStaged()
            // An update that was ready but didn't go in at the last quit (a crash, a forced quit, no quit
            // notification) goes in now, before any work is open.
            if staged != nil, failedLastTime == nil, Self.automatic { return restartToUpdate() }
            while true {
                if Self.automatic { await check() }
                if staged != nil, CommandLine.arguments.contains("-updateRestart") { return restartToUpdate() }
                try? await Task.sleep(for: .seconds(6 * 3600))
            }
        }
    }

    /// Looks for a newer release and downloads it. Returns once it is ready, or there is none.
    func check() async {
        guard canCheck else { return }
        let was = state
        state = .checking
        do {
            var request = URLRequest(url: feed, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            let (data, response) = try await URLSession.shared.data(for: request)
            if let status = (response as? HTTPURLResponse)?.statusCode, status != 200 {
                throw Failure(message: "GitHub answered with error \(status). Try again later.")
            }
            let latest = try MacReleases.newest(in: data, anyHost: feedOverridden)
            lastChecked = Date()
            guard let latest, MacReleases.isBuild(latest.build, newerThan: build) else {
                if case .ready = was { state = was } else { state = .idle }
                return
            }
            if let staged, Self.buildOf(staged) == latest.build { state = .ready(latest.name); return }
            state = .downloading(latest.name)
            let (file, answer) = try await URLSession.shared.download(from: latest.zip)
            if let status = (answer as? HTTPURLResponse)?.statusCode, status != 200 {
                try? FileManager.default.removeItem(at: file)
                throw Failure(message: "The update couldn't be downloaded (error \(status)).")
            }
            // Staging clears the folder, so an older update waiting there is gone from here on.
            staged = nil
            let (team, bundleID, build) = (team ?? "", bundleID, build)
            let app = try await Task.detached {
                defer { try? FileManager.default.removeItem(at: file) }
                return try Self.stage(zip: file, build: latest.build, current: build, team: team, bundleID: bundleID)
            }.value
            staged = app
            state = .ready(latest.name)
        } catch {
            // An update already waiting still goes in, so a later check that fails (offline) doesn't hide it.
            if staged != nil, case .ready = was { state = was } else { state = .failed(error.localizedDescription) }
        }
    }

    /// Quits; the update goes in on the way out and the new version opens.
    func restartToUpdate() {
        guard staged != nil else { return }
        relaunch = true
        // Swap now rather than in a quit notification: Catalyst doesn't always deliver one on the way out.
        installOnQuit()
        // A normal quit (NSApplication.shared.terminate(nil), reached by name).
        if let app = (NSClassFromString("NSApplication") as? NSObject.Type)?.value(forKey: "sharedApplication") as? NSObject {
            app.perform(NSSelectorFromString("terminate:"), with: nil)
        }
        // macOS cancels a quit while an alert or sheet is open. The new version is already in place, so leave anyway.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { exit(0) }
    }

    /// The menu's Check for Updates: checks, then says what it found.
    func checkFromMenu() async {
        await check()
        let alert: UIAlertController
        switch state {
        case .ready(let name):
            alert = UIAlertController(title: "TinyBot \(name) is ready", message: "It will be installed when you quit TinyBot.", preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "Later", style: .cancel))
            let restart = UIAlertAction(title: "Restart Now", style: .default) { _ in
                MainActor.assumeIsolated { MacUpdater.shared.restartToUpdate() }
            }
            alert.addAction(restart)
            alert.preferredAction = restart
        case .unavailable(let why), .failed(let why):
            alert = UIAlertController(title: "TinyBot couldn't update", message: why, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .cancel))
        case .checking, .downloading:
            alert = UIAlertController(title: "TinyBot is already checking", message: "Settings ▸ Software Update shows how far it is.", preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .cancel))
        case .idle:
            alert = UIAlertController(title: "TinyBot is up to date", message: "You have \(label).", preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .cancel))
        }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        var top = (scenes.first { $0.activationState == .foregroundActive } ?? scenes.first)?.keyWindow?.rootViewController
        while let next = top?.presentedViewController { top = next }
        top?.present(alert, animated: true)
    }

    // MARK: Installing

    /// Swaps the staged app in as this one quits. The running copy is moved aside first (a running
    /// app's bundle can be renamed), and put back if the new one can't take its place.
    func installOnQuit() {
        guard let staged, FileManager.default.fileExists(atPath: staged.path) else { return }
        self.staged = nil
        let fm = FileManager.default
        do {
            let holding = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: bundleURL, create: true)
            let old = holding.appendingPathComponent("previous.app")
            try fm.moveItem(at: bundleURL, to: old)
            do { try fm.moveItem(at: staged, to: bundleURL) } catch {
                try? fm.moveItem(at: old, to: bundleURL)
                throw error
            }
            try? fm.removeItem(at: holding)
            try? fm.removeItem(at: Self.folder)
        } catch {
            UserDefaults.standard.set("The downloaded update couldn't be installed: \(error.localizedDescription)", forKey: Self.errorKey)
        }
        guard relaunch else { return }
        // Opens the app again once this process is gone.
        Self.spawn("/bin/sh", ["-c", #"while kill -0 "$0" 2>/dev/null; do sleep 0.1; done; exec /usr/bin/open "$1""#,
                              String(ProcessInfo.processInfo.processIdentifier), bundleURL.path], wait: false)
    }

    /// An update downloaded earlier that never went in (the app crashed, the Mac restarted) is used
    /// again after the same checks; anything else in the folder is left over and removed.
    private func adoptStaged() async {
        let (team, bundleID, build) = (team ?? "", bundleID, build)
        let found = await Task.detached { () -> URL? in
            let fm = FileManager.default
            for dir in (try? fm.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: nil)) ?? [] {
                if MacReleases.isBuild(dir.lastPathComponent, newerThan: build), let app = Self.app(in: dir),
                   (try? Self.verify(app, build: dir.lastPathComponent, team: team, bundleID: bundleID)) != nil {
                    return app
                }
            }
            try? fm.removeItem(at: Self.folder)
            return nil
        }.value
        guard let found, let info = NSDictionary(contentsOf: found.appendingPathComponent("Contents/Info.plist")) else { return }
        staged = found
        if case .failed = state { return }
        state = .ready("\(info["CFBundleShortVersionString"] as? String ?? "") (\(info["CFBundleVersion"] as? String ?? ""))")
    }

    private func unavailableReason() -> String? {
        if team == nil { return "This copy of TinyBot isn't a signed release, so it doesn't update itself." }
        let folder = bundleURL.deletingLastPathComponent().path
        if bundleURL.path.contains("/AppTranslocation/") || !FileManager.default.isWritableFile(atPath: folder) {
            return "Move TinyBot to the Applications folder and open it from there to get updates."
        }
        return nil
    }

    // MARK: Checks (off the main actor)

    /// Unpacks the zip into Updates/<build>/ and returns the app in it, checked.
    nonisolated private static func stage(zip: URL, build: String, current: String, team: String, bundleID: String) throws -> URL {
        guard MacReleases.isBuild(build, newerThan: current) else { throw Failure(message: "The download isn't newer than this version.") }
        let fm = FileManager.default
        try? fm.removeItem(at: folder)
        let dir = folder.appendingPathComponent(build, isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        do {
            guard spawn("/usr/bin/ditto", ["-x", "-k", zip.path, dir.path]) == 0, let app = app(in: dir) else {
                throw Failure(message: "The update couldn't be unpacked.")
            }
            try verify(app, build: build, team: team, bundleID: bundleID)
            return app
        } catch {
            try? fm.removeItem(at: folder)
            throw error
        }
    }

    /// Runs a tool with its input and output closed (Catalyst has no `Process`). Returns its exit status,
    /// or 0 right away without `wait`; -1 when it couldn't start.
    @discardableResult
    nonisolated private static func spawn(_ path: String, _ arguments: [String], wait: Bool = true) -> Int32 {
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        for fd in [STDIN_FILENO, STDOUT_FILENO, STDERR_FILENO] {
            posix_spawn_file_actions_addopen(&actions, fd, "/dev/null", fd == STDIN_FILENO ? O_RDONLY : O_WRONLY, 0)
        }
        var argv: [UnsafeMutablePointer<CChar>?] = ([path] + arguments).map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        var pid: pid_t = 0
        guard posix_spawn(&pid, path, &actions, nil, &argv, nil) == 0 else { return -1 }
        guard wait else { return 0 }
        var status: Int32 = 0
        while waitpid(pid, &status, 0) == -1 { if errno != EINTR { return -1 } }
        return (status & 0x7f) == 0 ? (status >> 8) & 0xff : -1
    }

    nonisolated private static func app(in dir: URL) -> URL? {
        (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil))?.first { $0.pathExtension == "app" }
    }

    nonisolated private static func buildOf(_ app: URL) -> String? {
        NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))?["CFBundleVersion"] as? String
    }

    /// The app must be the build the release named, and this app (same bundle ID) signed with a
    /// Developer ID certificate of the team that signed the running copy, with nothing altered.
    nonisolated private static func verify(_ app: URL, build: String, team: String, bundleID: String) throws {
        guard buildOf(app) == build else { throw Failure(message: "The update isn't the version GitHub named.") }
        let safe = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-"))
        guard !team.isEmpty, !bundleID.isEmpty, (team + bundleID).unicodeScalars.allSatisfy(safe.contains) else {
            throw Failure(message: "This copy of TinyBot isn't a signed release.")
        }
        let text = "anchor apple generic and identifier \"\(bundleID)\""
            + " and certificate 1[field.1.2.840.113635.100.6.2.6] exists"
            + " and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
            + " and certificate leaf[subject.OU] = \"\(team)\""
        var code: SecStaticCode?
        var requirement: SecRequirement?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess, let requirement else {
            throw Failure(message: "The update's signature couldn't be read.")
        }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
        let status = SecStaticCodeCheckValidity(code, flags, requirement)
        guard status == errSecSuccess else {
            let why = SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)"
            throw Failure(message: "The update isn't signed by TinyBot's developer (\(why)).")
        }
    }

    /// The team whose Developer ID signed the running app; nil for development, ad hoc and unsigned builds.
    nonisolated private static func developerIDTeam() -> String? {
        var me: SecCode?
        var mine: SecStaticCode?
        var info: CFDictionary?
        var requirement: SecRequirement?
        let text = "anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
        guard SecCodeCopySelf([], &me) == errSecSuccess, let me,
              SecCodeCopyStaticCode(me, [], &mine) == errSecSuccess, let mine,
              SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess, let requirement,
              SecCodeCheckValidity(me, [], requirement) == errSecSuccess,
              SecCodeCopySigningInformation(mine, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess else { return nil }
        let team = (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
        return team?.isEmpty == false ? team : nil
    }
}

// MARK: - Settings

extension MacUpdater {
    /// The row that opens the Software Update page. The Settings screens reload it on `macUpdaterChanged`.
    func settingsRow(open: @escaping (SettingsListController) -> Void) -> SettingsRow {
        let (detail, color): (String?, UIColor) = switch state {
        case .unavailable: ("Off", .systemGray)
        case .idle: (nil, .systemGray)
        case .checking: ("Checking…", .systemGray)
        case .downloading: ("Downloading…", .systemBlue)
        case .ready: ("Ready to Install", .systemGreen)
        case .failed: ("Couldn't Update", .systemOrange)
        }
        return SettingsRow(title: "Software Update", detail: detail, icon: "arrow.triangle.2.circlepath", color: color) {
            let page = SettingsListController(style: .insetGrouped) { MacUpdater.shared.sections() }
            page.title = "Software Update"
            page.navigationItem.largeTitleDisplayMode = .never
            open(page)
        }
    }

    private func sections() -> [SettingsSection] {
        let checked = lastChecked.map { "Last checked \($0.formatted(date: .abbreviated, time: .shortened))" }
        let status = switch state {
        case .unavailable: "Doesn't update itself"
        case .idle: checked == nil ? "Not checked yet" : "Up to date"
        case .checking: "Checking GitHub…"
        case .downloading(let name): "Downloading \(name)…"
        case .ready(let name): "\(name) is ready and goes in when you quit"
        case .failed: "Couldn't update"
        }
        var footer = checked
        if case .unavailable(let why) = state { footer = why }
        if case .failed(let why) = state { footer = why }
        var rows = [SettingsRow(title: "TinyBot \(label)", subtitle: status, icon: "desktopcomputer", color: .systemBlue, selectable: false)]
        if case .ready = state {
            rows.append(SettingsRow(title: "Restart to Update", tint: true) { MacUpdater.shared.restartToUpdate() })
        }
        var check = SettingsRow(title: "Check for Updates", tint: true) { Task { await MacUpdater.shared.check() } }
        if !canCheck { check.disabled = true; check.selectable = false }
        rows.append(check)
        var sections = [SettingsSection(rows: rows, footer: footer)]
        if case .unavailable = state { return sections }
        var automatic = SettingsRow(title: "Update Automatically", selectable: false)
        automatic.toggle = (Self.automatic, { on in
            Self.automatic = on
            if on { Task { await MacUpdater.shared.check() } }
        })
        sections.append(SettingsSection(rows: [automatic], footer: "New versions come from TinyBot's releases on GitHub, are checked against its developer's signature and go in when you quit."))
        return sections
    }
}
#endif
