import Foundation
import Testing
@testable import FreefallApp
@testable import FreefallClient
@testable import FreefallCore

/// Public #2050: Local to Anthropic in Settings stopped the brain and never
/// asked for the disclosure that names Anthropic, so no brain ran until the
/// app was opened again. The switch asks at once; nothing starts before the
/// answer, and the answer starts the brain.
@MainActor
struct ProviderSwitchConsentTests {
    final class Calls {
        var disclosures = 0
        var specs: [String] = []
        var running = true
    }

    /// An install that accepted the disclosure for a model on this Mac, with
    /// its own brain running. No real brain starts or stops.
    func localUser() -> (AppState, Calls) {
        let s = onboardingState()
        let calls = Calls()
        s.autoStartBrain = true
        s.brainURL = "ws://127.0.0.1:8765/v1/session"
        s.provider = "Local"
        s.model = "qwen3-vl:4b-instruct"
        s.consent = Disclosure.Consent(accepted: [])  // agreed that nothing leaves the Mac
        #expect(s.disclosureAccepted)
        s.brainIsRunning = { calls.running }
        s.showDisclosure = { calls.disclosures += 1 }
        s.ensureBrain = { [unowned s] _, _ in calls.specs.append(s.brainProviderSpec) }  // never answers
        return (s, calls)
    }

    /// What Settings > Models does on a pick.
    func pick(_ name: String, _ s: AppState) {
        s.provider = name
        s.model = ModelChoice.preselectedModel(provider: name)
        s.brainSettingsChanged()
    }

    /// The restart stops the brain off the main thread, then connects.
    func settle(until done: () -> Bool) async throws {
        for _ in 0..<400 where !done() { try await Task.sleep(nanoseconds: 5_000_000) }
    }

    @Test func aNewCompanyIsAskedForAtOnceAndNothingStartsBeforeTheAnswer() async throws {
        let (s, calls) = localUser()
        s.session = ClientSession(config: SessionConfig())
        s.status = .connected
        pick("Anthropic", s)
        try await settle { calls.disclosures > 0 }
        #expect(calls.disclosures == 1)
        #expect(s.needsDisclosure)
        #expect(s.disclosureText.contains("Anthropic"))
        #expect(s.disclosureNewLine == "New since you last agreed: Anthropic.")
        #expect(s.session == nil && s.status == .off, "the old session is closed")
        #expect(calls.specs.isEmpty, "no brain for Anthropic before the user accepts it")
    }

    @Test func acceptingStartsTheBrainWithTheNewModelOnce() async throws {
        let (s, calls) = localUser()
        pick("Anthropic", s)
        try await settle { calls.disclosures > 0 }
        calls.running = false
        s.acceptDisclosure()
        #expect(s.disclosureAccepted && !s.needsDisclosure)
        #expect(calls.specs == [s.providerSpec])
        #expect(s.providerSpec.hasPrefix("anthropic:"))
        #expect(calls.disclosures == 1)
    }

    /// The window was closed with no answer: the key saved next neither
    /// starts a brain nor asks over and over. The next request asks again.
    @Test func noAnswerLeavesTheBrainStopped() async throws {
        let (s, calls) = localUser()
        pick("Anthropic", s)
        try await settle { calls.disclosures > 0 }
        calls.running = false
        s.keySaved(account: "ANTHROPIC_API_KEY")
        try await Task.sleep(nanoseconds: 50_000_000)
        #expect(calls.specs.isEmpty && calls.disclosures == 1)
        s.connect()
        #expect(calls.specs.isEmpty && calls.disclosures == 2)
    }

    /// A company already accepted needs no new answer: the brain restarts.
    @Test func anAcceptedCompanyRestartsWithoutAsking() async throws {
        let (s, calls) = localUser()
        s.consent = Disclosure.Consent(accepted: ["Anthropic"])
        pick("Anthropic", s)
        try await settle { !calls.specs.isEmpty }
        #expect(calls.specs == [s.providerSpec])
        #expect(calls.disclosures == 0 && !s.needsDisclosure)
    }
}
