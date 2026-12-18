import CryptoKit
import Foundation

// Flashes an image into a pretend ESP32: a pseudo-terminal whose other end
// answers the ROM bootloader protocol the way the chip does.
//
//   xcrun swiftc RoboCar/Firmware/ESP32Flasher.swift RoboCar/Firmware/FirmwareReleases.swift Tests/ESP32FlasherChecks.swift -o /tmp/tinybot-flasher-checks
//   /tmp/tinybot-flasher-checks

final class FakeESP32: @unchecked Sendable {
    let path: String
    private let master: Int32
    var flash = [UInt8](repeating: 0xAA, count: 4 << 20)
    var chipMagic: UInt32 = 0x00F0_1D83
    var flashSize: UInt32 = 0
    private var beginOffset = 0
    private(set) var blocksWritten = 0

    init() {
        var master: Int32 = 0, slave: Int32 = 0
        var name = [CChar](repeating: 0, count: 1024)
        precondition(openpty(&master, &slave, &name, nil, nil) == 0)
        self.master = master
        path = String(cString: name)
        // The slave stays open so the name remains valid between flasher opens.
        Thread.detachNewThread { [self] in serve() }
    }

    private func serve() {
        var buffer: [UInt8] = []
        var chunk = [UInt8](repeating: 0, count: 8192)
        while true {
            let count = read(master, &chunk, chunk.count)
            guard count > 0 else { return }
            buffer += chunk[..<count]
            while let frame = ESP32Flasher.slipDecode(&buffer) { handle(frame) }
        }
    }

    private func reply(_ opcode: UInt8, value: UInt32 = 0, data: [UInt8] = [], error: UInt8 = 0) {
        let body = data + [error == 0 ? 0 : 1, error, 0, 0]
        let frame = ESP32Flasher.slipEncode([0x01, opcode, UInt8(body.count), 0] + ESP32Flasher.le32(value) + body)
        _ = frame.withUnsafeBytes { write(master, $0.baseAddress, $0.count) }
    }

    private func handle(_ frame: [UInt8]) {
        guard frame.count >= 8, frame[0] == 0x00 else { return }
        let opcode = frame[1]
        let checksum = frame[4]
        let data = Array(frame[8...])
        func word(_ index: Int) -> Int {
            Int(data[index * 4]) | Int(data[index * 4 + 1]) << 8 | Int(data[index * 4 + 2]) << 16 | Int(data[index * 4 + 3]) << 24
        }
        switch opcode {
        case 0x08: for _ in 0..<3 { reply(opcode) }
        case 0x0A: reply(opcode, value: chipMagic)
        case 0x0D: reply(opcode)
        case 0x0B:
            flashSize = UInt32(word(1))
            reply(opcode)
        case 0x02:
            beginOffset = word(3)
            flash.replaceSubrange(beginOffset..<beginOffset + word(0), with: [UInt8](repeating: 0xFF, count: word(0)))
            reply(opcode)
        case 0x03:
            let payload = Array(data[16...])
            guard payload.count == word(0), payload.reduce(0xEF, ^) == checksum else { return reply(opcode, error: 0x07) }
            let at = beginOffset + word(1) * payload.count
            flash.replaceSubrange(at..<at + payload.count, with: payload)
            blocksWritten += 1
            reply(opcode)
        case 0x13:
            let digest = Insecure.MD5.hash(data: Data(flash[word(0)..<word(0) + word(1)]))
            reply(opcode, data: Array(digest.map { String(format: "%02x", $0) }.joined().utf8))
        default: reply(opcode, error: 0xFF)
        }
    }
}

func check(_ condition: @autoclosure () -> Bool, _ message: String, line: Int = #line) {
    guard condition() else {
        print("FAILED (line \(line)): \(message)")
        exit(1)
    }
}

@main
struct ESP32FlasherChecks {
    static func main() throws {
        // SLIP framing escapes the delimiter and the escape byte.
        let raw: [UInt8] = [0x01, 0xC0, 0xDB, 0x02]
        var encoded = ESP32Flasher.slipEncode(raw)
        check(encoded == [0xC0, 0x01, 0xDB, 0xDC, 0xDB, 0xDD, 0x02, 0xC0], "SLIP encoding")
        var partial = Array(encoded.dropLast(2))
        check(ESP32Flasher.slipDecode(&partial) == nil && !partial.isEmpty, "a partial frame waits for its end")
        encoded += ESP32Flasher.slipEncode([0x05])
        check(ESP32Flasher.slipDecode(&encoded) == raw, "SLIP decoding")
        check(ESP32Flasher.slipDecode(&encoded) == [0x05], "the next frame follows")

        // The version line, as the console prints it among other output.
        check(ESP32Flasher.version(inConsoleOutput: "\r\nversion\r\n\nTinyBot firmware 0.2.0 (two_motor)\r\n") == "0.2.0 (two_motor)", "version line")
        check(ESP32Flasher.version(inConsoleOutput: "TinyBot firmware 0.2") == nil, "a cut-off version line is not a version")
        check(ESP32Flasher.version(inConsoleOutput: "Unknown command: 'version'") == nil, "other firmware has no version")

        // GitHub's release list: firmware files only, newest version first.
        let listing = """
        [{"tag_name":"firmware-v0.2.0","draft":false,"prerelease":false,"published_at":"2026-12-18T22:00:00Z","assets":[
            {"name":"tinybot-esp32-0.2.0.bin","size":1008848,"browser_download_url":"https://github.com/syousif94/tinybot/releases/download/firmware-v0.2.0/tinybot-esp32-0.2.0.bin"},
            {"name":"notes.txt","size":10,"browser_download_url":"https://github.com/syousif94/tinybot/releases/download/firmware-v0.2.0/notes.txt"}]},
         {"tag_name":"firmware-v0.10.0","draft":false,"prerelease":false,"published_at":"2027-01-02T00:00:00Z","assets":[
            {"name":"tinybot-esp32-0.10.0.bin","size":5,"browser_download_url":"https://github.com/syousif94/tinybot/releases/download/firmware-v0.10.0/tinybot-esp32-0.10.0.bin"}]},
         {"tag_name":"firmware-v0.9.0","draft":true,"prerelease":false,"assets":[
            {"name":"tinybot-esp32-0.9.0.bin","size":5,"browser_download_url":"https://github.com/syousif94/tinybot/releases/download/firmware-v0.9.0/tinybot-esp32-0.9.0.bin"}]},
         {"tag_name":"firmware-v0.8.0","draft":false,"prerelease":false,"assets":[
            {"name":"tinybot-esp32-0.8.0.bin","size":5,"browser_download_url":"https://example.com/tinybot-esp32-0.8.0.bin"}]},
         {"tag_name":"v1.0","draft":false,"prerelease":false,"assets":[]}]
        """
        let releases = FirmwareReleases.parse(Data(listing.utf8))
        check(releases.map(\.version) == ["0.10.0", "0.2.0"], "firmware releases, newest first, without drafts or files hosted elsewhere")
        check(releases.last?.size == 1_008_848 && releases.last?.published != nil, "a release carries its size and date")
        check(FirmwareReleases.parse(Data("{\"message\":\"rate limited\"}".utf8)).isEmpty, "an error reply has no releases")
        check(FirmwareReleases.version(ofFileNamed: "tinybot-esp32-.bin") == nil && FirmwareReleases.version(ofFileNamed: "other.bin") == nil, "other files are not firmware")

        // An image laid out like a merged one: bootloader, partition table, app, blank between.
        var image = [UInt8](repeating: 0xFF, count: 0x12000)
        func fill(_ range: Range<Int>) { for index in range { image[index] = UInt8(truncatingIfNeeded: index &* 31 &+ index >> 8) } }
        fill(0x1000..<0x3A00)
        image.replaceSubrange(0x1000..<0x1004, with: [0xE9, 0x03, 0x02, 0x20])
        fill(0x8000..<0x8C00)
        fill(0x10000..<0x11F37)
        check((try? ESP32Flasher.flashSize(ofImage: image)) == 4 << 20, "flash size from the bootloader header")
        let segments = ESP32Flasher.segments(ofImage: image)
        check(segments.map(\.offset) == [0x1000, 0x8000, 0x10000], "segments start at the non-blank sectors")
        check(segments.map(\.data.count) == [0x3000, 0x1000, 0x2000], "segments are whole sectors")
        check((try? ESP32Flasher.flashSize(ofImage: Array(image[0x10000...]))) == nil, "an app-only image is refused")

        // A full flash against the pretend chip.
        let chip = FakeESP32()
        var stages: [ESP32Flasher.Stage] = []
        try ESP32Flasher.flash(image: image, port: chip.path, fastBaud: nil) { stages.append($0) }
        check(chip.flashSize == 4 << 20, "the flash size is sent")
        check(Array(chip.flash[0x1000..<0x3A00]) == Array(image[0x1000..<0x3A00]), "bootloader written")
        check(Array(chip.flash[0x8000..<0x8C00]) == Array(image[0x8000..<0x8C00]), "partition table written")
        check(Array(chip.flash[0x10000..<0x11F37]) == Array(image[0x10000..<0x11F37]), "app written")
        check(chip.flash[0x9000..<0x10000].allSatisfy { $0 == 0xAA }, "saved settings between the segments are left alone")
        check(chip.flash[..<0x1000].allSatisfy { $0 == 0xAA } && chip.flash[0x12000...].allSatisfy { $0 == 0xAA }, "nothing outside the image is touched")
        check(chip.blocksWritten == 0x6000 / 1024, "every block is written once")
        check(stages.first == .connecting && stages.last == .restarting && stages.contains(.writing(1)) && stages.contains(.verifying), "progress runs from connecting to restarting")

        // Another chip is refused before anything is erased.
        let other = FakeESP32()
        other.chipMagic = 0x0000_0009
        do {
            try ESP32Flasher.flash(image: image, port: other.path, fastBaud: nil) { _ in }
            check(false, "a different chip must be refused")
        } catch ESP32Flasher.Failure.notESP32 {
            check(other.flash.allSatisfy { $0 == 0xAA }, "a refused chip is not written")
        }

        // Nothing listening: reported as no bootloader.
        do {
            try ESP32Flasher.flash(image: image, port: "/dev/null", fastBaud: nil) { _ in }
            check(false, "no chip must fail")
        } catch ESP32Flasher.Failure.noBootloader {}

        print("ESP32 flasher checks passed")
    }
}
