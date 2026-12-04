import Foundation
import GWCore
import Testing
@testable import Capture

@Suite struct TerminalAgentPromptTests {
    private static let rule = String(repeating: "─", count: 80)
    private static let output = """
    ⏺ I moved the default into one place and the tests pass.

      Want me to open a pull request next?

    """

    private static func screen(_ box: [String], status: Bool = true, footer: Bool = true) -> String {
        var lines = output.components(separatedBy: "\n")
        if status { lines.append(String(repeating: " ", count: 60) + "◐ medium · /effort") }
        lines += [rule] + box + [rule]
        if footer { lines += ["  ? for shortcuts", "  ⏵⏵ auto mode on (shift+tab to cycle)", ""] }
        return lines.joined(separator: "\n")
    }

    private static func offset(of needle: String, in screen: String) -> Int {
        (screen as NSString).range(of: needle, options: .backwards).location
    }

    private static func belowBox(_ screen: String) -> Int {
        offset(of: "  ? for shortcuts", in: screen)
    }

    @Test func placeholderWithTheCursorAtTheDraftStartIsEmpty() throws {
        let screen = Self.screen(["❯ Try \"how do I log an error?\""])
        let cursor = Self.offset(of: "Try", in: screen)
        let prompt = try #require(TerminalAgentPrompt.find(in: screen, cursor: cursor))
        #expect(prompt.textBefore.isEmpty)
        #expect(prompt.textAfter.isEmpty)
        #expect(prompt.anchor == NSRange(location: cursor - 1, length: 1))
        #expect(prompt.draftStart == cursor)
    }

    @Test func leadCellIsTheSpaceBeforeTheDraft() throws {
        let screen = Self.screen(["❯ Refactor the settings pane "])
        let prompt = try #require(TerminalAgentPrompt.find(in: screen, cursor: Self.belowBox(screen)))
        #expect(prompt.leadCell == Self.offset(of: "Refactor", in: screen) - 1)
    }

    @Test func leadCellOfAnEmptyPromptIsTheGlyph() throws {
        let screen = Self.screen(["❯"])
        let prompt = try #require(TerminalAgentPrompt.find(in: screen, cursor: nil))
        #expect(prompt.leadCell == Self.offset(of: "❯", in: screen))
    }

    @Test func noBreakSpaceAfterThePromptGlyph() throws {
        let screen = Self.screen(["❯\u{00A0}Fix the failing test in the parser"])
        let prompt = try #require(TerminalAgentPrompt.find(in: screen, cursor: nil))
        #expect(prompt.textBefore == "Fix the failing test in the parser")
    }

    @Test func oneLineDraftDropsTheDrawnCaretCell() throws {
        let screen = Self.screen(["❯ Refactor the settings pane "])
        let prompt = try #require(TerminalAgentPrompt.find(in: screen, cursor: Self.belowBox(screen)))
        #expect(prompt.textBefore == "Refactor the settings pane")
        #expect(prompt.textAfter.isEmpty)
        #expect(prompt.anchor == NSRange(location: Self.offset(of: "pane ", in: screen) + 3, length: 1))
    }

    @Test func typedTrailingSpaceSurvivesTheCaretCell() throws {
        let screen = Self.screen(["❯ fix the  "])
        let prompt = try #require(TerminalAgentPrompt.find(in: screen, cursor: nil))
        #expect(prompt.textBefore == "fix the ")
    }

    @Test func softWrappedLinesJoinWithASpace() throws {
        let screen = Self.screen([
            "❯ Refactor the settings pane so the scope picker sits above the list and",
            "  keep the empty state copy short. Then check that ",
        ])
        let prompt = try #require(TerminalAgentPrompt.find(in: screen, cursor: Self.belowBox(screen)))
        #expect(prompt.textBefore == "Refactor the settings pane so the scope picker sits above the list and keep the empty state copy short. Then check that")
        #expect(prompt.anchor == NSRange(location: Self.offset(of: "t ", in: screen), length: 1))
        #expect(prompt.draftStart == Self.offset(of: "Refactor", in: screen))
    }

    @Test func aWordBrokenAtTheFullWidthJoinsWithoutASpace() throws {
        let rule = String(repeating: "─", count: 20)
        let screen = [rule, "❯ " + String(repeating: "a", count: 18), "  bbbb ", rule].joined(separator: "\n")
        let prompt = try #require(TerminalAgentPrompt.find(in: screen, cursor: nil))
        #expect(prompt.textBefore == String(repeating: "a", count: 18) + "bbbb")
    }

    @Test func caretCellWrappedOntoItsOwnLineAddsNothing() throws {
        let screen = Self.screen(["❯ ask about the release notes", "   "])
        let prompt = try #require(TerminalAgentPrompt.find(in: screen, cursor: nil))
        #expect(prompt.textBefore == "ask about the release notes")
    }

    @Test func cursorInsideTheDraftSplitsIt() throws {
        let screen = Self.screen(["❯ write the tests first"])
        let cursor = Self.offset(of: " tests", in: screen)
        let prompt = try #require(TerminalAgentPrompt.find(in: screen, cursor: cursor))
        #expect(prompt.textBefore == "write the")
        #expect(prompt.textAfter == " tests first")
    }

    @Test func roundedBoxJoinsItsLinesInsideTheBorders() throws {
        let screen = """
        Done. The build is green.

        ╭────────────────────────────╮
        │ > Fix the login bug in     │
        │   the auth module          │
        ╰────────────────────────────╯
          ~/project   model: default
        """
        let prompt = try #require(TerminalAgentPrompt.find(in: screen, cursor: nil))
        #expect(prompt.textBefore == "Fix the login bug in the auth module")
        #expect(prompt.transcript == "Done. The build is green.")
        #expect(prompt.anchor == NSRange(location: Self.offset(of: "e          │", in: screen), length: 1))
    }

    @Test func optionMenuIsNotAPrompt() {
        let screen = """
        \(Self.rule)
         Accessing workspace:

         Quick safety check: Is this a project you created or one you trust?

         ❯ No, exit
           Yes, I trust this folder

         Enter to confirm · Esc to cancel

        """
        #expect(TerminalAgentPrompt.find(in: screen, cursor: nil) == nil)
    }

    @Test func numberedOptionBetweenRulesIsNotAPrompt() {
        let screen = [Self.rule, "❯ 1. Yes", "  2. No", Self.rule].joined(separator: "\n")
        #expect(TerminalAgentPrompt.find(in: screen, cursor: nil) == nil)
    }

    @Test func shellPromptIsNotAPrompt() {
        let screen = "Last login: Tue on ttys004\n\n~ \n❯ git status\n"
        #expect(TerminalAgentPrompt.find(in: screen, cursor: nil) == nil)
    }

    @Test func shellPromptAfterAnOldBoxIsNotAPrompt() {
        let screen = Self.screen(["❯ an old draft "]) + "\n~ \n❯ ls"
        #expect(TerminalAgentPrompt.find(in: screen, cursor: nil) == nil)
    }

    @Test func shellPromptRightAboveABoxStaysInTheTranscript() throws {
        let screen = ["~ ", "❯ agent", Self.rule, "❯ hello there ", Self.rule].joined(separator: "\n")
        let prompt = try #require(TerminalAgentPrompt.find(in: screen, cursor: nil))
        #expect(prompt.textBefore == "hello there")
        #expect(prompt.transcript == "~\n❯ agent")
    }

    @Test func boxWithoutAClosingRuleIsNotAPrompt() {
        let screen = [Self.rule, "❯ half drawn", "  "].joined(separator: "\n")
        #expect(TerminalAgentPrompt.find(in: screen, cursor: nil) == nil)
    }

    @Test func transcriptDropsRulesAndTheStatusLine() throws {
        let prompt = try #require(TerminalAgentPrompt.find(in: Self.screen(["❯ next "]), cursor: nil))
        #expect(prompt.transcript == "⏺ I moved the default into one place and the tests pass.\n\n  Want me to open a pull request next?")
    }

    @Test func longScrollbackReadsOnlyTheLastRows() throws {
        let scrollback = (0..<5_000).map { "line \($0)" }.joined(separator: "\n")
        let screen = scrollback + "\n" + Self.screen(["❯ summarize the log "], status: false)
        let prompt = try #require(TerminalAgentPrompt.find(in: screen, cursor: nil))
        #expect(prompt.textBefore == "summarize the log")
        let transcriptLines = prompt.transcript.components(separatedBy: "\n")
        #expect(transcriptLines.count < TerminalAgentPrompt.scannedRows)
        #expect(!prompt.transcript.contains("line 0\n"))
        #expect(transcriptLines.contains("line 4999"))
    }

    @Test func emptyBoxWithTheMarkerAloneIsEmpty() throws {
        let screen = Self.screen(["❯"])
        let prompt = try #require(TerminalAgentPrompt.find(in: screen, cursor: nil))
        #expect(prompt.textBefore.isEmpty)
        #expect(prompt.draftStart == nil)
    }

    private static func blankCellScreen(_ draft: String) -> String {
        let rule = String(repeating: "─", count: 110)
        return [
            "",
            " ▐▛███▛█\0\0\0Agent\0v2.1",
            " ▝▝   ▝▝ \0\0~/project",
            "",
            "",
            String(repeating: "\0", count: 110),
            rule,
            "❯\u{00A0}" + draft,
            rule,
            "\0\0project | model [medium]",
            "\0\0⏵⏵ auto mode on (shift+tab to cycle)",
        ].joined(separator: "\n")
    }

    @Test func blankCellsReadAsSpacesWithTheCursorPastTheRowEnd() throws {
        let screen = Self.blankCellScreen("please\0run\0the\0tests")
        let rowEnd = Self.offset(of: "tests", in: screen) + 5
        let prompt = try #require(TerminalAgentPrompt.find(in: screen, cursor: rowEnd + 1))
        #expect(prompt.textBefore == "please run the tests")
        #expect(prompt.textAfter.isEmpty)
        #expect(prompt.anchor == NSRange(location: rowEnd - 1, length: 1))
        #expect(prompt.draftStart == Self.offset(of: "please", in: screen))
        #expect(prompt.transcript == " ▐▛███▛█   Agent v2.1\n ▝▝   ▝▝   ~/project")
    }

    @Test func blankCellsReadAsSpacesWithTheCursorAtTheRowEnd() throws {
        let screen = Self.blankCellScreen("please\0run\0the\0tests\0a")
        let cursor = Self.offset(of: "tests", in: screen) + 7
        let prompt = try #require(TerminalAgentPrompt.find(in: screen, cursor: cursor))
        #expect(prompt.textBefore == "please run the tests a")
    }

    @Test func blankCellsAfterTheCursorReadAsSpaces() throws {
        let screen = Self.blankCellScreen("please\0run\0the\0tests")
        let prompt = try #require(TerminalAgentPrompt.find(in: screen, cursor: Self.offset(of: "run", in: screen)))
        #expect(prompt.textBefore == "please ")
        #expect(prompt.textAfter == "run the tests")
    }

    @Test func placeholderBelowARowOfBlankCellsIsEmpty() throws {
        let screen = Self.blankCellScreen("Try \"fix lint errors\"")
        let prompt = try #require(TerminalAgentPrompt.find(in: screen, cursor: Self.offset(of: "Try", in: screen)))
        #expect(prompt.textBefore.isEmpty)
    }

    @Test func draftWithBlankCellsIsMoreThanOneWord() throws {
        let screen = Self.blankCellScreen("please\0run\0the\0tests")
        let prompt = try #require(TerminalAgentPrompt.find(in: screen, cursor: nil))
        let snapshot = FieldSnapshot(
            id: FieldID(pid: 1, elementHash: 1),
            app: AppIdentity(bundleID: "test", name: "Test", pid: 1),
            textBefore: prompt.textBefore,
            textAfter: prompt.textAfter,
            caretRect: .zero,
            fieldFrame: .zero
        )
        #expect(!snapshot.isSingleWord)
    }

    private static func shadedScreen(
        _ draft: [String], blank: String = " ", hints: String = "  ? for shortcuts" + String(repeating: " ", count: 192)
    ) -> String {
        let lines = ["  >_ Agent (v1.0)", "     ~/project"] + Array(repeating: blank, count: 6) + draft
            + [blank, "  model-x low · ~/project", hints, ""]
        return lines.joined(separator: "\n")
    }

    private static func rowEnd(of needle: String, in screen: String) -> Int {
        offset(of: needle, in: screen) + (needle as NSString).length
    }

    @Test func shadedPromptWithTheCursorAtTheDraftStartIsEmpty() throws {
        let screen = Self.shadedScreen(["› Ask the agent to do anything"])
        let cursor = Self.offset(of: "Ask", in: screen)
        let prompt = try #require(TerminalAgentPrompt.find(in: screen, cursor: cursor))
        #expect(prompt.textBefore.isEmpty)
        #expect(prompt.draftStart == cursor)
        #expect(prompt.leadCell == cursor - 1)
    }

    @Test func shadedPromptWithTheCursorPastTheRowEndReadsTheWholeDraft() throws {
        let screen = Self.shadedScreen(["› please summarize the open pull requests and"])
        let end = Self.rowEnd(of: "requests and", in: screen)
        let prompt = try #require(TerminalAgentPrompt.find(in: screen, cursor: end + 1))
        #expect(prompt.textBefore == "please summarize the open pull requests and")
        #expect(prompt.textAfter.isEmpty)
        #expect(prompt.anchor == NSRange(location: end - 1, length: 1))
        #expect(prompt.transcript == "  >_ Agent (v1.0)\n     ~/project")
    }

    @Test func shadedPromptJoinsItsWrappedRows() throws {
        let first = "› please summarize the open pull requests and review the failing integration tests in the capture "
            + "package, figure out why the terminal prompt detection misses prompts that have no rule line above them, write a"
        let second = "  short summary of the cause, then propose a minimal fix with a unit test that covers it"
        let screen = Self.shadedScreen([first, second])
        let prompt = try #require(TerminalAgentPrompt.find(in: screen, cursor: Self.rowEnd(of: "covers it", in: screen)))
        #expect(first.count == 209)
        #expect(prompt.textBefore == String(first.dropFirst(2)) + " " + String(second.dropFirst(2)))
        #expect(prompt.textBefore.contains("write a short summary"))
        #expect(prompt.draftStart == Self.offset(of: "please", in: screen))
    }

    @Test func shadedPromptBetweenEmptyRowsSplitsAtTheCursor() throws {
        let screen = Self.shadedScreen(["› write the tests first"], blank: "")
        let prompt = try #require(TerminalAgentPrompt.find(in: screen, cursor: Self.offset(of: " tests", in: screen)))
        #expect(prompt.textBefore == "write the")
        #expect(prompt.textAfter == " tests first")
    }

    @Test func shadedPromptOverARightAlignedHintRowReadsTheDraft() throws {
        let screen = Self.shadedScreen(
            ["› please summarize the open pull requests and"],
            hints: String(repeating: " ", count: 184) + "⚠ 2 warnings · f2 to view"
        )
        let prompt = try #require(TerminalAgentPrompt.find(in: screen, cursor: Self.rowEnd(of: "requests and", in: screen) + 1))
        #expect(prompt.textBefore == "please summarize the open pull requests and")
    }

    @Test func shadedPromptWithoutATerminalCursorIsNotAPrompt() {
        let screen = Self.shadedScreen(["› Ask the agent to do anything"])
        #expect(TerminalAgentPrompt.find(in: screen, cursor: nil) == nil)
    }

    @Test func shellCommandOverItsOutputIsNotAPrompt() {
        let screen = ["", "❯ npm run dev", "", "  VITE ready in 300 ms", "", "  Local: http://localhost:5173/", ""]
            .joined(separator: "\n")
        #expect(TerminalAgentPrompt.find(in: screen, cursor: (screen as NSString).length) == nil)
    }

    @Test func shellPromptBetweenBlankRowsIsNotAPrompt() {
        let screen = ["~/project", "", "❯ git status", "", "", ""].joined(separator: "\n")
        #expect(TerminalAgentPrompt.find(in: screen, cursor: Self.rowEnd(of: "git status", in: screen)) == nil)
    }

    @Test func shellPromptOverAStatusBarIsNotAPrompt() {
        let screen = ["", "❯ git status", "", "[0] 0:zsh*  12:00 04-Dec"].joined(separator: "\n")
        #expect(TerminalAgentPrompt.find(in: screen, cursor: Self.rowEnd(of: "git status", in: screen)) == nil)
    }

    @Test func shadedMenuIsNotAPrompt() {
        let numbered = Self.shadedScreen(["› 1. Update now", "  2. Skip", "  3. Skip until next version"])
        #expect(TerminalAgentPrompt.find(in: numbered, cursor: Self.rowEnd(of: "Update now", in: numbered)) == nil)
        let plain = Self.shadedScreen(["› Update now", "  Skip"])
        #expect(TerminalAgentPrompt.find(in: plain, cursor: (plain as NSString).length) == nil)
    }

    @Test func quoteInAnEditorIsNotAPrompt() {
        let screen = [
            "# Release notes", "", "> Remember to update the changelog before tagging.", "", "  Then push the tag to origin.",
            "~", "~", "\"notes.md\" 5L 104B                                            3,13          All",
        ].joined(separator: "\n")
        #expect(TerminalAgentPrompt.find(in: screen, cursor: Self.offset(of: "update", in: screen)) == nil)
    }

    @Test func quoteOverAnIndentedPairWithRowsBelowIsNotAPrompt() {
        let screen = [
            "  GNU nano 8.0                    notes.md", "", "> Remember to update the changelog before tagging.", "",
            "  Then push the tag to origin.", "  Then post the release in the channel.", "", "",
            "^G Help      ^O Write Out  ^W Where Is", "^X Exit      ^R Read File  ^\\ Replace", "",
        ].joined(separator: "\n")
        #expect(TerminalAgentPrompt.find(in: screen, cursor: Self.offset(of: "update", in: screen)) == nil)
    }

    @Test func wideCharactersFillTheLineByColumns() {
        #expect(TerminalAgentPrompt.columns("日本語") == 6)
        #expect(TerminalAgentPrompt.columns("abc") == 3)
    }
}
