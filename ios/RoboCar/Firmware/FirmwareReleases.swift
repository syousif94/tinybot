import Foundation

/// Firmware images published as GitHub releases of the TinyBot repository:
/// any release with a `tinybot-esp32-<version>.bin` attached.
nonisolated enum FirmwareReleases {
    static let repository = "syousif94/tinybot"
    static let listURL = URL(string: "https://api.github.com/repos/\(repository)/releases?per_page=30")!
    /// Downloads are only taken from the repository's own release files.
    static let downloadPrefix = "https://github.com/\(repository)/releases/download/"

    struct Release: Equatable {
        var version: String
        var fileName: String
        var url: URL
        var size: Int
        var published: Date?
    }

    /// The firmware releases in GitHub's release list, newest version first.
    /// Drafts, pre-releases and files from anywhere else are left out.
    static func parse(_ json: Data) -> [Release] {
        guard let list = try? JSONSerialization.jsonObject(with: json) as? [[String: Any]] else { return [] }
        let dates = ISO8601DateFormatter()
        var releases: [Release] = []
        for entry in list where entry["draft"] as? Bool != true && entry["prerelease"] as? Bool != true {
            for asset in entry["assets"] as? [[String: Any]] ?? [] {
                guard let name = asset["name"] as? String, let version = version(ofFileNamed: name),
                      let link = asset["browser_download_url"] as? String, link.hasPrefix(downloadPrefix), let url = URL(string: link),
                      let size = asset["size"] as? Int, size > 0,
                      !releases.contains(where: { $0.version == version }) else { continue }
                releases.append(Release(version: version, fileName: name, url: url, size: size,
                                        published: (entry["published_at"] as? String).flatMap(dates.date)))
            }
        }
        return releases.sorted { isVersion($0.version, newerThan: $1.version) }
    }

    /// "0.2.0" from "tinybot-esp32-0.2.0.bin"; nil for any other file.
    static func version(ofFileNamed name: String) -> String? {
        guard name.hasPrefix("tinybot-esp32-"), name.hasSuffix(".bin") else { return nil }
        let version = String(name.dropFirst("tinybot-esp32-".count).dropLast(".bin".count))
        return version.isEmpty || version.contains("/") ? nil : version
    }

    static func isVersion(_ a: String, newerThan b: String) -> Bool {
        a.compare(b, options: .numeric) == .orderedDescending
    }

    /// Where a downloaded release is kept, so it is fetched once.
    static func cachedFile(for release: Release) -> URL {
        let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Firmware", isDirectory: true)
        return folder.appendingPathComponent("tinybot-esp32-\(release.version).bin")
    }

    static func isDownloaded(_ release: Release) -> Bool {
        let size = (try? FileManager.default.attributesOfItem(atPath: cachedFile(for: release).path))?[.size] as? Int
        return size == release.size
    }
}
