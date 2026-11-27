import XCTest
@testable import AiNanBan

final class ModelStorageTests: XCTestCase {
    private var root: URL!
    private var storage: ModelStorage!

    override func setUpWithError() throws {
        root = try Fixture.temporaryDirectory()
        storage = ModelStorage(root: root.appending(path: "Models", directoryHint: .isDirectory))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func install(_ model: ApprovedModel, into directory: URL) throws {
        try storage.prepare(directory)
        for file in model.files {
            try Fixture.contents[file.path]!.write(to: directory.appending(path: file.path))
        }
    }

    func testIsInstalledOnlyWhenEveryFileHasItsPinnedSize() throws {
        let model = Fixture.model()
        XCTAssertFalse(storage.isInstalled(model))

        try install(model, into: storage.installDirectory(for: model))
        XCTAssertTrue(storage.isInstalled(model))

        try Data([1, 2, 3]).write(to: storage.installDirectory(for: model).appending(path: "model.safetensors"))
        XCTAssertFalse(storage.isInstalled(model), "a truncated file is not an install")
    }

    func testFullCheckFindsOnlyTheDamagedFile() async throws {
        let model = Fixture.model()
        let directory = storage.installDirectory(for: model)
        try install(model, into: directory)

        var clean = try await storage.corruptFiles(in: model, directory: directory)
        XCTAssertTrue(clean.isEmpty)

        // Same size, one byte flipped: only a hash can see this.
        var damaged = Fixture.large
        damaged[1_000] ^= 0xFF
        try damaged.write(to: directory.appending(path: "model.safetensors"))
        clean = try await storage.corruptFiles(in: model, directory: directory)
        XCTAssertEqual(clean.map(\.file), ["model.safetensors"])
        XCTAssertEqual(clean.first?.expected, model.files[1].sha256)
    }

    func testPromoteMovesStagingIntoPlaceAndRemovesOlderRevisions() throws {
        let old = Fixture.model(revision: "old")
        let new = Fixture.model(revision: "new")
        try install(old, into: storage.installDirectory(for: old))
        try install(new, into: storage.stagingDirectory(for: new))

        try storage.promote(new)

        XCTAssertTrue(storage.isInstalled(new))
        XCTAssertFalse(FileManager.default.fileExists(atPath: storage.stagingDirectory(for: new).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: storage.installDirectory(for: old).path), "the old revision is deleted")
    }

    func testModelFilesAreExcludedFromBackup() throws {
        let model = Fixture.model()
        try storage.prepare(storage.stagingDirectory(for: model))
        let values = try storage.root.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(values.isExcludedFromBackup, true)
    }

    func testReportsStagedAndTotalBytes() throws {
        let model = Fixture.model()
        XCTAssertEqual(storage.stagedBytes(for: model), 0)
        try storage.prepare(storage.stagingDirectory(for: model))
        try Data(repeating: 1, count: 1_234).write(to: storage.stagingDirectory(for: model).appending(path: "model.safetensors.part"))
        XCTAssertEqual(storage.stagedBytes(for: model), 1_234)
        XCTAssertEqual(storage.usedBytes(), 1_234)
    }

    func testRemoveAllDeletesEverythingAndIsSafeToRepeat() throws {
        let model = Fixture.model()
        try install(model, into: storage.installDirectory(for: model))
        try storage.removeAll()
        XCTAssertEqual(storage.usedBytes(), 0)
        XCTAssertNoThrow(try storage.removeAll())
    }
}
