/// The words S1-mini by Superwhisper is asked to clean with. The iPhone app, its
/// keyboard and the Mac app all compile this one file, so the two apps can't
/// drift apart in how they ask the model.
enum S1MiniPrompt {
    /// The model card is explicit that this exact system prompt and a control
    /// line are the input format it was trained on; other wording can make it
    /// hallucinate. Semi-formal is its recommended default: standard
    /// capitalization and punctuation, contractions kept.
    static let systemPrompt = """
        You are a text normalizer for speech-to-text transcripts. The input begins \
        with a control line specifying the styling, structure, and context settings; \
        clean the transcript to match those settings and output only the cleaned text.
        """
    static let controlLine = "[Styling: semi-formal] [Structure: prose] [Context: general]"

    /// Qwen3's chat format with thinking switched off (the empty think block),
    /// which the model requires: with thinking on it returns nothing at all.
    /// `before` and `after` hold control tokens; the text between them must be
    /// tokenized as plain text, so typed text can't rewrite the template.
    static let before = "<|im_start|>system\n\(systemPrompt)<|im_end|>\n<|im_start|>user\n\(controlLine)\n"
    static let after = "<|im_end|>\n<|im_start|>assistant\n<think>\n\n</think>\n\n"
}
