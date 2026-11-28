import Foundation

public struct RGBColor: Hashable, Sendable {
    public let r: UInt8
    public let g: UInt8
    public let b: UInt8

    public init(r: UInt8, g: UInt8, b: UInt8) {
        self.r = r
        self.g = g
        self.b = b
    }

    public init?(hex: String) {
        let raw = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard raw.count == 6, let value = UInt32(raw, radix: 16) else { return nil }
        self.r = UInt8((value >> 16) & 0xFF)
        self.g = UInt8((value >> 8) & 0xFF)
        self.b = UInt8(value & 0xFF)
    }

    public static let black = RGBColor(r: 0, g: 0, b: 0)
    public static let white = RGBColor(r: 255, g: 255, b: 255)

    public var luminance: Double {
        func linear(_ channel: UInt8) -> Double {
            let s = Double(channel) / 255.0
            return s <= 0.03928 ? s / 12.92 : pow((s + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
    }

    public func contrast(against other: RGBColor) -> Double {
        let a = luminance
        let b = other.luminance
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    /// Lifts foreground toward black or white (whichever yields higher contrast against `bg`)
    /// via 12-step binary search until WCAG contrast >= `minContrast`.
    public func lifted(against bg: RGBColor, minContrast: Double = 4.5) -> RGBColor {
        if contrast(against: bg) >= minContrast { return self }
        let goal = RGBColor.black.contrast(against: bg) > RGBColor.white.contrast(against: bg)
            ? RGBColor.black
            : RGBColor.white
        var lo = 0.0
        var hi = 1.0
        var best = goal
        for _ in 0..<12 {
            let mid = (lo + hi) * 0.5
            let candidate = mix(toward: goal, t: mid)
            if candidate.contrast(against: bg) >= minContrast {
                best = candidate
                hi = mid
            } else {
                lo = mid
            }
        }
        return best
    }

    private func mix(toward other: RGBColor, t: Double) -> RGBColor {
        func lerp(_ a: UInt8, _ b: UInt8) -> UInt8 {
            UInt8(max(0, min(255, Int((Double(a) + (Double(b) - Double(a)) * t).rounded()))))
        }
        return RGBColor(r: lerp(r, other.r), g: lerp(g, other.g), b: lerp(b, other.b))
    }
}

public struct TerminalTheme: Hashable, Sendable {
    public let background: RGBColor
    public let foreground: RGBColor
    public let cursor: RGBColor

    public var isLight: Bool { background.luminance > 0.35 }

    public init(background: RGBColor, foreground: RGBColor, cursor: RGBColor) {
        self.background = background
        self.foreground = foreground
        self.cursor = cursor
    }

    public static let defaultDark = TerminalTheme(
        background: RGBColor(r: 22, g: 23, b: 26),
        foreground: RGBColor(r: 230, g: 232, b: 236),
        cursor: RGBColor(r: 230, g: 232, b: 236)
    )
}

public struct TerminalStyleFlags: OptionSet, Hashable, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }

    public static let bold = TerminalStyleFlags(rawValue: 1)
    public static let italic = TerminalStyleFlags(rawValue: 2)
    public static let underline = TerminalStyleFlags(rawValue: 4)
    public static let strike = TerminalStyleFlags(rawValue: 16)
}

public struct RawTerminalStyle: Hashable, Sendable {
    public let foreground: RGBColor?
    public let background: RGBColor?
    public let flags: TerminalStyleFlags
    public let hyperlink: URL?

    public init(foreground: RGBColor?, background: RGBColor?, flags: TerminalStyleFlags, hyperlink: URL?) {
        self.foreground = foreground
        self.background = background
        self.flags = flags
        self.hyperlink = hyperlink
    }

    public func resolved(against theme: TerminalTheme) -> ResolvedStyle {
        let effectiveBg = background ?? theme.background
        let baseFg = foreground ?? theme.foreground
        let liftedFg = baseFg.lifted(against: effectiveBg)
        return ResolvedStyle(
            foreground: liftedFg,
            background: background,
            flags: flags,
            hyperlink: hyperlink
        )
    }
}

public struct ResolvedStyle: Hashable, Sendable {
    public let foreground: RGBColor
    public let background: RGBColor?
    public let flags: TerminalStyleFlags
    public let hyperlink: URL?

    public init(foreground: RGBColor, background: RGBColor?, flags: TerminalStyleFlags, hyperlink: URL?) {
        self.foreground = foreground
        self.background = background
        self.flags = flags
        self.hyperlink = hyperlink
    }
}

public struct StyleTable: Hashable, Sendable {
    private var rawByID: [UInt32: RawTerminalStyle] = [:]
    private var resolvedByID: [UInt32: ResolvedStyle] = [:]
    public private(set) var theme: TerminalTheme
    public private(set) var generation: UInt64 = 1

    public init(theme: TerminalTheme = .defaultDark) {
        self.theme = theme
    }

    public mutating func reset(theme: TerminalTheme) {
        rawByID.removeAll(keepingCapacity: true)
        resolvedByID.removeAll(keepingCapacity: true)
        self.theme = theme
        generation &+= 1
    }

    public mutating func updateTheme(_ next: TerminalTheme) {
        guard next != theme else { return }
        theme = next
        for (id, raw) in rawByID {
            resolvedByID[id] = raw.resolved(against: next)
        }
        generation &+= 1
    }

    public mutating func merge(_ added: [UInt32: RawTerminalStyle]) {
        guard !added.isEmpty else { return }
        for (id, raw) in added {
            rawByID[id] = raw
            resolvedByID[id] = raw.resolved(against: theme)
        }
        generation &+= 1
    }

    public subscript(id: UInt32) -> ResolvedStyle? {
        resolvedByID[id]
    }
}

public struct TerminalSpan: Hashable, Sendable {
    public let text: String
    public let styleID: UInt32

    public init(text: String, styleID: UInt32) {
        self.text = text
        self.styleID = styleID
    }
}

public struct TerminalRow: Hashable, Sendable {
    public let spans: [TerminalSpan]
    public let revision: UInt64
    public let utf16Length: Int

    public init(spans: [TerminalSpan], revision: UInt64) {
        self.spans = spans
        self.revision = revision
        self.utf16Length = spans.reduce(0) { $0 + $1.text.utf16.count }
    }

    public static let empty = TerminalRow(spans: [], revision: 0)
}

public struct TerminalCursor: Hashable, Sendable {
    public enum Shape: Hashable, Sendable {
        case block
        case bar
        case underline
    }

    public let row: UInt16
    public let col: UInt16
    public let shape: Shape

    public init(row: UInt16, col: UInt16, shape: Shape) {
        self.row = row
        self.col = col
        self.shape = shape
    }
}

internal struct LinesDelta: Sendable {
    let epoch: UInt32
    let isFull: Bool
    let cols: Int
    let rows: Int
    let isAltScreen: Bool
    let oldest: UInt64
    let live: UInt64
    let top: UInt64
    let len: Int
    let set: [(UInt64, [TerminalSpan])]
    let cursor: TerminalCursor?
    let anchor: UInt64?
}

/// Authoritative server line window. Invariant: `rows.count == heldRange.count`.
public struct TerminalBuffer: Equatable, Sendable {
    public private(set) var revision: UInt64 = 0
    public private(set) var epoch: UInt32 = 0
    public private(set) var hasFrame: Bool = false
    public private(set) var cols: Int = 0
    public private(set) var rowsCount: Int = 0
    public private(set) var isAltScreen: Bool = false
    public private(set) var oldestLine: UInt64 = 0
    public private(set) var liveLine: UInt64 = 0
    public private(set) var heldRange: Range<UInt64> = 0..<0
    public private(set) var cursor: TerminalCursor?
    public private(set) var lastAnchor: UInt64?

    private var rows: ContiguousArray<TerminalRow> = []
    private var nextRowRevision: UInt64 = 1

    public init() {}

    public var bottomLine: UInt64 { liveLine &+ UInt64(rowsCount) }

    public subscript(line: UInt64) -> TerminalRow? {
        guard heldRange.contains(line) else { return nil }
        return rows[Int(line - heldRange.lowerBound)]
    }

    public mutating func clear() {
        revision &+= 1
        hasFrame = false
        cols = 0
        rowsCount = 0
        isAltScreen = false
        oldestLine = 0
        liveLine = 0
        heldRange = 0..<0
        cursor = nil
        lastAnchor = nil
        rows.removeAll(keepingCapacity: true)
    }

    internal mutating func apply(_ update: LinesDelta) {
        let epochChanged = !hasFrame || update.epoch != epoch
        let reset = epochChanged || update.isFull || update.cols != cols || update.isAltScreen != isAltScreen
        let newEnd = update.top &+ UInt64(max(0, update.len))
        let newRange = update.top..<newEnd

        if reset || heldRange.isEmpty || newRange.upperBound <= heldRange.lowerBound || newRange.lowerBound >= heldRange.upperBound {
            rows = ContiguousArray(repeating: .empty, count: newRange.count)
        } else if newRange != heldRange {
            var next = ContiguousArray(repeating: TerminalRow.empty, count: newRange.count)
            let overlapStart = max(heldRange.lowerBound, newRange.lowerBound)
            let overlapEnd = min(heldRange.upperBound, newRange.upperBound)
            if overlapStart < overlapEnd {
                let srcStart = Int(overlapStart - heldRange.lowerBound)
                let dstStart = Int(overlapStart - newRange.lowerBound)
                let count = Int(overlapEnd - overlapStart)
                for i in 0..<count {
                    next[dstStart + i] = rows[srcStart + i]
                }
            }
            rows = next
        }

        for (line, spans) in update.set where newRange.contains(line) {
            nextRowRevision &+= 1
            rows[Int(line - newRange.lowerBound)] = TerminalRow(spans: spans, revision: nextRowRevision)
        }

        epoch = update.epoch
        hasFrame = true
        cols = update.cols
        rowsCount = update.rows
        isAltScreen = update.isAltScreen
        oldestLine = update.oldest
        liveLine = update.live
        heldRange = newRange
        cursor = update.cursor
        lastAnchor = epochChanged ? update.anchor : nil
        revision &+= 1
    }
}

public struct TerminalSnapshot: Equatable, Sendable {
    public let buffer: TerminalBuffer
    public let styles: StyleTable
    public let lastFrameAt: Date?

    public init(buffer: TerminalBuffer = TerminalBuffer(), styles: StyleTable = StyleTable(), lastFrameAt: Date? = nil) {
        self.buffer = buffer
        self.styles = styles
        self.lastFrameAt = lastFrameAt
    }
}
