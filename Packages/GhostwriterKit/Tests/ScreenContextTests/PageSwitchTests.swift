import CoreGraphics
import GWCore
import Synchronization
import Testing
@testable import ScreenContext

/// A window whose message box stays the same while the chat above it changes.
private final class ChatWindow: Sendable {
    private let message = Mutex("")
    private let scans = Mutex(0)

    var scanCount: Int { scans.withLock { $0 } }

    func show(_ text: String) { message.withLock { $0 = text } }

    func scan() -> AXWindowScan {
        scans.withLock { $0 += 1 }
        let frame = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let chunk = TextChunk(text: message.withLock { $0 }, frame: CGRect(x: 40, y: 500, width: 600, height: 20))
        return AXWindowScan(windowFrame: frame, chunks: [chunk], nodesVisited: 1, elapsedMs: 1, hitBudget: false)
    }
}

@Suite struct PageSwitchTests {
    private static let lunch = "Shall we have lunch at noon on Tuesday?"
    private static let invoice = "The invoice for October is still open."

    private let window = ChatWindow()
    private let options = {
        var options = ScreenContextOptions()
        options.allowOCR = false
        return options
    }()

    private func messageBox(title: String?) -> FieldSnapshot {
        FieldSnapshot(
            id: FieldID(pid: 1, elementHash: 7), app: AppIdentity(bundleID: "com.example.chat", name: "Chat", pid: 1),
            textBefore: "", textAfter: "", caretRect: CGRect(x: 40, y: 700, width: 1, height: 20),
            fieldFrame: CGRect(x: 40, y: 690, width: 600, height: 40), kind: .chat, windowTitle: title
        )
    }

    private func provider() -> ScreenContextProvider {
        ScreenContextProvider { [window] _, _ in window.scan() }
    }

    @Test func aFieldKeptAcrossChatsGetsTheTextOfTheNewChat() async throws {
        let provider = provider()
        window.show(Self.lunch)
        #expect(await provider.text(for: messageBox(title: "Sara"), options: options)?.contains("lunch") == true)
        window.show(Self.invoice)
        let text = try #require(await provider.text(for: messageBox(title: "Omar"), options: options))
        #expect(text.contains("invoice"))
        #expect(!text.contains("lunch"))
    }

    @Test func returningToTheSameChatReadsNothingAgain() async {
        let provider = provider()
        window.show(Self.lunch)
        _ = await provider.text(for: messageBox(title: "Sara"), options: options)
        _ = await provider.text(for: messageBox(title: "Sara"), options: options)
        #expect(window.scanCount == 1)
    }

    @Test func aScanStartedInTheOldChatIsNotUsedInTheNewOne() async throws {
        let (gate, release) = AsyncStream<Void>.makeStream()
        let (started, start) = AsyncStream<Void>.makeStream()
        let provider = ScreenContextProvider { [window] _, _ in
            let scan = window.scan()
            if window.scanCount == 1 {
                start.finish()
                for await _ in gate {}
            }
            return scan
        }
        window.show(Self.lunch)
        async let old = provider.text(for: messageBox(title: "Sara"), options: options)
        for await _ in started {}
        window.show(Self.invoice)
        async let new = provider.text(for: messageBox(title: "Omar"), options: options)
        await Task.yield()
        release.finish()
        #expect(await old?.contains("lunch") == true)
        let text = try #require(await new)
        #expect(text.contains("invoice") && !text.contains("lunch"))
    }

    @Test func recognizedTextStaysWithItsChat() {
        let key = WindowKey(pid: 1, frame: CGRect(x: 0, y: 0, width: 1000, height: 800))
        let chunk = TextChunk(text: Self.lunch, frame: CGRect(x: 40, y: 500, width: 600, height: 20))
        let now = ContinuousClock.now
        var reads = WindowReads()
        reads.store([chunk], of: key, titled: "Sara", at: now)
        #expect(reads.chunks(of: key, titled: "(1) Sara", outside: .zero, at: now) == [chunk])
        #expect(reads.chunks(of: key, titled: "Omar", outside: .zero, at: now) == nil)
        #expect(!reads.allowsRead(of: key, at: now))
    }

    @Test(arguments: [
        ("Notes", "Notes — Edited"), ("main.swift", "● main.swift"), ("notes.txt", "*notes.txt"),
        ("Inbox", "(3) Inbox"), ("(2) Inbox", "(3) Inbox"), ("Sara", nil),
    ])
    func markersKeepThePage(_ first: String, _ second: String?) {
        #expect(WindowTitle.maySharePage(first, second) && WindowTitle.maySharePage(second, first))
    }

    @Test(arguments: [("Sara", "Omar"), ("Alex", "Alex Smith"), ("Chapter 1", "Chapter 2"), ("Slack", "general - Slack")])
    func otherTitlesAreOtherPages(_ first: String, _ second: String) {
        #expect(!WindowTitle.maySharePage(first, second) && !WindowTitle.maySharePage(second, first))
    }
}
