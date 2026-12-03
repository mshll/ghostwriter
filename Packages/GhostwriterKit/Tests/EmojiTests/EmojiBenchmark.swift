import Foundation
import Testing
@testable import Emoji

@Suite struct EmojiBenchmark {
    private static let typos = [
        "smilee", "hart", "thumsup", "tadaa", "fier", "japn", "lauhg", "crry", "sobb", "heaart",
        "rokcet", "pizzza", "coffe", "beeer", "kat", "dgo", "unicron", "rainbw", "sunn", "moonn",
        "starr", "flowr", "treee", "applle", "bananna", "grap", "cak", "partyy", "musci", "gutiar",
        "footbal", "basebal", "trophyy", "medall", "carr", "trian", "plaen", "shipp", "housse", "schol",
        "offic", "computr", "phoen", "cameraa", "bokk", "pencl", "lokc", "keyy", "hamer", "zzqxj",
    ]

    @Test(.enabled(if: ProcessInfo.processInfo.environment["GW_EMOJI_BENCH"] != nil))
    func searchLatency() throws {
        let clock = ContinuousClock()
        let tsv = try EmojiIndex.bundledTSV()
        var index = EmojiIndex(tsv: "", maxVersion: 16)
        let load = clock.measure { index = EmojiIndex(tsv: tsv, maxVersion: 16) }
        let readAndLoad = try clock.measure { _ = EmojiIndex(tsv: try EmojiIndex.bundledTSV(), maxVersion: 16) }
        print("BENCH cold load from TSV string: \(Self.microseconds(load)) µs, read + load: \(Self.microseconds(readAndLoad)) µs")

        let lines = tsv.split(separator: "\n")
        let display = lines.compactMap { $0.split(separator: "\t", omittingEmptySubsequences: false)[3].split(separator: " ").first }
        let prefixes = display.flatMap { code in code.count < 2 ? [] : (2...code.count).map { String(code.prefix($0)) } }
        let queries = prefixes + Self.typos

        for query in queries { _ = index.search(query, limit: 8) }
        let times = queries.map { query in Self.microseconds(clock.measure { _ = index.search(query, limit: 8) }) }.sorted()
        let p50 = times[times.count / 2]
        let p95 = times[min(times.count - 1, times.count * 95 / 100)]
        print("BENCH queries: \(times.count), p50: \(p50) µs, p95: \(p95) µs, max: \(times.last ?? 0) µs")
    }

    private static func microseconds(_ duration: Duration) -> Int {
        Int(duration.components.seconds * 1_000_000 + duration.components.attoseconds / 1_000_000_000_000)
    }
}
