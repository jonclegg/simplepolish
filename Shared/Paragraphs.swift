import NaturalLanguage

/// S1-mini decides paragraphs on its own and keeps them long. This breaks a
/// cleaned text into more of them, changing only where the line breaks go,
/// never the words: a new paragraph where a sentence opens on a change of
/// topic ("Also", "Anyway", "Oh, and"), and at most `maximumSentences` in any
/// paragraph. Lines that are list items are left as they are.
enum Paragraphs {
    /// Dictation arrives as one run of words, so it's broken up more readily.
    static let dictationMaximumSentences = 3
    /// Typed text already has the writer's own breaks; only a long paragraph gets more.
    static let typedMaximumSentences = 4

    /// Openings that usually start a new topic in dictated or typed notes.
    /// Words like "first" or "next" are left out: they open ordinary sentences too often.
    static let topicOpenings = [
        "also", "anyway", "oh,", "oh and", "another thing", "finally", "lastly",
        "on another note", "separately", "one more thing", "and another thing",
        "besides that", "other than that", "in other news", "by the way", "speaking of",
        "meanwhile",
    ]

    static func split(_ text: String, maximumSentences: Int) -> String {
        text.components(separatedBy: "\n\n")
            .map { splitParagraph($0, maximumSentences: maximumSentences) }
            .joined(separator: "\n\n")
    }

    private static func splitParagraph(_ paragraph: String, maximumSentences: Int) -> String {
        // Lists and short replies keep their shape.
        guard !paragraph.contains("\n") else { return paragraph }
        let sentences = sentencesOf(paragraph)
        guard sentences.count > 1 else { return paragraph }
        // First at each change of topic, then each topic into even parts.
        var topics: [[String]] = [[]]
        for sentence in sentences {
            if !topics[topics.count - 1].isEmpty, opensNewTopic(sentence) {
                topics.append([sentence])
            } else {
                topics[topics.count - 1].append(sentence)
            }
        }
        return topics.flatMap { evenParts($0, maximumSentences: maximumSentences) }
            .map { $0.joined(separator: " ") }
            .joined(separator: "\n\n")
    }

    /// Splits a run of sentences into as few paragraphs as keep each within
    /// the limit, as even as possible: 4 sentences become 2 and 2, not 3 and 1.
    private static func evenParts(_ sentences: [String], maximumSentences: Int) -> [[String]] {
        let count = (sentences.count + maximumSentences - 1) / maximumSentences
        guard count > 1 else { return [sentences] }
        var parts: [[String]] = []
        var start = 0
        for index in 0..<count {
            let size = sentences.count / count + (index < sentences.count % count ? 1 : 0)
            parts.append(Array(sentences[start..<start + size]))
            start += size
        }
        return parts
    }

    private static func sentencesOf(_ paragraph: String) -> [String] {
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = paragraph
        return tokenizer.tokens(for: paragraph.startIndex..<paragraph.endIndex)
            .map { paragraph[$0].trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    private static func opensNewTopic(_ sentence: String) -> Bool {
        let opening = sentence.lowercased()
        return topicOpenings.contains { opening.hasPrefix($0 + " ") || opening.hasPrefix($0 + ",") || ($0.hasSuffix(",") && opening.hasPrefix($0)) }
    }
}
