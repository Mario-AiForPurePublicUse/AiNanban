import Foundation
import MLX
import MLXLMCommon
import MLXLLM
import Tokenizers

/// Runs the installed model with MLX, entirely on this device. Nothing here touches the network:
/// the model and tokenizer are read from local files.
///
/// The loaded model is kept between requests, so only the first request pays the load cost.
/// Each request builds a fresh `ChatSession` from the messages it is given. That keeps
/// interrupted answers and edited history consistent at the price of re-reading the prompt each
/// turn, which is short for a personal-assistant conversation. Reusing the KV cache across turns
/// is a later optimisation to take only if measured latency calls for it.
actor MLXInferenceEngine: InferenceEngine {
    private var container: ModelContainer?

    var isLoaded: Bool { container != nil }

    func load(from directory: URL) async throws {
        if container != nil { return }
        // MLX aborts the whole process on the iOS Simulator (its Metal backend finds no device name),
        // and an abort cannot be caught. Refuse before any MLX call. The selection logic should never
        // get here on a simulator; this is the last line of defence.
        guard ExecutionEnvironment.current == .physicalDevice else { throw EngineError.runtimeUnavailable(.simulator) }
        // A small buffer cache keeps memory low on iPhone; the model weights themselves are not cached here.
        Memory.cacheLimit = 24 * 1024 * 1024
        do {
            // The factory is named directly. The generic `loadModelContainer` finds it by class name
            // at runtime, which fails if the linker drops MLXLLM for lack of a visible reference.
            container = try await LLMModelFactory.shared.loadContainer(from: directory, using: TransformersTokenizerLoader())
        } catch {
            throw EngineError.loadFailed(stage: "reading model files from \(directory.lastPathComponent)", underlying: String(describing: error))
        }
    }

    func unload() {
        // Nothing was loaded, so there is no cache to clear. Clearing it would initialise Metal.
        guard container != nil else { return }
        container = nil
        Memory.clearCache()
    }

    nonisolated func generate(
        messages: [EngineMessage],
        options: GenerationOptions
    ) -> AsyncThrowingStream<GenerationEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    guard let container = await self.currentContainer() else { throw EngineError.notLoaded }
                    try await Self.run(container: container, messages: messages, options: options, into: continuation)
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            // The consumer stopped listening (cancelled or finished): stop decoding.
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func currentContainer() -> ModelContainer? { container }

    private static func run(
        container: ModelContainer,
        messages: [EngineMessage],
        options: GenerationOptions,
        into continuation: AsyncThrowingStream<GenerationEvent, Error>.Continuation
    ) async throws {
        let system = messages.first { $0.role == .system }?.content
        let turns: [Chat.Message] = messages.compactMap { message in
            switch message.role {
            case .system: nil
            case .user: .user(message.content)
            case .assistant: .assistant(message.content)
            }
        }

        var parameters = GenerateParameters()
        parameters.maxTokens = options.maxTokens
        parameters.temperature = options.temperature
        parameters.topP = options.topP
        let session = ChatSession(container, instructions: system, generateParameters: parameters)

        let clock = ContinuousClock()
        let start = clock.now
        var firstText: Double?
        var metrics = GenerationMetrics()

        for try await event in session.streamDetails(to: turns) {
            if Task.isCancelled { metrics.stopReason = .cancelled; break }
            switch event {
            case let .chunk(text):
                if firstText == nil { firstText = start.duration(to: clock.now).seconds }
                continuation.yield(.text(text))
            case let .info(info):
                metrics.promptTokens = info.promptTokenCount
                metrics.generatedTokens = info.generationTokenCount
                metrics.tokensPerSecond = info.tokensPerSecond
                metrics.stopReason = info.stopReason == .length ? .maxTokens : .endOfText
            default:
                break
            }
        }
        if Task.isCancelled { metrics.stopReason = .cancelled }
        metrics.firstTextSeconds = firstText
        metrics.totalSeconds = start.duration(to: clock.now).seconds
        continuation.yield(.finished(metrics))
    }
}

private extension Duration {
    var seconds: Double {
        Double(components.seconds) + Double(components.attoseconds) / 1e18
    }
}

// MARK: - Tokenizer

/// Loads the tokenizer from the model's own files with swift-transformers. No network access.
struct TransformersTokenizerLoader: TokenizerLoader {
    func load(from directory: URL) async throws -> any MLXLMCommon.Tokenizer {
        let upstream = try await AutoTokenizer.from(modelFolder: directory)
        return TransformersTokenizer(upstream)
    }
}

private struct TransformersTokenizer: MLXLMCommon.Tokenizer {
    private let upstream: any Tokenizers.Tokenizer

    init(_ upstream: any Tokenizers.Tokenizer) {
        self.upstream = upstream
    }

    func encode(text: String, addSpecialTokens: Bool) -> [Int] {
        upstream.encode(text: text, addSpecialTokens: addSpecialTokens)
    }

    func decode(tokenIds: [Int], skipSpecialTokens: Bool) -> String {
        upstream.decode(tokens: tokenIds, skipSpecialTokens: skipSpecialTokens)
    }

    func convertTokenToId(_ token: String) -> Int? { upstream.convertTokenToId(token) }
    func convertIdToToken(_ id: Int) -> String? { upstream.convertIdToToken(id) }

    var bosToken: String? { upstream.bosToken }
    var eosToken: String? { upstream.eosToken }
    var unknownToken: String? { upstream.unknownToken }

    func applyChatTemplate(
        messages: [[String: any Sendable]],
        tools: [[String: any Sendable]]?,
        additionalContext: [String: any Sendable]?
    ) throws -> [Int] {
        do {
            return try upstream.applyChatTemplate(messages: messages, tools: tools, additionalContext: additionalContext)
        } catch Tokenizers.TokenizerError.missingChatTemplate {
            throw MLXLMCommon.TokenizerError.missingChatTemplate
        }
    }
}
