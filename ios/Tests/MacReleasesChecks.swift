import Foundation

// Checks which GitHub release the Mac app updates to.
//
//   xcrun swiftc RoboCar/Firmware/FirmwareReleases.swift RoboCar/Updates/MacReleases.swift Tests/MacReleasesChecks.swift -o /tmp/tinybot-mac-release-checks
//   /tmp/tinybot-mac-release-checks

@main
enum MacReleasesChecks {
    static func entry(_ tag: String, _ file: String, host: String = FirmwareReleases.downloadPrefix, extra: String = "") -> String {
        #"{"tag_name":"\#(tag)",\#(extra)"assets":[{"name":"\#(file)","browser_download_url":"\#(host)\#(tag)/\#(file)"}]}"#
    }

    static func newest(_ entries: String..., anyHost: Bool = false) throws -> MacReleases.Release? {
        try MacReleases.newest(in: Data("[\(entries.joined(separator: ","))]".utf8), anyHost: anyHost)
    }

    static func expect(_ condition: Bool, line: UInt = #line) {
        precondition(condition, "line \(line)")
    }

    static func main() throws {
        let old = entry("mac-v1.0-202612212148", "TinyBot-1.0.zip")
        let new = entry("mac-v1.1-202612220101", "TinyBot-1.1.zip")
        let firmware = entry("firmware-v0.3.0", "tinybot-esp32-0.3.0.bin")
        try expect(newest(firmware, old, new)?.version.name == "1.1 (202612220101)")
        try expect(newest(new, old)?.version.build == "202612220101")
        try expect(newest(old)?.zip.absoluteString == FirmwareReleases.downloadPrefix + "mac-v1.0-202612212148/TinyBot-1.0.zip")
        try expect(newest(firmware) == nil)
        try expect(newest() == nil)
        // Not published yet, no zip, or a file from somewhere else.
        try expect(newest(old, entry("mac-v2-202701010000", "TinyBot-2.zip", extra: #""draft":true,"#))?.version.number == "1.0")
        try expect(newest(old, entry("mac-v2-202701010000", "TinyBot-2.zip", extra: #""prerelease":true,"#))?.version.number == "1.0")
        try expect(newest(old, entry("mac-v2-202701010000", "TinyBot-2.dmg"))?.version.number == "1.0")
        let elsewhere = entry("mac-v2-202701010000", "TinyBot-2.zip", host: "https://example.com/")
        try expect(newest(old, elsewhere)?.version.number == "1.0")
        try expect(newest(old, elsewhere, anyHost: true)?.version.number == "2")
        // GitHub's error answers are objects, not lists.
        var threw = false
        do { _ = try MacReleases.newest(in: Data(#"{"message":"rate limited"}"#.utf8)) } catch { threw = true }
        expect(threw)

        for bad in ["mac-v1.0", "mac-v-2026", "mac-v1.0-", "mac-v1.0-beta", "v1.0-2026"] { precondition(MacReleases.parse(tag: bad) == nil, bad) }
        precondition(MacReleases.isBuild("202612212148", newerThan: "1"))
        precondition(!MacReleases.isBuild("202612212148", newerThan: "202612212148"))
        precondition(!MacReleases.isBuild("x", newerThan: "1"))
        expect(MacReleases.Version(number: "1.0", build: "202612212148").date == Date(timeIntervalSince1970: 1_797_889_680))
        expect(MacReleases.Version(number: "1.0", build: "1").date == nil)
        print("MAC_RELEASES_CHECKS_PASSED")
    }
}
