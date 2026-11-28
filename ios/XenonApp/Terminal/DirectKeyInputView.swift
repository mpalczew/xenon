import UIKit
import XenonClient

/// Invisible `UIKeyInput` + hardware keyboard responder for Direct terminal typing.
/// Handles iPad Magic Keyboard chords (`Esc`, `Tab`, `Shift+Tab`, `Shift+Enter`, `Ctrl+A..Z`,
/// arrows, `PageUp`/`PageDown`, `Home`/`End`, `ForwardDelete`) without double-firing `insertText`.
@MainActor
final class DirectKeyInputView: UIView, UIKeyInput {
    var onKey: ((TerminalKey) -> Void)?
    var onText: ((String) -> Void)?
    var onZoom: ((Int) -> Void)? // -1 smaller, 0 reset, +1 larger

    override var canBecomeFirstResponder: Bool { true }
    var hasText: Bool { true }

    var autocorrectionType: UITextAutocorrectionType = .no
    var autocapitalizationType: UITextAutocapitalizationType = .none
    var spellCheckingType: UITextSpellCheckingType = .no
    var smartQuotesType: UITextSmartQuotesType = .no
    var smartDashesType: UITextSmartDashesType = .no
    var smartInsertDeleteType: UITextSmartInsertDeleteType = .no
    var keyboardAppearance: UIKeyboardAppearance = .default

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
            if let key = press.key, handleHardwareKey(key) {
                continue
            }
            remaining.insert(press)
        }
        if !remaining.isEmpty {
            super.pressesBegan(remaining, with: event)
        }
    }

    private func handleHardwareKey(_ key: UIKey) -> Bool {
        let mods = key.modifierFlags

        // Command shortcuts: let system handle Cmd+C/V/Q/W, catch Cmd +/-/0 for font zoom.
        if mods.contains(.command) {
            switch key.charactersIgnoringModifiers {
            case "+", "=": onZoom?(1); return true
            case "-": onZoom?(-1); return true
            case "0": onZoom?(0); return true
            default: return false
            }
        }

        // Control chords (Ctrl+A .. Ctrl+Z).
        if mods.contains(.control), let ch = key.charactersIgnoringModifiers.lowercased().first {
            switch ch {
            case "c": onKey?(.ctrlC); return true
            case "d": onKey?(.ctrlD); return true
            case "u": onKey?(.ctrlU); return true
            default:
                if let ascii = ch.asciiValue, ascii >= 97 && ascii <= 122 {
                    let ctrlByte = UnicodeScalar(ascii - 96)
                    onText?(String(ctrlByte))
                    return true
                }
            }
        }

        switch key.keyCode {
        case .keyboardEscape: onKey?(.escape); return true
        case .keyboardTab: onKey?(mods.contains(.shift) ? .shiftTab : .tab); return true
        case .keyboardReturnOrEnter, .keypadEnter:
            onKey?(mods.contains(.shift) ? .shiftEnter : .enter)
            return true
        case .keyboardDeleteOrBackspace: onKey?(.backspace); return true
        case .keyboardDeleteForward: onText?("\u{1B}[3~"); return true
        case .keyboardUpArrow: onKey?(.up); return true
        case .keyboardDownArrow: onKey?(.down); return true
        case .keyboardLeftArrow: onKey?(.left); return true
        case .keyboardRightArrow: onKey?(.right); return true
        case .keyboardPageUp: onKey?(.pageUp); return true
        case .keyboardPageDown: onKey?(.pageDown); return true
        case .keyboardHome: onText?("\u{1B}[H"); return true
        case .keyboardEnd: onText?("\u{1B}[F"); return true
        default:
            return false
        }
    }
}
