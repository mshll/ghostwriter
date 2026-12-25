/// Runs reads one at a time and lets every caller that asks before a read starts share its result. A slow app then
/// has at most one read waiting per key, and no caller gets text from before it asked.
@MainActor
final class SharedReads<Key: Equatable, Value: Sendable> {
    private struct Entry {
        var id: Int
        var key: Key
        var task: Task<Value, Never>
    }

    private var waiting: Entry?
    private var last: Entry?
    private var nextID = 0

    func value(for key: Key, read: @escaping @Sendable () async -> Value) async -> Value {
        if let waiting, waiting.key == key { return await waiting.task.value }
        let id = nextID
        nextID += 1
        let previous = last?.task
        let task = Task {
            _ = await previous?.value
            if waiting?.id == id { waiting = nil }
            let value = await read()
            if last?.id == id { last = nil }
            return value
        }
        let entry = Entry(id: id, key: key, task: task)
        waiting = entry
        last = entry
        return await task.value
    }
}
