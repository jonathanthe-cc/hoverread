import Foundation

/// The order of cards in a review session. Cards of different lessons are mixed (interleaving), so
/// you also have to work out what each card is about instead of staying inside one page.
public enum ReviewQueue {
    /// A card's place: which lesson, and which of its questions.
    public struct Card: Equatable, Sendable {
        public var lesson: Int
        public var question: Int

        public init(lesson: Int, question: Int) {
            self.lesson = lesson
            self.question = question
        }
    }

    /// Lessons are mixed up to this many at a time. A lesson is scored when its last card is
    /// answered, so in a long session the first lessons are finished (and kept) before you reach the end.
    public static let mixedAtOnce = 3

    /// Every card once. Two in a row come from the same lesson only when no other lesson in the group
    /// has cards left, and from the same kind only when there is no choice. A lesson's own-words card comes last.
    /// `kinds` holds the kinds of each lesson's questions, most overdue lesson first.
    public static func mixed<R: RandomNumberGenerator>(_ kinds: [[QuestionKind]], using rng: inout R) -> [Card] {
        guard !kinds.isEmpty else { return [] }
        // Even groups, so four lessons make 2 + 2 and not 3 + an unmixed 1.
        let groups = (kinds.count + mixedAtOnce - 1) / mixedAtOnce
        var out: [Card] = []
        var start = 0
        for g in 0..<groups {
            let size = kinds.count / groups + (g < kinds.count % groups ? 1 : 0)
            out += mixGroup(start..<(start + size), kinds, after: out.last, using: &rng)
            start += size
        }
        return out
    }

    private static func mixGroup<R: RandomNumberGenerator>(_ group: Range<Int>, _ kinds: [[QuestionKind]], after: Card?,
                                                           using rng: inout R) -> [Card] {
        var left = Dictionary(uniqueKeysWithValues: group.map { ($0, Array(kinds[$0].indices)) })
        var out: [Card] = []
        var last = after
        while true {
            let open = group.filter { !left[$0]!.isEmpty }
            guard !open.isEmpty else { return out }
            let others = open.filter { $0 != last?.lesson }
            let choices = others.isEmpty ? open : others
            // The lesson with the most cards left goes next, or it would pile up at the end.
            let most = choices.map { left[$0]!.count }.max()!
            let lesson = choices.filter { left[$0]!.count == most }.randomElement(using: &rng)!
            let cards = left[lesson]!
            let facts = cards.filter { kinds[lesson][$0] != .explain }
            let pool = facts.isEmpty ? cards : facts
            let lastKind = last.map { kinds[$0.lesson][$0.question] }
            let question = pool.first { kinds[lesson][$0] != lastKind } ?? pool[0]
            left[lesson]!.removeAll { $0 == question }
            let card = Card(lesson: lesson, question: question)
            out.append(card)
            last = card
        }
    }

    /// Whether showing `title` next to a question would give its answer away.
    public static func gives(away answers: [String], title: String) -> Bool {
        let t = " " + AnswerCheck.normalize(title) + " "
        return answers.map(AnswerCheck.normalize).contains { !$0.isEmpty && t.contains(" \($0) ") }
    }
}
