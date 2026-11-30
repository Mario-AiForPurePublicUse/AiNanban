import Foundation
import Metal

/// Where the app is running. Decided at compile time for the simulator, because the simulator is
/// a different platform build, and never guessed from device names at run time.
enum ExecutionEnvironment: String, Equatable, Sendable {
    case physicalDevice
    case simulator

    static var current: ExecutionEnvironment {
        #if targetEnvironment(simulator)
        .simulator
        #else
        .physicalDevice
        #endif
    }

    var title: String {
        switch self {
        case .physicalDevice: "Physical iPhone"
        case .simulator: "iOS Simulator"
        }
    }
}

/// Which engine answers. Exactly one is selected, in one place (`InferenceEngineFactory`).
enum EngineKind: String, Equatable, Sendable {
    /// The real on-device language model, run with MLX.
    case mlx
    /// A scripted engine for developing the interface in the simulator. It is not a language model.
    case demonstration
    /// No engine can run here.
    case unavailable

    var title: String {
        switch self {
        case .mlx: "MLX (on-device language model)"
        case .demonstration: "Development demonstration engine (not a language model)"
        case .unavailable: "None"
        }
    }
}

/// Why the real inference runtime cannot run in this environment.
enum RuntimeUnavailability: String, Equatable, Sendable {
    /// MLX needs Metal GPU features the iOS Simulator does not provide. Calling MLX there does not
    /// throw: it aborts the process (`mlx::core::metal::Device::Device()` receives no device name).
    case simulator
    /// A physical device whose Metal device could not be created.
    case noMetalDevice

    var explanation: String {
        switch self {
        case .simulator:
            "Local intelligence requires a compatible physical iPhone. This simulator is using development demonstration mode."
        case .noMetalDevice:
            "This device does not provide the GPU features the on-device language model needs, so conversation is not available. Everything else in the app still works."
        }
    }

    var category: FailureCategory { .runtime }
}

/// What can go wrong, in terms a person can act on. Reported with every failure and in diagnostics.
enum FailureCategory: String, Equatable, Sendable {
    case network
    case integrity
    case storage
    case memory
    case runtime
    case modelLoading
    case inference
    case other

    var title: String {
        switch self {
        case .network: "Network"
        case .integrity: "Model integrity"
        case .storage: "Storage"
        case .memory: "Memory"
        case .runtime: "Runtime unavailable"
        case .modelLoading: "Model loading"
        case .inference: "Inference"
        case .other: "Other"
        }
    }
}

/// The result of asking "can the real language model run here?" before anything is downloaded or
/// loaded. It is a plain value so every rule can be tested without a device.
struct InferenceRuntime: Equatable, Sendable {
    var environment: ExecutionEnvironment
    var engineKind: EngineKind
    var unavailability: RuntimeUnavailability?

    /// True only for the real engine on an environment that can run it.
    var supportsRealInference: Bool { engineKind == .mlx && unavailability == nil }
    var isDemonstration: Bool { engineKind == .demonstration }

    /// The selection rule. A simulator never selects MLX, a device never selects the demonstration
    /// engine, and a device without Metal selects nothing.
    static func assess(environment: ExecutionEnvironment, hasMetalDevice: Bool) -> InferenceRuntime {
        switch environment {
        case .simulator:
            InferenceRuntime(environment: .simulator, engineKind: .demonstration, unavailability: .simulator)
        case .physicalDevice:
            hasMetalDevice
                ? InferenceRuntime(environment: .physicalDevice, engineKind: .mlx, unavailability: nil)
                : InferenceRuntime(environment: .physicalDevice, engineKind: .unavailable, unavailability: .noMetalDevice)
        }
    }

    /// The running process. The Metal device is only asked about on a physical device.
    static var current: InferenceRuntime {
        let environment = ExecutionEnvironment.current
        return assess(environment: environment, hasMetalDevice: environment == .simulator || MTLCreateSystemDefaultDevice() != nil)
    }

    /// A physical device with a working runtime, for tests that exercise the install pipeline with a
    /// fake engine. Production code never uses this.
    static let testingMLX = InferenceRuntime(environment: .physicalDevice, engineKind: .mlx, unavailability: nil)
}

/// Builds the one engine a runtime calls for.
enum InferenceEngineFactory {
    static func make(for runtime: InferenceRuntime) -> any InferenceEngine {
        switch runtime.engineKind {
        case .mlx:
            return MLXInferenceEngine()
        case .demonstration:
            #if targetEnvironment(simulator)
            return DemonstrationEngine()
            #else
            // The demonstration engine is compiled out of device builds, so a device cannot select it.
            return UnavailableEngine(reason: runtime.unavailability ?? .noMetalDevice)
            #endif
        case .unavailable:
            return UnavailableEngine(reason: runtime.unavailability ?? .noMetalDevice)
        }
    }
}

/// Stands in where no engine can run. It fails with the real reason and never answers.
struct UnavailableEngine: InferenceEngine {
    let reason: RuntimeUnavailability

    var isLoaded: Bool { get async { false } }

    func load(from directory: URL) async throws {
        throw EngineError.runtimeUnavailable(reason)
    }

    func unload() async {}

    func generate(messages: [EngineMessage], options: GenerationOptions) -> AsyncThrowingStream<GenerationEvent, Error> {
        AsyncThrowingStream { $0.finish(throwing: EngineError.runtimeUnavailable(reason)) }
    }
}
