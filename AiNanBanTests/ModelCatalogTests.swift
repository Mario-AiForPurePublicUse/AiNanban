import XCTest
@testable import AiNanBan

final class ModelCatalogTests: XCTestCase {
    func testEveryApprovedModelIsPinnedAndHashed() {
        for model in ModelCatalog.approved {
            XCTAssertEqual(model.revision.count, 40, "\(model.id) must pin a full commit hash")
            XCTAssertTrue(model.revision.allSatisfy(\.isHexDigit))
            XCTAssertFalse(model.files.isEmpty)
            for file in model.files {
                XCTAssertEqual(file.sha256.count, 64, "\(file.path) needs a SHA-256")
                XCTAssertTrue(file.sha256.allSatisfy { $0.isHexDigit && !$0.isUppercase })
                XCTAssertGreaterThan(file.bytes, 0)
            }
            XCTAssertTrue(model.files.contains { $0.path == "config.json" })
            XCTAssertTrue(model.files.contains { $0.path == "tokenizer.json" })
            XCTAssertTrue(model.files.contains { $0.path.hasSuffix(".safetensors") })
        }
    }

    func testRemoteURLsAreTiedToThePinnedRevision() {
        let model = ModelCatalog.gemma3OneBillion
        let url = model.remoteURL(for: model.files[0]).absoluteString
        XCTAssertEqual(url, "https://huggingface.co/mlx-community/gemma-3-1b-it-qat-4bit/resolve/\(model.revision)/\(model.files[0].path)")
    }

    func testStorageRequirementCoversTheDownloadWithHeadroom() {
        let model = ModelCatalog.gemma3OneBillion
        XCTAssertEqual(model.downloadBytes, 767_171_175)
        XCTAssertGreaterThan(model.requiredFreeBytes, model.downloadBytes)
    }

    func testSelectsTheModelWhenTheDeviceFitsIt() {
        let selection = ModelSelector.select(device: DeviceCapability(memoryBytes: 8_000_000_000, freeStorageBytes: 20_000_000_000))
        XCTAssertEqual(selection.compatibility, .compatible)
        XCTAssertEqual(selection.model.id, ModelCatalog.gemma3OneBillion.id)
    }

    func testRefusesADeviceWithTooLittleMemory() {
        let selection = ModelSelector.select(device: DeviceCapability(memoryBytes: 2_000_000_000, freeStorageBytes: 20_000_000_000))
        XCTAssertEqual(selection.compatibility, .notEnoughMemory(available: 2_000_000_000, required: 3_000_000_000))
    }

    func testReportsMissingStorageSeparatelyFromMemory() {
        let selection = ModelSelector.select(device: DeviceCapability(memoryBytes: 8_000_000_000, freeStorageBytes: 100_000_000))
        guard case let .notEnoughStorage(available, required) = selection.compatibility else {
            return XCTFail("Expected a storage shortfall, got \(selection.compatibility)")
        }
        XCTAssertEqual(available, 100_000_000)
        XCTAssertEqual(required, ModelCatalog.gemma3OneBillion.requiredFreeBytes)
    }

    func testPrefersTheFirstModelThatFitsAndFallsBackToASmallerOne() {
        let big = ApprovedModel(
            id: "big", displayName: "Big", repository: "x/big", revision: String(repeating: "a", count: 40),
            files: [ModelFileSpec(path: "w.safetensors", bytes: 4_000_000_000, sha256: String(repeating: "0", count: 64))],
            minimumMemoryBytes: 6_000_000_000, license: Fixture.model().license
        )
        let small = Fixture.model(memory: 3_000_000_000)
        let catalog = [big, small]

        let roomy = ModelSelector.select(from: catalog, device: DeviceCapability(memoryBytes: 8_000_000_000, freeStorageBytes: 50_000_000_000))
        XCTAssertEqual(roomy.model.id, "big")

        let tight = ModelSelector.select(from: catalog, device: DeviceCapability(memoryBytes: 4_000_000_000, freeStorageBytes: 50_000_000_000))
        XCTAssertEqual(tight.model.id, small.id)
        XCTAssertEqual(tight.compatibility, .compatible)
    }

    func testDeviceModelStorageIsOutsideCustomerData() {
        // Erasing a customer's data must not delete the downloaded model.
        let customer = LocalStorage.directory.standardizedFileURL.path
        let device = LocalStorage.deviceDirectory.standardizedFileURL.path
        XCTAssertFalse(device.hasPrefix(customer + "/"))
        XCTAssertNotEqual(device, customer)
    }
}
