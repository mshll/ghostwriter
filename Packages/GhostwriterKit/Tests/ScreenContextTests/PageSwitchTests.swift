import CoreGraphics
import Foundation
import GWCore
import Synchronization
import Testing
@testable import ScreenContext

/// A window whose message box stays the same while the chat above it changes.
private final class ChatWindow: Sendable {
    typealias Chat = (title: String?, message: String)

    private let state = Mutex((chat: Chat(nil, ""), titleAfter: String??.none, scans: 0))

    var scanCount: Int { state.withLock { $0.scans } }
    var title: String? { state.withLock { $0.chat.title } }

    func show(_ chat: Chat) { state.withLock { $0.chat = chat } }

    /// Makes later scans find another title once they have read the text.
    func endScans(titled title: String?) { state.withLock { $0.titleAfter = title } }

    func countScan() -> Int {
        state.withLock {
            $0.scans += 1
            return $0.scans
        }
    }

    func read() -> AXWindowScan {
        let (chat, titleAfter) = state.withLock { ($0.chat, $0.titleAfter ?? $0.chat.title) }
        return AXWindowScan(
            windowFrame: CGRect(x: 0, y: 0, width: 1000, height: 800), chunks: [chunk(chat.message)],
            nodesVisited: 1, elapsedMs: 1, hitBudget: false, title: chat.title, titleAfter: titleAfter
        )
    }
}

private func chunk(_ text: String) -> TextChunk {
    TextChunk(text: text, frame: CGRect(x: 40, y: 500, width: 600, height: 20))
}

@Suite(.timeLimit(.minutes(1))) struct PageSwitchTests {
    private static let sara = ChatWindow.Chat("Sara", "Shall we have lunch at noon on Tuesday?")
    private static let omar = ChatWindow.Chat("Omar", "The invoice for October is still open.")

    private let window = ChatWindow()
    private let options = {
        var options = ScreenContextOptions()
        options.allowOCR = false
        return options
    }()

    private func messageBox(title: String?, url: String? = nil) -> FieldSnapshot {
        FieldSnapshot(
            id: FieldID(pid: 1, elementHash: 7), app: AppIdentity(bundleID: "com.example.chat", name: "Chat", pid: 1),
            textBefore: "", textAfter: "", caretRect: CGRect(x: 40, y: 700, width: 1, height: 20),
            fieldFrame: CGRect(x: 40, y: 690, width: 600, height: 40), kind: .chat, windowTitle: title,
            url: url.flatMap(URL.init(string:))
        )
    }

    /// Scan number `held` starts, tells `started` and reads the window only after `gate` ends.
    private func provider(
        holding held: Int = 0, until gate: AsyncStream<Void>? = nil, started: AsyncStream<Void>.Continuation? = nil
    ) -> ScreenContextProvider {
        ScreenContextProvider(
            scanWindow: { [window] _, _ in
                if window.countScan() == held, let gate {
                    started?.finish()
                    for await _ in gate {}
                }
                return window.read()
            },
            windowTitle: { [window] _ in window.title }
        )
    }

    @Test func aFieldKeptAcrossChatsGetsTheTextOfTheNewChat() async throws {
        let provider = provider()
        window.show(Self.sara)
        #expect(await provider.text(for: messageBox(title: "Sara"), options: options)?.contains("lunch") == true)
        window.show(Self.omar)
        let text = try #require(await provider.text(for: messageBox(title: "Omar"), options: options))
        #expect(text.contains("invoice"))
        #expect(!text.contains("lunch"))
    }

    @Test(arguments: ["Sara", nil])
    func returningToTheSameChatReadsNothingAgain(_ title: String?) async {
        let provider = provider()
        window.show((title, Self.sara.message))
        _ = await provider.text(for: messageBox(title: title), options: options)
        _ = await provider.text(for: messageBox(title: title), options: options)
        #expect(window.scanCount == 1)
    }

    @Test(arguments: [("Sara", nil), (nil, "Omar")] as [(String?, String?)])
    func aTitleMissingFromOneChatReadsTheWindowAgain(_ first: String?, _ second: String?) async throws {
        let provider = provider()
        window.show((first, Self.sara.message))
        _ = await provider.text(for: messageBox(title: first), options: options)
        window.show((second, Self.omar.message))
        let text = try #require(await provider.text(for: messageBox(title: second), options: options))
        #expect(text.contains("invoice") && !text.contains("lunch"))
    }

    @Test func documentsWithOneTitleAreToldApartByTheirAddress() async throws {
        let provider = provider()
        window.show(("Budget", Self.sara.message))
        _ = await provider.text(for: messageBox(title: "Budget", url: "file:///a/Budget.txt"), options: options)
        window.show(("Budget", Self.omar.message))
        let second = messageBox(title: "Budget", url: "file:///b/Budget.txt")
        let text = try #require(await provider.text(for: second, options: options))
        #expect(text.contains("invoice") && !text.contains("lunch"))
    }

    /// `titled` is false for an app whose title never names the chat, where only the address does.
    @Test(arguments: [true, false])
    func aScanOvertakenBySwitchesKeepsNoTextForItsChat(titled: Bool) async throws {
        func box(_ chat: ChatWindow.Chat) -> FieldSnapshot {
            messageBox(title: titled ? chat.title : "Chat", url: titled ? nil : "https://chat.example/\(chat.title ?? "")")
        }
        func show(_ chat: ChatWindow.Chat) { window.show((titled ? chat.title : "Chat", chat.message)) }
        let (gate, release) = AsyncStream<Void>.makeStream()
        let (started, start) = AsyncStream<Void>.makeStream()
        let provider = provider(holding: 1, until: gate, started: start)

        show(Self.omar)
        async let overtaken = provider.text(for: box(Self.omar), options: options)
        for await _ in started {}
        show(Self.sara)
        #expect(await provider.text(for: box(Self.sara), options: options)?.contains("lunch") == true)
        release.finish()
        #expect(await overtaken == nil)

        #expect(await provider.text(for: box(Self.sara), options: options)?.contains("lunch") == true)
        #expect(window.scanCount == 2)
        show(Self.omar)
        let text = try #require(await provider.text(for: box(Self.omar), options: options))
        #expect(text.contains("invoice") && !text.contains("lunch"))
    }

    @Test func aPageThatChangesDuringTheScanGivesNoText() async {
        let provider = provider()
        window.show(Self.sara)
        window.endScans(titled: "Omar")
        #expect(await provider.text(for: messageBox(title: "Sara"), options: options) == nil)
    }

    @Test func aTitleThatCannotBeReadAgainKeepsTheTextOutOfTheCache() async {
        let provider = provider()
        window.show(Self.sara)
        window.endScans(titled: nil)
        #expect(await provider.text(for: messageBox(title: "Sara"), options: options)?.contains("lunch") == true)
        _ = await provider.text(for: messageBox(title: "Sara"), options: options)
        #expect(window.scanCount == 2)
    }

    @Test func textReadUnderANewerTitleIsKeptForThatTitleOnly() async {
        let provider = provider()
        window.show(Self.omar)
        _ = await provider.text(for: messageBox(title: "Sara"), options: options)
        _ = await provider.text(for: messageBox(title: "Omar"), options: options)
        #expect(window.scanCount == 1)
        _ = await provider.text(for: messageBox(title: "Sara"), options: options)
        #expect(window.scanCount == 2)
    }

    private var readingScreenshots: ScreenContextOptions {
        var options = options
        options.allowOCR = true
        options.ocrBelowAXCharacters = 0
        return options
    }

    /// The first request is cancelled, as when the field loses focus, and the next one shares its scan.
    @Test func leavingAndComingBackDuringAScanKeepsTheRecognizedText() async throws {
        let options = readingScreenshots
        let (gate, release) = AsyncStream<Void>.makeStream()
        let (started, start) = AsyncStream<Void>.makeStream()
        let provider = provider(holding: 1, until: gate, started: start)
        let box = messageBox(title: "Sara")
        window.show(("Sara", "Hi"))
        let left = Task { await provider.text(for: box, options: options) }
        for await _ in started {}
        let turn = try #require(await provider.turns[box.id]?.number)
        left.cancel()
        async let back = provider.text(for: box, options: options)
        await Task.yield()
        release.finish()
        _ = await (left.value, back)
        #expect(window.scanCount == 1)
        let entry = try #require(await provider.cache[box.id])
        await provider.storeRecognized([chunk(Self.sara.message)], of: entry, in: box.id, turn: turn)
        #expect(await provider.textAfterOCR(for: box, options: options)?.contains("lunch") == true)
    }

    /// The screenshot has a title check of its own, so title reads that fail around the scan do not lose its text.
    @Test(arguments: [("Sara", nil), (nil, "Sara"), ("", "Sara"), (nil, nil)] as [(String?, String?)])
    func aTitleMissedAroundTheScanKeepsTheRecognizedText(_ before: String?, _ after: String?) async throws {
        let options = readingScreenshots
        let provider = provider()
        let box = messageBox(title: "Sara")
        window.show((before, "Hi"))
        window.endScans(titled: after)
        _ = await provider.text(for: box, options: options)
        let turn = try #require(await provider.turns[box.id]?.number)
        let entry = try #require(await provider.cache[box.id])
        window.show(("Sara", "Hi"))
        await provider.storeRecognized([chunk(Self.sara.message)], of: entry, in: box.id, turn: turn)
        #expect(await provider.textAfterOCR(for: box, options: options)?.contains("lunch") == true)
        #expect(!entry.hasConfirmedPage)
    }

    /// Omar's scan ends without a title, or on another page. The late lookup must not fall back to Sara's text.
    @Test(arguments: [nil, "Noor"], [true, false])
    func aLateLookupNeverGetsTheTextOfAnEarlierChat(_ titleAfter: String?, titled: Bool) async throws {
        let options = readingScreenshots
        let provider = provider()
        let sara = messageBox(title: titled ? "Sara" : "Chat", url: "https://chat.example/Sara")
        let omar = messageBox(title: titled ? "Omar" : "Chat", url: "https://chat.example/Omar")
        window.show((sara.windowTitle, "Hi"))
        _ = await provider.text(for: sara, options: options)
        let turn = try #require(await provider.turns[sara.id]?.number)
        let read = ScreenContextProvider.Entry(
            window: WindowKey(pid: 1, frame: window.read().windowFrame), page: WindowPage(sara)
        )
        await provider.storeRecognized([chunk(Self.sara.message)], of: read, in: sara.id, turn: turn)
        #expect(await provider.textAfterOCR(for: sara, options: options)?.contains("lunch") == true)
        window.show((omar.windowTitle, "Hi"))
        window.endScans(titled: titleAfter)
        _ = await provider.text(for: omar, options: options)
        #expect(await provider.textAfterOCR(for: omar, options: options) == nil)
    }

    enum Switch: CaseIterable { case none, titleOnly, overtaken }

    @Test(arguments: Switch.allCases)
    func recognizedTextIsKeptOnlyWhileThePageStays(_ change: Switch) async throws {
        let options = readingScreenshots
        let provider = provider()
        let box = messageBox(title: "Sara")
        window.show(("Sara", "Hi"))
        _ = await provider.text(for: box, options: options)
        let turn = try #require(await provider.turns[box.id]?.number)
        let read = ScreenContextProvider.Entry(
            window: WindowKey(pid: 1, frame: window.read().windowFrame), page: WindowPage(box)
        )
        if change == .titleOnly { window.show(Self.omar) }
        if change == .overtaken { _ = await provider.text(for: messageBox(title: "Omar"), options: options) }
        await provider.storeRecognized([chunk(Self.sara.message)], of: read, in: box.id, turn: turn)
        window.show(("Sara", "Hi"))
        let text = await provider.text(for: box, options: options) ?? ""
        #expect(text.contains("lunch") == (change == .none))
        let late = await provider.textAfterOCR(for: box, options: options) ?? ""
        #expect(late.contains("lunch") == (change == .none))
        #expect(await provider.textAfterOCR(for: messageBox(title: "Omar"), options: options) == nil)
    }

    @Test func recognizedTextStaysWithItsChat() {
        let key = WindowKey(pid: 1, frame: CGRect(x: 0, y: 0, width: 1000, height: 800))
        let lunch = chunk(Self.sara.message)
        let now = ContinuousClock.now
        var reads = WindowReads()
        reads.store([lunch], of: key, showing: WindowPage(title: "Sara"), at: now)
        #expect(reads.chunks(of: key, showing: WindowPage(title: "(1) Sara"), outside: .zero, at: now) == [lunch])
        #expect(reads.chunks(of: key, showing: WindowPage(title: "Omar"), outside: .zero, at: now) == nil)
        #expect(reads.chunks(of: key, showing: WindowPage(), outside: .zero, at: now) == nil)
        #expect(!reads.allowsRead(of: key, at: now))
    }

    @Test(arguments: [
        ("Notes", "Notes — Edited"), ("main.swift", "● main.swift"), ("notes.txt", "*notes.txt"),
        ("Inbox", "(3) Inbox"), ("(2) Inbox", "(3) Inbox"), ("Sara", "Sara "), (nil, nil), (nil, ""),
    ] as [(String?, String?)])
    func markersKeepThePage(_ first: String?, _ second: String?) {
        #expect(WindowPage(title: first).isSame(as: WindowPage(title: second)))
        #expect(WindowPage(title: second).isSame(as: WindowPage(title: first)))
    }

    @Test(arguments: [
        ("Sara", "Omar"), ("Alex", "Alex Smith"), ("Chapter 1", "Chapter 2"), ("Slack", "general - Slack"),
        ("Budget", "Budget-Edited"), ("Budget", "Budget - Edited"), ("C", "C*"), ("Sara", nil),
    ] as [(String?, String?)])
    func otherTitlesAreOtherPages(_ first: String?, _ second: String?) {
        #expect(!WindowPage(title: first).isSame(as: WindowPage(title: second)))
        #expect(!WindowPage(title: second).isSame(as: WindowPage(title: first)))
    }

    @Test func numberedDocumentsAreToldApartByTheirAddress() {
        let first = WindowPage(title: "(1) Budget", url: URL(filePath: "/a/(1) Budget"))
        let second = WindowPage(title: "(2) Budget", url: URL(filePath: "/a/(2) Budget"))
        #expect(!first.isSame(as: second))
        #expect(!first.isSame(as: WindowPage(title: "(1) Budget")))
    }
}
