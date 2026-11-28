import UIKit
import XenonClient

enum TerminalZoom {
    case zoomIn
    case zoomOut
    case reset
}

/// Invisible `UIKeyInput` + `UIKeyCommand` responder for Direct terminal typing.
/// Uses `UIKeyCommand` with `wantsPriorityOverSystemBehavior = true` so iPadOS delivers
/// native OS hardware key-repeat for Backspace, Forward Delete, arrows, and PageUp/PageDown.
@MainActor
final class DirectKeyInputView: UIView, UIKeyInput {
    var onKey: ((TerminalKey) -> Void)?
    var onText: ((String) -> Void)?
    var onZoom: ((TerminalZoom) -> Void)?
    var onPasteImage: ((Data) -> Void)?

    override var canBecomeFirstResponder: Bool { true }
    var hasText: Bool { true }

    var autocorrectionType: UITextAutocorrectionType = .no
    var autocapitalizationType: UITextAutocapitalizationType = .none
    var spellCheckingType: UITextSpellCheckingType = .no
    var smartQuotesType: UITextSmartQuotesType = .no
    var smartDashesType: UITextSmartDashesType = .no
    var smartInsertDeleteType: UITextSmartInsertDeleteType = .no
    var keyboardAppearance: UIKeyboardAppearance = .default

    private lazy var hardwareKeyCommands: [UIKeyCommand] = {
        @MainActor func cmd(_ input: String, _ mods: UIKeyModifierFlags = [], _ action: Selector) -> UIKeyCommand {
            let c = UIKeyCommand(input: input, modifierFlags: mods, action: action)
            c.wantsPriorityOverSystemBehavior = true
            return c
        }
        return [
            cmd("\u{8}", [], #selector(handleBackspace)),
            cmd(UIKeyCommand.inputDelete, [], #selector(handleForwardDelete)),
            cmd(UIKeyCommand.inputUpArrow, [], #selector(handleUp)),
            cmd(UIKeyCommand.inputDownArrow, [], #selector(handleDown)),
            cmd(UIKeyCommand.inputLeftArrow, [], #selector(handleLeft)),
            cmd(UIKeyCommand.inputRightArrow, [], #selector(handleRight)),
            cmd(UIKeyCommand.inputPageUp, [], #selector(handlePageUp)),
            cmd(UIKeyCommand.inputPageDown, [], #selector(handlePageDown)),
            cmd(UIKeyCommand.inputHome, [], #selector(handleHome)),
            cmd(UIKeyCommand.inputEnd, [], #selector(handleEnd)),
            cmd(UIKeyCommand.inputEscape, [], #selector(handleEscape)),
            cmd("\t", [], #selector(handleTab)),
            cmd("\t", .shift, #selector(handleShiftTab)),
            cmd("\r", [], #selector(handleEnter)),
            cmd("\r", .shift, #selector(handleShiftEnter)),
            cmd("c", .control, #selector(handleCtrlC)),
            cmd("d", .control, #selector(handleCtrlD)),
            cmd("u", .control, #selector(handleCtrlU)),
            cmd("+", .command, #selector(handleZoomIn)),
            cmd("=", .command, #selector(handleZoomIn)),
            cmd("-", .command, #selector(handleZoomOut)),
            cmd("0", .command, #selector(handleZoomReset)),
            cmd("v", .command, #selector(handlePaste)),
        ]
    }()

    override var keyCommands: [UIKeyCommand]? {
        hardwareKeyCommands
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(UIResponderStandardEditActions.paste(_:)) {
            return UIPasteboard.general.hasImages || UIPasteboard.general.hasStrings
        }
        return super.canPerformAction(action, withSender: sender)
    }

    override func paste(_ sender: Any?) {
        handlePaste()
    }

    func insertText(_ text: String) {
        if text == "\n" || text == "\r" {
            onKey?(.enter)
        } else if !text.isEmpty {
            onText?(text)
        }
    }

    func deleteBackward() {
        onKey?(.backspace)
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var remaining = Set<UIPress>()
        for press in presses {
            if let key = press.key, handleModifiedKey(key) {
                continue
            }
            remaining.insert(press)
        }
        if !remaining.isEmpty {
            super.pressesBegan(remaining, with: event)
        }
    }

    private func handleModifiedKey(_ key: UIKey) -> Bool {
        let mods = key.modifierFlags
        if mods.contains(.control),
           !mods.contains(.command),
           let ch = key.charactersIgnoringModifiers.lowercased().first,
           ch != "c", ch != "d", ch != "u",
           let ascii = ch.asciiValue, ascii >= 97 && ascii <= 122
        {
            onText?(String(UnicodeScalar(ascii - 96)))
            return true
        }
        if mods.contains(.alternate), !mods.contains(.command) {
            switch key.keyCode {
            case .keyboardDeleteOrBackspace:
                onText?("\u{1B}\u{7F}")
                return true
            case .keyboardLeftArrow:
                onText?("\u{1B}b")
                return true
            case .keyboardRightArrow:
                onText?("\u{1B}f")
                return true
            default:
                break
            }
        }
        if mods.contains(.control), !mods.contains(.command) {
            switch key.keyCode {
            case .keyboardLeftArrow:
                onText?("\u{1B}[1;5D")
                return true
            case .keyboardRightArrow:
                onText?("\u{1B}[1;5C")
                return true
            default:
                break
            }
        }
        return false
    }

    @objc private func handleBackspace() { onKey?(.backspace) }
    @objc private func handleForwardDelete() { onText?("\u{1B}[3~") }
    @objc private func handleUp() { onKey?(.up) }
    @objc private func handleDown() { onKey?(.down) }
    @objc private func handleLeft() { onKey?(.left) }
    @objc private func handleRight() { onKey?(.right) }
    @objc private func handlePageUp() { onKey?(.pageUp) }
    @objc private func handlePageDown() { onKey?(.pageDown) }
    @objc private func handleHome() { onText?("\u{1B}[H") }
    @objc private func handleEnd() { onText?("\u{1B}[F") }
    @objc private func handleEscape() { onKey?(.escape) }
    @objc private func handleTab() { onKey?(.tab) }
    @objc private func handleShiftTab() { onKey?(.shiftTab) }
    @objc private func handleEnter() { onKey?(.enter) }
    @objc private func handleShiftEnter() { onKey?(.shiftEnter) }
    @objc private func handleCtrlC() { onKey?(.ctrlC) }
    @objc private func handleCtrlD() { onKey?(.ctrlD) }
    @objc private func handleCtrlU() { onKey?(.ctrlU) }
    @objc private func handleZoomIn() { onZoom?(.zoomIn) }
    @objc private func handleZoomOut() { onZoom?(.zoomOut) }
    @objc private func handleZoomReset() { onZoom?(.reset) }

    @objc func handlePaste() {
        let pb = UIPasteboard.general
        for type in ["public.png", "public.jpeg", "public.heic", "com.compuserve.gif", "public.webp"] {
            if let data = pb.data(forPasteboardType: type), !data.isEmpty {
                onPasteImage?(data)
                return
            }
        }
        if let data = pb.image?.pngData() {
            onPasteImage?(data)
            return
        }
        if let text = pb.string, !text.isEmpty {
            onText?(text)
        }
    }
}
