import Foundation

// Run without a model: even a high restart score cannot authorize these deletions.
@main
struct Boundaries {
    static func main() {
        for text in [
            "Send it to Mary Smith, sorry, John Jones.",
            "I meant 1,200, sorry, 900 dollars.",
            "I meant 600, sorry, 1,900 dollars.",
            "Bring twenty two, sorry, six chairs.",
            "When I say left I mean right from where you are.",
            "By Monday I mean Tuesday in your time zone.",
            "Is Sam actually Harry in disguise?",
            "It was not Monday or Thursday.",
            "My friend Sam, sorry about the delay.",
            "No wait, I have an idea.",
        ] {
            precondition(replacement(text, score: 100) == text, text)
        }
        for prefix in ["Send it to Priya, I mean Jane", "Bring six, actually eight", "Bring 600, sorry, 1,"] {
            precondition(replacement(prefix, score: 100, lineContinues: true) == prefix, prefix)
        }
        for (input, expected) in [
            ("Send it to Priya, I mean Jane.", "Send it to Jane."),
            ("Bring six, actually eight chairs.", "Bring eight chairs."),
            ("Move it to Friday no wait Sunday.", "Move it to Sunday."),
        ] {
            precondition(replacement(input, score: 100) == expected, input)
            precondition(replacement(input, score: -100) == input, input)
        }
        print("Revision boundaries passed")
    }

    static func replacement(_ text: String, score: Float, lineContinues: Bool = false) -> String {
        var words = RoBERTaTokenizer.tokenizeGECToRLine(text)
        let scores = Array(repeating: Intent.Score(name: 0, preserve: 0, restart: score), count: words.count)
        guard let range = Revision.range(in: words, scores: scores, moreTextFollows: lineContinues) else { return text }
        words.removeSubrange(range)
        return RoBERTaTokenizer.detokenizeGECToRLine(words)
    }
}
