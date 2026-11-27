import Foundation

/// One file of an approved model, pinned by size and SHA-256 so a download can be verified
/// without trusting the server that delivered it.
struct ModelFileSpec: Codable, Equatable, Sendable {
    let path: String
    let bytes: Int64
    let sha256: String

    /// A relative path that stays inside the model's folder.
    var hasSafePath: Bool {
        !path.isEmpty && !path.hasPrefix("/") && !path.split(separator: "/").contains("..")
    }
}

struct ModelLicense: Equatable, Sendable {
    let name: String
    let termsURL: URL
    let usePolicyURL: URL
}

/// A model the app is allowed to install. The customer never picks one: `ModelSelector` does.
struct ApprovedModel: Identifiable, Equatable, Sendable {
    let id: String
    let displayName: String
    /// Hugging Face repository the files are fetched from.
    let repository: String
    /// Full commit hash. Pinning it means the bytes can never change underneath the hashes below.
    let revision: String
    let files: [ModelFileSpec]
    /// Physical memory below which the model is not offered. An estimate until measured on devices.
    let minimumMemoryBytes: UInt64
    let license: ModelLicense

    /// Short form of the revision, shown as the model version.
    var version: String { String(revision.prefix(7)) }

    var downloadBytes: Int64 { files.reduce(0) { $0 + $1.bytes } }

    /// Free space needed before downloading: the files plus working room for the move into place.
    var requiredFreeBytes: Int64 { downloadBytes + downloadBytes / 4 }

    func remoteURL(for file: ModelFileSpec) -> URL {
        URL(string: "https://huggingface.co/\(repository)/resolve/\(revision)/\(file.path)")!
    }
}

enum ModelCatalog {
    /// Ordered by preference: the first model that fits the device is installed.
    static let approved: [ApprovedModel] = [gemma3OneBillion]

    /// `mlx-community/gemma-3-1b-it-qat-4bit`: Google's Gemma 3 1B instruction-tuned model,
    /// quantization-aware-trained to 4 bits and converted to MLX format.
    static let gemma3OneBillion = ApprovedModel(
        id: "gemma-3-1b-it-qat-4bit",
        displayName: "Gemma 3 1B",
        repository: "mlx-community/gemma-3-1b-it-qat-4bit",
        revision: "15fed4eafb456c6fcb2a1165f19ac609670ed14b",
        files: [
            ModelFileSpec(path: "added_tokens.json", bytes: 35, sha256: "50b2f405ba56a26d4913fd772089992252d7f942123cc0a034d96424221ba946"),
            ModelFileSpec(path: "config.json", bytes: 1_105, sha256: "eb080baebedaa32151a71988721a64f0be067fc6cd7e20ca16ba11231f822533"),
            ModelFileSpec(path: "model.safetensors.index.json", bytes: 50_542, sha256: "b479eca1f14de16218fc5f45aa270d008944cd3f261f78e90f9b718c8857faef"),
            ModelFileSpec(path: "special_tokens_map.json", bytes: 662, sha256: "2f7b0adf4fb469770bb1490e3e35df87b1dc578246c5e7e6fc76ecf33213a397"),
            ModelFileSpec(path: "tokenizer_config.json", bytes: 1_156_959, sha256: "be9d72bdf5021aa82d67c3cc60cb0f8ddcc759d4d3f05eb129b9fcc345fc94b7"),
            ModelFileSpec(path: "tokenizer.json", bytes: 33_384_568, sha256: "4667f2089529e8e7657cfb6d1c19910ae71ff5f28aa7ab2ff2763330affad795"),
            ModelFileSpec(path: "model.safetensors", bytes: 732_577_304, sha256: "b6010f6b03a83f973ca8708eb5784d5b0f80c0e7e9143dbb4c95d0eefe39c837"),
        ],
        minimumMemoryBytes: 3_000_000_000,
        license: ModelLicense(
            name: "Gemma Terms of Use",
            termsURL: URL(string: "https://ai.google.dev/gemma/terms")!,
            usePolicyURL: URL(string: "https://ai.google.dev/gemma/prohibited_use_policy")!
        )
    )
}

/// What this device can offer a model.
struct DeviceCapability: Equatable, Sendable {
    let memoryBytes: UInt64
    let freeStorageBytes: Int64

    static func current() throws -> DeviceCapability {
        // "Important usage" capacity counts space iOS can reclaim, which is what a download may use.
        let home = URL(fileURLWithPath: NSHomeDirectory())
        let values = try home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return DeviceCapability(
            memoryBytes: ProcessInfo.processInfo.physicalMemory,
            freeStorageBytes: values.volumeAvailableCapacityForImportantUsage ?? 0
        )
    }
}

enum ModelCompatibility: Equatable, Sendable {
    case compatible
    case notEnoughMemory(available: UInt64, required: UInt64)
    case notEnoughStorage(available: Int64, required: Int64)
}

struct ModelSelection: Equatable, Sendable {
    let model: ApprovedModel
    let compatibility: ModelCompatibility
}

enum ModelSelector {
    /// Picks the most preferred approved model that fits this device's memory and free storage.
    /// When none fits, returns the best candidate with the reason it does not.
    static func select(from models: [ApprovedModel] = ModelCatalog.approved, device: DeviceCapability) -> ModelSelection {
        let fitsMemory = models.filter { $0.minimumMemoryBytes <= device.memoryBytes }
        if fitsMemory.isEmpty, let smallest = models.min(by: { $0.minimumMemoryBytes < $1.minimumMemoryBytes }) {
            return ModelSelection(
                model: smallest,
                compatibility: .notEnoughMemory(available: device.memoryBytes, required: smallest.minimumMemoryBytes)
            )
        }
        if let fit = fitsMemory.first(where: { $0.requiredFreeBytes <= device.freeStorageBytes }) {
            return ModelSelection(model: fit, compatibility: .compatible)
        }
        // Memory is fine but storage is short: that is something the owner can fix.
        let candidate = fitsMemory[0]
        return ModelSelection(
            model: candidate,
            compatibility: .notEnoughStorage(available: device.freeStorageBytes, required: candidate.requiredFreeBytes)
        )
    }
}
