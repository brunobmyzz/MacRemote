import Foundation

/// Throwaway settings suites for tests. A suite named by a plain name lives
/// in ~/Library/Preferences, and its file stays there even after
/// `removePersistentDomain`: hundreds of thousands piled up. A suite named
/// by an absolute path is stored at that path instead, so each test run
/// keeps its suites in one temporary folder and deletes it on exit.
enum TestDefaults {
    private static let folder: String = {
        let folder = NSTemporaryDirectory() + "MacRemoteTestDefaults-\(getpid())"
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        atexit { try? FileManager.default.removeItem(atPath: TestDefaults.folder) }
        return folder
    }()

    /// The suite name to pass to `UserDefaults(suiteName:)` or a subclass.
    static func path(_ name: String) -> String {
        folder + "/" + name
    }

    /// `UserDefaults(suiteName:)` for a suite that never touches ~/Library/Preferences.
    static func suite(_ name: String) -> UserDefaults? {
        UserDefaults(suiteName: path(name))
    }
}
