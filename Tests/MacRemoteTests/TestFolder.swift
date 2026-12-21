import Foundation

/// One temporary folder for the whole test run, deleted when the run ends.
/// A test that makes a folder and doesn't delete it itself puts it in here, as
/// does one whose app model may still save a file after the test's own cleanup.
/// Thousands had piled up in the Mac's temporary folder.
enum TestFolder {
    static let run: URL = {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("macremote-test-run-\(getpid())", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        atexit { try? FileManager.default.removeItem(at: TestFolder.run) }
        return folder
    }()
}
