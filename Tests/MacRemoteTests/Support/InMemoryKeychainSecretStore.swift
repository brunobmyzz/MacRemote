import Foundation
import Security
@testable import MacRemote

/// Deterministic Keychain substitute for unit tests. One instance represents
/// one service namespace and can be shared across reconstructed stores to test
/// relaunch persistence without calling Security.framework.
final class InMemoryKeychainSecretStore: KeychainSecretStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var secrets: [String: String] = [:]
    private var lockedAccounts: Set<String> = []
    private var foreignAccounts: Set<String> = []
    private let writeError: KeychainSecretStoreError?

    init(writeError: KeychainSecretStoreError? = nil) {
        self.writeError = writeError
    }

    /// Makes one item as it would be after another copy of the app saved it,
    /// signed with another certificate: it can't be read, but takes a new value.
    func setSavedByAnotherCopy(account: String) {
        lock.withLock { _ = foreignAccounts.insert(account) }
    }

    /// Refuses one item the way a locked Keychain does.
    func setLocked(_ isLocked: Bool, account: String) {
        lock.lock()
        defer { lock.unlock() }
        if isLocked {
            lockedAccounts.insert(account)
        } else {
            lockedAccounts.remove(account)
        }
    }

    func read(account: String, interactive: Bool) throws -> String {
        lock.lock()
        defer { lock.unlock() }
        if lockedAccounts.contains(account) || foreignAccounts.contains(account) {
            throw KeychainSecretStoreError.keychain(errSecAuthFailed)
        }
        guard let secret = secrets[account] else {
            throw KeychainSecretStoreError.keychain(errSecItemNotFound)
        }
        return secret
    }

    func write(_ secret: String, account: String) throws {
        if let writeError { throw writeError }
        lock.lock()
        defer { lock.unlock() }
        if lockedAccounts.contains(account) { throw KeychainSecretStoreError.keychain(errSecAuthFailed) }
        secrets[account] = secret
    }

    func canUpdate(account: String) -> Bool {
        lock.withLock { !lockedAccounts.contains(account) }
    }

    func delete(account: String) {
        lock.lock()
        defer { lock.unlock() }
        secrets.removeValue(forKey: account)
    }
}
