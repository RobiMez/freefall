import Foundation
import Testing
@testable import FreefallClient
@testable import FreefallCore

/// While Secure Input is on (a password field has focus) macOS shows the
/// user's keys to no event tap, so Esc twice stopped nothing. A hot key hears
/// Esc in its place. No real hot key, tap or key press here.
@MainActor @Suite struct SecureInputEscapeTests {
    final class HotKey {}

    /// A session whose Secure Input, hot key and clock-free Esc presses are the test's.
    final class Rig {
        let session: ClientSession
        let tap: UserInputTap
        var secure = false
        var refuse = false
        var hotKeyPress: (() -> Void)?
        var registered = 0
        var logs: [String] = []

        init(mode: InputMode = .background) {
            var cfg = SessionConfig()
            cfg.mode = mode
            cfg.driveConsent = true
            cfg.captureEnabled = false
            session = ClientSession(config: cfg)
            tap = UserInputTap(clock: session.clock)
            let s = session
            tap.agentBusy = { s.acceptsTakeover }
            tap.onDecision = { d, _ in s.userInput(d) }
            s.hearEscape(for: tap)
            s.events.log = { [weak self] in self?.logs.append($0.text) }
            s.secureEscape?.secureInput = { [weak self] in self?.secure ?? false }
            s.secureEscape?.register = { [weak self] pressed in
                guard let self, !self.refuse else { return nil }
                self.registered += 1
                self.hotKeyPress = pressed
                return HotKey()
            }
        }
        deinit { session.secureEscape?.stop() }

        var holds: Bool { session.secureEscape?.holdsHotKey ?? false }
        func label(_ l: String) { session.handle(Envelope(type: EventType.labelUpdated, ts: 0, data: ["label": .string(l)])) }
        func refresh() { session.secureEscape?.refresh() }
        /// The user presses Esc: the tap hears it only without Secure Input.
        func pressEscape() {
            if !secure { tap.handle(ObservedInput(kind: .keyDown, keyCode: Keys.escapeKeyCode, time: session.clock.now())) }
            if holds { hotKeyPress?() }
        }
        func pause(_ s: Double = 0.07) { Thread.sleep(forTimeInterval: s) }
    }

    @Test(arguments: [InputMode.background, .drive, .dryRun])
    func escTwiceStopsATaskWhileSecureInputIsOn(_ mode: InputMode) {
        let r = Rig(mode: mode)
        r.label("Working")
        r.secure = true
        r.refresh()
        r.pressEscape()
        #expect(r.session.stops == 0)
        r.pause()
        r.refresh()
        #expect(r.holds, "the first Esc must not end the listening for the second")
        r.pressEscape()
        #expect(r.session.stops == 1)
        r.refresh()
        #expect(!r.holds)
    }

    @Test func escTwiceStopsATaskThatWaitsForAnAnswer() {
        let r = Rig()
        r.secure = true
        r.label("Waiting for you")
        r.pressEscape()
        r.pause()
        r.pressEscape()
        #expect(r.session.stops == 1)
    }

    /// Esc goes to the app in front as always, unless a task runs under Secure Input.
    @Test func theHotKeyIsHeldOnlyForATaskUnderSecureInput() {
        let r = Rig()
        r.secure = true
        r.refresh()
        #expect(!r.holds && r.session.secureEscape?.isWatching == false)
        r.label("Thinking")
        #expect(r.holds && r.session.secureEscape?.isWatching == true)
        r.secure = false
        r.refresh()
        #expect(!r.holds)
        r.secure = true
        r.refresh()
        #expect(r.holds && r.registered == 2)
        r.label("Listening")
        r.refresh()
        #expect(!r.holds && r.session.secureEscape?.isWatching == false)
    }

    /// Secure Input just turned off: the tap and the hot key both hear one press.
    @Test(arguments: [true, false]) func onePressHeardTwiceIsOnePress(_ tapFirst: Bool) {
        let t = UserInputTap(clock: SessionClock())
        let press = { (time: Double, byHotKey: Bool) in
            t.handle(ObservedInput(kind: .keyDown, keyCode: Keys.escapeKeyCode, time: time), byHotKey: byHotKey)
        }
        #expect(press(1.000, !tapFirst) == .ignore)
        #expect(press(1.004, tapFirst) == .ignore)
        // The next press, heard by either, is the second one.
        #expect(press(1.300, tapFirst) == .killAll)
    }

    @Test func aFirstEscByTheTapAndASecondByTheHotKeyStop() {
        let r = Rig()
        r.label("Working")
        r.pressEscape()
        r.secure = true
        r.pause()
        r.refresh()
        r.pressEscape()
        #expect(r.session.stops == 1)
    }

    /// `press escape` goes to the app, and is never read as the user's.
    @Test func freefallsOwnEscapeIsNotTakenByTheHotKey() async throws {
        for line in ["press escape", "press esc", "hold escape", "release escape"] {
            #expect(CommandParser.parse(line)?.command?.usesEscape == true, "\(line)")
        }
        for line in ["press return", "type \"escape\"", "wait 10"] {
            #expect(CommandParser.parse(line)?.command?.usesEscape == false, "\(line)")
        }
        let r = Rig(mode: .dryRun)
        r.label("Working")
        r.secure = true
        r.refresh()
        #expect(r.holds)
        r.session.handle(Envelope(type: EventType.commands, ts: 1,
                                  data: ["cmds": [["cmd_id": "c1", "line": "press escape", "mode": "dry-run"]]]))
        #expect(!r.holds, "released before the key is posted")
        for _ in 0..<200 where r.session.inFlight != nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(r.session.inFlight == nil)
        try await Task.sleep(for: .milliseconds(200))
        r.refresh()
        #expect(r.holds, "and held again after it")
        #expect(r.session.stops == 0)
    }

    @Test func aRefusedHotKeyIsLoggedOnce() {
        let r = Rig()
        r.refuse = true
        r.secure = true
        r.label("Working")
        r.refresh()
        r.refresh()
        #expect(r.logs.filter { $0.contains("Esc twice cannot be heard") }.count == 1)
    }
}
