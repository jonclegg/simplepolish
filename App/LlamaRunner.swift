#if canImport(llama) && !targetEnvironment(simulator)
import Accelerate
import Foundation
import llama

/// One GGUF chat model loaded through llama.cpp answering with greedy decoding.
///
/// Big Polish runs only in the app, never the keyboard: a keyboard is stopped
/// at about 177 MB, and loading Gemma 4 E4B alone took 180 MB even with small
/// GPU batches and an 8-bit cache (iPhone Air). So this is set up for speed
/// rather than a small footprint: the weights are memory-mapped (clean
/// file pages iOS can drop and read back, not counted as the app's own
/// memory), and prompts are prefilled 512 tokens at a time.
///
/// Answers mostly repeat the text they correct, so each step also checks the
/// tokens `AnswerGuesser` expects next from that text, and keeps every one the
/// model agrees with at the cost of a single step. Every token is the
/// model's own first choice, though GPU rounding depends on how many tokens are
/// read together, so a near-tie can fall differently than one token at a time.
///
/// The context outlives a request, so the instructions, which are most of the
/// prompt and the same every time, are read only once. Unlike the weights it
/// counts as the app's memory, about 150 MB on an iPhone Air, so only one of
/// the usual size is kept.
final class LlamaRunner {
    enum Failure: LocalizedError {
        case load, context, tooLong, answerRanOn, decode(Int32)

        var errorDescription: String? {
            switch self {
            case .load: "Big Polish didn't load. Try downloading it again in Settings."
            case .context: "Big Polish didn't start. Close other apps and try again."
            case .tooLong: "That's too long for Big Polish at once. Try a shorter piece."
            case .answerRanOn: "Big Polish went wrong on this one and nothing was changed."
            case .decode(let code): "Big Polish failed (llama.cpp error \(code))."
            }
        }
    }

    /// One piece of a prompt. `special` pieces are the chat template, where text
    /// like `<start_of_turn>` must become control tokens; the person's text goes
    /// in a non-special piece, so it can't rewrite the template.
    struct Segment {
        let text: String
        let special: Bool
    }

    /// Room for a 1,200-character piece (`BigPolish.pieces`) of dense text, its
    /// answer at twice its length, and the ~300-token prompt.
    static let maximumContextTokens = 8192
    private static let batchTokens = 512
    /// The context's usual size: a 1,200-character piece of ordinary text fits.
    private static let usualContextTokens = 2048
    /// How many expected tokens to check in one step. A GPU step of up to 8
    /// tokens (these and the one just written) costs little more than a step of
    /// one, and a ninth nearly doubles it. On the CPU every token costs about
    /// the same, so a wrong guess is wasted time (docs/big-polish.md).
    private var guessTokens: Int { processor == .gpu ? 7 : 0 }

    let processor: BigPolishEngine.Processor
    private let model: OpaquePointer
    /// How the last answer's time split between reading the prompt and writing.
    private(set) var lastTimings = ""
    private let vocab: OpaquePointer
    private var context: OpaquePointer?
    private var contextTokens = 0
    /// The tokens the context has read, to reuse what the next prompt starts with.
    private var tokensRead: [llama_token] = []

    private static let backend: Void = {
        llama_backend_init()
        llama_log_set({ _, _, _ in }, nil)
    }()

    init(modelPath: String, processor: BigPolishEngine.Processor) throws {
        self.processor = processor
        _ = Self.backend
        var modelParams = llama_model_default_params()
        // Copying the weights into the app's own memory measured no faster on
        // an iPhone Air and costs gigabytes of the app's ~6 GB limit.
        modelParams.load_mode = LLAMA_LOAD_MODE_MMAP
        modelParams.n_gpu_layers = processor == .gpu ? 999 : 0
        // A nil devices pointer lets llama.cpp discover Metal. An empty,
        // null-terminated list excludes it even for individual operations.
        var endOfDevices: OpaquePointer?
        let loaded = withUnsafeMutablePointer(to: &endOfDevices) { emptyDevices in
            if processor == .cpu { modelParams.devices = emptyDevices }
            return llama_model_load_from_file(modelPath, modelParams)
        }
        guard let model = loaded else { throw Failure.load }
        guard let vocab = llama_model_get_vocab(model) else {
            llama_model_free(model)
            throw Failure.load
        }
        self.model = model
        self.vocab = vocab
    }

    deinit {
        dropContext()
        llama_model_free(model)
    }

    /// How many tokens `text` is, for sizing an answer.
    func tokenCount(_ text: String) throws -> Int {
        try tokenize(text, addBOS: false, special: false).count
    }

    /// Reads the start every prompt shares, so the first request doesn't wait for it.
    func readAhead(_ segments: [Segment]) throws {
        let prompt = try promptTokens(segments)
        let context = try context(holding: prompt.count)
        var batch = llama_batch_init(Int32(Self.batchTokens), 0, 1)
        defer { llama_batch_free(batch) }
        try read(prompt, in: context, batch: &batch)
    }

    /// Continues the prompt until the model ends its answer, which may run to
    /// `answerTokens`. `source` is the text in the prompt that the answer corrects.
    func complete(_ segments: [Segment], correcting source: String, answerTokens: Int) throws -> String {
        let prompt = try promptTokens(segments)
        let context = try context(holding: prompt.count + answerTokens + guessTokens + 8)
        defer { if contextTokens > Self.usualContextTokens { dropContext() } }
        var batch = llama_batch_init(Int32(Self.batchTokens), 0, 1)
        defer { llama_batch_free(batch) }

        let started = Date()
        let reused = try read(prompt, in: context, batch: &batch)
        var next = argmax(context, outputIndex: batch.n_tokens - 1)
        let decodeStarted = Date()

        var guesser = AnswerGuesser(
            source: try tokenize(source, addBOS: false, special: false).map(guesserToken),
            endOfAnswer: try tokenize(BigPolish.templateEndOfAnswer, addBOS: false, special: true)[0])
        var written: [llama_token] = []
        var steps = 0
        while !llama_vocab_is_eog(vocab, next) {
            try Task.checkCancellation()
            written.append(next)
            guesser.wrote(guesserToken(next))
            guard written.count < answerTokens else {
                let ending = String(decoding: detokenize(written.suffix(40)), as: UTF8.self)
                EventLog.write("big polish answer ran past \(answerTokens) tokens; it ended: \(ending)")
                throw Failure.answerRanOn
            }
            let position = prompt.count + written.count - 1
            let guess = guesser.guess(guessTokens)
            fill(&batch, tokens: ([next] + guess)[...], firstPosition: position, scoreLastOnly: false)
            try decode(batch, in: context)
            steps += 1
            // Keep each guessed token the model would have written itself.
            var accepted = 0
            next = argmax(context, outputIndex: 0)
            while accepted < guess.count, next == guess[accepted], !llama_vocab_is_eog(vocab, next) {
                written.append(next)
                guesser.wrote(guesserToken(next))
                accepted += 1
                next = argmax(context, outputIndex: Int32(accepted))
            }
            // Forget the rejected guesses, so the next step writes over them.
            forget(from: position + 1 + accepted, in: context)
        }
        lastTimings = String(format: "read %d of %d tokens %.2fs, wrote %d tokens in %d steps %.2fs",
                             prompt.count - reused, prompt.count, decodeStarted.timeIntervalSince(started),
                             written.count, steps, Date().timeIntervalSince(decodeStarted))
        EventLog.write("big polish " + lastTimings)
        // Pieces can split a multi-byte character, so decode once at the end.
        return String(decoding: detokenize(written[...]), as: UTF8.self)
    }

    private func promptTokens(_ segments: [Segment]) throws -> [llama_token] {
        var prompt: [llama_token] = []
        for (index, segment) in segments.enumerated() {
            prompt += try tokenize(segment.text, addBOS: index == 0, special: segment.special)
        }
        return prompt
    }

    /// The context, made anew only when it is too small.
    private func context(holding tokens: Int) throws -> OpaquePointer {
        guard tokens <= Self.maximumContextTokens else { throw Failure.tooLong }
        if let context, tokens <= contextTokens { return context }
        dropContext()
        let size = tokens <= Self.usualContextTokens ? Self.usualContextTokens : Self.maximumContextTokens

        var params = llama_context_default_params()
        params.offload_kqv = processor == .gpu
        params.op_offload = processor == .gpu
        params.n_ctx = UInt32(size)
        params.n_batch = UInt32(Self.batchTokens)
        params.n_ubatch = UInt32(Self.batchTokens)
        params.n_seq_max = 1
        params.flash_attn_type = LLAMA_FLASH_ATTN_TYPE_ENABLED
        // Gemma's sliding-window layers otherwise keep only the window, and a
        // rejected guess could have overwritten cells still in it.
        params.swa_full = true
        params.n_threads = 4
        params.n_threads_batch = 4
        params.no_perf = true
        guard let made = llama_init_from_model(model, params) else { throw Failure.context }
        context = made
        contextTokens = size
        return made
    }

    private func dropContext() {
        if let context { llama_free(context) }
        context = nil
        contextTokens = 0
        tokensRead = []
    }

    /// Runs the model over a batch. After a failure, such as iOS refusing the
    /// GPU to an app that just left the front, the context keeps failing, so it
    /// is dropped and the next request starts with a new one.
    private func decode(_ batch: llama_batch, in context: OpaquePointer) throws {
        let status = llama_decode(context, batch)
        guard status == 0 else {
            dropContext()
            throw Failure.decode(status)
        }
    }

    /// Drops everything the context has read from `position` on.
    private func forget(from position: Int, in context: OpaquePointer) {
        let forgotten = llama_memory_seq_rm(llama_get_memory(context), 0, llama_pos(position), -1)
        precondition(forgotten, "llama.cpp can always drop the end of a full-size cache")
    }

    /// Reads the prompt, leaving the scores after its last token, and returns
    /// how many of its tokens the context already held.
    @discardableResult
    private func read(_ prompt: [llama_token], in context: OpaquePointer, batch: inout llama_batch) throws -> Int {
        // The last token is always read, for its scores.
        let reused = min(zip(prompt, tokensRead).prefix { $0 == $1 }.count, prompt.count - 1)
        // Noted before anything can fail: past here the context may hold a
        // cancelled or failed request, which the next one clears.
        tokensRead = Array(prompt[..<reused])
        forget(from: reused, in: context)
        var start = reused
        while start < prompt.count {
            try Task.checkCancellation()
            let end = min(start + Self.batchTokens, prompt.count)
            fill(&batch, tokens: prompt[start..<end], firstPosition: start, scoreLastOnly: true)
            try decode(batch, in: context)
            tokensRead += prompt[start..<end]
            start = end
        }
        llama_synchronize(context)
        return reused
    }

    private func guesserToken(_ token: llama_token) -> AnswerGuesser.Token {
        // A letter, a digit or part of a non-ASCII character with no space before it.
        let first = detokenize([token]).first
        let continuesWord = first.map { $0 >= 0x80 || Character(Unicode.Scalar($0)).isLetter || Character(Unicode.Scalar($0)).isNumber }
        return AnswerGuesser.Token(identifier: token, continuesWord: continuesWord ?? false)
    }

    private func fill(_ batch: inout llama_batch, tokens: ArraySlice<llama_token>, firstPosition: Int, scoreLastOnly: Bool) {
        batch.n_tokens = Int32(tokens.count)
        for (offset, token) in tokens.enumerated() {
            batch.token[offset] = token
            batch.pos[offset] = llama_pos(firstPosition + offset)
            batch.n_seq_id[offset] = 1
            batch.seq_id[offset]![0] = 0
            batch.logits[offset] = (!scoreLastOnly || offset == tokens.count - 1) ? 1 : 0
        }
    }

    private func argmax(_ context: OpaquePointer, outputIndex: Int32) -> llama_token {
        var best: Float = 0
        var bestIndex: vDSP_Length = 0
        vDSP_maxvi(llama_get_logits_ith(context, outputIndex)!, 1, &best, &bestIndex, vDSP_Length(llama_vocab_n_tokens(vocab)))
        return llama_token(bestIndex)
    }

    private func tokenize(_ text: String, addBOS: Bool, special: Bool) throws -> [llama_token] {
        let utf8Count = Int32(text.utf8.count)
        var tokens = [llama_token](repeating: 0, count: Int(utf8Count) + 8)
        let count = llama_tokenize(vocab, text, utf8Count, &tokens, Int32(tokens.count), addBOS, special)
        guard count >= 0 else { throw Failure.tooLong }
        return Array(tokens.prefix(Int(count)))
    }

    private func detokenize(_ tokens: ArraySlice<llama_token>) -> Data {
        var output = Data()
        var buffer = [CChar](repeating: 0, count: 64)
        for token in tokens {
            var length = llama_token_to_piece(vocab, token, &buffer, Int32(buffer.count), 0, false)
            if length < 0 {
                buffer = [CChar](repeating: 0, count: Int(-length))
                length = llama_token_to_piece(vocab, token, &buffer, Int32(buffer.count), 0, false)
            }
            output.append(contentsOf: buffer.prefix(Int(max(0, length))).map { UInt8(bitPattern: $0) })
        }
        return output
    }
}
#endif
