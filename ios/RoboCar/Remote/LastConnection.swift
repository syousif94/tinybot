import Foundation

/// What this device last connected to. Only that is reconnected on its own: the robot's board over Bluetooth, or the brain it was controlling.
enum LastConnection: String {
    case board, brain

    private static let key = "LastConnection"

    static var current: LastConnection? {
        get { UserDefaults.standard.string(forKey: key).flatMap(Self.init) }
        set { UserDefaults.standard.set(newValue?.rawValue, forKey: key) }
    }

    /// The board was last, and the user hasn't disconnected it since.
    static var waitsForBoard: Bool { waitsForBoard(last: current, remembersBoard: ESP32BLEManager.shared.remembersBoard) }

    static func waitsForBoard(last: LastConnection?, remembersBoard: Bool) -> Bool {
        remembersBoard && last != .brain
    }
}
