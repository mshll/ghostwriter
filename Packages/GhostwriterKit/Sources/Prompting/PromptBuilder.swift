import Foundation
import GWCore

public struct PromptBuilder: Sendable {
    public let counter: any TokenCounting
    public var budgets: PromptBudgets
    public var includeAfterText = true
    public var timeZone = TimeZone.autoupdatingCurrent
    private(set) var memory = SectionMemory()

    public init(counter: any TokenCounting, budgets: PromptBudgets = PromptBudgets()) {
        self.counter = counter
        self.budgets = budgets
    }

    /// Drops the remembered sections. A build already running keeps the old ones until it returns.
    public mutating func forgetSections() {
        memory = SectionMemory()
    }

    public func build(_ context: PromptContext) -> BuiltPrompt {
        let typed = PartialWord.split(context.textBefore)
        let language = LanguageDetector.language(ofTextBefore: context.textBefore)
        let budgets = budgets.adjusted(for: context.mode)
        let fitter = SectionFitter(counter: counter)

        let afterSource = context.mode == .inline && includeAfterText
            ? Self.afterCaretExcerpt(context.textAfter) : ""
        var sections = memory.recall()
        sections.instructions.follow(context.instructions ?? "")
        sections.examples.follow(context.examples)
        sections.screen.follow(context.screenText ?? "")
        sections.clipboard.follow(context.clipboard ?? "")
        sections.recentWindow.follow(context.recentWindow?.text ?? "")
        sections.after.follow(afterSource)
        let recentTokens = context.recentWindow?.tokens
            ?? sections.recentWindow.tokens(limit: budgets.recentWindow, fitter)

        let allocation = BudgetAllocator.allocate(
            demands: [
                budgets.before,
                budgets.after,
                min(sections.examples.demand(limit: budgets.examples, fitter), budgets.examples),
                min(sections.screen.tokens(limit: budgets.screen, fitter), budgets.screen),
                min(sections.clipboard.tokens(limit: budgets.clipboard, fitter), budgets.clipboard),
                min(recentTokens, budgets.recentWindow),
            ],
            priorities: [0, 0, 1, 1, 2, 3],
            total: budgets.total,
            step: budgets.step
        )

        let instructions = sections.instructions.fit(budget: budgets.instructions, keep: .start, fitter)
        let environment = EnvironmentLines.make(for: context)
        let latestLines = EnvironmentLines.volatile(for: context, language: language, timeZone: timeZone)
        let linesOutdatedSince = Self.outdatedSince(context, latest: latestLines, grace: budgets.linesGrace)
        let volatile = linesOutdatedSince == nil ? latestLines : context.pins?.lines ?? latestLines
        let pickedExamples = sections.examples.pack(budget: allocation[2], limit: budgets.examples, fitter)
        let screenSection = sections.screen.fit(budget: allocation[3], keep: .end, fitter)
        let clipboardSection = sections.clipboard.fit(budget: allocation[4], keep: .start, fitter)
        let recentSection = (context.recentWindow?.tokens ?? .max) <= allocation[5]
            ? sections.recentWindow.text : sections.recentWindow.fit(budget: allocation[5], keep: .start, fitter)
        let after = sections.after.fit(budget: allocation[1], keep: .start, fitter)
        let typedText = Self.plainTrailingSpaces(typed.head).drop(while: \.isWhitespace)
        let cut = context.mode == .inline
            ? sections.before.fit(
                typedText, budget: allocation[0], slack: budgets.beforeSlack, grace: budgets.beforeGrace,
                held: context.renewsPins ? nil : context.pins?.start, fitter
            )
            : EndCut(text: fitter.fit(typedText, budget: allocation[0], keep: .end))
        memory.remember(sections)

        var text = PromptText.preamble
        if !instructions.isEmpty { text += PromptText.instructionsLabel + instructions + "\n\n" }
        if !environment.isEmpty { text += environment.joined(separator: "\n") + "\n\n" }
        if !pickedExamples.isEmpty {
            text += PromptText.examplesLabel + pickedExamples.joined(separator: PromptText.exampleSeparator) + "\n\n"
        }
        if !recentSection.isEmpty, let window = context.recentWindow {
            text += PromptText.recentWindowLabel(window) + recentSection + "\n\n"
        }
        if !clipboardSection.isEmpty { text += PromptText.clipboardLabel + clipboardSection + "\n\n" }
        if !screenSection.isEmpty { text += PromptText.screenLabel + screenSection + "\n\n" }
        if !after.isEmpty { text += PromptText.afterLabel + after + "\n\n" }
        if !volatile.isEmpty { text += volatile.joined(separator: "\n") + "\n\n" }
        text += after.isEmpty ? PromptText.typingLabel : PromptText.typingMidLineLabel
        text += cut.text

        return BuiltPrompt(
            text: text,
            partialWord: String(typed.partial),
            localSuffix: context.mode == .inline && context.textAfter.isEmpty
                ? Self.localSuffix(for: typed.partial, in: [cut.text, screenSection]) : nil,
            language: language,
            pins: context.mode == .inline ? PromptPins(
                start: cut.start, lines: volatile, hasDate: EnvironmentLines.includesDate(context, language: language),
                linesOutdatedSince: linesOutdatedSince
            ) : nil,
            isOutdated: cut.isOutdated || linesOutdatedSince != nil
        )
    }

    /// Since when the pinned lines are outdated, or nil when the prompt takes the latest ones.
    private static func outdatedSince(_ context: PromptContext, latest: [String], grace: TimeInterval) -> Date? {
        guard context.mode == .inline, !context.renewsPins, let pins = context.pins, pins.lines != latest else { return nil }
        let since = pins.linesOutdatedSince ?? context.now
        return context.now.timeIntervalSince(since) < grace ? since : nil
    }

    /// A single spelling in the current draft and visible conversation can confirm a word boundary.
    private static func localSuffix(for partial: Substring, in sections: [String]) -> String? {
        guard partial.count >= 3, partial.allSatisfy(\.isLetter) else { return nil }
        var match: Substring?
        var repeated = false
        for section in sections {
            for word in section.split(whereSeparator: { !$0.isWordCharacter }) where word.hasPrefix(partial) {
                if let match {
                    guard match == word else { return nil }
                    repeated = true
                } else {
                    match = word
                }
            }
        }
        guard let match, match != partial, repeated || match.first?.isUppercase == true,
              match.allSatisfy(\.isLetter) else { return nil }
        return String(match.dropFirst(partial.count))
    }

    /// The window's text cut to its section budget and counted once, so building each prompt does neither again.
    public func fitted(_ window: PromptContext.RecentWindow) -> PromptContext.RecentWindow {
        var fitted = window
        fitted.text = SectionFitter(counter: counter)
            .fit(Self.trimmed(window.text)[...], budget: budgets.recentWindow, keep: .start)
        fitted.tokens = counter.countTokens(fitted.text)
        return fitted
    }

    /// Rich text editors report a space typed at the end as a no-break space. As a plain one it goes to the
    /// engine as typed, so no suggestion starts with another space.
    static func plainTrailingSpaces(_ text: Substring) -> Substring {
        let run = text.reversed().prefix { $0 == " " || $0 == "\u{00A0}" }.count
        guard text.suffix(run).contains("\u{00A0}") else { return text }
        return text.dropLast(run) + String(repeating: " ", count: run)
    }

    static func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func afterCaretExcerpt(_ textAfter: String) -> String {
        let lines = textAfter.split(maxSplits: 2, omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        guard let current = lines.first, !current.allSatisfy(\.isWhitespace) else { return "" }
        return trimmed(lines.prefix(2).joined(separator: "\n"))
    }

    static func pack(
        _ examples: [String], tokens: [Int], separatorTokens: Int, budget: Int, fitter: SectionFitter
    ) -> [String] {
        guard budget > 0 else { return [] }
        var picked: [String] = []
        var used = 0
        for (example, cost) in zip(examples, tokens) {
            let total = cost + (picked.isEmpty ? 0 : separatorTokens)
            if used + total <= budget {
                picked.append(example)
                used += total
            }
        }
        if picked.isEmpty, let first = examples.first {
            let cut = fitter.fit(first[...], budget: budget, keep: .start)
            if !cut.isEmpty { picked = [cut] }
        }
        return picked
    }
}

extension PromptBudgets {
    func adjusted(for mode: PromptMode) -> PromptBudgets {
        guard mode == .draft else { return self }
        var draft = self
        draft.before = before * 3
        draft.examples = examples / 2
        draft.clipboard = clipboard / 2
        draft.total = total + before * 2
        return draft
    }
}

enum PromptText {
    static let preamble =
        "I am typing on my Mac. My text comes last; before it is some context, which may or may not be relevant.\n\n"
    /// The preamble's second sentence, which drafts echo after rewording the first.
    static let preambleTail = "My text comes last; before it is"
    static let instructionsLabel = "Notes about me and my writing:\n"
    static let examplesLabel = "Passages I wrote earlier:\n"
    static let exampleSeparator = "\n\n---\n\n"
    static let separatorStop = "\n\n---\n"
    static let clipboardLabel = "Text I recently copied:\n"
    static let recentWindowLabelStart = "Text in the window I just left"
    static let screenLabel = "Text on my screen:\n"
    static let afterLabel = "Text that comes right after my cursor:\n"
    static let typingLabel = "What I am writing:\n\n"
    static let typingMidLineLabel = "What I am writing, up to my cursor:\n\n"

    static func recentWindowLabel(_ window: PromptContext.RecentWindow) -> String {
        let app = EnvironmentLines.singleLine(window.appName)
        let title = EnvironmentLines.singleLine(window.title).flatMap { title in
            title.caseInsensitiveCompare(app ?? "") == .orderedSame ? nil : "\"\(title)\""
        }
        let parts = [app, title, EnvironmentLines.singleLine(window.host)].compactMap { $0 }
        guard !parts.isEmpty else { return recentWindowLabelStart + ":\n" }
        return recentWindowLabelStart + " (" + parts.joined(separator: ", ") + "):\n"
    }

    static let labels = [
        instructionsLabel, examplesLabel, clipboardLabel, screenLabel, afterLabel, typingLabel, typingMidLineLabel,
    ]
}
