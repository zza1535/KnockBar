import AppKit

/// Only the user's toggle (or a per-app request) can start prompting.
/// Keep the queue alive while the settings popover closes for a system prompt.
@MainActor
final class PermissionCenter: ObservableObject {
    typealias Inspect = @Sendable (AccessItem, Bool) -> AccessStatus
    @Published private(set) var enabled: Bool
    @Published private(set) var states = [AccessItem: AccessStatus]()
    @Published private(set) var requesting: AccessItem?
    @Published private(set) var busy = false
    @Published private(set) var needsBiliSettings = false
    private let defaults: UserDefaults
    // System dialogs can outlive cancellation. The next pass must wait
    // for the previous answer before issuing another request.
    private actor Inspector {
        let check: Inspect
        init(_ check: @escaping Inspect) { self.check = check }
        func run(_ item: AccessItem, prompt: Bool) -> AccessStatus {
            guard !Task.isCancelled else { return .unavailable }
            return check(item, prompt)
        }
    }
    private let inspector: Inspector
    private var worker: Task<Void, Never>?
    private var queue = [AccessItem]()
    private var prompts = Set<AccessItem>()
    private var attempted = Set<AccessItem>()
    private var generation = 0
    private static let key = "requestPlayerPermissions"
    private static let order = AccessItem.allCases.filter { $0 != .bilibili } + [.bilibili]

    init(defaults: UserDefaults, inspect: @escaping Inspect = { $0.inspect(prompt: $1) }) {
        self.defaults = defaults
        self.inspector = Inspector(inspect)
        self.enabled = defaults.bool(forKey: Self.key)
    }

    var listed: [AccessItem] {
        AccessItem.allCases.filter { states[$0] != .notInstalled }
    }

    func setEnabled(_ newValue: Bool) {
        guard enabled != newValue else { return }
        enabled = newValue
        defaults.set(newValue, forKey: Self.key)
        if newValue { retry() }
        else { cancel() }
    }

    func start() {
        if enabled { enqueue(Self.order, prompt: true) }
    }

    func refresh() { enqueue(Self.order, prompt: false) }

    func refreshPendingBili() {
        if needsBiliSettings && !busy { enqueue([.bilibili], prompt: false) }
    }

    func retry() {
        guard enabled else { return }
        attempted.removeAll()
        enqueue(Self.order, prompt: true)
    }

    func request(_ item: AccessItem) {
        attempted.remove(item)
        enqueue([item], prompt: true)
    }

    func activated(_ bundle: String) {
        guard enabled, let item = AccessItem.allCases.first(where: { $0.bundle == bundle }),
              !attempted.contains(item), states[item] != .granted, states[item] != .denied else { return }
        enqueue([item], prompt: true)
    }

    func cancel() {
        generation += 1
        worker?.cancel()
        worker = nil
        queue.removeAll()
        prompts.removeAll()
        attempted.removeAll()
        requesting = nil
        busy = false
    }

    private func enqueue(_ items: [AccessItem], prompt: Bool) {
        for item in items {
            if prompt && !attempted.contains(item) { prompts.insert(item) }
            if !queue.contains(item) && requesting != item { queue.append(item) }
        }
        guard worker == nil else { return }
        let epoch = generation
        busy = true
        worker = Task { [weak self] in await self?.drain(epoch) }
    }

    private func drain(_ epoch: Int) async {
        while generation == epoch, !Task.isCancelled, !queue.isEmpty {
            let item = queue.removeFirst()
            var status = await inspector.run(item, prompt: false)
            guard generation == epoch, !Task.isCancelled else { return }
            states[item] = status
            if item == .bilibili && status != .needsConsent { needsBiliSettings = false }
            if prompts.remove(item) != nil && status == .needsConsent {
                requesting = item
                attempted.insert(item)
                // Apple events can block until the user answers. Serialize
                // them, then request the asynchronous AX permission last.
                status = await inspector.run(item, prompt: true)
                guard generation == epoch, !Task.isCancelled else { return }
                states[item] = status
                // A pending AX dialog and a suppressed prompt have the same
                // return value. Offer a manual route without claiming denial.
                if item == .bilibili { needsBiliSettings = status == .needsConsent }
                requesting = nil
            }
        }
        if generation == epoch {
            worker = nil
            busy = false
        }
    }
}
