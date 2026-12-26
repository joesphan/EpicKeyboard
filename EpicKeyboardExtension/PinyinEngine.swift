import Foundation

/// Offline pinyin -> Chinese candidate lookup backed by the bundled PinyinLexicon.txt.
final class PinyinEngine {
    static let shared = PinyinEngine()

    private var map: [String: [String]] = [:]
    private var sortedKeys: [String] = []

    private init() {
        guard let url = Bundle(for: PinyinEngine.self).url(forResource: "PinyinLexicon", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: "\t")
            guard parts.count >= 2 else { continue }
            map[String(parts[0])] = parts.dropFirst().map(String.init)
        }
        sortedKeys = map.keys.sorted()
    }

    func candidates(for input: String, limit: Int = 9) -> [String] {
        let query = String(input.lowercased().filter { $0.isASCII && $0.isLetter })
        guard !query.isEmpty else { return [] }
        if let exact = map[query] {
            return Array(exact.prefix(limit))
        }
        var result: [String] = []
        var seen = Set<String>()
        for key in sortedKeys where key.hasPrefix(query) {
            guard let cands = map[key] else { continue }
            for candidate in cands where seen.insert(candidate).inserted {
                result.append(candidate)
                if result.count >= limit { return result }
            }
        }
        return result
    }
}
