import Foundation

/// On-device lexicon, typo map, and bigram/trigram language model loaded from LanguageModel.bin.
final class LanguageModel {
    static let shared = LanguageModel()

    struct Entry {
        let word: String
        let bytes: [UInt8]
        let prob: Double
    }

    static let bigramWeight = 0.85
    static let sentinel: UInt16 = 0xFFFF

    private(set) var entries: [Entry] = []
    private var indexMap: [String: Int] = [:]
    private(set) var entriesByLength: [Int: [Int]] = [:]
    private var byFirstLetter: [Character: [Int]] = [:]
    private var typoMap: [String: String] = [:]

    private var biKeys: [UInt32] = []
    private var biProbs: [Float] = []
    private var biHasPrev: [UInt8] = []
    private var triKeys: [UInt64] = []
    private var triProbs: [Float] = []
    private var triContexts: [UInt32] = []
    private var biNext: [UInt16] = []
    private var triNext: [UInt16] = []
    private var validWordHashes: [UInt32] = []

    private init() {
        guard let url = Bundle.main.url(forResource: "LanguageModel", withExtension: "bin"),
              let data = try? Data(contentsOf: url) else { return }
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard raw.count >= 8 else { return }
            guard raw[0] == 0x45, raw[1] == 0x4B, raw[2] == 0x4C, raw[3] == 0x4D else { return }
            var off = 4
            func readU32() -> UInt32 {
                let v = raw.loadUnaligned(fromByteOffset: off, as: UInt32.self)
                off += 4
                return UInt32(littleEndian: v)
            }
            func readU16() -> UInt16 {
                let v = raw.loadUnaligned(fromByteOffset: off, as: UInt16.self)
                off += 2
                return UInt16(littleEndian: v)
            }
            func readU64() -> UInt64 {
                let v = raw.loadUnaligned(fromByteOffset: off, as: UInt64.self)
                off += 8
                return UInt64(littleEndian: v)
            }
            func readFloat() -> Float {
                Float(bitPattern: readU32())
            }
            func readString() -> String {
                let len = Int(raw[off])
                off += 1
                let start = off
                off += len
                return String(decoding: raw[start..<(start + len)], as: UTF8.self)
            }

            let version = readU32()
            guard version == 2 else { return }

            // Lexicon
            let vocabCount = Int(readU32())
            var loadedEntries: [Entry] = []
            loadedEntries.reserveCapacity(vocabCount)
            var loadedIndex: [String: Int] = [:]
            loadedIndex.reserveCapacity(vocabCount)
            for i in 0..<vocabCount {
                let word = readString()
                let prob = Double(readFloat())
                loadedEntries.append(Entry(word: word, bytes: Array(word.utf8), prob: prob))
                loadedIndex[word] = i
            }
            entries = loadedEntries
            indexMap = loadedIndex

            // Typo map
            let typoCount = Int(readU32())
            var loadedTypos: [String: String] = [:]
            loadedTypos.reserveCapacity(typoCount)
            for _ in 0..<typoCount {
                let wrong = readString()
                let correctIdx = Int(readU16())
                if correctIdx < loadedEntries.count {
                    loadedTypos[wrong] = loadedEntries[correctIdx].word
                }
            }
            typoMap = loadedTypos

            // Bigram probabilities
            let biCount = Int(readU32())
            biKeys = [UInt32](repeating: 0, count: biCount)
            biProbs = [Float](repeating: 0, count: biCount)
            for i in 0..<biCount { biKeys[i] = readU32() }
            for i in 0..<biCount { biProbs[i] = readFloat() }
            biHasPrev = [UInt8](repeating: 0, count: vocabCount)
            for i in 0..<vocabCount { biHasPrev[i] = raw[off + i] != 0 ? 1 : 0 }
            off += vocabCount

            // Trigram probabilities
            let triCount = Int(readU32())
            triKeys = [UInt64](repeating: 0, count: triCount)
            triProbs = [Float](repeating: 0, count: triCount)
            for i in 0..<triCount { triKeys[i] = readU64() }
            for i in 0..<triCount { triProbs[i] = readFloat() }

            // Trigram contexts
            let contextCount = Int(readU32())
            triContexts = [UInt32](repeating: 0, count: contextCount)
            for i in 0..<contextCount { triContexts[i] = readU32() }

            // Prediction tables
            biNext = [UInt16](repeating: LanguageModel.sentinel, count: vocabCount * 3)
            for i in 0..<(vocabCount * 3) { biNext[i] = readU16() }
            triNext = [UInt16](repeating: LanguageModel.sentinel, count: contextCount * 3)
            for i in 0..<(contextCount * 3) { triNext[i] = readU16() }

            // Rare valid English words (outside the 30k LM lexicon)
            let validCount = Int(readU32())
            validWordHashes = [UInt32](repeating: 0, count: validCount)
            for i in 0..<validCount { validWordHashes[i] = readU32() }
        }

        for (i, entry) in entries.enumerated() {
            entriesByLength[entry.word.count, default: []].append(i)
            if let first = entry.word.first {
                byFirstLetter[first, default: []].append(i)
            }
        }
    }

    func index(of word: String) -> Int? {
        indexMap[word]
    }

    func wordIndices(firstLetter: Character) -> [Int] {
        byFirstLetter[firstLetter] ?? []
    }

    func typoCorrection(for lower: String) -> String? {
        typoMap[lower]
    }

    private static func fnv1a(_ word: String) -> UInt32 {
        var hash: UInt32 = 0x811c9dc5
        for byte in word.utf8 {
            hash ^= UInt32(byte)
            hash = hash &* 16777619
        }
        return hash
    }

    /// True for real English words outside the LM lexicon (e.g. "bleeder") so they are left alone.
    func isEnglishWord(_ lower: String) -> Bool {
        guard !validWordHashes.isEmpty else { return false }
        let target = LanguageModel.fnv1a(lower)
        var lo = 0
        var hi = validWordHashes.count - 1
        while lo <= hi {
            let mid = (lo + hi) >> 1
            let value = validWordHashes[mid]
            if value == target { return true }
            if value < target { lo = mid + 1 } else { hi = mid - 1 }
        }
        return false
    }

    func isKnownWord(_ lower: String) -> Bool {
        indexMap[lower] != nil || isEnglishWord(lower)
    }

    private func hasBigrams(_ prev: Int) -> Bool {
        prev >= 0 && prev < biHasPrev.count && biHasPrev[prev] != 0
    }

    private func bigramProb(prev: Int, next: Int) -> Double {
        guard prev >= 0, next >= 0 else { return 0 }
        let key = (UInt32(prev) << 16) | UInt32(next)
        var lo = 0
        var hi = biKeys.count - 1
        while lo <= hi {
            let mid = (lo + hi) >> 1
            let value = biKeys[mid]
            if value == key { return Double(biProbs[mid]) }
            if value < key { lo = mid + 1 } else { hi = mid - 1 }
        }
        return 0
    }

    private func trigramProb(a: Int, b: Int, c: Int) -> Double {
        guard a >= 0, b >= 0, c >= 0 else { return 0 }
        let key = (UInt64(a) << 32) | (UInt64(b) << 16) | UInt64(c)
        var lo = 0
        var hi = triKeys.count - 1
        while lo <= hi {
            let mid = (lo + hi) >> 1
            let value = triKeys[mid]
            if value == key { return Double(triProbs[mid]) }
            if value < key { lo = mid + 1 } else { hi = mid - 1 }
        }
        return 0
    }

    private func trigramContextIndex(a: Int, b: Int) -> Int? {
        guard a >= 0, b >= 0 else { return nil }
        let key = (UInt32(a) << 16) | UInt32(b)
        var lo = 0
        var hi = triContexts.count - 1
        while lo <= hi {
            let mid = (lo + hi) >> 1
            let value = triContexts[mid]
            if value == key { return mid }
            if value < key { lo = mid + 1 } else { hi = mid - 1 }
        }
        return nil
    }

    func logUnigram(_ next: Int) -> Double {
        guard next >= 0, next < entries.count else { return log(1e-12) }
        return log(max(entries[next].prob, 1e-12))
    }

    func logP2(next: Int, prev: Int) -> Double {
        let pUni = entries[next].prob
        guard hasBigrams(prev) else { return log(max(pUni, 1e-12)) }
        let pBi = bigramProb(prev: prev, next: next)
        let p = LanguageModel.bigramWeight * pBi + (1 - LanguageModel.bigramWeight) * pUni
        return log(max(p, 1e-12))
    }

    func logP3(next: Int, a: Int, b: Int) -> Double {
        let pUni = entries[next].prob
        let pBi = hasBigrams(b) ? bigramProb(prev: b, next: next) : 0
        if trigramContextIndex(a: a, b: b) != nil {
            let pTri = trigramProb(a: a, b: b, c: next)
            let p = 0.70 * pTri + 0.20 * pBi + 0.10 * pUni
            return log(max(p, 1e-12))
        }
        if hasBigrams(b) {
            let p = LanguageModel.bigramWeight * pBi + (1 - LanguageModel.bigramWeight) * pUni
            return log(max(p, 1e-12))
        }
        return log(max(pUni, 1e-12))
    }

    /// Predicted next words given the up to last two context word ids (most recent last).
    func predictedWords(contextIds: [Int]) -> [String] {
        if contextIds.count >= 2 {
            let a = contextIds[contextIds.count - 2]
            let b = contextIds[contextIds.count - 1]
            if let ci = trigramContextIndex(a: a, b: b) {
                return slots(triNext, base: ci * 3)
            }
        }
        if let b = contextIds.last, b >= 0, b < entries.count {
            return slots(biNext, base: b * 3)
        }
        return []
    }

    private func slots(_ table: [UInt16], base: Int) -> [String] {
        var result: [String] = []
        for k in 0..<3 {
            let idx = Int(table[base + k])
            if idx == Int(LanguageModel.sentinel) { continue }
            if idx < entries.count { result.append(entries[idx].word) }
        }
        return result
    }
}
