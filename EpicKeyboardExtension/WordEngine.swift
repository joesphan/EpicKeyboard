import CoreGraphics
import Foundation

enum WordEngine {
    // MARK: - Keyboard geometry (QWERTY key positions for near-key edit costs)

    private static let posRow: [Int8] = {
        var rows = [Int8](repeating: -1, count: 128)
        let layout: [(String, Float)] = [
            ("qwertyuiop", 0.0),
            ("asdfghjkl", 0.35),
            ("zxcvbnm", 0.0)
        ]
        for (r, item) in layout.enumerated() {
            for ch in item.0.utf8 { rows[Int(ch)] = Int8(r) }
        }
        rows[39] = 3 // apostrophe
        return rows
    }()

    private static let posX: [Float] = {
        var xs = [Float](repeating: 0, count: 128)
        let layout: [(String, Float)] = [
            ("qwertyuiop", 0.0),
            ("asdfghjkl", 0.35),
            ("zxcvbnm", 0.0)
        ]
        for item in layout {
            for (i, ch) in item.0.utf8.enumerated() { xs[Int(ch)] = Float(i) + item.1 }
        }
        xs[39] = 3.5
        return xs
    }()

    private static func keyAdjacent(_ a: UInt8, _ b: UInt8) -> Bool {
        guard a < 128, b < 128 else { return false }
        let ra = posRow[Int(a)]
        let rb = posRow[Int(b)]
        guard ra >= 0, rb >= 0, ra != 3, rb != 3 else { return false }
        let dr = abs(Int(ra) - Int(rb))
        guard dr <= 1 else { return false }
        let dx = abs(posX[Int(a)] - posX[Int(b)])
        return dr == 0 ? dx <= 1.01 : dx <= 0.85
    }

    private static func subCost(_ a: UInt8, _ b: UInt8, farSubstitutionCost: Float) -> Float {
        if a == b { return 0 }
        if a == 39 || b == 39 { return 0.5 }
        return keyAdjacent(a, b) ? 0.5 : farSubstitutionCost
    }

    private static func insCost(_ ch: UInt8, prev: UInt8?, next: UInt8?) -> Float {
        if ch == 39 { return 0.1 }
        if prev == ch || next == ch { return 0.2 }
        return 0.6
    }

    private static func delCost(_ ch: UInt8) -> Float {
        return ch == 39 ? 0.5 : 0.65
    }

    /// Optimal string alignment (Damerau-Levenshtein) with keyboard-aware costs and early exit.
    private static func weightedOSA(_ x: [UInt8],
                                    _ y: [UInt8],
                                    maxDistance: Float,
                                    farSubstitutionCost: Float,
                                    _ buf0: UnsafeMutablePointer<Float>,
                                    _ buf1: UnsafeMutablePointer<Float>,
                                    _ buf2: UnsafeMutablePointer<Float>) -> Float {
        let n = x.count
        let m = y.count
        if abs(n - m) > 2 { return maxDistance + 1 }
        let inf = maxDistance + 1
        var prevPrev = buf0
        var prev = buf1
        var curr = buf2
        prev[0] = 0
        if m > 0 {
            for j in 1...m {
                let ch = y[j - 1]
                let pv: UInt8? = j >= 2 ? y[j - 2] : nil
                let nx: UInt8? = j < m ? y[j] : nil
                prev[j] = prev[j - 1] + insCost(ch, prev: pv, next: nx)
            }
        }
        if n == 0 { return prev[m] }
        for i in 1...n {
            let xi = x[i - 1]
            curr[0] = prev[0] + delCost(xi)
            var rowMin = curr[0]
            if m > 0 {
                for j in 1...m {
                    let yj = y[j - 1]
                    var v = prev[j] + delCost(xi)
                    let pv: UInt8? = j >= 2 ? y[j - 2] : nil
                    let nx: UInt8? = j < m ? y[j] : nil
                    let ins = curr[j - 1] + insCost(yj, prev: pv, next: nx)
                    if ins < v { v = ins }
                    let sub = prev[j - 1] + subCost(xi, yj, farSubstitutionCost: farSubstitutionCost)
                    if sub < v { v = sub }
                    if i > 1, j > 1, xi == y[j - 2], x[i - 2] == yj {
                        let tr = prevPrev[j - 2] + 0.4
                        if tr < v { v = tr }
                    }
                    curr[j] = v
                    if v < rowMin { rowMin = v }
                }
            }
            if rowMin > maxDistance { return inf }
            let tmp = prevPrev
            prevPrev = prev
            prev = curr
            curr = tmp
        }
        return prev[m]
    }

    // MARK: - Completions

    /// Prefix completions: recently used lookback words first, then custom words, then the frequency list.
    static func completions(for prefix: String,
                            extraWords: [String] = [],
                            lookback: [String] = [],
                            limit: Int = 3) -> [String] {
        let lower = prefix.lowercased()
        guard !lower.isEmpty else { return [] }
        var result: [String] = []
        var seen: Set<String> = [lower]
        for raw in lookback {
            let word = raw.lowercased()
            if word.hasPrefix(lower), seen.insert(word).inserted {
                result.append(word)
                if result.count >= limit { return result }
            }
        }
        for raw in extraWords {
            let candidate = raw.lowercased()
            if candidate.hasPrefix(lower), seen.insert(candidate).inserted {
                result.append(candidate)
                if result.count >= limit { return result }
            }
        }
        guard let first = lower.first else { return result }
        let model = LanguageModel.shared
        for entryIdx in model.wordIndices(firstLetter: first) {
            let word = model.entries[entryIdx].word
            if word.hasPrefix(lower), seen.insert(word).inserted {
                result.append(word)
                if result.count >= limit { return result }
            }
        }
        return result
    }

    // MARK: - Autocorrect

    private static func matchCase(_ completion: String, like word: String) -> String {
        guard let first = word.first, first.isUppercase else { return completion }
        return completion.prefix(1).uppercased() + completion.dropFirst()
    }

    /// Correction for a misspelled or contextually unlikely word, preserving a leading capital.
    static func autocorrect(_ word: String,
                            contextWords: [String] = [],
                            extraWords: [String] = [],
                            isCancelled: (() -> Bool)? = nil) -> String? {
        let model = LanguageModel.shared
        let lower = word.lowercased()
        guard lower.count >= 2, lower.allSatisfy({ $0.isLetter || $0 == "'" }) else { return nil }
        // Leave names and acronyms alone.
        if word.dropFirst().contains(where: { $0.isUppercase }) { return nil }
        if word.count > 1, word == word.uppercased(), word != lower { return nil }
        if let typo = model.typoCorrection(for: lower) {
            return matchCase(typo, like: word)
        }
        let typedIdx = model.index(of: lower)
        // Real English words outside the 30k lexicon are only replaced for an adjacent-key
        // single-letter slip that the preceding context actually predicts.
        let isEnglishOnly = typedIdx == nil && model.isEnglishWord(lower)
        // Never context-replace the most common function words (a, an, the, ...).
        if let ti = typedIdx, ti < 500 { return nil }

        // Look back across the last ~48 words (multiple sentences) for context and repeated words.
        let lowerContext = Array(contextWords.suffix(48).map { $0.lowercased() })
        // A valid word with no preceding context is never rewritten on frequency alone.
        if typedIdx != nil, lowerContext.isEmpty { return nil }
        var lastId: Int?
        var secondId: Int?
        if let lastWord = lowerContext.last {
            lastId = model.index(of: lastWord)
            if lastId != nil, lowerContext.count >= 2 {
                secondId = model.index(of: lowerContext[lowerContext.count - 2])
            }
        }
        let lookbackTail: [String] = Array(lowerContext.suffix(12))
        let previousWord = lowerContext.last

        func logProbability(_ candidateIdx: Int?) -> Float {
            guard let idx = candidateIdx else { return Float(log(1e-7)) }
            if let a = secondId, let b = lastId {
                return Float(model.logP3(next: idx, a: a, b: b))
            }
            if let b = lastId {
                return Float(model.logP2(next: idx, prev: b))
            }
            return Float(model.logUnigram(idx))
        }

        let typedBytes = Array(lower.utf8)
        let validDistanceCap: Float = 1.22
        // Unknown words only correct on a tight typo distance, or against a word already in
        // the lookback; valid words use the context-correction path.
        let searchDist: Float = typedIdx != nil ? validDistanceCap : 1.3
        // For valid words, a far-key substitution is more likely a different deliberate word
        // (e.g. "typing" vs "trying") than a typo, so exclude it from context replacement.
        let farSubstitutionCost: Float = typedIdx != nil ? 1.4 : 1.0

        let capacity = 24 * 3
        let raw = UnsafeMutablePointer<Float>.allocate(capacity: capacity)
        defer { raw.deallocate() }
        let buf0 = raw
        let buf1 = raw.advanced(by: 24)
        let buf2 = raw.advanced(by: 48)

        var bestWord = ""
        var bestCost = Float.infinity
        var bestLP = Float.infinity

        func evaluate(_ candidate: String, distance: Float, candidateIdx: Int?) {
            let inLookback = !lowerContext.isEmpty && lowerContext.contains(candidate)
            if let ti = typedIdx {
                if candidateIdx != ti, distance > validDistanceCap { return }
            } else if isEnglishOnly {
                guard candidateIdx != nil, distance <= 0.55 else { return }
            } else {
                if distance > 1.3 { return }
                if !inLookback, distance > 1.2 { return }
            }
            let lp = logProbability(candidateIdx)
            var bonus: Float = 0
            if !lowerContext.isEmpty, distance <= 1.3 {
                if candidate == previousWord {
                    bonus = 2.5
                } else if lookbackTail.contains(candidate) {
                    bonus = 2.2
                } else if inLookback {
                    bonus = 2.2
                }
            }
            let lengthPenalty = 0.8 * Float(max(0, lower.count - candidate.count))
            let cost = 2.5 * distance - 0.5 * lp - bonus + lengthPenalty
            if cost < bestCost {
                bestCost = cost
                bestLP = lp
                bestWord = candidate
            }
        }

        let minLen = max(1, lower.count - 2)
        let maxLen = lower.count + 2
        var visited = 0
        for length in minLen...maxLen {
            guard let bucket = model.entriesByLength[length] else { continue }
            for entryIdx in bucket {
                visited += 1
                if visited & 63 == 0, let isCancelled, isCancelled() { return nil }
                let entry = model.entries[entryIdx]
                let distance = weightedOSA(typedBytes, entry.bytes, maxDistance: searchDist,
                                           farSubstitutionCost: farSubstitutionCost, buf0, buf1, buf2)
                guard distance <= searchDist else { continue }
                evaluate(entry.word, distance: distance, candidateIdx: entryIdx)
            }
        }
        // Custom/protected words outside the bundled lexicon.
        var seenExtra = Set<String>()
        for rawWord in extraWords {
            let candidate = rawWord.lowercased()
            guard candidate != lower, seenExtra.insert(candidate).inserted,
                  candidate.count >= minLen, candidate.count <= maxLen,
                  model.index(of: candidate) == nil else { continue }
            let bytes = Array(candidate.utf8)
            let distance = weightedOSA(typedBytes, bytes, maxDistance: searchDist,
                                       farSubstitutionCost: farSubstitutionCost, buf0, buf1, buf2)
            guard distance <= searchDist else { continue }
            evaluate(candidate, distance: distance, candidateIdx: nil)
        }

        if bestWord.isEmpty || bestWord == lower { return nil }

        if let ti = typedIdx {
            // Typed word is in the dictionary: only replace it with strong context evidence.
            let typedLP = logProbability(ti)
            var typedBonus: Float = 0
            if !lowerContext.isEmpty {
                if lower == previousWord {
                    typedBonus = 2.5
                } else if lookbackTail.contains(lower) {
                    typedBonus = 2.2
                } else if lowerContext.contains(lower) {
                    typedBonus = 2.2
                }
            }
            let typedCost = -0.5 * typedLP - typedBonus
            guard bestLP - typedLP >= 5.0 else { return nil }
            guard typedCost - bestCost >= 1.0 else { return nil }
        }
        return matchCase(bestWord, like: word)
    }

    /// Re-ranks a word we previously auto-corrected using words that came after it.
    /// Returns a replacement only when another near-candidate is clearly better in both
    /// left and right context.
    static func recheck(original: String,
                        committed: String,
                        leftContext: [String],
                        rightContext: [String],
                        extraWords: [String] = [],
                        isCancelled: (() -> Bool)? = nil) -> String? {
        guard !rightContext.isEmpty else { return nil }
        let model = LanguageModel.shared
        let origLower = original.lowercased()
        let committedLower = committed.lowercased()
        guard origLower.count >= 2,
              origLower.allSatisfy({ $0.isLetter || $0 == "'" }),
              let committedIdx = model.index(of: committedLower) else { return nil }
        let nextWord = rightContext[0].lowercased()
        // "were" is a word, so left-context autocorrect leaves it alone. Revisit it once the
        // next word arrives and clearly calls for the contraction "we're".
        if origLower == "were", committedLower == "were" {
            let questionSubjects: Set<String> = ["i", "you", "we", "they", "he", "she", "it", "there",
                                                  "who", "that", "which", "these", "those"]
            if questionSubjects.contains(nextWord) { return nil }
            let left = leftContext.suffix(2).map { $0.lowercased() }
            let triggers: Set<String> = ["and", "but", "so", "because", "think", "know", "hope",
                                         "believe", "guess", "sure", "glad", "sorry", "afraid",
                                         "happy", "now", "well", "yes", "no", "oh", "hey", "ok",
                                         "okay", "actually", "really", "probably", "maybe",
                                         "definitely", "still", "already", "just", "finally",
                                         "here", "remember", "mean", "said", "says", "promise",
                                         "look", "listen", "right", "wrong"]
            guard left.last.map({ triggers.contains($0) }) ?? true else { return nil }
            let followers: Set<String> = ["going", "gonna", "not", "here", "back", "ready",
                                          "still", "just", "all", "so", "too", "trying", "working",
                                          "doing", "making", "getting", "looking", "running",
                                          "coming", "leaving", "staying", "talking", "waiting",
                                          "planning", "happy", "sorry", "glad", "sure", "done",
                                          "late", "early", "busy", "ready"]
            guard followers.contains(nextWord) || nextWord.hasSuffix("ing") else { return nil }
            return matchCase("we're", like: committed)
        }
        guard let nextId = model.index(of: nextWord) else { return nil }
        var next2Id: Int?
        if rightContext.count >= 2 {
            next2Id = model.index(of: rightContext[1].lowercased())
        }
        let left = leftContext.suffix(2).map { $0.lowercased() }
        var prevId: Int?
        var prevPrevId: Int?
        if let last = left.last { prevId = model.index(of: last) }
        if left.count >= 2, let beforePrev = left.dropLast().last {
            prevPrevId = model.index(of: beforePrev)
        }

        func leftLP(_ idx: Int) -> Float {
            if let a = prevPrevId, let b = prevId {
                return Float(model.logP3(next: idx, a: a, b: b))
            }
            if let b = prevId {
                return Float(model.logP2(next: idx, prev: b))
            }
            return Float(model.logUnigram(idx))
        }
        func rightLP(_ idx: Int) -> Float {
            var total = 0.9 * Float(model.logP2(next: nextId, prev: idx))
            if let n2 = next2Id {
                total += 0.4 * Float(model.logP3(next: n2, a: idx, b: nextId))
            }
            return total
        }
        func score(_ idx: Int, _ distance: Float) -> Float {
            2.5 * distance - 0.5 * leftLP(idx) - rightLP(idx)
        }

        let origBytes = Array(origLower.utf8)
        let committedBytes = Array(committedLower.utf8)
        let stride = 64
        let raw = UnsafeMutablePointer<Float>.allocate(capacity: stride * 3)
        defer { raw.deallocate() }
        let b0 = raw
        let b1 = raw.advanced(by: stride)
        let b2 = raw.advanced(by: stride * 2)
        let committedDist = weightedOSA(origBytes, committedBytes, maxDistance: 2.0,
                                        farSubstitutionCost: 1.0, b0, b1, b2)
        guard committedDist <= 2.0 else { return nil }
        let committedScore = score(committedIdx, committedDist)
        var bestAlt: String?
        var bestAltScore = Float.infinity
        let minLen = max(1, origLower.count - 2)
        let maxLen = origLower.count + 2
        var visited = 0
        for length in minLen...maxLen {
            guard let bucket = model.entriesByLength[length] else { continue }
            for entryIdx in bucket {
                visited += 1
                if visited & 63 == 0, let isCancelled, isCancelled() { return nil }
                let entry = model.entries[entryIdx]
                if entry.word.lowercased() == committedLower { continue }
                let dist = weightedOSA(origBytes, entry.bytes, maxDistance: 1.4,
                                       farSubstitutionCost: 1.0, b0, b1, b2)
                guard dist <= 1.4 else { continue }
                let s = score(entryIdx, dist)
                if s < bestAltScore {
                    bestAltScore = s
                    bestAlt = entry.word
                }
            }
        }
        guard let candidate = bestAlt,
              let candidateIdx = model.index(of: candidate.lowercased()),
              bestAltScore + 1.3 < committedScore,
              rightLP(candidateIdx) > rightLP(committedIdx) + 1.2 else { return nil }
        return matchCase(candidate, like: committed)
    }

    // MARK: - Next-word prediction

    /// On-device next-word predictions from the last one or two context words.
    static func predictions(after contextWords: [String], limit: Int = 3) -> [String] {
        let model = LanguageModel.shared
        guard let lastWord = contextWords.last, let lastId = model.index(of: lastWord.lowercased()) else { return [] }
        if contextWords.count >= 2 {
            let prevWord = contextWords[contextWords.count - 2]
            if let prevId = model.index(of: prevWord.lowercased()) {
                return Array(model.predictedWords(contextIds: [prevId, lastId]).prefix(limit))
            }
        }
        return Array(model.predictedWords(contextIds: [lastId]).prefix(limit))
    }

    // MARK: - Swipe decoding

    private static let swipeSamples = 20

    /// Resample a polyline uniformly by arc length into `out` (count points).
    private static func resampleInto(_ points: [CGPoint],
                                     pointCount: Int,
                                     count: Int,
                                     into out: inout [CGPoint],
                                     segments: inout [CGFloat]) {
        guard pointCount > 0, out.count >= count, segments.count >= max(1, pointCount - 1) else { return }
        if pointCount == 1 {
            for i in 0..<count { out[i] = points[0] }
            return
        }
        var total: CGFloat = 0
        for i in 1..<pointCount {
            let dx = points[i].x - points[i - 1].x
            let dy = points[i].y - points[i - 1].y
            let d = (dx * dx + dy * dy).squareRoot()
            segments[i - 1] = d
            total += d
        }
        if total <= 0 {
            for i in 0..<count { out[i] = points[0] }
            return
        }
        out[0] = points[0]
        let step = total / CGFloat(count - 1)
        var segIdx = 0
        var cumulative: CGFloat = 0
        for k in 1..<(count - 1) {
            let want = step * CGFloat(k)
            while segIdx < pointCount - 2 && cumulative + segments[segIdx] < want {
                cumulative += segments[segIdx]
                segIdx += 1
            }
            let d = segments[segIdx]
            let t = d > 0 ? (want - cumulative) / d : 0
            let p0 = points[segIdx]
            let p1 = points[segIdx + 1]
            out[k] = CGPoint(x: p0.x + (p1.x - p0.x) * t, y: p0.y + (p1.y - p0.y) * t)
        }
        out[count - 1] = points[pointCount - 1]
    }

    /// Dynamic time warping average distance between two equal-length point sequences.
    private static func dtwDistance(_ a: [CGPoint],
                                    _ b: [CGPoint],
                                    count: Int,
                                    prev: inout [CGFloat],
                                    curr: inout [CGFloat]) -> CGFloat {
        let inf: CGFloat = 1e9
        for j in 0...count { prev[j] = j == 0 ? 0 : CGFloat(j) * inf }
        for i in 1...count {
            curr[0] = CGFloat(i) * inf
            let ax = a[i - 1].x
            let ay = a[i - 1].y
            for j in 1...count {
                let dx = ax - b[j - 1].x
                let dy = ay - b[j - 1].y
                let d = (dx * dx + dy * dy).squareRoot()
                let best = min(prev[j], curr[j - 1], prev[j - 1])
                curr[j] = d + best
            }
            swap(&prev, &curr)
        }
        return prev[count] / CGFloat(count * 2)
    }

    /// Decode a swipe path into candidate words, best first.
    /// Geometric matching: the finger path and each candidate word's key-center polyline are
    /// resampled by arc length and compared with DTW, plus start/end key distance and LM score.
    static func decodeSwipe(points: [CGPoint],
                            keyCenters: [Character: CGPoint],
                            contextWords: [String] = [],
                            limit: Int = 3) -> [String] {
        guard points.count >= 2, keyCenters.count >= 10 else { return [] }
        let model = LanguageModel.shared
        let count = swipeSamples
        let startPoint = points[0]
        let endPoint = points[points.count - 1]

        // ASCII lookup tables for key centers (letters are lowercase).
        var centersByByte = [CGPoint](repeating: .zero, count: 128)
        var hasCenter = [Bool](repeating: false, count: 128)
        for (ch, center) in keyCenters {
            for b in ch.utf8 where b < 128 {
                centersByByte[Int(b)] = center
                hasCenter[Int(b)] = true
            }
        }
        guard hasCenter[Int(UInt8(ascii: "a"))] else { return [] }

        // Scale start/end tolerance to actual key pitch.
        let topRow = Array("qwertyuiop")
        let topXs = topRow.compactMap { keyCenters[$0]?.x }.sorted()
        var keySpacing: CGFloat = 40
        if let first = topXs.first, let last = topXs.last, topXs.count > 1 {
            keySpacing = (last - first) / CGFloat(topXs.count - 1)
        }
        let tolerance = keySpacing * 1.5

        // Context LM ids for ranking.
        let lowerContext = Array(contextWords.suffix(2).map { $0.lowercased() })
        var lastId: Int?
        var secondId: Int?
        if let lastWord = lowerContext.last, let id = model.index(of: lastWord) {
            lastId = id
            if lowerContext.count >= 2,
               let id2 = model.index(of: lowerContext[lowerContext.count - 2]) {
                secondId = id2
            }
        }
        func lmLogProb(_ idx: Int) -> CGFloat {
            if let a = secondId, let b = lastId {
                return CGFloat(model.logP3(next: idx, a: a, b: b))
            }
            if let b = lastId {
                return CGFloat(model.logP2(next: idx, prev: b))
            }
            return CGFloat(model.logUnigram(idx))
        }

        var actual = [CGPoint](repeating: .zero, count: count)
        var ideal = [CGPoint](repeating: .zero, count: count)
        var collapsed = [CGPoint](repeating: .zero, count: 20)
        var segments = [CGFloat](repeating: 0, count: max(points.count, 32))
        var prev = [CGFloat](repeating: 0, count: count + 1)
        var curr = [CGFloat](repeating: 0, count: count + 1)
        resampleInto(points, pointCount: points.count, count: count, into: &actual, segments: &segments)

        func scan(tolerance: CGFloat) -> [(word: String, cost: CGFloat)] {
            var scored: [(word: String, cost: CGFloat)] = []
            scored.reserveCapacity(1024)
            for entryIdx in 0..<model.entries.count {
                let entry = model.entries[entryIdx]
                let bytes = entry.bytes
                guard bytes.count >= 2, bytes.count <= 16,
                      let firstByte = bytes.first, let finalByte = bytes.last,
                      firstByte < 128, finalByte < 128,
                      hasCenter[Int(firstByte)], hasCenter[Int(finalByte)] else { continue }
                let firstCenter = centersByByte[Int(firstByte)]
                let lastCenter = centersByByte[Int(finalByte)]
                let dsX = startPoint.x - firstCenter.x
                let dsY = startPoint.y - firstCenter.y
                let deX = endPoint.x - lastCenter.x
                let deY = endPoint.y - lastCenter.y
                let startDist = (dsX * dsX + dsY * dsY).squareRoot()
                let endDist = (deX * deX + deY * deY).squareRoot()
                if startDist > tolerance || endDist > tolerance { continue }

                var collapsedCount = 0
                var lastByte: UInt8 = 0
                var valid = true
                for b in bytes {
                    if b == 39 { continue } // apostrophe has no key on the letters page
                    guard b < 128, hasCenter[Int(b)] else { valid = false; break }
                    if b != lastByte {
                        collapsed[collapsedCount] = centersByByte[Int(b)]
                        collapsedCount += 1
                        lastByte = b
                    }
                }
                guard valid, collapsedCount > 0 else { continue }

                resampleInto(collapsed, pointCount: collapsedCount, count: count, into: &ideal, segments: &segments)
                let geom = dtwDistance(actual, ideal, count: count, prev: &prev, curr: &curr)
                let endpointPenalty = 0.15 * (startDist + endDist)
                let cost = geom + endpointPenalty - 1.8 * lmLogProb(entryIdx)
                scored.append((entry.word, cost))
            }
            return scored
        }

        var scored = scan(tolerance: tolerance)
        if scored.isEmpty {
            scored = scan(tolerance: .greatestFiniteMagnitude)
        }
        guard !scored.isEmpty else { return [] }
        scored.sort { $0.cost < $1.cost }
        return scored.prefix(limit).map { $0.word }
    }
}
