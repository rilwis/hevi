// Right Option: hold to talk, release to insert. Double-tap to lock hands-free; tap again to finish.
enum HotkeyAction { case none, start, cancel, finish }

struct Hotkey {
    static let shortTap = 0.3, doubleTapGap = 0.4
    private(set) var recording = false, locked = false
    private var ignoreUp = false, downAt = 0.0, lastShortTap = -10.0

    mutating func down(_ t: Double) -> HotkeyAction {
        if locked { locked = false; recording = false; ignoreUp = true; return .finish }
        downAt = t; recording = true
        return .start
    }

    mutating func up(_ t: Double) -> HotkeyAction {
        if ignoreUp { ignoreUp = false; return .none }
        guard recording else { return .none }
        if t - downAt < Self.shortTap {
            if downAt - lastShortTap < Self.doubleTapGap { locked = true; lastShortTap = -10; return .none }
            lastShortTap = t; recording = false
            return .cancel
        }
        recording = false
        return .finish
    }

    // Another key while holding: Option is being used to type a character, not to dictate.
    mutating func otherKey() -> HotkeyAction {
        guard recording, !locked else { return .none }
        recording = false; ignoreUp = true
        return .cancel
    }

    static func selfTest() {
        var h = Hotkey()
        precondition(h.down(0) == .start && h.up(1) == .finish, "hold")
        precondition(h.down(5) == .start && h.up(5.1) == .cancel, "short tap ignored")
        precondition(h.down(5.3) == .start && h.up(5.4) == .none && h.locked, "double tap locks")
        precondition(h.down(9) == .finish && h.up(9.1) == .none && !h.recording, "tap ends lock")
        precondition(h.down(10) == .start && h.otherKey() == .cancel && h.up(11) == .none, "option+key cancels")
        precondition(h.down(20) == .start && h.up(20.1) == .cancel && h.down(21) == .start && h.up(22) == .finish, "slow second press is a hold")
        print("selftest ok")
    }
}
