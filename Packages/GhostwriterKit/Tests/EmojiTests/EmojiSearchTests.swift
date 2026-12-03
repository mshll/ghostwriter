import Foundation
import Testing
@testable import Emoji

@Suite struct EmojiSearchTests {
    static let index: EmojiIndex = {
        do {
            return EmojiIndex(tsv: try EmojiIndex.bundledTSV(), maxVersion: 16)
        } catch {
            Issue.record(error)
            return EmojiIndex(tsv: "", maxVersion: 16)
        }
    }()

    private func first(_ query: String, recent: [String] = []) -> EmojiMatch? {
        Self.index.search(query, limit: 8, recent: recent).first
    }

    @Test(arguments: [
        ("sob", "😭"), ("joy", "😂"), ("fire", "🔥"), ("thumbsup", "👍"), ("+1", "👍"), ("-1", "👎"), ("tada", "🎉"), ("japan", "🇯🇵"),
        ("red_heart", "❤️"), ("heart_eyes", "😍"), ("hart", "❤️"), ("smilee", "😄"),
    ])
    func commonNamesFindTheirEmojiFirst(query: String, emoji: String) {
        #expect(first(query)?.emoji == emoji)
    }

    @Test func heartIsTheRedHeartWithItsVariationSelector() {
        #expect(first("heart")?.emoji.unicodeScalars.map(\.value) == [0x2764, 0xFE0F])
    }

    @Test func technologistFindsAJoinedSequence() {
        #expect(first("technologist")?.emoji.unicodeScalars.contains { $0.value == 0x200D } == true)
    }

    @Test func matchReportsTheShortcodeThatMatched() {
        #expect(first("thumbsup")?.shortcode == "thumbsup")
        #expect(first("+1")?.shortcode == "+1")
        #expect(first("-1")?.shortcode == "-1")
        #expect(first("tad")?.shortcode == "tada")
    }

    @Test func recentEmojiDoesNotDisplaceAnExactShortcode() {
        let results = Self.index.search("heart", limit: 8, recent: ["💗"])
        #expect(results.map(\.emoji).prefix(2) == ["❤️", "💗"])
    }

    @Test func recentEmojiLeadsItsTier() {
        #expect(first("hear")?.emoji == "❤️")
        #expect(first("hear", recent: ["💗"])?.emoji == "💗")
    }

    @Test func queryIsNormalised() {
        #expect(first("Red-Heart")?.emoji == "❤️")
        #expect(first("__fire__")?.emoji == "🔥")
    }

    @Test(arguments: [("støp", "🛑"), ("kißs", "💋")])
    func aTypoOnALetterOutsideASCIIIsOneEdit(query: String, emoji: String) {
        #expect(Self.index.search(query, limit: 8).map(\.emoji).contains(emoji))
    }

    @Test func typoToleranceCountsCharactersNotBytes() {
        let index = EmojiIndex(tsv: "🍞\t1\tbrød\tbread\tloaf", maxVersion: 16)
        #expect(index.search("brod", limit: 8).map(\.emoji) == ["🍞"])
        #expect(index.search("brøxy", limit: 8).isEmpty)
    }

    @Test func shorterPrefixMatchLeadsByCharacterCount() {
        let index = EmojiIndex(tsv: "🥖\t1\tbaguette\tbrxyz\t\n🍞\t1\tbread\tbrøt\t", maxVersion: 16)
        #expect(index.search("br", limit: 8).map(\.emoji) == ["🍞", "🥖"])
    }

    @Test func noMatchIsEmpty() {
        #expect(Self.index.search("zzqxj", limit: 8).isEmpty)
        #expect(Self.index.search("___", limit: 8).isEmpty)
    }

    @Test func limitCapsTheResults() {
        #expect(Self.index.search("he", limit: 3).count == 3)
    }

    @Test func emojiNewerThanTheSupportedVersionAreLeftOut() {
        let tsv = """
        😀\t1\tgrinning face\tgrinning grinning_face\tsmile|happy
        🫩\t16\tface with bags under eyes\tface_with_bags_under_eyes\ttired|sleepy
        🫈\t17\thairy creature\thairy_creature\tbigfoot|sasquatch
        ❇️\t0.6\tsparkle\tsparkle\t
        """
        let index = EmojiIndex(tsv: tsv, maxVersion: 16)
        #expect(index.search("hairy", limit: 8).isEmpty)
        #expect(index.search("face", limit: 8).map(\.emoji) == ["🫩", "😀"])
        #expect(index.search("sparkle", limit: 8).map(\.emoji) == ["❇️"])
        #expect(EmojiIndex(tsv: tsv, maxVersion: 17).search("hairy", limit: 8).map(\.emoji) == ["🫈"])
    }
}

@Suite struct EmojiQueryTests {
    @Test(arguments: [
        ("I feel :smi", "smi"), (":+1", "+1"), ("so :e-mail", "e-mail"), ("so :thumbs_up", "thumbs_up"),
        ("a :red-heart", "red-heart"), ("line\n:tada", "tada"), ("no :-1", "-1"),
    ])
    func opensAfterAColonAtAWordStart(text: String, query: String) {
        #expect(EmojiIndex.pendingQuery(in: text) == query)
    }

    @Test(arguments: ["I feel :D", "ok :-D", "ok :-P", "it is :-10", "x :-12", "at 10:30", "ratio 3:2", "leaves at :30", "score :100", "http://x", ":a", "say :smi le", "no colon", "x :_a"])
    func staysClosed(text: String) {
        #expect(EmojiIndex.pendingQuery(in: text) == nil)
    }

    @Test func queryCharacters() {
        #expect("a1_+-".allSatisfy(EmojiIndex.isQueryCharacter))
        #expect(!" :).".contains(where: EmojiIndex.isQueryCharacter))
    }
}

@Suite struct EmojiVersionTests {
    @Test(arguments: [
        (26, 0, 16.0), (26, 3, 16.0), (26, 4, 17.0), (26, 7, 17.0), (27, 0, 17.0), (27, 2, 17.0),
    ])
    func supportedVersion(major: Int, minor: Int, version: Double) {
        let os = OperatingSystemVersion(majorVersion: major, minorVersion: minor, patchVersion: 0)
        #expect(EmojiIndex.supportedVersion(on: os) == version)
    }
}
