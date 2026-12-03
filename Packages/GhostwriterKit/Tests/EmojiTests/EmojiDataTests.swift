import Foundation
import Testing
@testable import Emoji

@Suite struct EmojiDataTests {
    let root = FileManager.default.temporaryDirectory.appending(path: "gw-emoji-\(UUID().uuidString)", directoryHint: .isDirectory)

    func placeBundle(holding data: Data, in folder: String) throws -> URL {
        let directory = root.appending(path: folder, directoryHint: .isDirectory)
        let resources = directory.appending(path: "GhostwriterKit_Emoji.bundle/Contents/Resources", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        try data.write(to: resources.appending(path: "emoji.tsv"))
        return directory
    }

    @Test func missingDataGivesAnEmptyIndex() {
        let tsv = EmojiIndex.bundledTSV(searching: [nil, root])
        #expect(tsv.isEmpty)
        #expect(EmojiIndex(tsv: tsv, maxVersion: 17).search("smile", limit: 8).isEmpty)
    }

    @Test func unreadableDataGivesAnEmptyIndex() throws {
        let directory = try placeBundle(holding: Data([0xC3, 0x28]), in: "invalid")
        #expect(EmojiIndex.bundledTSV(searching: [directory]).isEmpty)
    }

    @Test func dataComesFromTheFirstDirectoryHoldingTheBundle() throws {
        let row = "😀\t1\tgrinning face\tgrinning\tsmile"
        let directory = try placeBundle(holding: Data(row.utf8), in: "valid")
        #expect(EmojiIndex.bundledTSV(searching: [nil, root.appending(path: "empty"), directory]) == row)
    }
}
