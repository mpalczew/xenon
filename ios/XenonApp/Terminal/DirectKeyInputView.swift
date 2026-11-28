import UIKit
import XenonClient

/// Invisible `UIKeyInput` + hardware keyboard responder for Direct terminal typing.
/// Handles iPad Magic Keyboard chords (`Esc`, `Tab`, `Shift+Tab`, `Shift+Enter`, `Ctrl+A..Z`,
/// arrows, `PageUp`/`PageDown`, `Home`/`End`, `ForwardDelete`) with hardware key-repeat.
@MainActor
final class DirectKeyInputView: UIView, UIKeyInput {
    var onKey: ((TerminalKey) -> Void)?
    var onText: ((String) -> Void)?
    var onZoom: ((Int) -> Void)? // -1 smaller, 0 reset, +1 larger

    private var repeatTask: Task<Void, Never>?
    private var repeatingKeyCode: UIKeyboardHIDUsage?

    override var canBecomeFirstResponder: Bool { true }
    var hasText: Bool { true }

    var autocorrectionType: UITextAutocorrectionType = .no
    var autocapitalizationType: UITextAutocapitalizationType = .none
    var spellCheckingType: UITextSpellCheckingType = .no
    var smartQuotesType: UITextSmartQuotesType = .no
    var smartDashesType: UITextSmartDashesType = .no
    var smartInsertDeleteType: UITextSmartInsertDeleteType = .no
    var keyboardAppearance: UIKeyboardAppearance = .default

    @discardableResult
    override func resignFirstResponder() -> Bool {
        stopRepeat()
        return super.resignFirstResponder()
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
            if let key = press.key, let action = hardwareAction(for: key) {
                fire(action)
                if isRepeatable(key.keyCode) {
                    startRepeat(keyCode: key.keyCode, action: action)
                } else {
                    stopRepeat()
                }
                continue
            }
            remaining.insert(press)
        }
        if !remaining.isEmpty {
            super.pressesBegan(remaining, with: event)
        }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        cancelRepeatIfMatching(presses)
        super.pressesEnded(presses, with: event)
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        cancelRepeatIfMatching(presses)
        super.pressesCancelled(presses, with: event)
    }

    private enum KeyAction {
        case key(TerminalKey)
        case text(String)
        case zoom(Int)
    }

    private func fire(_ action: KeyAction) {
        switch action {
        case .key(let k): onKey?(k)
        case .text(let s): onText?(s)
        case .zoom(let d): onZoom?(d)
        }
    }

    private func isRepeatable(_ code: UIKeyboardHIDUsage) -> Bool {
        switch code {
        case .keyboardDeleteOrBackspace, .keyboardDeleteForward,
             .keyboardUpArrow, .keyboardDownArrow, .keyboardLeftArrow, .keyboardRightArrow,
             .keyboardPageUp, .keyboardPageDown:
            return true
        default:
            return false
        }
    }

    private func startRepeat(keyCode: UIKeyboardHIDUsage, action: KeyAction) {
        stopRepeat()
        repeatingKeyCode = keyCode
        repeatTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(380))
            while !Task.isCancelled {
                self?.fire(action)
                try? await Task.sleep(for: .milliseconds(45))
            }
        }
    }

    private func cancelRepeatIfMatching(_ presses: Set<UIPress>) {
        guard let active = repeatingKeyCode else { return }
        if presses.contains(where: { $0.key?.keyCode == active }) {
            stopRepeat()
        }
    }

    private func stopRepeat() {
        repeatTask?.cancel()
        repeatTask = nil
        repeatingKeyCode = nil
    }

    private func hardwareAction(for key: UIKey) -> KeyAction? {
        let mods = key.modifierFlags

        if mods.contains(.command) {
            switch key.charactersIgnoringModifiers {
            case "+", "=": return .zoom(1)
            case "-": return .zoom(-1)
            case "0": return .zoom(0)
            default: return nil
            }
        }

        if mods.contains(.control), let ch = key.charactersIgnoringModifiers.lowercased().first {
            switch ch {
            case "c": return .key(.ctrlC)
            case "d": return .key(.ctrlD)
            case "u": return .key(.ctrlU)
            default:
                if let ascii = ch.asciiValue, ascii >= 97 && ascii <= 122 {
                    return .text(String(UnicodeScalar(ascii - 96)))
                }
            }
        }

        switch key.keyCode {
        case .keyboardEscape: return .key(.escape)
        case .keyboardTab: return .key(mods.contains(.shift) ? .shiftTab : .tab)
        case .keyboardReturnOrEnter, .keypadEnter:
            return .key(mods.contains(.shift) ? .shiftEnter : .enter)
        case .keyboardDeleteOrBackspace: return .key(.backspace)
        case .keyboardDeleteForward: return .text("\u{1B}[3~")
        case .keyboardUpArrow: return .key(.up)
        case .keyboardDownArrow: return .key(.down)
        case .keyboardLeftArrow: return .key(.left)
        case .keyboardRightArrow: return .key(.right)
        case .keyboardPageUp: return .key(.pageUp)
        case .keyboardPageDown: return .key(.pageDown)
        case .keyboardHome: return .text("\u{1B}[H")
        case .keyboardEnd: return .text("\u{1B}[F")
        default:
            return nil
        }
    }
}
