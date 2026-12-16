import Foundation

struct TableCell {
    let text: String
    /// Unique per row across all tables, so a change means "new row".
    let row: Int
}

/// Browsers return a table selection with all cell texts glued together ("NameAgeAna31").
/// Given the cells of the table(s) in document order, this finds them inside the selected
/// string and inserts a tab between cells and a newline between rows.
/// Matching ignores whitespace, so it works whatever spacing the app put in.
enum TableBreaks {
    struct Result {
        let text: String
        let cells: Int
        let rows: Int
    }

    static func insert(into s: String, cells: [TableCell]) -> Result? {
        let chars = Array(s)
        var sc: [Character] = []   // selection without whitespace
        var map: [Int] = []        // index in sc → index in chars
        for (i, ch) in chars.enumerated() where !ch.isWhitespace {
            sc.append(ch)
            map.append(i)
        }
        let cs: [[Character]] = cells.map { Array($0.text.filter { !$0.isWhitespace }) }
        guard !sc.isEmpty, cs.count >= 2 else { return nil }

        // Find the longest run of consecutive cells matching the selection.
        var best: [(q: Int, k: Int)] = []
        var bestEnd = 0
        var bestScore = 0
        for i in cs.indices where !cs[i].isEmpty {
            let first = cs[i][0]
            for p in sc.indices where sc[p] == first {
                var q = p, k = i
                var starts: [(q: Int, k: Int)] = []
                while k < cs.count, q < sc.count {
                    let c = cs[k]
                    if c.isEmpty { k += 1; continue }
                    let remaining = sc.count - q
                    if remaining >= c.count {
                        guard sc[q..<(q + c.count)].elementsEqual(c) else { break }
                        starts.append((q, k)); q += c.count; k += 1
                    } else {
                        // Selection ends partway through this cell.
                        if c[0..<remaining].elementsEqual(sc[q...]) { starts.append((q, k)); q = sc.count }
                        break
                    }
                }
                if starts.count >= 2, q - p > bestScore {
                    best = starts; bestScore = q - p; bestEnd = q
                }
            }
        }
        guard !best.isEmpty else { return nil }
        var run = best

        // Selection may start partway through the previous cell.
        if let firstStart = run.first, firstStart.q > 0, firstStart.k > 0 {
            let lead = sc[0..<firstStart.q]
            let prev = cs[firstStart.k - 1]
            if prev.count >= lead.count, prev.suffix(lead.count).elementsEqual(lead) {
                run.insert((0, firstStart.k - 1), at: 0)
            }
        }

        var startAt: [Int: Int] = [:]  // original char index → cell index
        for s in run { startAt[map[s.q]] = s.k }
        let endAt = bestEnd < sc.count ? map[bestEnd] : nil

        var out = ""
        var prevCell: Int?
        for (i, ch) in chars.enumerated() {
            if let k = startAt[i] {
                trimTrailingWhitespace(&out)
                if let pk = prevCell {
                    out += cells[k].row == cells[pk].row ? "\t" : "\n"
                } else if !out.isEmpty {
                    out += "\n"
                }
                prevCell = k
            } else if i == endAt {
                trimTrailingWhitespace(&out)
                out += "\n"
            }
            out.append(ch)
        }
        let rows = Set(run.map { cells[$0.k].row }).count
        return Result(text: out, cells: run.count, rows: rows)
    }

    private static func trimTrailingWhitespace(_ s: inout String) {
        while let last = s.last, last == " " || last == "\u{00A0}" { s.removeLast() }
        while let last = s.last, last.isWhitespace { s.removeLast() }
    }
}
