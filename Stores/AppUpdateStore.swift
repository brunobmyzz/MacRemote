import Foundation
import Observation

/// What Settings › General ▸ Updates shows. One check runs at a time, and the
/// answer stays on screen until the next check or a relaunch.
enum AppUpdateState: Equatable {
    case idle
    case checking
    case upToDate(current: String)
    case available(AppUpdateRelease)
    case failed(AppUpdateError)
}

/// Owns the manual update check. The app never downloads or installs a release
/// by itself: the store only asks GitHub whether a newer version exists and
/// keeps the answer for the Updates section.
@MainActor
@Observable
final class AppUpdateStore {
    private(set) var state: AppUpdateState = .idle

    /// The running app's version, the baseline the release is compared with.
    let currentVersion: String

    private let checker: AppUpdateChecker

    init(checker: AppUpdateChecker = AppUpdateChecker(),
         currentVersion: String = MacRemoteProductInfo.version) {
        self.checker = checker
        self.currentVersion = currentVersion
    }

    var isChecking: Bool { state == .checking }

    /// Asks GitHub for the latest release unless a check is already in flight.
    func checkForUpdates() {
        guard state != .checking else { return }
        state = .checking
        let current = currentVersion
        let checker = self.checker
        Task { [weak self] in
            let outcome = await checker.check(currentVersion: current)
            guard let self, self.state == .checking else { return }
            switch outcome {
            case .upToDate(let version):
                self.state = .upToDate(current: version)
            case .updateAvailable(let release):
                self.state = .available(release)
            case .failed(let error):
                self.state = .failed(error)
            }
        }
    }

    /// Test seam: applies an outcome as the in-flight check would.
    func finish(_ outcome: AppUpdateOutcome) {
        switch outcome {
        case .upToDate(let version):
            state = .upToDate(current: version)
        case .updateAvailable(let release):
            state = .available(release)
        case .failed(let error):
            state = .failed(error)
        }
    }
}
