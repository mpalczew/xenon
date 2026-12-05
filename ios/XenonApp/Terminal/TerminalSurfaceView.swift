import SwiftUI
import UIKit
import XenonClient

struct TerminalSurfaceView: UIViewRepresentable {
    let selection: TerminalSelection
    let snapshot: TerminalSnapshot
    let inputMode: TerminalInputMode
    let fontSize: CGFloat
    let jumpToLiveToken: Int
    let onEvent: (TerminalSurfaceEvent) -> Void
    let onFollowChanged: (Bool) -> Void
    let onZoom: (TerminalZoom) -> Void
    let onPasteImage: (Data) -> Void

    func makeCoordinator() -> TerminalSurfaceCoordinator {
        TerminalSurfaceCoordinator(
            onEvent: onEvent,
            onFollowChanged: onFollowChanged,
            onZoom: onZoom,
            onPasteImage: onPasteImage
        )
    }

    func makeUIView(context: Context) -> TerminalContainerView {
        let view = TerminalContainerView()
        context.coordinator.attach(to: view)
        return view
    }

    func updateUIView(_ uiView: TerminalContainerView, context: Context) {
        context.coordinator.onEvent = onEvent
        context.coordinator.onFollowChanged = onFollowChanged
        context.coordinator.onZoom = onZoom
        context.coordinator.onPasteImage = onPasteImage
        context.coordinator.update(
            selection: selection,
            snapshot: snapshot,
            inputMode: inputMode,
            fontSize: fontSize,
            jumpToLiveToken: jumpToLiveToken
        )
    }
}

@MainActor
final class TerminalTextView: UITextView {
    var pinToBottom: Bool = true
    var pinnedOffsetY: CGFloat?
    var onPaste: (() -> Void)?
    private var programmaticScrollDepth: Int = 0
    private var isResizingBounds: Bool = false

    var isProgrammaticScroll: Bool { programmaticScrollDepth > 0 || isResizingBounds }

    override var bounds: CGRect {
        willSet {
            if newValue.size != bounds.size {
                isResizingBounds = true
            }
        }
        didSet {
            if bounds.size != oldValue.size {
                isResizingBounds = false
            }
        }
    }

    func performProgrammaticScroll(_ body: () -> Void) {
        programmaticScrollDepth += 1
        defer { programmaticScrollDepth -= 1 }
        body()
    }

    /// Never let UITextView auto-scroll to `selectedRange` ({0, 0}) on text or selection changes.
    override func scrollRangeToVisible(_ range: NSRange) {}
    override func scrollRectToVisible(_ rect: CGRect, animated: Bool) {}

    override var selectedRange: NSRange {
        get { super.selectedRange }
        set {
            let saved = contentOffset
            performProgrammaticScroll {
                super.selectedRange = newValue
                restorePinnedOffset(fallback: saved)
            }
        }
    }

    override var selectedTextRange: UITextRange? {
        get { super.selectedTextRange }
        set {
            let saved = contentOffset
            performProgrammaticScroll {
                super.selectedTextRange = newValue
                restorePinnedOffset(fallback: saved)
            }
        }
    }

    override func resignFirstResponder() -> Bool {
        let saved = contentOffset
        var resigned = false
        performProgrammaticScroll {
            resigned = super.resignFirstResponder()
            restorePinnedOffset(fallback: saved)
        }
        return resigned
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(UIResponderStandardEditActions.paste(_:)) {
            return UIPasteboard.general.hasImages || UIPasteboard.general.hasStrings
        }
        return super.canPerformAction(action, withSender: sender)
    }

    override func paste(_ sender: Any?) {
        onPaste?()
    }

    override func layoutSubviews() {
        if isDragging || isDecelerating {
            super.layoutSubviews()
            return
        }
        let saved = contentOffset
        performProgrammaticScroll {
            super.layoutSubviews()
            restorePinnedOffset(fallback: saved)
        }
    }

    private func restorePinnedOffset(fallback: CGPoint) {
        let maxY = max(0, contentSize.height - bounds.height)
        let targetY: CGFloat
        if pinToBottom {
            targetY = maxY
        } else if let pinned = pinnedOffsetY {
            targetY = min(max(0, pinned), maxY)
        } else {
            targetY = min(max(0, fallback.y), maxY)
        }
        if abs(contentOffset.y - targetY) > 0.5 {
            contentOffset.y = targetY
        }
    }
}

@MainActor
final class TerminalContainerView: UIView {
    let textView = TerminalTextView(usingTextLayoutManager: true)
    let cursorView = UIView()
    let directInput = DirectKeyInputView()
    var onLayoutChanged: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        textView.isEditable = false
        textView.isSelectable = true
        textView.alwaysBounceVertical = true
        textView.showsHorizontalScrollIndicator = false
        textView.textContainer.lineFragmentPadding = 0
        textView.textContainer.lineBreakMode = .byClipping
        textView.textContainer.widthTracksTextView = false
        textView.textContainer.size = CGSize(width: 100_000, height: CGFloat.greatestFiniteMagnitude)
        textView.contentInsetAdjustmentBehavior = .never
        textView.linkTextAttributes = [:]
        textView.translatesAutoresizingMaskIntoConstraints = false

        cursorView.isUserInteractionEnabled = false
        cursorView.isHidden = true
        textView.addSubview(cursorView)

        directInput.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
        directInput.backgroundColor = .clear
        directInput.isUserInteractionEnabled = false
        addSubview(directInput)
        addSubview(textView)

        NSLayoutConstraint.activate([
            textView.topAnchor.constraint(equalTo: topAnchor),
            textView.leadingAnchor.constraint(equalTo: leadingAnchor),
            textView.trailingAnchor.constraint(equalTo: trailingAnchor),
            textView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        onLayoutChanged?()
    }
}

@MainActor
final class TerminalSurfaceCoordinator: NSObject, UITextViewDelegate, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    var onEvent: (TerminalSurfaceEvent) -> Void
    var onFollowChanged: (Bool) -> Void
    var onZoom: (TerminalZoom) -> Void
    var onPasteImage: (Data) -> Void

    private weak var container: TerminalContainerView?
    private var lastSelection: TerminalSelection?
    private var scrollState = TerminalScrollState()
    private var currentSnapshot = TerminalSnapshot()
    private var pendingSnapshot: TerminalSnapshot?
    private var renderedRevision: UInt64 = 0
    private var renderedStyleGen: UInt64 = 0
    private var renderedScale: CGFloat = 1.0
    private var baseFontSize: CGFloat = 14.0
    private var lastJumpToken: Int = 0
    private var inputMode: TerminalInputMode = .field

    private var cellWidth: CGFloat = 8.4
    private var lineHeight: CGFloat = 18.0
    private var attrCache: [UInt32: [NSAttributedString.Key: Any]] = [:]
    private var defaultAttrs: [NSAttributedString.Key: Any] = [:]

    private var lastSentFit: TerminalSize?
    private var fitWorkItem: DispatchWorkItem?
    private var scrollSettleWorkItem: DispatchWorkItem?
    private var altWheelPan: UIPanGestureRecognizer?
    private var altWheelAccum: CGFloat = 0

    private let padX: CGFloat = 8
    private let padY: CGFloat = 6

    init(
        onEvent: @escaping (TerminalSurfaceEvent) -> Void,
        onFollowChanged: @escaping (Bool) -> Void,
        onZoom: @escaping (TerminalZoom) -> Void,
        onPasteImage: @escaping (Data) -> Void
    ) {
        self.onEvent = onEvent
        self.onFollowChanged = onFollowChanged
        self.onZoom = onZoom
        self.onPasteImage = onPasteImage
    }

    func attach(to container: TerminalContainerView) {
        self.container = container
        container.textView.delegate = self
        container.textView.onPaste = { [weak container] in
            container?.directInput.handlePaste()
        }
        container.onLayoutChanged = { [weak self] in
            self?.scheduleFitCheck()
        }
        container.directInput.onKey = { [weak self] key in self?.onEvent(.key(key)) }
        container.directInput.onText = { [weak self] text in self?.onEvent(.text(text)) }
        container.directInput.onZoom = { [weak self] delta in self?.onZoom(delta) }
        container.directInput.onPasteImage = { [weak self] data in self?.onPasteImage(data) }

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        tap.cancelsTouchesInView = false
        tap.delegate = self
        container.textView.addGestureRecognizer(tap)

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleAltPan(_:)))
        pan.allowedScrollTypesMask = [.continuous, .discrete]
        pan.isEnabled = false
        container.textView.addGestureRecognizer(pan)
        altWheelPan = pan
    }

    func update(
        selection: TerminalSelection,
        snapshot: TerminalSnapshot,
        inputMode: TerminalInputMode,
        fontSize: CGFloat,
        jumpToLiveToken: Int
    ) {
        guard let container else { return }
        if lastSelection != selection {
            lastSelection = selection
            resetScrollState()
        }
        let modeChanged = self.inputMode != inputMode
        self.inputMode = inputMode
        if modeChanged {
            if inputMode == .direct {
                container.directInput.becomeFirstResponder()
            } else {
                container.directInput.resignFirstResponder()
            }
        }
        if abs(baseFontSize - fontSize) > 0.05 {
            baseFontSize = fontSize
            renderedRevision = 0
            scheduleFitCheck()
        }
        if jumpToLiveToken != lastJumpToken {
            lastJumpToken = jumpToLiveToken
            jumpToLive()
        }
        applySnapshotIfAllowed(snapshot)
    }

    private func resetScrollState() {
        scrollSettleWorkItem?.cancel()
        scrollSettleWorkItem = nil
        pendingSnapshot = nil
        let wasFollowing = scrollState.follow
        scrollState.reset()
        if let tv = container?.textView {
            tv.pinToBottom = true
            tv.pinnedOffsetY = nil
        }
        if !wasFollowing {
            DispatchQueue.main.async { [weak self] in
                self?.onFollowChanged(true)
            }
        }
    }

    private func applySnapshotIfAllowed(_ snapshot: TerminalSnapshot) {
        guard let tv = container?.textView else { return }
        if !snapshot.buffer.hasFrame {
            resetScrollState()
            render(snapshot)
            return
        }
        if tv.selectedRange.length > 0 {
            pendingSnapshot = snapshot
            return
        }
        pendingSnapshot = nil
        render(snapshot)
    }

    private func render(_ snapshot: TerminalSnapshot) {
        guard let container else { return }
        let tv = container.textView
        let buf = snapshot.buffer
        let styles = snapshot.styles
        let theme = styles.theme

        let bgColor = uiColor(theme.background)
        container.backgroundColor = bgColor
        tv.backgroundColor = bgColor
        tv.indicatorStyle = theme.isLight ? .black : .white
        container.directInput.keyboardAppearance = theme.isLight ? .light : .dark

        let availWidth = max(1, container.bounds.width - padX * 2)
        let (baseCW, _) = measureFont(size: baseFontSize)
        let naturalWidth = CGFloat(max(1, buf.cols)) * baseCW
        let scale = buf.hasFrame ? min(1.0, availWidth / max(1, naturalWidth)) : 1.0

        let needsRender = buf.revision != renderedRevision
            || styles.generation != renderedStyleGen
            || abs(scale - renderedScale) > 0.005
        guard needsRender else { return }

        currentSnapshot = snapshot
        renderedRevision = buf.revision
        renderedStyleGen = styles.generation
        renderedScale = scale

        let scaledSize = max(7.0, baseFontSize * scale)
        let (cw, lh) = measureFont(size: scaledSize)
        cellWidth = cw
        lineHeight = lh
        rebuildStyleCache(fontSize: scaledSize, lineHeight: lh, styles: styles)

        let epochChanged = scrollState.syncEpoch(from: buf)
        let isScrolling = tv.isDragging || tv.isDecelerating
        let rebased = scrollState.rebaseIfNeeded(buffer: buf, isScrolling: isScrolling)

        let attrString = buildAttributedWindow(buffer: buf)
        let topUnheld = buf.heldRange.lowerBound > scrollState.originLine
            ? CGFloat(buf.heldRange.lowerBound - scrollState.originLine) * lh
            : 0
        let bottomUnheld = buf.bottomLine > buf.heldRange.upperBound
            ? CGFloat(buf.bottomLine - buf.heldRange.upperBound) * lh
            : 0

        let oldOffsetY = tv.contentOffset.y
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        tv.performProgrammaticScroll {
            let newInset = UIEdgeInsets(top: padY + topUnheld, left: padX, bottom: padY + bottomUnheld, right: padX)
            if tv.textContainerInset != newInset {
                tv.textContainerInset = newInset
            }
            tv.textStorage.beginEditing()
            tv.textStorage.setAttributedString(attrString)
            tv.textStorage.endEditing()
            if let tlm = tv.textLayoutManager {
                tlm.ensureLayout(for: tlm.documentRange)
            }
            if tv.isScrollEnabled != !buf.isAltScreen {
                tv.isScrollEnabled = !buf.isAltScreen
            }
            altWheelPan?.isEnabled = buf.isAltScreen

            let targetOffset: CGFloat?
            if rebased > 0 && !scrollState.follow {
                targetOffset = max(0, oldOffsetY - CGFloat(rebased) * lh)
            } else if epochChanged, let anchor = buf.lastAnchor, !scrollState.follow {
                let targetLine = anchor >= scrollState.originLine ? anchor - scrollState.originLine : 0
                targetOffset = max(0, CGFloat(targetLine) * lh)
            } else if !scrollState.follow {
                targetOffset = oldOffsetY
            } else {
                targetOffset = nil
            }

            tv.pinToBottom = scrollState.follow && !isScrolling
            tv.pinnedOffsetY = targetOffset
            tv.layoutIfNeeded()
            if tv.pinToBottom {
                scrollToBottom(tv)
            } else if let targetOffset {
                let maxY = max(0, tv.contentSize.height - tv.bounds.height)
                tv.contentOffset.y = min(max(0, targetOffset), maxY)
            }
        }
        updateCursor(buffer: buf, theme: theme)
        CATransaction.commit()
    }

    private func buildAttributedWindow(buffer: TerminalBuffer) -> NSAttributedString {
        guard buffer.hasFrame, !buffer.heldRange.isEmpty else { return NSAttributedString() }
        let out = NSMutableAttributedString()
        let lo = buffer.heldRange.lowerBound
        let hi = buffer.heldRange.upperBound
        for line in lo..<hi {
            if let row = buffer[line] {
                for span in row.spans where !span.text.isEmpty {
                    let attrs = attrCache[span.styleID] ?? defaultAttrs
                    out.append(NSAttributedString(string: span.text, attributes: attrs))
                }
            }
            if line + 1 < hi {
                out.append(NSAttributedString(string: "\n", attributes: defaultAttrs))
            }
        }
        return out
    }

    private func rebuildStyleCache(fontSize: CGFloat, lineHeight: CGFloat, styles: StyleTable) {
        let regular = UIFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        let bold = UIFont.monospacedSystemFont(ofSize: fontSize, weight: .bold)
        let para = NSMutableParagraphStyle()
        para.minimumLineHeight = lineHeight
        para.maximumLineHeight = lineHeight
        para.lineBreakMode = .byClipping

        defaultAttrs = [
            .font: regular,
            .foregroundColor: uiColor(styles.theme.foreground),
            .paragraphStyle: para,
        ]
        attrCache.removeAll(keepingCapacity: true)

        for rowLine in currentSnapshot.buffer.heldRange {
            guard let row = currentSnapshot.buffer[rowLine] else { continue }
            for span in row.spans where attrCache[span.styleID] == nil {
                guard let resolved = styles[span.styleID] else { continue }
                var font = resolved.flags.contains(.bold) ? bold : regular
                if resolved.flags.contains(.italic),
                   let desc = font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(.traitItalic))
                {
                    font = UIFont(descriptor: desc, size: fontSize)
                }
                var attrs: [NSAttributedString.Key: Any] = [
                    .font: font,
                    .foregroundColor: uiColor(resolved.foreground),
                    .paragraphStyle: para,
                ]
                if let bg = resolved.background {
                    attrs[.backgroundColor] = uiColor(bg)
                }
                if resolved.flags.contains(.underline) || resolved.hyperlink != nil {
                    attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
                }
                if resolved.flags.contains(.strike) {
                    attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                }
                if let link = resolved.hyperlink {
                    attrs[.link] = link
                }
                attrCache[span.styleID] = attrs
            }
        }
    }

    private func updateCursor(buffer: TerminalBuffer, theme: TerminalTheme) {
        guard let cursorView = container?.cursorView,
              buffer.hasFrame,
              let cursor = buffer.cursor
        else {
            container?.cursorView.isHidden = true
            return
        }
        let line = buffer.liveLine &+ UInt64(cursor.row)
        guard line >= scrollState.originLine else {
            cursorView.isHidden = true
            return
        }
        let x = padX + CGFloat(cursor.col) * cellWidth
        let y = padY + CGFloat(line - scrollState.originLine) * lineHeight
        let color = uiColor(theme.cursor)
        switch cursor.shape {
        case .block:
            cursorView.frame = CGRect(x: x, y: y, width: cellWidth, height: lineHeight)
            cursorView.backgroundColor = color.withAlphaComponent(0.35)
        case .bar:
            cursorView.frame = CGRect(x: x, y: y, width: 2, height: lineHeight)
            cursorView.backgroundColor = color
        case .underline:
            cursorView.frame = CGRect(x: x, y: y + lineHeight - 2, width: cellWidth, height: 2)
            cursorView.backgroundColor = color
        }
        cursorView.isHidden = false
    }

    private func jumpToLive() {
        guard let tv = container?.textView else { return }
        scrollState.follow = true
        tv.pinToBottom = true
        tv.pinnedOffsetY = nil
        onFollowChanged(true)
        scrollToBottom(tv)
        emitScrollReport(tv, force: true)
    }

    private func scrollToBottom(_ tv: TerminalTextView) {
        let maxY = max(0, tv.contentSize.height - tv.bounds.height)
        tv.performProgrammaticScroll {
            tv.contentOffset.y = maxY
        }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard let tv = container?.textView, !tv.isProgrammaticScroll else { return }
        guard currentSnapshot.buffer.hasFrame, !currentSnapshot.buffer.isAltScreen, lineHeight > 0 else { return }
        let maxY = max(0, scrollView.contentSize.height - scrollView.bounds.height)
        let atBottom = (maxY - scrollView.contentOffset.y) <= lineHeight * 1.5
        tv.pinToBottom = atBottom
        tv.pinnedOffsetY = atBottom ? nil : scrollView.contentOffset.y
        if atBottom != scrollState.follow {
            scrollState.follow = atBottom
            onFollowChanged(atBottom)
        }
        emitScrollReport(scrollView, force: false)
        scheduleScrollSettle(scrollView)
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { handleScrollSettled(scrollView) }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        handleScrollSettled(scrollView)
    }

    private func scheduleScrollSettle(_ scrollView: UIScrollView) {
        scrollSettleWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self, weak scrollView] in
            guard let self, let scrollView, !scrollView.isDragging, !scrollView.isDecelerating else { return }
            self.handleScrollSettled(scrollView)
        }
        scrollSettleWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(150), execute: item)
    }

    private func handleScrollSettled(_ scrollView: UIScrollView) {
        scrollSettleWorkItem?.cancel()
        scrollSettleWorkItem = nil
        guard currentSnapshot.buffer.hasFrame, lineHeight > 0 else { return }
        let bottomGap = (scrollView.contentSize.height - scrollView.bounds.height) - scrollView.contentOffset.y
        let atBottom = bottomGap <= lineHeight * 1.5
        if let tv = container?.textView {
            tv.pinToBottom = atBottom
            tv.pinnedOffsetY = atBottom ? nil : scrollView.contentOffset.y
        }
        if atBottom != scrollState.follow {
            scrollState.follow = atBottom
            onFollowChanged(atBottom)
        }
        emitScrollReport(scrollView, force: true)
        if let pending = pendingSnapshot {
            applySnapshotIfAllowed(pending)
        }
    }

    func textViewDidChangeSelection(_ textView: UITextView) {
        if textView.selectedRange.length == 0, let pending = pendingSnapshot {
            applySnapshotIfAllowed(pending)
        }
    }

    func textView(_ textView: UITextView, primaryActionFor textItem: UITextItem, defaultAction: UIAction) -> UIAction? {
        if case .link(let url) = textItem.content {
            return UIAction { [weak self] _ in
                if url.isFileURL {
                    self?.onEvent(.openPath(url.path, fallbackClick: nil))
                } else {
                    self?.onEvent(.openLink(url))
                }
            }
        }
        return defaultAction
    }

    @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
        guard let container else { return }
        let tv = container.textView
        let hadSelection = tv.selectedRange.length > 0
        if inputMode == .direct {
            container.directInput.becomeFirstResponder()
        }
        let buf = currentSnapshot.buffer
        guard buf.hasFrame, lineHeight > 0, cellWidth > 0 else { return }
        let pt = gesture.location(in: tv)
        let lineIdx = scrollState.originLine + UInt64(max(0, Int(floor((pt.y - padY) / lineHeight))))
        let col = Int(floor((pt.x - padX) / cellWidth))
        let cell: CellPosition? = if lineIdx >= buf.liveLine {
            {
                let row = Int(lineIdx - buf.liveLine)
                return (row >= 0 && row < buf.rowsCount && col >= 0 && col < buf.cols)
                    ? CellPosition(col: UInt16(col), row: UInt16(row))
                    : nil
            }()
        } else {
            nil
        }

        if !hadSelection, !buf.isAltScreen {
            if hasLinkAttribute(in: tv, at: pt) {
                return
            }
            if let hit = detectLink(in: tv, at: pt) {
                switch hit {
                case .url(let url):
                    onEvent(.openLink(url))
                case .path(let path):
                    onEvent(.openPath(path, fallbackClick: cell))
                }
                return
            }
        }
        if let cell {
            onEvent(.click(cell))
        }
    }

    private func hasLinkAttribute(in tv: UITextView, at pt: CGPoint) -> Bool {
        guard let pos = tv.closestPosition(to: pt) else { return false }
        let attr = tv.attributedText ?? NSAttributedString()
        let offset = tv.offset(from: tv.beginningOfDocument, to: pos)
        guard offset >= 0, offset < attr.length else { return false }
        return attr.attribute(.link, at: offset, effectiveRange: nil) != nil
    }

    private func detectLink(in tv: UITextView, at pt: CGPoint) -> TerminalLink? {
        guard let pos = tv.closestPosition(to: pt) else { return nil }
        let ns = (tv.text ?? "") as NSString
        let offset = tv.offset(from: tv.beginningOfDocument, to: pos)
        guard offset >= 0, offset < ns.length else { return nil }
        let lineRange = ns.lineRange(for: NSRange(location: offset, length: 0))
        let lineText = ns.substring(with: lineRange)
        return TerminalLink.detect(in: lineText, utf16Offset: offset - lineRange.location)
    }

    @objc private func handleAltPan(_ gesture: UIPanGestureRecognizer) {
        guard let container, currentSnapshot.buffer.isAltScreen, lineHeight > 0 else { return }
        let deltaY = gesture.translation(in: container.textView).y
        gesture.setTranslation(.zero, in: container.textView)
        altWheelAccum += deltaY
        let steps = Int32(altWheelAccum / lineHeight)
        guard steps != 0 else { return }
        altWheelAccum -= CGFloat(steps) * lineHeight
        let pt = gesture.location(in: container.textView)
        let col = UInt16(max(0, min(currentSnapshot.buffer.cols - 1, Int(floor((pt.x - padX) / max(1, cellWidth))))))
        let row = UInt16(max(0, min(currentSnapshot.buffer.rowsCount - 1, Int(floor((pt.y - padY) / lineHeight)))))
        onEvent(.altWheel(AltWheelDelta(rows: steps, cell: CellPosition(col: col, row: row))))
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }

    private func scheduleFitCheck() {
        fitWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.emitFitIfNeeded()
        }
        fitWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(80), execute: item)
    }

    private func emitFitIfNeeded() {
        guard let container, container.window != nil else { return }
        let availW = container.bounds.width - padX * 2
        let availH = container.bounds.height - padY * 2
        guard availW > 80, availH > 80 else { return }
        let (cw, lh) = measureFont(size: baseFontSize)
        guard cw > 0, lh > 0 else { return }
        let cols = Int(floor(availW / cw))
        let rows = Int(floor(availH / lh))
        let size = TerminalSize(clampingCols: cols, rows: rows)
        guard size != lastSentFit else { return }
        lastSentFit = size
        onEvent(.fit(size))
    }

    private func emitScrollReport(_ scrollView: UIScrollView, force: Bool) {
        guard lineHeight > 0 else { return }
        let topLine = scrollState.originLine + UInt64(max(0, Int(floor((scrollView.contentOffset.y - padY) / lineHeight + 0.01))))
        let visibleLines = UInt16(max(1, Int(ceil(scrollView.bounds.height / lineHeight))))
        if let report = scrollState.makeReportIfNeeded(
            buffer: currentSnapshot.buffer,
            topLine: topLine,
            visibleLines: visibleLines,
            force: force
        ) {
            onEvent(.scroll(report))
        }
    }

    private func measureFont(size: CGFloat) -> (CGFloat, CGFloat) {
        let font = UIFont.monospacedSystemFont(ofSize: size, weight: .regular)
        let cw = ("M" as NSString).size(withAttributes: [.font: font]).width
        let scale = container?.traitCollection.displayScale ?? 2.0
        let lh = ceil(font.lineHeight * scale) / scale
        return (cw, max(10, lh))
    }

    private func uiColor(_ rgb: RGBColor) -> UIColor {
        UIColor(
            red: CGFloat(rgb.r) / 255.0,
            green: CGFloat(rgb.g) / 255.0,
            blue: CGFloat(rgb.b) / 255.0,
            alpha: 1.0
        )
    }
}
