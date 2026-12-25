import Synchronization

/// Set by the worker when it begins a read, so a caller can tell a waiting read from a running one.
final class ReadStart: Sendable {
    private let happened = Atomic(false)

    var hasHappened: Bool { happened.load(ordering: .acquiring) }

    func mark() { happened.store(true, ordering: .releasing) }
}

/// Lets callers that ask while the latest read still waits share its result, so reads of a slow app do not pile up.
/// A read that has started is never shared: its text may be from before the caller asked.
@MainActor
final class SharedReads<Key: Equatable, Value: Sendable> {
    private final class Read {
        let key: Key
        let start = ReadStart()
        var joined: [CheckedContinuation<Value, Never>] = []

        init(key: Key) {
            self.key = key
        }
    }

    private var latest: Read?

    /// `read` must mark the start before it looks at the field.
    func value(for key: Key, read: (ReadStart) async -> Value) async -> Value {
        if let latest, latest.key == key, !latest.start.hasHappened {
            return await withCheckedContinuation { latest.joined.append($0) }
        }
        let own = Read(key: key)
        latest = own
        let value = await read(own.start)
        if latest === own { latest = nil }
        own.joined.forEach { $0.resume(returning: value) }
        return value
    }
}
