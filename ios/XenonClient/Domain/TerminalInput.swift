import Foundation

public enum TerminalKey: String, CaseIterable, Sendable {
    case enter = "enter"
    case shiftEnter = "shift-enter"
    case escape = "esc"
    case ctrlC = "ctrl-c"
    case tab = "tab"
    case shiftTab = "shift-tab"
    case up = "up"
    case down = "down"
    case left = "left"
    case right = "right"
    case backspace = "backspace"
    case pageUp = "page-up"
    case pageDown = "page-down"
    case ctrlD = "ctrl-d"
    case ctrlU = "ctrl-u"
}

public struct TerminalSize: Hashable, Sendable {
    public let cols: UInt16
    public let rows: UInt16

    public init(clampingCols cols: Int, rows: Int) {
        self.cols = UInt16(min(300, max(20, cols)))
        self.rows = UInt16(min(200, max(8, rows)))
    }
}

public struct CellPosition: Hashable, Sendable {
    public let col: UInt16
    public let row: UInt16

    public init(col: UInt16, row: UInt16) {
        self.col = col
        self.row = row
    }
}

public struct AltWheelDelta: Hashable, Sendable {
    public let rows: Int32
    public let cell: CellPosition

    public init(rows: Int32, cell: CellPosition) {
        self.rows = rows
        self.cell = cell
    }
}

public struct ScrollReport: Hashable, Sendable {
    public let epoch: UInt32
    public let topLine: UInt64
    public let follow: Bool
    public let visibleLines: UInt16

    public init(epoch: UInt32, topLine: UInt64, follow: Bool, visibleLines: UInt16) {
        self.epoch = epoch
        self.topLine = topLine
        self.follow = follow
        self.visibleLines = visibleLines
    }
}

public enum TerminalInputMode: String, Codable, Sendable {
    case field
    case direct
}

public enum TerminalSurfaceEvent: Sendable {
    case fit(TerminalSize)
    case scroll(ScrollReport)
    case text(String)
    case key(TerminalKey)
    case click(CellPosition)
    case altWheel(AltWheelDelta)
    case openLink(URL)
}

public enum ComposerPath {
    public static func insert(_ remotePath: String, into draft: String) -> String {
        let escaped = remotePath.contains(" ") ? "\"\(remotePath)\"" : remotePath
        if draft.isEmpty { return "\(escaped) " }
        if draft.hasSuffix(" ") || draft.hasSuffix("\n") { return "\(draft)\(escaped) " }
        return "\(draft) \(escaped) "
    }
}
