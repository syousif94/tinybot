import Foundation

/// Mac builds published as GitHub releases of the TinyBot repository by `scripts/release-mac.sh`:
/// tagged `mac-v<version>-<build>` with `TinyBot-<version>.zip` attached. Firmware releases share the list.
nonisolated enum MacReleases {
    static let listURL = FirmwareReleases.listURL

    struct Version: Equatable {
        var number: String
        /// UTC time of the build, yyyyMMddHHmm.
        var build: String

        var name: String { build.isEmpty ? number : "\(number) (\(build))" }

        /// When it was built; nil for a development build's plain number.
        var date: Date? {
            guard build.count == 12, build.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
            let format = DateFormatter()
            format.locale = Locale(identifier: "en_US_POSIX")
            format.timeZone = TimeZone(identifier: "UTC")
            format.dateFormat = "yyyyMMddHHmm"
            return format.date(from: build)
        }
    }

    struct Release: Equatable {
        var version: Version
        var zip: URL
    }

    /// The newest Mac release in GitHub's release list. Drafts, pre-releases and, unless `anyHost`, files from
    /// anywhere but the repository's own releases are left out. Throws when the list can't be read.
    static func newest(in json: Data, anyHost: Bool = false) throws -> Release? {
        guard let list = try JSONSerialization.jsonObject(with: json) as? [[String: Any]] else { throw URLError(.cannotParseResponse) }
        var newest: Release?
        for entry in list where entry["draft"] as? Bool != true && entry["prerelease"] as? Bool != true {
            guard let tag = entry["tag_name"] as? String, let (version, build) = parse(tag: tag),
                  newest.map({ isBuild(build, newerThan: $0.version.build) }) ?? true else { continue }
            for asset in entry["assets"] as? [[String: Any]] ?? [] {
                guard asset["name"] as? String == "TinyBot-\(version).zip",
                      let link = asset["browser_download_url"] as? String,
                      anyHost || link.hasPrefix(FirmwareReleases.downloadPrefix), let url = URL(string: link) else { continue }
                newest = Release(version: Version(number: version, build: build), zip: url)
            }
        }
        return newest
    }

    /// ("1.0", "202612212148") from "mac-v1.0-202612212148"; nil for any other tag.
    static func parse(tag: String) -> (version: String, build: String)? {
        guard tag.hasPrefix("mac-v"), let dash = tag.lastIndex(of: "-") else { return nil }
        let start = tag.index(tag.startIndex, offsetBy: "mac-v".count)
        guard start < dash else { return nil }
        let build = String(tag[tag.index(after: dash)...])
        guard !build.isEmpty, build.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return (String(tag[start..<dash]), build)
    }

    /// Anything that isn't a number never counts as newer.
    static func isBuild(_ a: String, newerThan b: String) -> Bool {
        guard let a = Int(a) else { return false }
        return a > (Int(b) ?? 0)
    }
}
