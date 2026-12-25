import CoreGraphics
import Foundation
import GWCore
import Synchronization
import Testing
@testable import ScreenContext

/// A window whose message box stays the same while the chat above it changes.
private final class ChatWindow: Sendable {
    typealias Chat = (title: String?, message: String)

    private let state = Mutex((chat: Chat(nil, ""), url: URL?.none, pageAfter: WindowPage?.none, scans: 0))

    var scanCount: Int { state.withLock { $0.scans } }
    var page: WindowPage { state.withLock { WindowPage(title: $0.chat.title, url: $0.url) } }

    func show(_ chat: Chat, at url: String? = nil) {
        state.withLock {
            $0.chat = chat
            $0.url = url.flatMap(URL.init(string:))
        }
    }

    /// Makes later scans find this page once they have read the text.
    func endScans(on page: WindowPage) { state.withLock { $0.pageAfter = page } }

    func countScan() -> Int {
        state.withLock {
            $0.scans += 1
            return $0.scans
        }
    }

    func read() -> AXWindowScan {
        let page = page
        let (message, pageAfter) = state.withLock { ($0.chat.message, $0.pageAfter ?? page) }
        return AXWindowScan(
            windowFrame: CGRect(x: 0, y: 0, width: 1000, height: 800), chunks: [chunk(message)],
            nodesVisited: 1, elapsedMs: 1, hitBudget: false, page: page, pageAfter: pageAfter
        )
    }
}

private func chunk(_ text: String) -> TextChunk {
    TextChunk(text: text, frame: CGRect(x: 40, y: 500, width: 600, height: 20))
}

@Suite(.timeLimit(.minutes(1))) struct PageSwitchTests {
    private static let sara = ChatWindow.Chat("Sara", "Shall we have lunch at noon on Tuesday?")
    private static let omar = ChatWindow.Chat("Omar", "The invoice for October is still open.")

    private static let saraURL = "https://chat.example/Sara"
    private static let omarURL = "https://chat.example/Omar"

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
            currentPage: { [window] _, _ in window.page }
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
        window.show(("Budget", Self.sara.message), at: "file:///a/Budget.txt")
        _ = await provider.text(for: messageBox(title: "Budget", url: "file:///a/Budget.txt"), options: options)
        window.show(("Budget", Self.omar.message), at: "file:///b/Budget.txt")
        let second = messageBox(title: "Budget", url: "file:///b/Budget.txt")
        let text = try #require(await provider.text(for: second, options: options))
        #expect(text.contains("invoice") && !text.contains("lunch"))
    }

    /// `titled` is false for an app whose title never names the chat, where only the address does.
    @Test(arguments: [true, false])
    func aScanOvertakenBySwitchesKeepsNoTextForItsChat(titled: Bool) async throws {
        func url(_ chat: ChatWindow.Chat) -> String? { titled ? nil : "https://chat.example/\(chat.title ?? "")" }
        func box(_ chat: ChatWindow.Chat) -> FieldSnapshot { messageBox(title: titled ? chat.title : "Chat", url: url(chat)) }
        func show(_ chat: ChatWindow.Chat) { window.show((titled ? chat.title : "Chat", chat.message), at: url(chat)) }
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
        window.endScans(on: WindowPage(title: "Omar"))
        #expect(await provider.text(for: messageBox(title: "Sara"), options: options) == nil)
    }

    @Test func aTitleThatCannotBeReadAgainKeepsTheTextOutOfTheCache() async {
        let provider = provider()
        window.show(Self.sara)
        window.endScans(on: WindowPage())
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

    @Test func textReadAtANewerAddressIsKeptForThatAddressOnly() async {
        let provider = provider()
        let sara = messageBox(title: "Chat", url: Self.saraURL), omar = messageBox(title: "Chat", url: Self.omarURL)
        window.show(("Chat", Self.omar.message), at: Self.omarURL)
        _ = await provider.text(for: sara, options: options)
        _ = await provider.text(for: omar, options: options)
        #expect(window.scanCount == 1)
        window.show(("Chat", Self.sara.message), at: Self.saraURL)
        #expect(await provider.text(for: sara, options: options)?.contains("lunch") == true)
    }

    @Test func anAddressThatChangesDuringTheScanGivesNoText() async {
        let provider = provider()
        window.show(("Chat", Self.sara.message), at: Self.saraURL)
        window.endScans(on: WindowPage(title: "Chat", url: URL(string: Self.omarURL)))
        #expect(await provider.text(for: messageBox(title: "Chat", url: Self.saraURL), options: options) == nil)
    }

    /// Omar's scan ends without a title, or on another page. Neither may leave Sara's text for the late lookup.
    @Test(arguments: [nil, "Noor"])
    func aLateLookupNeverGetsTheTextOfAnEarlierChat(_ titleAfter: String?) async throws {
        var options = options
        options.allowOCR = true
        options.ocrBelowAXCharacters = 0
        let provider = provider()
        let sara = messageBox(title: "Sara"), omar = messageBox(title: "Omar")
        window.show(("Sara", "Hi"))
        _ = await provider.text(for: sara, options: options)
        let turn = try #require(await provider.turns[sara.id]?.number)
        let read = ScreenContextProvider.Entry(
            window: WindowKey(pid: 1, frame: window.read().windowFrame), page: WindowPage(sara)
        )
        await provider.storeRecognized([chunk(Self.sara.message)], of: read, in: sara.id, turn: turn)
        window.show(Self.omar)
        window.endScans(on: WindowPage(title: titleAfter))
        _ = await provider.text(for: omar, options: options)
        #expect(await provider.textAfterOCR(for: omar, options: options) == nil)
    }

    enum Switch: CaseIterable { case none, titleOnly, addressOnly, overtaken }

    @Test(arguments: Switch.allCases)
    func recognizedTextIsKeptOnlyWhileThePageStays(_ change: Switch) async throws {
        var options = options
        options.allowOCR = true
        options.ocrBelowAXCharacters = 0
        let provider = provider()
        let box = messageBox(title: "Sara", url: Self.saraURL)
        window.show(("Sara", "Hi"), at: Self.saraURL)
        _ = await provider.text(for: box, options: options)
        let turn = try #require(await provider.turns[box.id]?.number)
        let read = ScreenContextProvider.Entry(
            window: WindowKey(pid: 1, frame: window.read().windowFrame), page: WindowPage(box)
        )
        if change == .titleOnly { window.show(Self.omar, at: Self.saraURL) }
        if change == .addressOnly { window.show(("Sara", "Hi"), at: Self.omarURL) }
        if change == .overtaken { _ = await provider.text(for: messageBox(title: "Omar"), options: options) }
        await provider.storeRecognized([chunk(Self.sara.message)], of: read, in: box.id, turn: turn)
        window.show(("Sara", "Hi"), at: Self.saraURL)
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
