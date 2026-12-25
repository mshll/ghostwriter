import Foundation
import Testing
@testable import Memory

private let reply = "Thanks for sending the figures over. I went through the forecast and the second quarter looks right to me now."
private let otherReply = "One more thing: could we move Thursday's review to the afternoon, so the finance team can join us as well?"
private let draft = "I would also suggest that we schedule a short follow-up meeting next week to confirm the final numbers with everyone."

private let messages = [
    "Sounds good, see you at five",
    "I'll bring the charger and the cables",
    "Running ten minutes late, sorry!",
    "Grab a table near the window",
]

private func shared(_ length: Int) -> String {
    let paragraph = "The committee reviewed the proposal in detail and agreed to revisit the budget at the next session.\n"
    return String(String(repeating: paragraph, count: length / paragraph.count + 1).prefix(length))
}

@Suite struct FieldWritingTests {
    @Test func aFieldOpenedOnlyToReadStoresNothing() {
        let document = shared(2_000)
        let writing = FieldWriting(baseline: document)
        #expect(writing.excerpt(of: document) == nil)
        #expect(writing.excerpt(of: document + reply) == nil)
    }

    @Test func typingBelowTheMinimumStoresNothing() {
        var writing = FieldWriting(baseline: "")
        writing.typed(FieldWriting.minimumTyped - 1)
        #expect(writing.excerpt(of: reply) == nil)
        writing.typed(1)
        #expect(writing.excerpt(of: reply) == reply)
    }

    @Test func textTypedWhileRecordingWasOffIsNeverStored() {
        var writing = FieldWriting(baseline: "")
        writing.typedUnrecorded()
        writing.refocused()
        writing.typed(reply.count)
        #expect(writing.excerpt(of: draft + " " + reply) == nil)
        #expect(writing.excerpt(of: draft + "\n" + reply) == nil)
        writing.emptied(from: draft + " " + reply, to: "", keepsMessage: true)
        writing.typed(otherReply.count)
        #expect(writing.excerpt(of: otherReply) == otherReply)
    }

    @Test func messagesSentBeforeRecordingWasOffAreNotStoredAgain() {
        var writing = FieldWriting(baseline: "")
        writing.typed(reply.count)
        writing.emptied(from: reply, to: "", keepsMessage: true)
        writing.typedUnrecorded()
        #expect(writing.excerpt(of: draft) == nil)
        writing.emptied(from: draft, to: "", keepsMessage: true)
        writing.typed(otherReply.count)
        #expect(writing.excerpt(of: otherReply) == otherReply)
    }

    @Test func mostlyInsertedTextIsNotStored() {
        var writing = FieldWriting(baseline: "")
        var text = ""
        for word in reply.split(separator: " ") {
            writing.typed(1)
            text += word.prefix(1)
            writing.inserted(String(word.dropFirst()) + " ", after: text)
            text += word.dropFirst() + " "
        }
        #expect(writing.excerpt(of: text) == nil)
    }

    @Test func insertedTextIsLeftOutOfWhatIsStored() {
        var writing = FieldWriting(baseline: "")
        writing.typed(reply.count)
        writing.inserted(" " + draft, after: reply)
        writing.typed(otherReply.count + 1)
        let excerpt = writing.excerpt(of: reply + " " + draft + "\n" + otherReply)
        #expect(excerpt == reply + "\n" + otherReply)
    }

    @Test func wordsAcceptedOneAfterAnotherAreLeftOutTogether() {
        var writing = FieldWriting(baseline: "")
        writing.typed(reply.count)
        for word in ["We ", "should ", "meet ", "again ", "soon."] { writing.inserted(word, after: reply + " ") }
        writing.typed(otherReply.count + 1)
        let excerpt = writing.excerpt(of: reply + " We should meet again soon.\n" + otherReply)
        #expect(excerpt == reply + " \n" + otherReply)
    }

    @Test func wordsOfARunTheUserEditedAreLeftOutOneByOne() {
        var writing = FieldWriting(baseline: "")
        writing.typed(reply.count)
        for word in ["We ", "should ", "meet ", "again ", "soon."] { writing.inserted(word, after: reply + " ") }
        writing.typed(otherReply.count + 5)
        let excerpt = writing.excerpt(of: reply + " We should talk again soon.\n" + otherReply)
        #expect(excerpt == reply + " talk \n" + otherReply)
    }

    @Test func textAroundTheEditThatTheUserDidNotChangeIsLeftOut() {
        let thread = "\n\nOn Monday, Sam wrote:\n" + shared(3_000)
        var writing = FieldWriting(baseline: thread)
        writing.typed(reply.count)
        #expect(writing.excerpt(of: reply + thread) == reply)
    }

    @Test func quotedLinesBetweenTheUsersLinesAreDropped() {
        let quoted = "> Can you check the forecast?\n> And the review date?\n"
        var writing = FieldWriting(baseline: quoted)
        writing.typed(reply.count + otherReply.count + 2)
        let answered = "> Can you check the forecast?\n" + reply + "\n> And the review date?\n" + otherReply + "\n"
        #expect(writing.excerpt(of: answered) == reply + "\n" + otherReply)
    }

    @Test func aLargeFieldStoresAtMostTheCap() throws {
        let typed = shared(200_000)
        var writing = FieldWriting(baseline: "")
        writing.typed(typed.count)
        let excerpt = try #require(writing.excerpt(of: typed))
        #expect(excerpt.count <= FieldWriting.maximumLength)
        #expect(excerpt.count > FieldWriting.maximumLength - 200)
        #expect(typed.trimmingCharacters(in: .newlines).hasSuffix(excerpt))
    }

    @Test func anEditInsideALargeSingleLineFieldStoresTheEditWithLimitedContext() throws {
        let line = shared(200_000).replacingOccurrences(of: "\n", with: " ")
        let middle = line.index(line.startIndex, offsetBy: 100_000)
        var writing = FieldWriting(baseline: line)
        writing.typed(reply.count)
        let excerpt = try #require(writing.excerpt(of: line[..<middle] + reply + line[middle...]))
        #expect(excerpt.contains(reply))
        #expect(excerpt.count <= FieldWriting.maximumLength)
    }

    @Test func aNewVisitNeedsNewTypingButKeepsEarlierWriting() {
        var writing = FieldWriting(baseline: "")
        writing.typed(reply.count)
        writing.refocused()
        #expect(writing.excerpt(of: reply) == nil)
        writing.typed(otherReply.count + 1)
        #expect(writing.excerpt(of: reply + "\n" + otherReply) == reply + "\n" + otherReply)
    }

    @Test func aShortAcceptedWordIsLeftOut() {
        var writing = FieldWriting(baseline: "")
        writing.typed(reply.count)
        writing.inserted(" soon", after: reply)
        writing.typed(otherReply.count + 1)
        #expect(writing.excerpt(of: reply + " soon\n" + otherReply) == reply + "\n" + otherReply)
    }

    @Test func aRepeatedWordIsLeftOutWhereItWasInserted() {
        let before = "We went through the forecast with the team and "
        let after = "budget for the second quarter, and the numbers look right to the finance team now."
        var writing = FieldWriting(baseline: "")
        writing.typed(before.count)
        writing.inserted("the ", after: before)
        writing.typed(after.count)
        #expect(writing.excerpt(of: before + "the " + after) == before + after)
    }

    @Test func aReadThatMissesTheLastTypedKeysStillFindsTheInsertion() {
        let before = "We went through the forecast with the team and "
        let after = "budget for the second quarter, and the numbers look right to the finance team now."
        var writing = FieldWriting(baseline: "")
        writing.typed(before.count)
        writing.inserted("the ", after: String(before.dropLast(4)))
        writing.typed(after.count)
        #expect(writing.excerpt(of: before + "the " + after) == before + after)
    }

    @Test func aWordAcceptedAtTheStartOfTheFieldIsLeftOut() {
        var writing = FieldWriting(baseline: "")
        writing.inserted("Thanks ", after: "")
        writing.typed(reply.count)
        #expect(writing.excerpt(of: "Thanks " + reply) == reply)
    }

    @Test func aCorrectionThatReplacedATypedWordIsLeftOut() {
        let before = "We went through the forecast with the team and "
        let after = "budget for the second quarter, and the numbers look right to the finance team now."
        var writing = FieldWriting(baseline: "")
        writing.typed(before.count + "teh ".count)
        writing.inserted("the ", after: before)
        writing.typed(after.count)
        #expect(writing.excerpt(of: before + "the " + after) == before + after)
    }

    @Test func aCorrectionOverAnAcceptedWordLeavesOutBoth() {
        let typed = "We went through the forecast with the team and agreed on teh"
        var writing = FieldWriting(baseline: "")
        writing.typed(typed.count)
        writing.inserted(" budget", after: typed)
        writing.inserted("the budget", after: "We went through the forecast with the team and agreed on ")
        writing.typed(otherReply.count + 1)
        let text = "We went through the forecast with the team and agreed on the budget\n" + otherReply
        #expect(writing.excerpt(of: text) == "We went through the forecast with the team and agreed on \n" + otherReply)
    }

    @Test func anInsertionThatCannotBeLocatedStoresNothing() {
        let before = "We went through the forecast with the team and "
        let after = "budget for the second quarter, and the numbers look right to the finance team now."
        var writing = FieldWriting(baseline: "")
        writing.typed(before.count)
        writing.inserted("the ", after: "Some text that the user later rewrote completely, ")
        writing.typed(after.count)
        #expect(writing.excerpt(of: before + "the " + after) == nil)
    }

    @Test func messagesSentFromOneFieldAreStoredTogether() {
        var writing = FieldWriting(baseline: "")
        for message in messages {
            writing.typed(message.count)
            writing.emptied(from: message, to: "", keepsMessage: true)
        }
        #expect(writing.excerpt(of: "") == messages.joined(separator: "\n"))
    }

    @Test func theDraftFollowsTheSentMessages() {
        var writing = FieldWriting(baseline: "")
        writing.typed(messages[0].count)
        writing.emptied(from: messages[0], to: "", keepsMessage: true)
        writing.typed(reply.count)
        #expect(writing.excerpt(of: reply) == messages[0] + "\n" + reply)
    }

    @Test func aMessageTheUserDidNotTypeIsNotKept() {
        var writing = FieldWriting(baseline: "")
        writing.typed(3)
        writing.emptied(from: draft, to: "", keepsMessage: true)
        writing.typed(reply.count)
        #expect(writing.excerpt(of: reply) == reply)
    }

    @Test func aMessageSentWhileRecordingIsNotAllowedIsNotKept() {
        var writing = FieldWriting(baseline: "")
        writing.typed(draft.count)
        writing.emptied(from: draft, to: "", keepsMessage: false)
        writing.typed(reply.count)
        #expect(writing.excerpt(of: reply) == reply)
    }

    @Test func wordsAcceptedInAMessageAreLeftOutOfIt() {
        var writing = FieldWriting(baseline: "")
        writing.typed(messages[0].count)
        writing.inserted(" then", after: messages[0])
        writing.emptied(from: messages[0] + " then", to: "", keepsMessage: true)
        writing.typed(reply.count)
        #expect(writing.excerpt(of: reply) == messages[0] + "\n" + reply)
    }

    @Test func manyMessagesStoreTheMostRecentWithinTheCap() throws {
        var writing = FieldWriting(baseline: "")
        for index in 0..<400 {
            let message = "\(index): " + messages[index % messages.count]
            writing.typed(message.count)
            writing.emptied(from: message, to: "\n", keepsMessage: true)
        }
        let excerpt = try #require(writing.excerpt(of: "\n"))
        #expect(excerpt.count <= FieldWriting.maximumLength)
        #expect(excerpt.count > FieldWriting.maximumLength - 200)
        #expect(excerpt.hasSuffix("399: " + messages[399 % messages.count]))
    }
}
