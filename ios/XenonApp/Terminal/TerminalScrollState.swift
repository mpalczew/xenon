import Foundation
import XenonClient

struct TerminalScrollState {
    var epoch: UInt32 = 0
    var hasEpoch: Bool = false
    var originLine: UInt64 = 0
    var follow: Bool = true
    var lastReportedTop: UInt64 = 0
    var lastReportedFollow: Bool = true
    var lastReportedLines: UInt16 = 0

    mutating func reset() {
        epoch = 0
        hasEpoch = false
        originLine = 0
        follow = true
        lastReportedTop = 0
        lastReportedFollow = true
        lastReportedLines = 0
    }

    mutating func syncEpoch(from buffer: TerminalBuffer) -> Bool {
        guard buffer.hasFrame else { return false }
        if !hasEpoch || buffer.epoch != epoch {
            epoch = buffer.epoch
            hasEpoch = true
            originLine = buffer.oldestLine
            return true
        }
        return false
    }

    mutating func rebaseIfNeeded(buffer: TerminalBuffer, isScrolling: Bool) -> UInt64 {
        guard !isScrolling, !buffer.isAltScreen, buffer.oldestLine > originLine else { return 0 }
        let shift = buffer.oldestLine - originLine
        guard shift >= UInt64(max(1, buffer.rowsCount)) else { return 0 }
        originLine = buffer.oldestLine
        return shift
    }

    mutating func makeReportIfNeeded(
        buffer: TerminalBuffer,
        topLine: UInt64,
        visibleLines: UInt16,
        force: Bool
    ) -> ScrollReport? {
        guard buffer.hasFrame else { return nil }
        let quarterScreen = UInt64(max(1, Int(visibleLines) / 4))
        let movedEnough = topLine >= lastReportedTop
            ? (topLine - lastReportedTop) >= quarterScreen
            : (lastReportedTop - topLine) >= quarterScreen
        guard force || follow != lastReportedFollow || visibleLines != lastReportedLines || movedEnough else {
            return nil
        }
        lastReportedTop = topLine
        lastReportedFollow = follow
        lastReportedLines = visibleLines
        return ScrollReport(epoch: buffer.epoch, topLine: topLine, follow: follow, visibleLines: visibleLines)
    }
}
