/// Guesses the next tokens of a corrected text from the text being corrected.
///
/// A correction mostly repeats its source, so once the answer's position in
/// the source is known, the source tokens from there on are a good guess at
/// what comes next. The position is the cheapest alignment (edit distance) of
/// the answer so far with the start of the source, so it is right again
/// straight after a word is changed, added or dropped. `LlamaRunner` checks the
/// guesses with the model and keeps only the ones it agrees with, so a bad guess
/// costs time.
///
/// The costs were chosen by replaying Gemma 4 E4B's answers to the test sets (docs/big-polish.md).
struct AnswerGuesser {
    /// A token of the source, or of the answer.
    struct Token {
        let identifier: Int32
        /// Whether it carries on the word before it ("iew" in "rev" + "iew").
        let continuesWord: Bool
    }

    /// Adding or dropping the rest of a word is cheap: "reveiw" is three
    /// tokens and "review" is one.
    private static let continuationCost = 3
    private static let wordCost = 10

    private let source: [Token]
    private let endOfAnswer: Int32
    /// `costs[position]` aligns the answer so far with the first `position` source tokens.
    private var costs: [Int]
    private var lastWritten: Int32?

    init(source: [Token], endOfAnswer: Int32) {
        // The first word starts the text without a space in front.
        self.source = source.enumerated().map { index, token in
            index == 0 ? Token(identifier: token.identifier, continuesWord: false) : token
        }
        self.endOfAnswer = endOfAnswer
        costs = [0]
        for token in self.source { costs.append(costs[costs.count - 1] + Self.cost(of: token)) }
    }

    /// Notes one more token of the answer.
    mutating func wrote(_ token: Token) {
        let added = Self.cost(of: token)
        var diagonal = costs[0]
        costs[0] += added
        for position in 1..<costs.count {
            let sourceToken = source[position - 1]
            let replaced = diagonal + (sourceToken.identifier == token.identifier ? 0 : Self.wordCost)
            diagonal = costs[position]
            costs[position] = min(replaced, costs[position] + added, costs[position - 1] + Self.cost(of: sourceToken))
        }
        lastWritten = token.identifier
    }

    /// Up to `count` tokens expected next, ending with the end of the answer once the source runs out.
    func guess(_ count: Int) -> [Int32] {
        let position = sourcePosition()
        var guess = source[position..<min(position + count, source.count)].map(\.identifier)
        if guess.count < count { guess.append(endOfAnswer) }
        return guess
    }

    private func sourcePosition() -> Int {
        let cheapest = costs.min()!
        // Of equally cheap positions, best is one just after the token written last, then the furthest.
        func rank(_ position: Int) -> (Int, Int) {
            (position > 0 && source[position - 1].identifier == lastWritten ? 1 : 0, position)
        }
        var position = costs.indices.filter { costs[$0] == cheapest }.max { rank($0) < rank($1) }!
        // After a changed word, the rest of the source's word is gone too.
        if position > 0, source[position - 1].identifier != lastWritten {
            while position < source.count, source[position].continuesWord { position += 1 }
        }
        return position
    }

    private static func cost(of token: Token) -> Int {
        token.continuesWord ? continuationCost : wordCost
    }
}
