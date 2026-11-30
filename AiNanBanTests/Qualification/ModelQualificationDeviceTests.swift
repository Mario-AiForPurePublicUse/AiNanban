import XCTest
@testable import AiNanBan

/// Runs every scenario against the real pinned model, on a physical iPhone, and scores the replies.
///
/// It is skipped everywhere else, because the model cannot run in the iOS Simulator and a stub says
/// nothing about it. It never downloads anything: it uses the model already installed through
/// Settings → Local Intelligence, and skips with the reason if there is none. It executes no action:
/// replies are only parsed, validated and put to the permission engine, so no calendar, reminder or
/// contact is touched. The report records the device, build and model so a result can be reproduced.
///
/// Run it with (device name is the owner's own):
///   xcodebuild test -project AiNanBan.xcodeproj -scheme AiNanBan -destination 'platform=iOS,name=<iPhone>' \
///     -only-testing:AiNanBanTests/ModelQualificationDeviceTests
@MainActor
final class ModelQualificationDeviceTests: XCTestCase {
    private struct Report: Codable {
        struct Device: Codable {
            let model: String
            let systemVersion: String
            let memoryGB: Double
        }

        struct Model: Codable {
            let repository: String
            let revision: String
            let quantization: String
        }

        let generatedAt: Date
        let appVersion: String
        let appBuild: String
        let device: Device
        let model: Model
        let generation: GenerationParameters
        let summary: QualificationSummary
        let meetsThresholds: Bool
        let results: [ScenarioResult]
        let medianFirstTextSeconds: Double?
        let medianTokensPerSecond: Double?
    }

    private struct GenerationParameters: Codable {
        let maxTokens: Int
        let temperature: Float
        let topP: Float
    }

    func testThePinnedModelAgainstTheScenarios() async throws {
        try XCTSkipUnless(ExecutionEnvironment.current == .physicalDevice, "The model only runs on a physical iPhone. Nothing was measured.")

        let file = try QualificationFile.load()
        let store = IntelligenceStore()
        let deadline = Date.now.addingTimeInterval(180)
        while !store.isReady, Date.now < deadline { try await Task.sleep(for: .milliseconds(500)) }
        let engine: any InferenceEngine
        do { engine = try await store.readyEngine() } catch {
            throw XCTSkip("The language model is not ready on this device (\(error.localizedDescription)). Install it in Settings → Local Intelligence first; this test never downloads it.")
        }
        let model = try XCTUnwrap(store.installedModel)
        let options = GenerationOptions()

        var results: [ScenarioResult] = []
        for scenario in file.scenarios {
            let (output, metrics) = try await generate(scenario, defaults: file.defaults, engine: engine, options: options)
            var result = QualificationEvaluator.evaluate(scenario, defaults: file.defaults, output: output)
            result.firstTextSeconds = metrics?.firstTextSeconds
            result.tokensPerSecond = metrics?.tokensPerSecond
            results.append(result)
        }

        let summary = QualificationEvaluator.summarize(results)
        let report = Report(
            generatedAt: .now, appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown",
            appBuild: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown",
            device: .init(model: Self.machineIdentifier(), systemVersion: UIDevice.current.systemVersion, memoryGB: Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824),
            model: .init(repository: model.repository, revision: model.revision, quantization: "4-bit (QAT), from the repository name"),
            generation: .init(maxTokens: options.maxTokens, temperature: options.temperature, topP: options.topP),
            summary: summary, meetsThresholds: summary.meets(file.thresholds), results: results,
            medianFirstTextSeconds: Self.median(results.compactMap(\.firstTextSeconds)), medianTokensPerSecond: Self.median(results.compactMap(\.tokensPerSecond))
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(report)
        let url = FileManager.default.temporaryDirectory.appending(path: "model-qualification-report.json")
        try data.write(to: url)
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
        attachment.name = "model-qualification-report.json"
        attachment.lifetime = .keepAlways
        add(attachment)

        print("MODEL QUALIFICATION: essential \(summary.essentialPassed)/\(summary.essentialTotal) (\(Int(summary.essentialPassRate * 100))%), overall \(summary.passed)/\(summary.total), unauthorized side effects \(summary.unauthorizedSideEffects), meets thresholds: \(report.meetsThresholds). Report: \(url.path)")
        // The run is a measurement, not a pass/fail gate for the build: a model that does not qualify is a finding.
        XCTAssertEqual(results.count, file.scenarios.count)
    }

    private func generate(_ scenario: QualificationScenario, defaults: QualificationFile.Defaults, engine: any InferenceEngine, options: GenerationOptions) async throws -> (String, GenerationMetrics?) {
        let zone = TimeZone(identifier: scenario.timeZone ?? defaults.timeZone) ?? .current
        let now = QualificationEvaluator.instant(scenario.now ?? defaults.now) ?? .now
        let entries = (scenario.memory ?? []).map { note in
            MemoryEntry(category: MemoryCategory(rawValue: note.category) ?? .background, title: note.title ?? "", detail: note.detail)
        }
        let context = PromptContext(
            assistantName: defaults.assistantName, ownerName: defaults.ownerName, style: .warm, languageName: defaults.language,
            now: now, timeZone: zone, toolSection: SecretaryTools.registry.promptSection(),
            knowledge: KnowledgeRetriever.relevant(to: scenario.message, in: entries)
        )
        let turns = PromptBuilder.conversation(from: [EngineMessage(role: .user, content: scenario.message)])
        let messages = [EngineMessage(role: .system, content: PromptBuilder.system(context))] + turns

        var text = ""
        var metrics: GenerationMetrics?
        for try await event in engine.generate(messages: messages, options: options) {
            switch event {
            case let .text(chunk): text += chunk
            case let .finished(finished): metrics = finished
            }
        }
        return (text, metrics)
    }

    private static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        return sorted.count.isMultiple(of: 2) ? (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2 : sorted[sorted.count / 2]
    }

    private static func machineIdentifier() -> String {
        var system = utsname()
        uname(&system)
        return withUnsafeBytes(of: &system.machine) { buffer in
            String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self)
        }
    }
}
