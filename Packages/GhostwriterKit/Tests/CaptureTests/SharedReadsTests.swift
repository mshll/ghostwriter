import Testing
@testable import Capture

/// A field whose reads begin and end when the test says so.
@MainActor
private final class SlowField {
    var text = ""
    var asked = 0
    private(set) var reads: [String] = []
    private var pending: [(start: ReadStart, seen: String?, done: CheckedContinuation<String, Never>)] = []

    func read(_ key: String, _ start: ReadStart) async -> String {
        reads.append(key)
        return await withCheckedContinuation { pending.append((start, nil, $0)) }
    }

    func begin() {
        pending[0].start.mark()
        pending[0].seen = text
    }

    func finish() {
        let read = pending.removeFirst()
        read.done.resume(returning: read.seen ?? text)
    }

    func finishAll() {
        while !pending.isEmpty { finish() }
    }
}

@MainActor
@Suite struct SharedReadsTests {
    private let field = SlowField()
    private let reads = SharedReads<String, String>()

    /// Returns once the request is made, so the order of requests is the order of the calls.
    private func request(_ key: String = "app") async -> Task<String, Never> {
        let before = field.asked
        let task = Task {
            field.asked += 1
            return await reads.value(for: key) { await field.read(key, $0) }
        }
        while field.asked == before { await Task.yield() }
        return task
    }

    @Test func requestsWhileAReadWaitsShareIt() async throws {
        field.text = "a"
        let running = await request()
        field.begin()
        var waiting: [Task<String, Never>] = []
        for text in ["ab", "abc", "abcd"] {
            field.text = text
            waiting.append(await request())
        }
        try #require(field.reads.count == 2)
        field.finishAll()
        #expect(await running.value == "a")
        for task in waiting { #expect(await task.value == "abcd") }
    }

    @Test func aRequestNeverSharesAReadThatHasStarted() async throws {
        field.text = "a"
        let first = await request()
        field.begin()
        field.text = "ab"
        let second = await request()
        try #require(field.reads.count == 2)
        field.finishAll()
        #expect(await first.value == "a")
        #expect(await second.value == "ab")
    }

    @Test func otherKeysGetTheirOwnRead() async throws {
        let tasks = [await request("mail"), await request("notes"), await request("notes")]
        try #require(field.reads == ["mail", "notes"])
        field.finishAll()
        for task in tasks { _ = await task.value }
    }

    @Test func aRequestAfterAFinishedReadReadsAgain() async throws {
        field.text = "a"
        let first = await request()
        field.begin()
        field.finishAll()
        #expect(await first.value == "a")
        field.text = "ab"
        let second = await request()
        try #require(field.reads.count == 2)
        field.finishAll()
        #expect(await second.value == "ab")
    }
}
