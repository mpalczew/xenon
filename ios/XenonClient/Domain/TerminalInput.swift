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
    case openPath(String)
}

public enum TerminalLink: Equatable, Sendable {
    case url(URL)
    case path(String)

    private static let urlRegex = try! NSRegularExpression(pattern: #"https?://[^\s<>"'`)]+"#)
    private static let pathRegex = try! NSRegularExpression(
        pattern: #"(?:(?:\.{0,2}/)?[\w.\-+@~]+(?:/[\w.\-+@~]+)+|[\w\-+@][\w.\-+@]*\.[A-Za-z][A-Za-z0-9]{0,7})(?<!\.)(?::\d+){0,2}"#
    )

    public static func detect(in line: String, column: Int) -> TerminalLink? {
        guard column >= 0, !line.isEmpty else { return nil }
        let ns = line as NSString
        let full = NSRange(location: 0, length: ns.length)

        // Map character column to UTF-16 offset.
        var utf16Offset = 0
        var charIdx = 0
        for ch in line {
            if charIdx == column { break }
            utf16Offset += ch.utf16.count
            charIdx += 1
        }
        guard charIdx == column, utf16Offset < ns.length else { return nil }

        for match in urlRegex.matches(in: line, range: full) {
            if NSLocationInRange(utf16Offset, match.range) {
                let raw = ns.substring(with: match.range)
                if let url = URL(string: raw) {
                    return .url(url)
                }
            }
        }
        for match in pathRegex.matches(in: line, range: full) {
            if NSLocationInRange(utf16Offset, match.range) {
                return .path(ns.substring(with: match.range))
            }
        }
        return nil
    }

    public static func stripLineSuffix(_ raw: String) -> String {
        var result = raw
        var stripped = 0
        while stripped < 2, let colon = result.lastIndex(of: ":") {
            let tail = result[result.index(after: colon)...]
            guard !tail.isEmpty, tail.allSatisfy(\.isNumber) else { break }
            result = String(result[..<colon])
            stripped += 1
        }
        return result
    }

    public static func workspaceCandidates(raw: String, cwd: String, workspaceRoot: String) -> [String] {
        let cleaned = stripLineSuffix(raw)
        let root = URL(fileURLWithPath: workspaceRoot).standardizedFileURL.path
        let prefix = root.hasSuffix("/") ? root : root + "/"

        func relative(from fullPath: String) -> String? {
            let std = URL(fileURLWithPath: fullPath).standardizedFileURL.path
            guard std.hasPrefix(prefix) else { return nil }
            let rel = String(std.dropFirst(prefix.count))
            return rel.isEmpty ? nil : rel
        }

        if cleaned.hasPrefix("file://") {
            let noFrag = cleaned.split(separator: "#", maxSplits: 1).first.map(String.init) ?? cleaned
            guard let path = URL(string: noFrag)?.path, let rel = relative(from: path) else { return [] }
            return [rel]
        }
        if cleaned.hasPrefix("~/") {
            return []
        }
        if cleaned.hasPrefix("/") {
            guard let rel = relative(from: cleaned) else { return [] }
            return [rel]
        }

        var out: [String] = []
        if !cwd.isEmpty {
            let base = URL(fileURLWithPath: cwd, isDirectory: true)
            if let rel = relative(from: URL(fileURLWithPath: cleaned, relativeTo: base).path) {
                out.append(rel)
            }
        }
        let rootBase = URL(fileURLWithPath: root, isDirectory: true)
        if let rel = relative(from: URL(fileURLWithPath: cleaned, relativeTo: rootBase).path),
           !out.contains(rel)
        {
            out.append(rel)
        }
        return out
    }
}

public enum ComposerPath {
    public static func insert(_ remotePath: String, into draft: String) -> String {
        let escaped = remotePath.contains(" ") ? "\"\(remotePath)\"" : remotePath
        if draft.isEmpty { return "\(escaped) " }
        if draft.hasSuffix(" ") || draft.hasSuffix("\n") { return "\(draft)\(escaped) " }
        return "\(draft) \(escaped) "
    }
}
