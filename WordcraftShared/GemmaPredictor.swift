#if canImport(llama)
import Foundation
import llama
import os

/// Predicts the next word with Gemma 3 270M, small enough to run inside the keyboard extension.
///
/// The predictor reads the model's next-token probabilities directly instead of prompting for a list,
/// so a suggestion takes one pass over the context.
actor GemmaPredictor {
    /// iOS can create several keyboards in one extension process, and only one copy of the model fits.
    static let shared = GemmaPredictor()

    /// The app and the keyboard share the copy inside the keyboard extension.
    static let modelURL: URL? = {
        let file = "gemma-3-270m"
        if let url = Bundle.main.url(forResource: file, withExtension: "gguf") { return url }
        return Bundle.main.builtInPlugInsURL
            .flatMap { Bundle(url: $0.appending(path: "WordcraftKeyboard.appex")) }?
            .url(forResource: file, withExtension: "gguf")
    }()

    /// Loading takes about 40 MB beyond the memory-mapped weights. iOS terminates a keyboard that exceeds its limit.
    private static let requiredMemory = 60_000_000
    private static let contextSize = 64
    private static let candidateTokenCount = 24

    // Loaded once and kept for the life of the process.
    private var model: OpaquePointer?
    private var context: OpaquePointer?

    private init() {}

    /// Returns true when the model is ready, loading it on first use.
    func prepareIfNeeded() -> Bool {
        if context != nil { return true }
        guard let path = Self.modelURL?.path, os_proc_available_memory() >= Self.requiredMemory else { return false }

        // Predictions run on the CPU. Without this, llama.cpp first compiles its GPU shaders, which takes
        // over 10 seconds after an install and about 60 MB of memory.
        setenv("GGML_METAL_DEVICES", "0", 1)
        var modelParameters = llama_model_default_params()
        // Repacked weights would be a private copy that counts toward the keyboard's memory limit.
        modelParameters.use_extra_bufts = false
        guard let model = llama_model_load_from_file(path, modelParameters) else { return false }

        var parameters = llama_context_default_params()
        parameters.n_ctx = UInt32(Self.contextSize)
        parameters.n_batch = UInt32(Self.contextSize)
        parameters.n_ubatch = UInt32(Self.contextSize)
        parameters.n_threads = 2
        parameters.n_threads_batch = 4
        guard let context = llama_init_from_model(model, parameters) else {
            llama_model_free(model)
            return false
        }
        self.model = model
        self.context = context
        return true
    }

    func nextWords(after text: String, count: Int) -> [String] {
        guard let model, let context, let vocabulary = llama_model_get_vocab(model),
              let batch = llama_batch_ext_init(context) else { return [] }
        defer { llama_batch_ext_free(batch) }

        let tokens = tokenize(text.trimmingCharacters(in: .whitespacesAndNewlines), vocabulary: vocabulary)
        guard !tokens.isEmpty else { return [] }

        llama_memory_clear(llama_get_memory(context), true)
        for (position, token) in tokens.enumerated() {
            let index = llama_batch_ext_add_token(batch, 0, token)
            var position = llama_pos(position)
            guard index >= 0, llama_batch_ext_set_pos(batch, index, &position) else { return [] }
        }
        guard llama_batch_ext_set_output_logits(batch, Int32(tokens.count - 1), true) else { return [] }
        guard llama_process(context, LLAMA_PROCESS_TYPE_DECODE, batch) == 0,
              let logits = llama_get_logits_ith(context, -1) else { return [] }

        var words: [String] = []
        for token in likeliestTokens(logits, vocabularySize: Int(llama_vocab_n_tokens(vocabulary))) {
            // A leading space marks the start of a new word.
            let piece = self.piece(for: token, vocabulary: vocabulary)
            let word = String(piece.dropFirst())
            guard piece.first == " ", !word.isEmpty, word.allSatisfy({ $0.isLetter || $0 == "'" }),
                  !words.contains(where: { $0.caseInsensitiveCompare(word) == .orderedSame }) else { continue }
            words.append(word)
            if words.count == count { break }
        }
        return words
    }

    private func tokenize(_ text: String, vocabulary: OpaquePointer) -> [llama_token] {
        // Every token covers at least one byte, plus one token for the start marker.
        var tokens = [llama_token](repeating: 0, count: text.utf8.count + 1)
        let count = Int(llama_tokenize(vocabulary, text, Int32(text.utf8.count), &tokens, Int32(tokens.count), true, false))
        guard count > 1 else { return [] }
        tokens.removeSubrange(count...)
        guard count > Self.contextSize else { return tokens }
        return [tokens[0]] + tokens.suffix(Self.contextSize - 1)
    }

    private func piece(for token: llama_token, vocabulary: OpaquePointer) -> String {
        var buffer = [CChar](repeating: 0, count: 64)
        let length = Int(llama_token_to_piece(vocabulary, token, &buffer, Int32(buffer.count), 0, false))
        return String(decoding: buffer.prefix(max(0, length)).map(UInt8.init(bitPattern:)), as: UTF8.self)
    }

    /// Keeps a short sorted list, because sorting the whole 262,144-token vocabulary is slow.
    private func likeliestTokens(_ logits: UnsafePointer<Float>, vocabularySize: Int) -> [llama_token] {
        var top: [(score: Float, token: llama_token)] = []
        for token in 0..<vocabularySize {
            let score = logits[token]
            if top.count == Self.candidateTokenCount {
                guard score > top[top.count - 1].score else { continue }
                top.removeLast()
            }
            let index = top.firstIndex { $0.score < score } ?? top.count
            top.insert((score, llama_token(token)), at: index)
        }
        return top.map(\.token)
    }
}
#endif
