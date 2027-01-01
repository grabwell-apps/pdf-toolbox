import Foundation

/// Differences between two sequences of keys: which items stay, which were removed from the old one and which were
/// added in the new one. Words that occur exactly once on both sides anchor the match (so moved paragraphs and long
/// documents stay cheap); the gaps between anchors are matched item by item, shortest edit first.
public enum SequenceDiff {
    public enum Kind: Equatable, Sendable { case equal, delete, insert, replace }
    public struct Edit: Equatable, Sendable {
        public var kind: Kind
        public var old: Range<Int>
        public var new: Range<Int>
    }

    /// Edits covering both sequences in order. Neighbouring removals and additions become one replacement.
    public static func edits<T: Hashable>(_ a: [T], _ b: [T], maxEdits: Int = 2000) -> [Edit] {
        var ids: [T: Int] = [:]
        let x = a.map { k -> Int in if let v = ids[k] { return v }; let v = ids.count; ids[k] = v; return v }
        let y = b.map { k -> Int in if let v = ids[k] { return v }; let v = ids.count; ids[k] = v; return v }
        var pairs: [(Int, Int)] = []
        match(x, 0..<x.count, y, 0..<y.count, maxEdits: maxEdits, into: &pairs)
        pairs.sort { $0.0 < $1.0 }
        var out: [Edit] = []
        var i = 0, j = 0
        func push(_ k: Kind, _ o: Range<Int>, _ n: Range<Int>) {
            if let last = out.last, last.kind == k, last.old.upperBound == o.lowerBound, last.new.upperBound == n.lowerBound {
                out[out.count - 1].old = last.old.lowerBound..<o.upperBound
                out[out.count - 1].new = last.new.lowerBound..<n.upperBound
            } else { out.append(Edit(kind: k, old: o, new: n)) }
        }
        func gap(_ ei: Int, _ ej: Int) {
            if i < ei, j < ej { push(.replace, i..<ei, j..<ej) }
            else if i < ei { push(.delete, i..<ei, j..<j) }
            else if j < ej { push(.insert, i..<i, j..<ej) }
        }
        for (pi, pj) in pairs {
            gap(pi, pj)
            push(.equal, pi..<pi + 1, pj..<pj + 1)
            i = pi + 1; j = pj + 1
        }
        gap(x.count, y.count)
        return out
    }

    static func match(_ a: [Int], _ ar: Range<Int>, _ b: [Int], _ br: Range<Int>, maxEdits: Int, into out: inout [(Int, Int)]) {
        var lo = ar.lowerBound, hi = ar.upperBound, blo = br.lowerBound, bhi = br.upperBound
        // Common start and end.
        while lo < hi, blo < bhi, a[lo] == b[blo] { out.append((lo, blo)); lo += 1; blo += 1 }
        while lo < hi, blo < bhi, a[hi - 1] == b[bhi - 1] { out.append((hi - 1, bhi - 1)); hi -= 1; bhi -= 1 }
        guard lo < hi, blo < bhi else { return }
        // Anchors: keys found exactly once on each side, in an order both sides agree on.
        var countA: [Int: Int] = [:], countB: [Int: Int] = [:], posA: [Int: Int] = [:], posB: [Int: Int] = [:]
        for k in lo..<hi { countA[a[k], default: 0] += 1; posA[a[k]] = k }
        for k in blo..<bhi { countB[b[k], default: 0] += 1; posB[b[k]] = k }
        var cand: [(Int, Int)] = []
        for k in lo..<hi where countA[a[k]] == 1 && countB[a[k]] == 1 { cand.append((k, posB[a[k]]!)) }
        let anchors = longestIncreasing(cand)
        if anchors.isEmpty {
            shortest(a, lo..<hi, b, blo..<bhi, maxEdits: maxEdits, into: &out)
            return
        }
        var pi = lo, pj = blo
        for (ai, bj) in anchors {
            match(a, pi..<ai, b, pj..<bj, maxEdits: maxEdits, into: &out)
            out.append((ai, bj))
            pi = ai + 1; pj = bj + 1
        }
        match(a, pi..<hi, b, pj..<bhi, maxEdits: maxEdits, into: &out)
    }

    /// The longest run of pairs increasing in both positions (patience sorting).
    static func longestIncreasing(_ pairs: [(Int, Int)]) -> [(Int, Int)] {
        guard !pairs.isEmpty else { return [] }
        var tails: [Int] = []          // index into pairs of the smallest tail of each length
        var prev = [Int](repeating: -1, count: pairs.count)
        for (n, p) in pairs.enumerated() {
            var l = 0, h = tails.count
            while l < h { let m = (l + h) / 2; if pairs[tails[m]].1 < p.1 { l = m + 1 } else { h = m } }
            if l > 0 { prev[n] = tails[l - 1] }
            if l == tails.count { tails.append(n) } else { tails[l] = n }
        }
        var out: [(Int, Int)] = []
        var k = tails.last ?? -1
        while k >= 0 { out.append(pairs[k]); k = prev[k] }
        return out.reversed()
    }

    /// Shortest edit script between two short stretches; past `maxEdits` the stretch counts as replaced whole.
    static func shortest(_ a: [Int], _ ar: Range<Int>, _ b: [Int], _ br: Range<Int>, maxEdits: Int, into out: inout [(Int, Int)]) {
        let n = ar.count, m = br.count
        let limit = min(n + m, maxEdits)
        let off = limit + 1
        var v = [Int](repeating: 0, count: 2 * limit + 3)
        var trace: [[Int]] = []
        var found = -1
        outer: for d in 0...limit {
            trace.append(Array(v[(off - d)...(off + d)]))
            for k in stride(from: -d, through: d, by: 2) {
                var x = (k == -d || (k != d && v[off + k - 1] < v[off + k + 1])) ? v[off + k + 1] : v[off + k - 1] + 1
                var y = x - k
                while x < n, y < m, a[ar.lowerBound + x] == b[br.lowerBound + y] { x += 1; y += 1 }
                v[off + k] = x
                if x >= n, y >= m { found = d; break outer }
            }
        }
        guard found >= 0 else { return }
        var x = n, y = m
        for d in stride(from: found, to: 0, by: -1) {
            let row = trace[d]               // V before step d, for k in -d…d (offset d)
            let k = x - y
            func at(_ kk: Int) -> Int { row[kk + d] }
            let down = k == -d || (k != d && at(k - 1) < at(k + 1))
            let pk = down ? k + 1 : k - 1
            let px = at(pk), py = px - pk
            while x > px + (down ? 0 : 1), y > py + (down ? 1 : 0) { x -= 1; y -= 1; out.append((ar.lowerBound + x, br.lowerBound + y)) }
            x = px; y = py
        }
        while x > 0, y > 0 { x -= 1; y -= 1; out.append((ar.lowerBound + x, br.lowerBound + y)) }
    }

    /// Edit distance capped at 2 (enough to tell one-letter differences).
    public static func smallDistance(_ s: String, _ t: String) -> Int {
        let a = Array(s), b = Array(t)
        if abs(a.count - b.count) > 1 { return 2 }
        var prev = Array(0...b.count)
        for i in 1...max(1, a.count) where !a.isEmpty {
            var cur = [i] + [Int](repeating: 0, count: b.count)
            for j in 1...max(1, b.count) where !b.isEmpty {
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            }
            prev = cur
        }
        return min(2, a.isEmpty ? b.count : b.isEmpty ? a.count : prev[b.count])
    }
}
