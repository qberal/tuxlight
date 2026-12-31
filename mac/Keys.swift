import AppKit
import Carbon.HIToolbox

// MARK: - Keyboard

/// Mac virtual key code -> Linux evdev code (physical position, so both sides must use the same layout).
let evdev: [Int: UInt32] = {
    var m: [Int: UInt32] = [
        kVK_ANSI_A: 30, kVK_ANSI_S: 31, kVK_ANSI_D: 32, kVK_ANSI_F: 33, kVK_ANSI_H: 35, kVK_ANSI_G: 34, kVK_ANSI_Z: 44, kVK_ANSI_X: 45, kVK_ANSI_C: 46,
        kVK_ANSI_V: 47, kVK_ANSI_B: 48, kVK_ANSI_Q: 16, kVK_ANSI_W: 17, kVK_ANSI_E: 18, kVK_ANSI_R: 19, kVK_ANSI_Y: 21, kVK_ANSI_T: 20, kVK_ANSI_1: 2,
        kVK_ANSI_2: 3, kVK_ANSI_3: 4, kVK_ANSI_4: 5, kVK_ANSI_6: 7, kVK_ANSI_5: 6, kVK_ANSI_Equal: 13, kVK_ANSI_9: 10, kVK_ANSI_7: 8, kVK_ANSI_Minus: 12,
        kVK_ANSI_8: 9, kVK_ANSI_0: 11, kVK_ANSI_RightBracket: 27, kVK_ANSI_O: 24, kVK_ANSI_U: 22, kVK_ANSI_LeftBracket: 26, kVK_ANSI_I: 23, kVK_ANSI_P: 25,
        kVK_Return: 28, kVK_ANSI_L: 38, kVK_ANSI_J: 36, kVK_ANSI_Quote: 40, kVK_ANSI_K: 37, kVK_ANSI_Semicolon: 39, kVK_ANSI_Backslash: 43,
        kVK_ANSI_Comma: 51, kVK_ANSI_Slash: 53, kVK_ANSI_N: 49, kVK_ANSI_M: 50, kVK_ANSI_Period: 52, kVK_Tab: 15, kVK_Space: 57, kVK_Delete: 14,
        kVK_Escape: 1, kVK_ANSI_KeypadDecimal: 83, kVK_ANSI_KeypadMultiply: 55, kVK_ANSI_KeypadPlus: 78, kVK_ANSI_KeypadClear: 69, kVK_ANSI_KeypadDivide: 98,
        kVK_ANSI_KeypadEnter: 96, kVK_ANSI_KeypadMinus: 74, kVK_ANSI_KeypadEquals: 117, kVK_ANSI_Keypad0: 82, kVK_ANSI_Keypad1: 79, kVK_ANSI_Keypad2: 80,
        kVK_ANSI_Keypad3: 81, kVK_ANSI_Keypad4: 75, kVK_ANSI_Keypad5: 76, kVK_ANSI_Keypad6: 77, kVK_ANSI_Keypad7: 71, kVK_ANSI_Keypad8: 72, kVK_ANSI_Keypad9: 73,
        kVK_F1: 59, kVK_F2: 60, kVK_F3: 61, kVK_F4: 62, kVK_F5: 63, kVK_F6: 64, kVK_F7: 65, kVK_F8: 66, kVK_F9: 67, kVK_F10: 68, kVK_F11: 87, kVK_F12: 88,
        kVK_Home: 102, kVK_End: 107, kVK_PageUp: 104, kVK_PageDown: 109, kVK_ForwardDelete: 111, kVK_Help: 110,
        kVK_LeftArrow: 105, kVK_RightArrow: 106, kVK_DownArrow: 108, kVK_UpArrow: 103,
        kVK_Shift: 42, kVK_RightShift: 54, kVK_Control: 29, kVK_RightControl: 97, kVK_CapsLock: 58,
        kVK_Command: 29, kVK_RightCommand: 29, kVK_Option: 100, kVK_RightOption: 100,
    ]
    m[kVK_ANSI_Grave] = 41; m[kVK_ISO_Section] = 86   // see evdevCode
    return m
}()

/// The keys left of 1 and right of the left Shift trade codes from one keyboard model to another, and several can be plugged in.
/// What the key types tells which one it is; otherwise the model of the keyboard does.
func evdevCode(_ mac: Int, types: String?, model: Int) -> UInt32? {
    guard mac == kVK_ANSI_Grave || mac == kVK_ISO_Section else { return evdev[mac] }
    if let t = types { if "@#²`~".contains(t), !t.isEmpty { return 41 }; if "<>".contains(t), !t.isEmpty { return 86 } }
    return (KBGetLayoutType(Int16(model)) == UInt32(kKeyboardISO)) == (mac == kVK_ISO_Section) ? 41 : 86
}
extension NSEvent {
    var linuxKey: UInt32? { evdevCode(Int(keyCode), types: type == .flagsChanged ? nil : charactersIgnoringModifiers, model: cgEvent.map { Int($0.getIntegerValueField(.keyboardEventKeyboardType)) } ?? Int(LMGetKbdType())) }
}

/// The character a key gives without modifiers.
enum UCKey {
    static func char(_ code: UInt16) -> String? { CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true).flatMap { NSEvent(cgEvent: $0) }?.charactersIgnoringModifiers }
}

/// Which keys type a character with the Mac's layout, which the PC shares.
enum Typist {
    static let keys: [Character: Combo] = {
        var m: [Character: Combo] = [" ": Combo(code: 57)]
        guard let src = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(), let raw = TISGetInputSourceProperty(src, kTISPropertyUnicodeKeyLayoutData) else { return m }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        var plain: [Int: String] = [:]
        for (state, mods) in [(0, []), (shiftKey >> 8, [PC.shift]), (optionKey >> 8, [PC.altGr]), ((shiftKey | optionKey) >> 8, [PC.shift, PC.altGr])] as [(Int, Set<UInt32>)] {
            for mac in evdev.keys where mac < 0x33 && ![kVK_Return, kVK_Tab, kVK_Space].contains(mac) {
                var dead: UInt32 = 0, n = 0, out = [UniChar](repeating: 0, count: 4)
                let e = data.withUnsafeBytes { UCKeyTranslate($0.bindMemory(to: UCKeyboardLayout.self).baseAddress!, UInt16(mac), UInt16(kUCKeyActionDown), UInt32(state), UInt32(LMGetKbdType()), 0, &dead, 4, &n, &out) }
                guard e == noErr, dead == 0, n == 1, out[0] > 32, let c = String(utf16CodeUnits: out, count: 1).first else { continue }
                if state == 0 { plain[mac] = String(c) }
                if m[c] == nil, let linux = evdevCode(mac, types: plain[mac], model: Int(LMGetKbdType())) { m[c] = Combo(mods: mods, code: linux) }
            }
        }
        return m
    }()
}

/// A key press on the PC, with exactly these modifiers held.
struct Combo {
    var mods: Set<UInt32>
    var code: UInt32
    init(mods: Set<UInt32> = [], code: UInt32) { self.mods = mods; self.code = code }
}

enum PC {
    static let ctrl: UInt32 = 29, shift: UInt32 = 42, alt: UInt32 = 56, altGr: UInt32 = 100, superKey: UInt32 = 125
    static let left: UInt32 = 105, right: UInt32 = 106, up: UInt32 = 103, down: UInt32 = 108, home: UInt32 = 102, end: UInt32 = 107
    static let pageUp: UInt32 = 104, pageDown: UInt32 = 109, backspace: UInt32 = 14, delete: UInt32 = 111, escape: UInt32 = 1

    /// Modifiers held on the Mac, as the PC should see them. Cmd acts as Ctrl so Mac shortcuts work;
    /// Option is AltGr, which the PC's fr+mac layout expects for @ # [ ] { } etc.
    static func natural(_ f: NSEvent.ModifierFlags) -> Set<UInt32> {
        var m = Set<UInt32>()
        if f.contains(.command) || f.contains(.control) { m.insert(ctrl) }
        if f.contains(.shift) { m.insert(shift) }
        if f.contains(.option) { m.insert(altGr) }
        return m
    }

    /// What a Mac shortcut is called on Linux, when Cmd -> Ctrl is not the answer. nil: send the key as it is.
    static func remap(_ e: NSEvent, in w: RemoteWindow?) -> [Combo]? {
        let f = e.modifierFlags, cmd = f.contains(.command), opt = f.contains(.option), ctl = f.contains(.control)
        let s: Set<UInt32> = f.contains(.shift) ? [shift] : [], key = Int(e.keyCode), ch = e.charactersIgnoringModifiers?.lowercased() ?? ""
        if ctl || !(cmd || opt) { return nil }
        if cmd && opt {
            switch key {
            case kVK_LeftArrow: return [Combo(mods: [ctrl], code: pageUp)]        // previous tab
            case kVK_RightArrow: return [Combo(mods: [ctrl], code: pageDown)]
            default: return ["i", "j", "c", "k"].contains(ch) ? evdev[key].map { [Combo(mods: [ctrl, shift], code: $0)] } : nil   // developer tools
            }
        }
        if opt {
            switch key {   // by word
            case kVK_LeftArrow: return [Combo(mods: s.union([ctrl]), code: left)]
            case kVK_RightArrow: return [Combo(mods: s.union([ctrl]), code: right)]
            case kVK_UpArrow: return [Combo(mods: s.union([ctrl]), code: up)]
            case kVK_DownArrow: return [Combo(mods: s.union([ctrl]), code: down)]
            case kVK_Delete: return [Combo(mods: [ctrl], code: backspace)]
            case kVK_ForwardDelete: return [Combo(mods: [ctrl], code: delete)]
            default: return nil
            }
        }
        switch key {
        case kVK_LeftArrow: return [Combo(mods: s, code: home)]
        case kVK_RightArrow: return [Combo(mods: s, code: end)]
        case kVK_UpArrow: return [Combo(mods: s.union([ctrl]), code: home)]
        case kVK_DownArrow: return [Combo(mods: s.union([ctrl]), code: end)]
        case kVK_Delete: return [Combo(mods: [shift], code: home), Combo(code: backspace)]
        case kVK_ForwardDelete: return [Combo(mods: [shift], code: end), Combo(code: delete)]
        default: break
        }
        if ch == "." { return [Combo(code: escape)] }
        if ch == "[" || ch == "{" { return [s.isEmpty ? Combo(mods: [alt], code: left) : Combo(mods: [ctrl], code: pageUp)] }
        if ch == "]" || ch == "}" { return [s.isEmpty ? Combo(mods: [alt], code: right) : Combo(mods: [ctrl], code: pageDown)] }
        if w?.isBrowser == true, let n = evdev[key], (2...10).contains(n) { return [Combo(mods: [alt], code: n)] }                       // tab number
        if w?.isTerminal == true, s.isEmpty, "cvxtwnfa".contains(ch), ch.count == 1, let n = evdev[key] { return [Combo(mods: [ctrl, shift], code: n)] }   // Ctrl+C alone interrupts
        return nil
    }
}

extension RemoteWindow {
    var isBrowser: Bool { ["edge", "chrom", "brave", "vivaldi", "opera"].contains { (wmClass ?? appId).lowercased().contains($0) } }
    var isTerminal: Bool { ["terminal", "ghostty", "kitty", "alacritty", "ptyxis", "console", "tilix", "terminator", "wezterm", "foot", "xterm"].contains { (wmClass ?? appId).lowercased().contains($0) } }
}
