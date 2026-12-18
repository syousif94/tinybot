import CryptoKit
import Foundation

/// Writes a firmware image to an ESP32 over its USB serial port, speaking the
/// chip's ROM bootloader protocol (the one esptool uses) directly.
///
/// Everything here blocks, so call it off the main thread.
nonisolated enum ESP32Flasher {

    enum Failure: LocalizedError {
        case cannotOpen(String, Int32)
        case noBootloader
        case notESP32(UInt32)
        case timeout(String)
        case rejected(String, UInt8)
        case verifyFailed(UInt32)
        case badImage(String)

        var errorDescription: String? {
            switch self {
            case .cannotOpen(let path, let code):
                "Could not open \(path): \(String(cString: strerror(code))). Close any serial monitor that is using it."
            case .noBootloader:
                "The board did not enter its bootloader. Hold the BOOT button, tap RESET (EN), release BOOT, then try again."
            case .notESP32(let magic):
                "This is not an ESP32 (chip ID \(String(magic, radix: 16))). The firmware only runs on the original ESP32."
            case .timeout(let step): "The board stopped answering (\(step))."
            case .rejected(let step, let code): "The board refused the command (\(step), error \(code))."
            case .verifyFailed(let offset): "The data read back at 0x\(String(offset, radix: 16)) does not match. Try again."
            case .badImage(let why): "This is not a TinyBot firmware image: \(why)."
            }
        }
    }

    // MARK: - Ports

    /// USB serial adapters now plugged in, as `/dev/cu.*` paths.
    static func serialPorts() -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: "/dev")) ?? []
        return names.filter { name in
            name.hasPrefix("cu.") && ["usbserial", "usbmodem", "SLAB_USBtoUART", "wchusbserial"].contains { name.contains($0) }
        }.sorted().map { "/dev/" + $0 }
    }

    /// The version the running firmware reports ("0.2.0 (two_motor)"), or nil
    /// when the board does not answer as TinyBot firmware.
    static func installedVersion(port path: String) -> String? {
        guard let port = try? SerialPort(path: path, baud: 115_200) else { return nil }
        port.write(Array("\r\nversion\r\n".utf8))
        var text = ""
        let deadline = Date().addingTimeInterval(1.2)
        while Date() < deadline {
            text += String(decoding: port.read(timeout: 0.1), as: UTF8.self)
            if let version = version(inConsoleOutput: text) { return version }
        }
        return nil
    }

    /// Finds the firmware's version line in serial console output.
    static func version(inConsoleOutput text: String) -> String? {
        let marker = "TinyBot firmware "
        for line in text.split(whereSeparator: \.isNewline) {
            guard let range = line.range(of: marker) else { continue }
            let version = line[range.upperBound...].trimmingCharacters(in: .whitespaces)
            // The line is complete once the build variant has arrived.
            if version.hasSuffix(")") { return version }
        }
        return nil
    }

    // MARK: - Image

    /// A run of the image to write at `offset`.
    struct Segment: Equatable {
        var offset: UInt32
        var data: [UInt8]
    }

    static let sectorSize = 4096
    static let blockSize = 1024

    /// Checks that `image` is a whole-flash ESP32 image (bootloader at 0x1000,
    /// as `espflash save-image --merge` writes) and returns its flash size.
    static func flashSize(ofImage image: [UInt8]) throws -> UInt32 {
        guard image.count > 0x1010 else { throw Failure.badImage("the file is too small") }
        guard image[0x1000] == 0xE9 else {
            throw Failure.badImage("it has no bootloader at 0x1000 (use the merged .bin, not the app-only one)")
        }
        let megabytes: [UInt8: UInt32] = [0: 1, 1: 2, 2: 4, 3: 8, 4: 16]
        guard let size = megabytes[image[0x1003] >> 4] else { throw Failure.badImage("its flash size is unknown") }
        guard image.count <= Int(size) << 20 else { throw Failure.badImage("it is larger than the flash") }
        return size << 20
    }

    /// Splits the image into the runs of flash sectors that hold data. Blank
    /// (all 0xFF) sectors are left out, so they are neither erased nor
    /// written: the board's saved Wi-Fi network and radio mode survive.
    static func segments(ofImage image: [UInt8]) -> [Segment] {
        var segments: [Segment] = []
        var start: Int?
        let sectors = (image.count + sectorSize - 1) / sectorSize
        for sector in 0...sectors {
            let lower = sector * sectorSize
            let blank = sector == sectors || image[lower..<min(lower + sectorSize, image.count)].allSatisfy { $0 == 0xFF }
            if !blank, start == nil { start = lower }
            if blank, let from = start {
                var data = Array(image[from..<min(lower, image.count)])
                data += [UInt8](repeating: 0xFF, count: (blockSize - data.count % blockSize) % blockSize)
                segments.append(Segment(offset: UInt32(from), data: data))
                start = nil
            }
        }
        return segments
    }

    // MARK: - Flashing

    enum Stage: Equatable {
        case connecting
        case erasing
        /// Fraction written, 0...1.
        case writing(Double)
        case verifying
        case restarting
    }

    /// Puts the board in its bootloader, writes `image`, checks it and
    /// restarts the board into the new firmware.
    ///
    /// `fastBaud` is the speed used after connecting; if the adapter cannot
    /// do it the whole attempt is repeated at 115200.
    static func flash(image: [UInt8], port path: String, fastBaud: Int? = 460_800, progress: @escaping (Stage) -> Void) throws {
        let flashSize = try flashSize(ofImage: image)
        let segments = segments(ofImage: image)
        do {
            try attempt(segments: segments, flashSize: flashSize, port: path, baud: fastBaud, progress: progress)
        } catch Failure.timeout where fastBaud != nil {
            try attempt(segments: segments, flashSize: flashSize, port: path, baud: nil, progress: progress)
        }
    }

    private static func attempt(segments: [Segment], flashSize: UInt32, port path: String, baud: Int?, progress: (Stage) -> Void) throws {
        progress(.connecting)
        let port = try SerialPort(path: path, baud: 115_200)
        var rom = ROM(port: port)
        try rom.connect()

        let magic = try rom.readRegister(0x4000_1000)
        guard magic == 0x00F0_1D83 else { throw Failure.notESP32(magic) }

        if let baud {
            try rom.command(.changeBaud, le32(UInt32(baud)) + le32(0), step: "change speed")
            Thread.sleep(forTimeInterval: 0.05)
            guard port.setBaud(baud) else { throw Failure.timeout("change speed") }
            port.discardInput()
            _ = try rom.readRegister(0x4000_1000)
        }

        try rom.command(.spiAttach, [UInt8](repeating: 0, count: 8), step: "attach flash")
        try rom.command(.spiSetParams, le32(0) + le32(flashSize) + le32(0x10000) + le32(0x1000) + le32(0x100) + le32(0xFFFF), step: "set flash size")

        let total = segments.reduce(0) { $0 + $1.data.count }
        var written = 0
        for segment in segments {
            progress(.erasing)
            let blocks = segment.data.count / blockSize
            // The ROM erases the whole region before it answers.
            let eraseTimeout = 10 + 30 * Double(segment.data.count) / 1_048_576
            try rom.command(.flashBegin, le32(UInt32(segment.data.count)) + le32(UInt32(blocks)) + le32(UInt32(blockSize)) + le32(segment.offset),
                            timeout: eraseTimeout, step: "erase")
            for block in 0..<blocks {
                let payload = Array(segment.data[block * blockSize..<(block + 1) * blockSize])
                try rom.command(.flashData, le32(UInt32(blockSize)) + le32(UInt32(block)) + le32(0) + le32(0) + payload,
                                checksum: payload.reduce(0xEF, ^), timeout: 5, step: "write")
                written += blockSize
                progress(.writing(Double(written) / Double(total)))
            }
        }

        progress(.verifying)
        for segment in segments {
            let reply = try rom.command(.spiFlashMD5, le32(segment.offset) + le32(UInt32(segment.data.count)) + le32(0) + le32(0),
                                        timeout: 10 + 8 * Double(segment.data.count) / 1_048_576, step: "verify")
            let expected = Insecure.MD5.hash(data: Data(segment.data)).map { String(format: "%02x", $0) }.joined()
            guard String(decoding: reply.prefix(32), as: UTF8.self).lowercased() == expected else { throw Failure.verifyFailed(segment.offset) }
        }

        progress(.restarting)
        port.hardReset()
    }

    static func le32(_ value: UInt32) -> [UInt8] {
        [UInt8(value & 0xFF), UInt8(value >> 8 & 0xFF), UInt8(value >> 16 & 0xFF), UInt8(value >> 24)]
    }

    // MARK: - SLIP framing

    static func slipEncode(_ bytes: [UInt8]) -> [UInt8] {
        var out: [UInt8] = [0xC0]
        for byte in bytes {
            switch byte {
            case 0xC0: out += [0xDB, 0xDC]
            case 0xDB: out += [0xDB, 0xDD]
            default: out.append(byte)
            }
        }
        out.append(0xC0)
        return out
    }

    /// Takes the first whole frame out of `buffer`, or returns nil and leaves
    /// a partial frame in place.
    static func slipDecode(_ buffer: inout [UInt8]) -> [UInt8]? {
        while true {
            guard let start = buffer.firstIndex(of: 0xC0) else { buffer.removeAll(); return nil }
            guard let end = buffer[(start + 1)...].firstIndex(of: 0xC0) else {
                buffer.removeFirst(start)
                return nil
            }
            let body = buffer[(start + 1)..<end]
            // Two delimiters in a row: the first closed the previous frame.
            buffer.removeFirst(body.isEmpty ? start + 1 : end + 1)
            if body.isEmpty { continue }
            var frame: [UInt8] = []
            var escaped = false
            for byte in body {
                if escaped {
                    frame.append(byte == 0xDC ? 0xC0 : byte == 0xDD ? 0xDB : byte)
                    escaped = false
                } else if byte == 0xDB {
                    escaped = true
                } else {
                    frame.append(byte)
                }
            }
            return frame
        }
    }

    // MARK: - ROM bootloader

    enum Opcode: UInt8 {
        case flashBegin = 0x02, flashData = 0x03, sync = 0x08, readRegister = 0x0A
        case spiSetParams = 0x0B, spiAttach = 0x0D, changeBaud = 0x0F, spiFlashMD5 = 0x13
    }

    static func request(_ opcode: Opcode, _ data: [UInt8], checksum: UInt8 = 0) -> [UInt8] {
        slipEncode([0x00, opcode.rawValue, UInt8(data.count & 0xFF), UInt8(data.count >> 8)] + le32(UInt32(checksum)) + data)
    }

    private struct ROM {
        let port: SerialPort
        var buffer: [UInt8] = []

        /// Resets the board into its bootloader and waits for it to answer.
        mutating func connect() throws {
            let sync = request(.sync, [0x07, 0x07, 0x12, 0x20] + [UInt8](repeating: 0x55, count: 32))
            for _ in 0..<4 {
                port.resetIntoBootloader()
                port.discardInput()
                buffer.removeAll()
                for _ in 0..<6 {
                    port.write(sync)
                    if (try? response(to: .sync, timeout: 0.15)) != nil {
                        // The ROM answers a sync several times over.
                        Thread.sleep(forTimeInterval: 0.1)
                        port.discardInput()
                        buffer.removeAll()
                        return
                    }
                }
            }
            throw Failure.noBootloader
        }

        mutating func readRegister(_ address: UInt32) throws -> UInt32 {
            port.write(request(.readRegister, le32(address)))
            return try response(to: .readRegister, timeout: 1, step: "read chip ID").value
        }

        /// Sends a command and returns its reply's data, without the status bytes.
        @discardableResult
        mutating func command(_ opcode: Opcode, _ data: [UInt8], checksum: UInt8 = 0, timeout: TimeInterval = 3, step: String) throws -> [UInt8] {
            port.write(request(opcode, data, checksum: checksum))
            return try response(to: opcode, timeout: timeout, step: step).data
        }

        private mutating func response(to opcode: Opcode, timeout: TimeInterval, step: String = "sync") throws -> (value: UInt32, data: [UInt8]) {
            let deadline = Date().addingTimeInterval(timeout)
            while true {
                while let frame = slipDecode(&buffer) {
                    guard frame.count >= 8, frame[0] == 0x01, frame[1] == opcode.rawValue else { continue }
                    let value = UInt32(frame[4]) | UInt32(frame[5]) << 8 | UInt32(frame[6]) << 16 | UInt32(frame[7]) << 24
                    let data = Array(frame[8...])
                    // The ROM ends every reply with four status bytes: failed, error code, 0, 0.
                    guard data.count >= 4 else { throw Failure.timeout(step) }
                    if data[data.count - 4] != 0 { throw Failure.rejected(step, data[data.count - 3]) }
                    return (value, Array(data.dropLast(4)))
                }
                let remaining = deadline.timeIntervalSinceNow
                guard remaining > 0 else { throw Failure.timeout(step) }
                buffer += port.read(timeout: min(remaining, 0.25))
            }
        }
    }
}

/// A serial port opened raw, 8N1, with the modem lines an ESP32 board's
/// auto-reset circuit listens to.
nonisolated final class SerialPort {
    private let fd: Int32

    init(path: String, baud: Int) throws {
        fd = open(path, O_RDWR | O_NOCTTY | O_NONBLOCK)
        guard fd >= 0 else { throw ESP32Flasher.Failure.cannotOpen(path, errno) }
        var options = termios()
        tcgetattr(fd, &options)
        cfmakeraw(&options)
        options.c_cflag |= tcflag_t(CLOCAL | CREAD)
        options.c_cflag &= ~tcflag_t(HUPCL)
        cfsetspeed(&options, speed_t(baud))
        tcsetattr(fd, TCSANOW, &options)
    }

    deinit { close(fd) }

    /// False when the adapter's driver refuses the speed.
    func setBaud(_ baud: Int) -> Bool {
        // IOSSIOSPEED: the only way to set speeds termios has no constant for.
        var speed = speed_t(baud)
        return ioctl(fd, 0x8008_5402, &speed) == 0
    }

    func write(_ bytes: [UInt8]) {
        var sent = 0
        while sent < bytes.count {
            let count = bytes[sent...].withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
            if count > 0 {
                sent += count
            } else if count < 0, errno == EAGAIN || errno == EINTR {
                var descriptor = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                poll(&descriptor, 1, 100)
            } else {
                return
            }
        }
    }

    /// Whatever arrives within `timeout`; empty when nothing does.
    func read(timeout: TimeInterval) -> [UInt8] {
        var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        guard poll(&descriptor, 1, Int32(max(1, timeout * 1000))) > 0 else { return [] }
        var bytes = [UInt8](repeating: 0, count: 4096)
        let count = Darwin.read(fd, &bytes, bytes.count)
        return count > 0 ? Array(bytes[..<count]) : []
    }

    func discardInput() {
        tcflush(fd, TCIFLUSH)
    }

    /// DTR pulls GPIO0 low and RTS pulls EN low, through the board's two
    /// transistors; with both asserted neither pin moves.
    private func setLines(dtr: Bool, rts: Bool) {
        var bits: Int32 = (dtr ? 0x002 : 0) | (rts ? 0x004 : 0)  // TIOCM_DTR, TIOCM_RTS
        _ = ioctl(fd, 0x8004_746D, &bits)  // TIOCMSET
    }

    /// Restarts the chip with GPIO0 held low, which starts the ROM bootloader.
    func resetIntoBootloader() {
        setLines(dtr: false, rts: false)
        setLines(dtr: true, rts: true)
        setLines(dtr: false, rts: true)
        Thread.sleep(forTimeInterval: 0.1)
        setLines(dtr: true, rts: false)
        Thread.sleep(forTimeInterval: 0.05)
        setLines(dtr: false, rts: false)
    }

    /// Restarts the chip into the firmware in its flash.
    func hardReset() {
        setLines(dtr: false, rts: true)
        Thread.sleep(forTimeInterval: 0.1)
        setLines(dtr: false, rts: false)
    }
}
