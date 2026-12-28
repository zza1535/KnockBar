import Foundation

// Only this in-memory implementation is injected. No application lookup,
// Apple event, or accessibility check is performed by these tests.
private final class FakeAccess: @unchecked Sendable {
    struct Log {
        var checks = [AccessItem]()
        var requests = [AccessItem]()
        var active = 0
        var peak = 0
    }
    private let lock = NSLock()
    private let gate = DispatchSemaphore(value: 0)
    private var trace = Log()
    private var statuses: [AccessItem: AccessStatus]
    private var answers: [AccessItem: AccessStatus]
    private var blocked: AccessItem?

    init(_ statuses: [AccessItem: AccessStatus], answers: [AccessItem: AccessStatus] = [:],
         pauseFirstPromptFor item: AccessItem? = nil) {
        self.statuses = statuses
        self.answers = answers
        blocked = item
    }

    var log: Log { lock.withLock { trace } }
    func release() { gate.signal() }
    func set(_ item: AccessItem, _ status: AccessStatus) { lock.withLock { statuses[item] = status } }
    func grantOnRetry() { lock.withLock { answers.removeAll() } }

    func inspect(_ item: AccessItem, _ prompt: Bool) -> AccessStatus {
        precondition(!Thread.isMainThread, "a blocking inspection ran on the UI thread")
        let pause = lock.withLock {
            trace.active += 1
            trace.peak = max(trace.peak, trace.active)
            if prompt { trace.requests.append(item) } else { trace.checks.append(item) }
            guard prompt, blocked == item else { return false }
            blocked = nil
            return true
        }
        if pause { precondition(gate.wait(timeout: .now() + 5) == .success, "test gate timed out") }
        return lock.withLock {
            defer { trace.active -= 1 }
            let current = statuses[item] ?? .granted
            guard prompt else { return current }
            precondition(current == .needsConsent, "unexpected request for \(item)")
            let result = answers[item] ?? .granted
            statuses[item] = result
            return result
        }
    }
}

@main @MainActor
enum PermissionTests {
    private static func wait(_ condition: () -> Bool) async {
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !condition() {
            precondition(ContinuousClock.now < deadline, "permission queue timed out")
            try? await Task.sleep(for: .milliseconds(2))
        }
    }

    private static func drained(_ center: PermissionCenter) async {
        await wait { !center.busy }
        precondition(center.requesting == nil)
    }

    private static func individual(_ defaults: UserDefaults) async {
        let fake = FakeAccess([.chrome: .needsConsent, .music: .needsConsent, .tv: .denied])
        let center = PermissionCenter(defaults: defaults, inspect: fake.inspect)
        center.start()
        center.activated(AccessItem.chrome.bundle)
        center.retry()
        precondition(!center.enabled && !center.busy && fake.log.checks.isEmpty)
        center.request(.chrome)
        await drained(center)
        precondition(!center.enabled && center.states == [.chrome: .granted])
        precondition(fake.log.checks == [.chrome] && fake.log.requests == [.chrome])
        center.request(.chrome)
        center.request(.tv)
        center.refresh()
        await drained(center)
        precondition(center.states[.tv] == .denied && center.states[.music] == .needsConsent)
        precondition(fake.log.requests == [.chrome], "refresh or redundant request prompted")
        print("PASS default off, individual consent and passive refresh")
    }

    private static func bilibiliSettings(_ defaults: UserDefaults) async {
        let fake = FakeAccess([.bilibili: .needsConsent], answers: [.bilibili: .needsConsent])
        let center = PermissionCenter(defaults: defaults, inspect: fake.inspect)
        precondition(!center.needsBiliSettings)
        center.refresh()
        await drained(center)
        precondition(center.states[.bilibili] == .needsConsent && !center.needsBiliSettings)
        precondition(fake.log.requests.isEmpty)

        center.request(.bilibili)
        await drained(center)
        precondition(center.states[.bilibili] == .needsConsent && center.needsBiliSettings)
        precondition(fake.log.requests == [.bilibili])

        fake.set(.bilibili, .granted)
        center.refresh()
        await drained(center)
        precondition(center.states[.bilibili] == .granted && !center.needsBiliSettings)
        precondition(fake.log.requests == [.bilibili])
        print("PASS Bilibili settings hint appears only after an unresolved request and clears on grant")
    }

    private static func batch(_ defaults: UserDefaults) async {
        let fake = FakeAccess([.safari: .needsConsent, .chrome: .waitingForLaunch, .music: .granted,
                               .tv: .denied, .quickTime: .unavailable, .spotify: .notInstalled,
                               .vlc: .needsConsent, .bilibili: .needsConsent],
                              answers: [.vlc: .needsConsent, .bilibili: .needsConsent],
                              pauseFirstPromptFor: .safari)
        let center = PermissionCenter(defaults: defaults, inspect: fake.inspect)
        center.setEnabled(true)
        center.setEnabled(true)
        await wait { center.requesting == .safari && fake.log.requests == [.safari] }
        precondition(center.busy && fake.log.checks == [.safari])
        center.start()
        center.activated(AccessItem.safari.bundle)
        fake.release()
        await drained(center)
        let order = AccessItem.allCases.filter { $0 != .bilibili } + [.bilibili]
        precondition(fake.log.checks == order && fake.log.requests == [.safari, .vlc, .bilibili])
        precondition(fake.log.peak == 1 && center.states.count == AccessItem.allCases.count)
        precondition(center.listed == AccessItem.allCases.filter { $0 != .spotify })
        precondition(center.states[.chrome] == .waitingForLaunch && center.states[.tv] == .denied)
        print("PASS serial batch, skipped ineligible apps and requested Bilibili last")

        for bundle in [AccessItem.safari.bundle, AccessItem.tv.bundle, AccessItem.vlc.bundle, "test.unknown"] {
            center.activated(bundle)
            precondition(!center.busy)
        }
        fake.set(.chrome, .needsConsent)
        center.activated(AccessItem.chrome.bundle)
        center.activated(AccessItem.chrome.bundle)
        await drained(center)
        precondition(center.states[.chrome] == .granted)
        precondition(fake.log.requests == [.safari, .vlc, .bilibili, .chrome])
        fake.grantOnRetry()
        center.retry()
        await drained(center)
        precondition(fake.log.requests == [.safari, .vlc, .bilibili, .chrome, .vlc, .bilibili])
        precondition(center.states[.vlc] == .granted && center.states[.bilibili] == .granted)
        print("PASS deferred activation, duplicate suppression and explicit retry")

        fake.set(.music, .needsConsent)
        let relaunched = PermissionCenter(defaults: defaults, inspect: fake.inspect)
        precondition(relaunched.enabled && !relaunched.busy)
        relaunched.start()
        await drained(relaunched)
        precondition(fake.log.requests.count == 7 && fake.log.requests.last == .music)
        relaunched.setEnabled(false)
        let disabled = PermissionCenter(defaults: defaults, inspect: fake.inspect)
        disabled.start()
        precondition(!disabled.enabled && !disabled.busy)
        print("PASS enabled and disabled preferences persist across instances")
    }

    private static func cancellation(_ defaults: UserDefaults) async {
        let fake = FakeAccess([.safari: .needsConsent, .chrome: .needsConsent], pauseFirstPromptFor: .safari)
        let center = PermissionCenter(defaults: defaults, inspect: fake.inspect)
        center.setEnabled(true)
        await wait { center.requesting == .safari && fake.log.requests == [.safari] }
        center.setEnabled(false)
        precondition(!center.busy && center.requesting == nil && !center.enabled)
        fake.release()
        await wait { fake.log.active == 0 }
        try? await Task.sleep(for: .milliseconds(20))
        precondition(center.states == [.safari: .needsConsent], "stale answer overwrote cancelled state")
        precondition(fake.log.checks == [.safari] && fake.log.requests == [.safari])
        center.setEnabled(true)
        await drained(center)
        precondition(center.states[.safari] == .granted && center.states[.chrome] == .granted)
        precondition(fake.log.requests == [.safari, .chrome])
        print("PASS cancellation discarded late answers and rechecked before resuming")
    }

    static func main() async {
        let suite = "local.knockbar.tests.permissions.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        precondition(Set(AccessItem.allCases.map(\.bundle)).count == AccessItem.allCases.count)
        await individual(defaults)
        await bilibiliSettings(defaults)
        await batch(defaults)
        await cancellation(defaults)
        let fake = FakeAccess([.safari: .needsConsent, .chrome: .needsConsent], pauseFirstPromptFor: .safari)
        let center = PermissionCenter(defaults: defaults, inspect: fake.inspect)
        center.start()
        await wait { fake.log.requests == [.safari] }
        center.setEnabled(false)
        center.setEnabled(true)
        try? await Task.sleep(for: .milliseconds(30))
        precondition(fake.log.peak == 1)
        fake.release()
        await drained(center)
        precondition(fake.log.requests == [.safari, .chrome] && fake.log.peak == 1)
        print("PASS rapid off/on preserves a single outstanding system prompt")
    }
}
