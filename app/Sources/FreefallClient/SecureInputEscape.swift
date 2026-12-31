import Carbon
import Foundation

/// Hears Esc while Secure Input is on. macOS then shows the user's keys to no
/// event tap (a password field has focus, or Terminal's Secure Keyboard Entry
/// is on), and the tap still counts as enabled: Esc twice did nothing, and
/// nothing said so. A global hot key is still delivered.
///
/// The hot key takes Esc from the app in front, so it is held only while a
/// task runs and Secure Input is on. Main thread only.
final class SecureInputEscape {
    /// How often Secure Input is read while a task runs. Nothing runs otherwise.
    static let interval = 0.1

    /// A task runs, or the user may still be pressing Esc the second time.
    let active: () -> Bool
    /// False around an Esc that Freefall presses: the hot key would take it
    /// from the app and read it as the user's.
    let allowed: () -> Bool
    let pressed: () -> Void
    var secureInput: () -> Bool = { IsSecureEventInputEnabled() }
    /// Holds the hot key for as long as the result lives; nil when macOS refuses.
    var register: (_ pressed: @escaping () -> Void) -> AnyObject? = { EscapeHotKey(pressed: $0) }
    var onRefused: () -> Void = {}
    private var hotKey: AnyObject?
    private var refused = false
    private var timer: Timer?

    var holdsHotKey: Bool { hotKey != nil }
    var isWatching: Bool { timer != nil }

    init(active: @escaping () -> Bool, allowed: @escaping () -> Bool, pressed: @escaping () -> Void) {
        self.active = active
        self.allowed = allowed
        self.pressed = pressed
    }

    deinit { timer?.invalidate() }

    /// Take or give back the hot key for how things are now. Called when a
    /// task starts, ends or runs a line, and by the timer in between.
    func refresh() {
        guard active() else { return stop() }
        if timer == nil {
            let t = Timer(timeInterval: Self.interval, repeats: true) { [weak self] _ in self?.refresh() }
            t.tolerance = Self.interval / 5
            RunLoop.main.add(t, forMode: .common)
            timer = t
        }
        guard allowed(), secureInput() else {
            hotKey = nil
            return
        }
        guard hotKey == nil else { return }
        hotKey = register { [weak self] in self?.pressed() }
        if hotKey == nil, !refused {
            refused = true
            onRefused()
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        hotKey = nil
        refused = false
    }
}

/// Esc without modifiers as a global hot key, until released.
final class EscapeHotKey {
    static let id = EventHotKeyID(signature: OSType(0x4646_4553), id: 0x455343)  // "FFES", "ESC"
    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let pressed: () -> Void

    init?(pressed: @escaping () -> Void) {
        self.pressed = pressed
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let me = Unmanaged.passUnretained(self).toOpaque()
        let installed = InstallEventHandler(GetApplicationEventTarget(), { _, event, data in
            guard let data, let event else { return OSStatus(eventNotHandledErr) }
            var hid = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &hid)
            // The app's own shortcuts have their own handlers.
            guard hid.signature == EscapeHotKey.id.signature, hid.id == EscapeHotKey.id.id else {
                return OSStatus(eventNotHandledErr)
            }
            Unmanaged<EscapeHotKey>.fromOpaque(data).takeUnretainedValue().pressed()
            return noErr
        }, 1, &type, me, &handler)
        guard installed == noErr,
              RegisterEventHotKey(UInt32(kVK_Escape), 0, Self.id, GetApplicationEventTarget(), 0, &ref) == noErr
        else { return nil }
    }

    deinit {
        if let ref { UnregisterEventHotKey(ref) }
        if let handler { RemoveEventHandler(handler) }
    }
}
