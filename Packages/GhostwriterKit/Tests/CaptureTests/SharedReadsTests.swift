import Testing
@testable import Capture

/// A field whose reads end only when the test says so.
@MainActor
private final class SlowField {
    var text = ""
    var asked = 0
    private(set) var started: [String] = []
    private(set) var running = 0
    private(set) var mostRunning = 0
    private var open: [CheckedContinuation<Void, Never>] = []

    func read(_ key: String) async -> String {
        started.append(key)
        running += 1
        mostRunning = max(mostRunning, running)
        let seen = text
        await withCheckedContinuation { open.append($0) }
        running -= 1
        return seen
    }

    func finishRead() async {
        while open.isEmpty { await Task.yield() }
        open.removeFirst().resume()
    }

    func waitForStart(of count: Int) async {
        while started.count < count { await Task.yield() }
    }
}

@MainActor
@Suite(.timeLimit(.minutes(1))) struct SharedReadsTests {
    private let field = SlowField()
    private let reads = SharedReads<String, String>()

    /// Returns once the request is made, so the order of requests is the order of the calls.
    private func request(_ key: String = "app") async -> Task<String, Never> {
        let before = field.asked
        let task = Task {
            field.asked += 1
            return await reads.value(for: key) { [field] in await field.read(key) }
        }
        while field.asked == before { await Task.yield() }
        return task
    }

    @Test func requestsDuringARunningReadShareTheNextOne() async {
        field.text = "a"
        let first = await request()
        await field.waitForStart(of: 1)
        var later: [Task<String, Never>] = []
        for text in ["ab", "abc", "abcd"] {
            field.text = text
            later.append(await request())
        }
        await field.finishRead()
        #expect(await first.value == "a")
        await field.finishRead()
        for task in later { #expect(await task.value == "abcd") }
        #expect(field.started.count == 2)
    }

    @Test func aRequestNeverGetsAReadThatStartedBeforeIt() async {
        field.text = "a"
        let first = await request()
        await field.waitForStart(of: 1)
        field.text = "ab"
        let second = await request()
        await field.finishRead()
        #expect(await first.value == "a")
        await field.waitForStart(of: 2)
        field.text = "abc"
        let third = await request()
        await field.finishRead()
        #expect(await second.value == "ab")
        await field.finishRead()
        #expect(await third.value == "abc")
    }

    @Test func differentKeysReadSeparatelyInOrder() async {
        let first = await request("mail")
        await field.waitForStart(of: 1)
        let second = await request("mail")
        let third = await request("notes")
        for _ in 0 ..< 3 { await field.finishRead() }
        for task in [first, second, third] { _ = await task.value }
        #expect(field.started == ["mail", "mail", "notes"])
        #expect(field.mostRunning == 1)
    }

    @Test func aRequestAfterAllReadsEndedReadsAgain() async {
        field.text = "a"
        let first = await request()
        await field.finishRead()
        #expect(await first.value == "a")
        field.text = "ab"
        let second = await request()
        await field.finishRead()
        #expect(await second.value == "ab")
    }
}
