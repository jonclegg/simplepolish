import Foundation
import llama

/// One GGUF model loaded through llama.cpp, completing a prompt with greedy decoding.
///
/// Set up to fit inside a keyboard, which iOS kills past about 177 MB: the weights
/// are memory-mapped and never copied, so their clean pages don't count against
/// the limit; the context is sized to each prompt; `microBatchTokens = 16` keeps
/// the Metal compute scratch buffer around 16 MiB (saving ~47 MiB vs 64); and
/// llama.cpp is told only one position per batch needs scores, so it doesn't
/// reserve a buffer of scores for every position in the batch.
final class LlamaRunner {
    /// Room for the fine-tuned system prompt framing (100–110 tokens), a max piece
    /// (350 tokens), and a matching cleaned answer (up to 501 tokens) with headroom.
    static let maximumContextTokens = 1024
    /// Logical batch fed per `llama_decode` call during prefill.
    private static let batchTokens = 64
    /// Physical micro-batch size: Metal compute scratch scales linearly with this.
    /// 16 keeps compute scratch compact (keeping total keyboard peak RAM well
    /// below iOS's ~177 MB Jetsam limit) while prefilling the short Gemma-3
    /// prompt in well under 0.1 s.
    private static let microBatchTokens = 16

    enum Failure: LocalizedError {
        case load, context, tooLong, answerRanOn, decode(Int32)

        var errorDescription: String? {
            switch self {
            case .load: "The cleanup model didn't load."
            case .context: "The cleanup model didn't start."
            case .tooLong: "That's too long to clean up at once. Try a shorter piece."
            case .answerRanOn: "Cleanup went wrong on this one and nothing was typed. The log has the details."
            case .decode(let code): "Cleanup failed (llama.cpp error \(code))."
            }
        }
    }

    /// One piece of a prompt. `special` pieces are the model's chat template,
    /// where text like `<|im_start|>` must become control tokens; the person's
    /// text goes in a non-special piece, so it can't rewrite the template.
    struct Segment {
        let text: String
        let special: Bool
    }

    private let model: OpaquePointer
    private let vocab: OpaquePointer

    private static let backend: Void = {
        llama_backend_init()
        llama_log_set({ _, _, _ in }, nil)
    }()

    /// Runs on the GPU: on an iPhone Air the CPU took 15 s just to load S1-mini
    /// and 21 s for a whole note, against 0.5 s and 3 s on the GPU. iOS refuses
    /// GPU work from an app in the background, so cleanup only runs in front:
    /// in the keyboard, or in the app while it's open.
    init(modelPath: String) throws {
        _ = Self.backend
        var modelParams = llama_model_default_params()
        modelParams.load_mode = LLAMA_LOAD_MODE_MMAP
        modelParams.n_gpu_layers = 99
        // Repacking copies the weights into anonymous memory, which counts against the limit.
        modelParams.use_extra_bufts = false
        guard let model = llama_model_load_from_file(modelPath, modelParams) else { throw Failure.load }
        guard let vocab = llama_model_get_vocab(model) else {
            llama_model_free(model)
            throw Failure.load
        }
        self.model = model
        self.vocab = vocab
    }

    deinit {
        llama_model_free(model)
    }

    /// Continues the prompt until the model ends its answer. `answerTokens` is
    /// how long the answer may run; the context holds the prompt plus that.
    func complete(_ segments: [Segment], answerTokens: Int) throws -> String {
        var tokens: [llama_token] = []
        for (index, segment) in segments.enumerated() {
            tokens += try tokenize(segment.text, addBOS: index == 0, special: segment.special)
        }
        let contextTokens = tokens.count + answerTokens + 16
        guard contextTokens <= Self.maximumContextTokens else { throw Failure.tooLong }

        var params = llama_context_default_params()
        params.n_ctx = UInt32(contextTokens)
        params.n_batch = UInt32(Self.batchTokens)
        params.n_ubatch = UInt32(Self.microBatchTokens)
        params.n_outputs_max = 1
        params.op_offload = true
        params.offload_kqv = true
        params.n_threads = 4
        params.n_threads_batch = 4
        params.flash_attn_type = LLAMA_FLASH_ATTN_TYPE_ENABLED
        // Gemma-3-120M has a single KV head: Q4_0 KV cache degrades accuracy and
        // causes token corruption, whereas Q8_0 keeps full BF16 accuracy (~9 MiB at ctx=1024).
        params.type_k = GGML_TYPE_Q8_0
        params.type_v = GGML_TYPE_Q8_0
        params.no_perf = true
        guard let context = llama_init_from_model(model, params) else { throw Failure.context }
        defer { llama_free(context) }
        guard let sampler = llama_sampler_chain_init(llama_sampler_chain_default_params()) else { throw Failure.context }
        defer { llama_sampler_free(sampler) }
        llama_sampler_chain_add(sampler, llama_sampler_init_greedy())

        let prefillStarted = Date()
        var start = 0
        while start < tokens.count {
            try Task.checkCancellation()
            var slice = Array(tokens[start..<min(start + Self.batchTokens, tokens.count)])
            let status = slice.withUnsafeMutableBufferPointer {
                llama_decode(context, llama_batch_get_one($0.baseAddress, Int32($0.count)))
            }
            guard status == 0 else { throw Failure.decode(status) }
            start += slice.count
        }

        EventLog.write(String(format: "prefilled %d tokens in %.2fs", tokens.count, Date().timeIntervalSince(prefillStarted)))
        let decodeStarted = Date()
        var output = Data()
        var position = tokens.count
        while true {
            try Task.checkCancellation()
            var next = llama_sampler_sample(sampler, context, -1)
            if llama_vocab_is_eog(vocab, next) { break }
            // Running out of room mid-answer would hand back a cleanup cut off partway.
            // An answer that long is usually the model repeating itself; the log keeps its end to tell.
            guard position < contextTokens - 1 else {
                let ending = String(decoding: output, as: UTF8.self).suffix(160)
                EventLog.write("answer ran past \(answerTokens) tokens for \(tokens.count) in; it ended: \(ending)")
                throw Failure.answerRanOn
            }
            output.append(piece(next))
            position += 1
            let status = llama_decode(context, llama_batch_get_one(&next, 1))
            guard status == 0 else { throw Failure.decode(status) }
        }
        EventLog.write(String(format: "wrote %d tokens in %.2fs", position - tokens.count, Date().timeIntervalSince(decodeStarted)))
        // Pieces can split a multi-byte character, so decode once at the end.
        return String(decoding: output, as: UTF8.self)
    }

    /// How many tokens `text` is, for sizing an answer.
    func tokenCount(_ text: String) throws -> Int {
        try tokenize(text, addBOS: false, special: false).count
    }

    /// Total prompt token count matching `complete(_:answerTokens:)`.
    func tokenCount(_ segments: [Segment]) throws -> Int {
        var total = 0
        for (index, segment) in segments.enumerated() {
            total += try tokenize(segment.text, addBOS: index == 0, special: segment.special).count
        }
        return total
    }

    private func tokenize(_ text: String, addBOS: Bool, special: Bool) throws -> [llama_token] {
        let utf8Count = Int32(text.utf8.count)
        var tokens = [llama_token](repeating: 0, count: Int(utf8Count) + 8)
        let count = llama_tokenize(vocab, text, utf8Count, &tokens, Int32(tokens.count), addBOS, special)
        guard count >= 0 else { throw Failure.tooLong }
        return Array(tokens.prefix(Int(count)))
    }

    private func piece(_ token: llama_token) -> Data {
        var buffer = [CChar](repeating: 0, count: 64)
        var length = llama_token_to_piece(vocab, token, &buffer, Int32(buffer.count), 0, false)
        if length < 0 {
            buffer = [CChar](repeating: 0, count: Int(-length))
            length = llama_token_to_piece(vocab, token, &buffer, Int32(buffer.count), 0, false)
        }
        return Data(buffer.prefix(Int(max(0, length))).map { UInt8(bitPattern: $0) })
    }
}
