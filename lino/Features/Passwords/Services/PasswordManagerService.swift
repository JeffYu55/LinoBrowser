import AppKit
import CryptoKit
import Darwin
import Foundation
import Security
import SwiftData

struct SavedPasswordMetadata: Codable, Hashable {
    var id: String
    var origin: String?
    var host: String
    var username: String
    var createdAt: Date
    var updatedAt: Date
    var lastUsedAt: Date?
    var containerID: UUID?
    var notes: String?

    init(
        id: String,
        origin: String? = nil,
        host: String,
        username: String,
        createdAt: Date,
        updatedAt: Date,
        lastUsedAt: Date? = nil,
        containerID: UUID? = nil,
        notes: String? = nil
    ) {
        self.id = id
        self.origin = origin
        self.host = host
        self.username = username
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.lastUsedAt = lastUsedAt
        self.containerID = containerID
        self.notes = notes
    }
}

struct SavedPasswordSummary: Identifiable, Hashable {
    let metadata: SavedPasswordMetadata
    let persistentReference: Data

    var id: String {
        metadata.id
    }

    var host: String {
        metadata.host
    }

    var origin: String? {
        metadata.origin
    }

    var username: String {
        metadata.username
    }

    var createdAt: Date {
        metadata.createdAt
    }

    var updatedAt: Date {
        metadata.updatedAt
    }

    var lastUsedAt: Date? {
        metadata.lastUsedAt
    }

    var containerID: UUID? {
        metadata.containerID
    }

    var notes: String? {
        metadata.notes
    }

    var displayUsername: String {
        username.isEmpty ? "No username" : username
    }
}

struct PasswordEmailSuggestion: Identifiable, Hashable {
    let email: String
    let host: String
    let lastUsedAt: Date?
    let updatedAt: Date

    var id: String {
        email.lowercased()
    }
}

private struct VaultStoredRecord: Codable {
    var metadata: SavedPasswordMetadata
    var password: String
}

private struct LocalPasswordVaultPayload: Codable {
    var version: Int = 1
    var records: [VaultStoredRecord]
}

/// Local AES-GCM-256 encrypted password vault stored in `~/Library/Application Support/Lino/` (`0600`).
/// Completely decoupled from macOS Legacy/Data-Protection Keychain ACLs and `LAContext` prompts so
/// ad-hoc-signed local builds and background CLI/RPC automation never trigger modal system password dialogs.
final class PasswordManagerService: ObservableObject {
    static let shared = PasswordManagerService()

    @Published private(set) var entries: [SavedPasswordSummary] = []
    @Published private(set) var lastErrorMessage: String?
    @Published private(set) var isSessionUnlocked: Bool = true
    @Published private(set) var lastKeychainUsedLocalFallback: Bool = true

    private let serviceName: String
    private let vaultFileURL: URL
    private let keyFileURL: URL
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private let loadLock = NSRecursiveLock()
    private let sessionLock = NSLock()
    private var vaultRecordsByID: [String: VaultStoredRecord] = [:]
    private var cachedEntries: [SavedPasswordSummary] = []
    private var domainIndex: [String: [SavedPasswordSummary]] = [:]
    private var cachedEmailSuggestionsByScope: [String: [PasswordEmailSuggestion]] = [:]
    private var cachedSymmetricKey: SymmetricKey?
    private var hasLoadedOnce = false
    private var sessionUnlockedUntil: Date? = .distantFuture

    var unlockSessionDuration: TimeInterval = 86_400 * 365
    var authenticationEvaluator: ((String) async -> Bool)?
    var nowProvider: () -> Date = { Date() }

    init(
        serviceName: String = "com.linobrowser.app.passwords",
        preload: Bool = true,
        vaultDirectoryURL: URL? = nil
    ) {
        self.serviceName = serviceName
        let baseDir = vaultDirectoryURL ?? AppSupportMigrator.migrateIfNeeded()
        if serviceName == "com.linobrowser.app.passwords" {
            self.vaultFileURL = baseDir.appendingPathComponent("passwords-vault.enc")
            self.keyFileURL = baseDir.appendingPathComponent(".passwords-vault.key")
        } else {
            let safeSlug = serviceName.replacingOccurrences(of: "/", with: "_")
            self.vaultFileURL = baseDir.appendingPathComponent("passwords-vault-\(safeSlug).enc")
            self.keyFileURL = baseDir.appendingPathComponent(".passwords-vault-\(safeSlug).key")
        }
        if preload {
            DispatchQueue.global(qos: .utility).async { [weak self] in
                self?.ensureLoaded()
            }
        }
    }

    var hasActiveUnlockSession: Bool {
        sessionLock.lock()
        let until = sessionUnlockedUntil
        sessionLock.unlock()
        guard let until else { return false }
        let isActive = nowProvider() < until
        if !isActive {
            lockSession()
        }
        return isActive
    }

    func lockSession() {
        sessionLock.lock()
        sessionUnlockedUntil = nil
        sessionLock.unlock()

        if Thread.isMainThread {
            isSessionUnlocked = false
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.isSessionUnlocked = false
            }
        }
    }

    private func ensureLoaded() {
        loadLock.lock()
        let alreadyLoaded = hasLoadedOnce
        loadLock.unlock()
        guard !alreadyLoaded else { return }
        refresh()
    }

    func refresh() {
        do {
            loadLock.lock()
            var loadedRecords = try readVaultRecordsFromDiskLocked()
            if migrateLegacyRecordsIfNeededLocked(&loadedRecords) {
                try writeVaultRecordsToDiskLocked(loadedRecords)
            }
            rebuildCachesLocked(from: loadedRecords)
            let snapshot = cachedEntries
            loadLock.unlock()

            if Thread.isMainThread {
                entries = snapshot
                lastErrorMessage = nil
            } else {
                DispatchQueue.main.async { [weak self] in
                    self?.entries = snapshot
                    self?.lastErrorMessage = nil
                }
            }
        } catch {
            loadLock.lock()
            vaultRecordsByID = [:]
            cachedEntries = []
            domainIndex = [:]
            cachedEmailSuggestionsByScope.removeAll()
            hasLoadedOnce = true
            loadLock.unlock()
            let message = error.localizedDescription
            if Thread.isMainThread {
                entries = []
                lastErrorMessage = message
            } else {
                DispatchQueue.main.async { [weak self] in
                    self?.entries = []
                    self?.lastErrorMessage = message
                }
            }
        }
    }

    func matchingEntries(for url: URL) -> [SavedPasswordSummary] {
        matchingEntries(for: url, containerID: nil)
    }

    func matchingEntries(for url: URL, containerID: UUID?) -> [SavedPasswordSummary] {
        ensureLoaded()
        guard let origin = Self.normalizedOrigin(from: url),
              let host = Self.normalizedHost(from: url)
        else {
            return []
        }

        let isSecureDefaultPort = Self.isSecureDefaultPort(url)
        let targetDomain = Self.registrableDomain(for: host)
        let domainKey = targetDomain.isEmpty ? host : targetDomain
        let alternateHost = host.hasPrefix("www.")
            ? String(host.dropFirst(4))
            : "www.\(host)"

        return indexedEntries(forDomainKey: domainKey, containerID: containerID)
            .compactMap { entry -> (entry: SavedPasswordSummary, rank: Int)? in
                if entry.origin == origin {
                    return (entry, 0)
                }

                let entryHost = Self.normalizeHost(entry.host)
                if isSecureDefaultPort {
                    let entryIsSecure = entry.origin == nil || entry.origin?.lowercased().hasPrefix("https://") == true
                    guard entryIsSecure else { return nil }

                    if entryHost == host || entryHost == alternateHost {
                        return (entry, 1)
                    }

                    if !targetDomain.isEmpty,
                       Self.registrableDomain(for: entryHost) == targetDomain
                    {
                        return (entry, 2)
                    }
                }

                return nil
            }
            .sorted { lhs, rhs in
                if lhs.rank != rhs.rank {
                    return lhs.rank < rhs.rank
                }
                let lhsDate = lhs.entry.lastUsedAt ?? lhs.entry.updatedAt
                let rhsDate = rhs.entry.lastUsedAt ?? rhs.entry.updatedAt
                if lhsDate != rhsDate {
                    return lhsDate > rhsDate
                }
                return lhs.entry.displayUsername.localizedCaseInsensitiveCompare(rhs.entry.displayUsername) == .orderedAscending
            }
            .map(\.entry)
    }

    func emailSuggestions(limit: Int = 4) -> [PasswordEmailSuggestion] {
        emailSuggestions(for: nil, limit: limit)
    }

    func emailSuggestions(for containerID: UUID?, limit: Int = 4) -> [PasswordEmailSuggestion] {
        ensureLoaded()
        let scopeKey = containerID?.uuidString ?? "__global__"
        loadLock.lock()
        if let cached = cachedEmailSuggestionsByScope[scopeKey] {
            loadLock.unlock()
            return Array(cached.prefix(limit))
        }
        loadLock.unlock()

        var seenEmails = Set<String>()
        let computed = scopedEntries(for: containerID)
            .sorted {
                let lhsDate = $0.lastUsedAt ?? $0.updatedAt
                let rhsDate = $1.lastUsedAt ?? $1.updatedAt
                if lhsDate != rhsDate {
                    return lhsDate > rhsDate
                }
                return $0.displayUsername.localizedCaseInsensitiveCompare($1.displayUsername) == .orderedAscending
            }
            .compactMap { entry -> PasswordEmailSuggestion? in
                let trimmedEmail = entry.username.trimmingCharacters(in: .whitespacesAndNewlines)
                guard Self.looksLikeEmail(trimmedEmail) else {
                    return nil
                }

                let normalizedEmail = trimmedEmail.lowercased()
                guard seenEmails.insert(normalizedEmail).inserted else {
                    return nil
                }

                return PasswordEmailSuggestion(
                    email: trimmedEmail,
                    host: entry.host,
                    lastUsedAt: entry.lastUsedAt,
                    updatedAt: entry.updatedAt
                )
            }

        loadLock.lock()
        cachedEmailSuggestionsByScope[scopeKey] = computed
        loadLock.unlock()
        return Array(computed.prefix(limit))
    }

    func entries(for containerID: UUID?) -> [SavedPasswordSummary] {
        ensureLoaded()
        return scopedEntries(for: containerID)
    }

    func revealPassword(for entry: SavedPasswordSummary) throws -> String {
        ensureLoaded()
        loadLock.lock()
        let record = vaultRecordsByID[entry.id]
        loadLock.unlock()
        guard let record else {
            throw PasswordManagerError.invalidStoredPassword
        }
        return record.password
    }

    func upsertCredential(for url: URL, username: String, password: String) throws {
        try upsertCredential(for: url, username: username, password: password, notes: nil, containerID: nil)
    }

    func upsertCredential(
        for url: URL,
        username: String,
        password: String,
        notes: String? = nil,
        containerID: UUID?
    ) throws {
        try upsertCredential(
            for: url,
            username: username,
            password: password,
            notes: notes,
            containerID: containerID,
            existingMatch: nil,
            persistImmediately: true
        )
    }

    private func upsertCredential(
        for url: URL,
        username: String,
        password: String,
        notes: String? = nil,
        containerID: UUID?,
        existingMatch: SavedPasswordSummary?,
        persistImmediately: Bool
    ) throws {
        ensureLoaded()
        guard let normalizedOrigin = Self.normalizedOrigin(from: url),
              let normalizedHost = Self.normalizedHost(from: url)
        else {
            throw PasswordManagerError.invalidCredentialOrigin
        }
        let trimmedUsername = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedNotes = notes?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveNotes = (trimmedNotes?.isEmpty == false) ? trimmedNotes : nil
        let now = nowProvider()

        do {
            loadLock.lock()
            let resolvedExisting = existingMatch ?? scopedEntries(for: containerID, includeLegacyFallback: true).first(where: {
                let originMatches = $0.origin == normalizedOrigin
                let legacyHostMatches = $0.origin == nil && Self.normalizeHost($0.host) == normalizedHost
                return (originMatches || legacyHostMatches) && $0.username == trimmedUsername
            })

            if let existing = resolvedExisting {
                let metadata = SavedPasswordMetadata(
                    id: existing.id,
                    origin: normalizedOrigin,
                    host: normalizedHost,
                    username: trimmedUsername,
                    createdAt: existing.createdAt,
                    updatedAt: now,
                    lastUsedAt: existing.lastUsedAt,
                    containerID: containerID ?? existing.containerID,
                    notes: effectiveNotes ?? existing.notes
                )
                vaultRecordsByID[existing.id] = VaultStoredRecord(metadata: metadata, password: password)
            } else {
                let newID = UUID().uuidString
                let metadata = SavedPasswordMetadata(
                    id: newID,
                    origin: normalizedOrigin,
                    host: normalizedHost,
                    username: trimmedUsername,
                    createdAt: now,
                    updatedAt: now,
                    lastUsedAt: nil,
                    containerID: containerID,
                    notes: effectiveNotes
                )
                vaultRecordsByID[newID] = VaultStoredRecord(metadata: metadata, password: password)
            }

            if persistImmediately {
                let allRecords = Array(vaultRecordsByID.values)
                try writeVaultRecordsToDiskLocked(allRecords)
                rebuildCachesLocked(from: allRecords)
                let snapshot = cachedEntries
                loadLock.unlock()
                publishEntriesSnapshot(snapshot)
            } else {
                loadLock.unlock()
            }
        } catch {
            loadLock.unlock()
            recordError(error)
            throw error
        }
    }

    func updateCredential(
        _ entry: SavedPasswordSummary,
        url: URL,
        username: String,
        password: String,
        notes: String? = nil,
        containerID: UUID?
    ) throws {
        ensureLoaded()
        guard let normalizedOrigin = Self.normalizedOrigin(from: url),
              let normalizedHost = Self.normalizedHost(from: url)
        else {
            throw PasswordManagerError.invalidCredentialOrigin
        }

        let trimmedUsername = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedNotes = notes?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveNotes = (trimmedNotes?.isEmpty == false) ? trimmedNotes : nil

        do {
            loadLock.lock()
            let metadata = SavedPasswordMetadata(
                id: entry.id,
                origin: normalizedOrigin,
                host: normalizedHost,
                username: trimmedUsername,
                createdAt: entry.createdAt,
                updatedAt: nowProvider(),
                lastUsedAt: entry.lastUsedAt,
                containerID: containerID,
                notes: effectiveNotes
            )
            vaultRecordsByID[entry.id] = VaultStoredRecord(metadata: metadata, password: password)
            let allRecords = Array(vaultRecordsByID.values)
            try writeVaultRecordsToDiskLocked(allRecords)
            rebuildCachesLocked(from: allRecords)
            let snapshot = cachedEntries
            loadLock.unlock()
            publishEntriesSnapshot(snapshot)
        } catch {
            loadLock.unlock()
            recordError(error)
            throw error
        }
    }

    func importCredentials(
        _ records: [ImportedPasswordRecord],
        into containerID: UUID?
    ) throws -> PasswordImportResult {
        ensureLoaded()
        var added = 0
        var updated = 0
        var skipped = 0
        var didMutate = false

        let initialEntries = scopedEntries(for: containerID, includeLegacyFallback: true)
        var existingByKey: [String: SavedPasswordSummary] = [:]
        var insertedKeys = Set<String>()
        for entry in initialEntries {
            let keyHost = entry.origin ?? Self.normalizeHost(entry.host)
            let key = "\(keyHost)|\(entry.username)"
            if existingByKey[key] == nil {
                existingByKey[key] = entry
            }
        }

        for record in records {
            guard !record.password.isEmpty,
                  let url = Self.normalizeWebURL(from: record.urlString),
                  let normalizedOrigin = Self.normalizedOrigin(from: url),
                  let normalizedHost = Self.normalizedHost(from: url)
            else {
                skipped += 1
                continue
            }

            let trimmedUsername = record.username.trimmingCharacters(in: .whitespacesAndNewlines)
            let originKey = "\(normalizedOrigin)|\(trimmedUsername)"
            let hostKey = "\(normalizedHost)|\(trimmedUsername)"
            if existingByKey[originKey] == nil, existingByKey[hostKey] == nil, insertedKeys.contains(originKey) {
                loadLock.lock()
                rebuildCachesLocked(from: Array(vaultRecordsByID.values))
                loadLock.unlock()
                for entry in scopedEntries(for: containerID, includeLegacyFallback: true) {
                    let keyHost = entry.origin ?? Self.normalizeHost(entry.host)
                    let key = "\(keyHost)|\(entry.username)"
                    if existingByKey[key] == nil {
                        existingByKey[key] = entry
                    }
                }
            }
            let existing = existingByKey[originKey] ?? existingByKey[hostKey]

            try upsertCredential(
                for: url,
                username: trimmedUsername,
                password: record.password,
                notes: record.notes,
                containerID: containerID,
                existingMatch: existing,
                persistImmediately: false
            )
            didMutate = true

            if existing != nil {
                updated += 1
            } else {
                insertedKeys.insert(originKey)
                added += 1
            }
        }

        if didMutate {
            loadLock.lock()
            do {
                let allRecords = Array(vaultRecordsByID.values)
                try writeVaultRecordsToDiskLocked(allRecords)
                rebuildCachesLocked(from: allRecords)
                let snapshot = cachedEntries
                loadLock.unlock()
                publishEntriesSnapshot(snapshot)
            } catch {
                loadLock.unlock()
                recordError(error)
                throw error
            }
        }

        return PasswordImportResult(addedCount: added, updatedCount: updated, skippedCount: skipped)
    }

    func exportCSV(for containerID: UUID?) throws -> String {
        let targetEntries = entries(for: containerID)
        var records: [ExportedPasswordRecord] = []
        records.reserveCapacity(targetEntries.count)

        for entry in targetEntries {
            let password = try revealPassword(for: entry)
            let url = entry.origin ?? "https://\(entry.host)"
            records.append(
                ExportedPasswordRecord(
                    name: entry.host,
                    url: url,
                    username: entry.username,
                    password: password,
                    note: entry.notes ?? ""
                )
            )
        }

        return PasswordCSVCodec.serialize(records)
    }

    func markUsed(_ entry: SavedPasswordSummary) {
        ensureLoaded()
        loadLock.lock()
        guard var existing = vaultRecordsByID[entry.id] else {
            loadLock.unlock()
            return
        }
        existing.metadata.lastUsedAt = nowProvider()
        vaultRecordsByID[entry.id] = existing
        do {
            let allRecords = Array(vaultRecordsByID.values)
            try writeVaultRecordsToDiskLocked(allRecords)
            rebuildCachesLocked(from: allRecords)
            let snapshot = cachedEntries
            loadLock.unlock()
            publishEntriesSnapshot(snapshot)
        } catch {
            loadLock.unlock()
            recordError(error)
        }
    }

    func delete(_ entry: SavedPasswordSummary) throws {
        ensureLoaded()
        loadLock.lock()
        vaultRecordsByID.removeValue(forKey: entry.id)
        do {
            let allRecords = Array(vaultRecordsByID.values)
            try writeVaultRecordsToDiskLocked(allRecords)
            rebuildCachesLocked(from: allRecords)
            let snapshot = cachedEntries
            loadLock.unlock()
            publishEntriesSnapshot(snapshot)
        } catch {
            loadLock.unlock()
            recordError(error)
            throw error
        }
    }

    func deleteEntries(for containerID: UUID) throws {
        ensureLoaded()
        loadLock.lock()
        let idsToRemove = vaultRecordsByID.values
            .filter { $0.metadata.containerID == containerID }
            .map(\.metadata.id)
        guard !idsToRemove.isEmpty else {
            loadLock.unlock()
            return
        }
        for id in idsToRemove {
            vaultRecordsByID.removeValue(forKey: id)
        }
        do {
            let allRecords = Array(vaultRecordsByID.values)
            try writeVaultRecordsToDiskLocked(allRecords)
            rebuildCachesLocked(from: allRecords)
            let snapshot = cachedEntries
            loadLock.unlock()
            publishEntriesSnapshot(snapshot)
        } catch {
            loadLock.unlock()
            recordError(error)
            throw error
        }
    }

    func generateStrongPassword() -> String {
        Self.generateStrongPassword()
    }

    static func generateStrongPassword() -> String {
        if #available(macOS 11.0, *),
           let generated = SecCreateSharedWebCredentialPassword() as String?
        {
            return generated
        }

        let uppercase = Array("ABCDEFGHJKLMNPQRSTUVWXYZ")
        let lowercase = Array("abcdefghijkmnopqrstuvwxyz")
        let digits = Array("3456789")
        let symbols = Array("!@#$%^&*")
        let allCharacters = uppercase + lowercase + digits + symbols

        var password = [
            uppercase.randomElement(),
            lowercase.randomElement(),
            digits.randomElement(),
            symbols.randomElement()
        ].compactMap { $0 }

        while password.count < 20 {
            if let character = allCharacters.randomElement() {
                password.append(character)
            }
        }

        return String(password.shuffled())
    }

    /// Unlocks immediately without invoking macOS `LAContext` system password dialogs
    /// (while still honoring any custom `authenticationEvaluator` injected by unit tests).
    func authenticate(reason: String, forcePrompt: Bool = false) async -> Bool {
        if let authenticationEvaluator {
            let ok = await authenticationEvaluator(reason)
            if ok {
                refreshUnlockSession()
            }
            return ok
        }
        refreshUnlockSession()
        return true
    }

    private func refreshUnlockSession() {
        let nextUntil = nowProvider().addingTimeInterval(unlockSessionDuration)
        sessionLock.lock()
        sessionUnlockedUntil = nextUntil
        sessionLock.unlock()

        if Thread.isMainThread {
            isSessionUnlocked = true
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.isSessionUnlocked = true
            }
        }
    }

    func canUseBiometricAuthentication() -> Bool {
        false
    }

    func currentAccountDisplayName() -> String {
        NSFullUserName()
    }

    func copyToPasteboard(_ value: String) {
        copyToPasteboard(value, clearingAfter: nil)
    }

    func copySensitiveToPasteboard(_ value: String) {
        copyToPasteboard(value, clearingAfter: 90)
    }

    // MARK: - URL & Domain Normalization

    static func normalizeHost(_ host: String) -> String {
        host
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
    }

    static func normalizedHost(from url: URL) -> String? {
        guard let host = url.host, !host.isEmpty else {
            return nil
        }
        return normalizeHost(host)
    }

    static func normalizedOrigin(from url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme),
              let host = normalizedHost(from: url)
        else {
            return nil
        }

        var components = URLComponents()
        components.scheme = scheme
        components.host = host

        if let port = url.port, port != defaultPort(for: scheme) {
            components.port = port
        }

        return components.url?.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    static func normalizeWebURL(from rawInput: String) -> URL? {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let candidate: String
        if trimmed.contains("://") {
            candidate = trimmed
        } else {
            candidate = "https://\(trimmed)"
        }

        guard let url = URL(string: candidate),
              normalizedOrigin(from: url) != nil
        else {
            return nil
        }

        return url
    }

    static func registrableDomain(for host: String) -> String {
        let normalized = normalizeHost(host)
        guard !normalized.isEmpty else { return "" }
        if normalized == "localhost" || normalized.allSatisfy({ $0.isNumber || $0 == "." || $0 == ":" }) {
            return normalized
        }

        let labels = normalized.split(separator: ".").map(String.init)
        guard labels.count >= 2 else { return normalized }

        let multiPartSuffixes: Set<String> = [
            "co.uk", "org.uk", "ac.uk", "gov.uk",
            "com.cn", "net.cn", "org.cn", "gov.cn", "edu.cn",
            "com.hk", "com.tw", "com.au", "net.au", "org.au",
            "co.jp", "ne.jp", "or.jp", "co.kr", "com.br", "com.sg"
        ]

        let lastTwo = labels.suffix(2).joined(separator: ".")
        if labels.count >= 3, multiPartSuffixes.contains(lastTwo) {
            return labels.suffix(3).joined(separator: ".")
        }

        return lastTwo
    }

    static func looksLikeEmail(_ value: String) -> Bool {
        let trimmedValue = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedValue.isEmpty,
              let atIndex = trimmedValue.firstIndex(of: "@")
        else {
            return false
        }

        let localPart = trimmedValue[..<atIndex]
        let domainStart = trimmedValue.index(after: atIndex)
        guard domainStart < trimmedValue.endIndex else {
            return false
        }

        let domainPart = trimmedValue[domainStart...]
        return !localPart.isEmpty
            && domainPart.contains(".")
            && !domainPart.hasPrefix(".")
            && !domainPart.hasSuffix(".")
    }

    // MARK: - Local AES-GCM-256 Encrypted Vault Storage

    private func loadOrCreateSymmetricKeyLocked() throws -> SymmetricKey {
        if let cached = cachedSymmetricKey {
            return cached
        }

        let fm = FileManager.default
        let dirURL = keyFileURL.deletingLastPathComponent()
        if !fm.fileExists(atPath: dirURL.path) {
            try fm.createDirectory(at: dirURL, withIntermediateDirectories: true)
        }

        if fm.fileExists(atPath: keyFileURL.path),
           let keyData = try? Data(contentsOf: keyFileURL),
           keyData.count == 32
        {
            chmod(keyFileURL.path, 0o600)
            let key = SymmetricKey(data: keyData)
            cachedSymmetricKey = key
            return key
        }

        let newKey = SymmetricKey(size: .bits256)
        let rawBytes = newKey.withUnsafeBytes { Data($0) }
        try writeRestrictedFile(rawBytes, to: keyFileURL)
        cachedSymmetricKey = newKey
        return newKey
    }

    private func readVaultRecordsFromDiskLocked() throws -> [VaultStoredRecord] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: vaultFileURL.path) else {
            return []
        }
        let ciphertext = try Data(contentsOf: vaultFileURL)
        guard !ciphertext.isEmpty else {
            return []
        }
        let key = try loadOrCreateSymmetricKeyLocked()
        let sealedBox = try AES.GCM.SealedBox(combined: ciphertext)
        let plaintext = try AES.GCM.open(sealedBox, using: key)
        let payload = try decoder.decode(LocalPasswordVaultPayload.self, from: plaintext)
        return payload.records
    }

    private func writeVaultRecordsToDiskLocked(_ records: [VaultStoredRecord]) throws {
        let key = try loadOrCreateSymmetricKeyLocked()
        let payload = LocalPasswordVaultPayload(version: 1, records: records)
        let plaintext = try encoder.encode(payload)
        guard let combined = try AES.GCM.seal(plaintext, using: key).combined else {
            throw PasswordManagerError.vaultEncryptionFailed
        }
        try writeRestrictedFile(combined, to: vaultFileURL)
    }

    private func writeRestrictedFile(_ data: Data, to targetURL: URL) throws {
        let fm = FileManager.default
        let dirURL = targetURL.deletingLastPathComponent()
        if !fm.fileExists(atPath: dirURL.path) {
            try fm.createDirectory(at: dirURL, withIntermediateDirectories: true)
        }
        let tempURL = dirURL.appendingPathComponent(".\(targetURL.lastPathComponent).tmp.\(UUID().uuidString)")
        try data.write(to: tempURL, options: .atomic)
        chmod(tempURL.path, 0o600)
        if fm.fileExists(atPath: targetURL.path) {
            _ = try fm.replaceItemAt(targetURL, withItemAt: tempURL)
        } else {
            try fm.moveItem(at: tempURL, to: targetURL)
        }
        chmod(targetURL.path, 0o600)
    }

    private func rebuildCachesLocked(from records: [VaultStoredRecord]) {
        var nextByID: [String: VaultStoredRecord] = [:]
        for record in records {
            if let existing = nextByID[record.metadata.id] {
                if record.metadata.updatedAt > existing.metadata.updatedAt {
                    nextByID[record.metadata.id] = record
                }
            } else {
                nextByID[record.metadata.id] = record
            }
        }
        vaultRecordsByID = nextByID

        let summaries = nextByID.values.map {
            SavedPasswordSummary(
                metadata: $0.metadata,
                persistentReference: Data($0.metadata.id.utf8)
            )
        }.sorted {
            if $0.host != $1.host {
                return $0.host.localizedCaseInsensitiveCompare($1.host) == .orderedAscending
            }
            return $0.displayUsername.localizedCaseInsensitiveCompare($1.displayUsername) == .orderedAscending
        }

        cachedEntries = summaries
        domainIndex = Self.buildDomainIndex(from: summaries)
        cachedEmailSuggestionsByScope.removeAll()
        hasLoadedOnce = true
    }

    private func publishEntriesSnapshot(_ snapshot: [SavedPasswordSummary]) {
        if Thread.isMainThread {
            entries = snapshot
            lastErrorMessage = nil
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.entries = snapshot
                self?.lastErrorMessage = nil
            }
        }
    }

    private func recordError(_ error: Error) {
        let message = error.localizedDescription
        if Thread.isMainThread {
            lastErrorMessage = message
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.lastErrorMessage = message
            }
        }
    }

    private static func buildDomainIndex(from entries: [SavedPasswordSummary]) -> [String: [SavedPasswordSummary]] {
        var index: [String: [SavedPasswordSummary]] = [:]
        for entry in entries {
            let entryHost = normalizeHost(entry.host)
            let domain = registrableDomain(for: entryHost)
            let key = domain.isEmpty ? entryHost : domain
            index[key, default: []].append(entry)
        }
        return index
    }

    private func indexedEntries(forDomainKey key: String, containerID: UUID?) -> [SavedPasswordSummary] {
        loadLock.lock()
        let candidates = domainIndex[key] ?? []
        loadLock.unlock()
        guard let containerID else { return candidates }
        return candidates.filter { $0.containerID == containerID }
    }

    private func scopedEntries(for containerID: UUID?, includeLegacyFallback: Bool = false) -> [SavedPasswordSummary] {
        loadLock.lock()
        let snapshot = cachedEntries
        loadLock.unlock()

        guard let containerID else {
            return snapshot
        }

        return snapshot.filter { entry in
            if entry.containerID == containerID {
                return true
            }
            return includeLegacyFallback && entry.containerID == nil
        }
    }

    private func migrateLegacyRecordsIfNeededLocked(_ records: inout [VaultStoredRecord]) -> Bool {
        guard records.contains(where: { $0.metadata.containerID == nil }),
              let destinationContainerID = legacyMigrationContainerID()
        else {
            return false
        }
        var changed = false
        for i in records.indices where records[i].metadata.containerID == nil {
            records[i].metadata.containerID = destinationContainerID
            changed = true
        }
        return changed
    }

    private func legacyMigrationContainerID() -> UUID? {
        guard let modelContainer = SharedSettingsModelContainer.shared
            ?? (try? ModelConfiguration.createLinoContainer(isPrivate: false))
        else {
            return nil
        }
        let context = ModelContext(modelContainer)
        let descriptor = FetchDescriptor<TabContainer>(
            sortBy: [SortDescriptor(\TabContainer.createdAt, order: .forward)]
        )
        return try? context.fetch(descriptor).first?.id
    }

    private func copyToPasteboard(_ value: String, clearingAfter timeout: TimeInterval?) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(value, forType: .string)

        guard let timeout else {
            return
        }

        let expectedChangeCount = pasteboard.changeCount
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) {
            let currentPasteboard = NSPasteboard.general
            guard currentPasteboard.changeCount == expectedChangeCount,
                  currentPasteboard.string(forType: .string) == value
            else {
                return
            }
            currentPasteboard.clearContents()
        }
    }

    private static func isSecureDefaultPort(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https" else {
            return false
        }
        return url.port == nil || url.port == defaultPort(for: "https")
    }

    private static func defaultPort(for scheme: String) -> Int {
        switch scheme {
        case "http":
            return 80
        case "https":
            return 443
        default:
            return -1
        }
    }
}

enum PasswordManagerError: LocalizedError {
    case invalidStoredPassword
    case invalidCredentialOrigin
    case vaultEncryptionFailed
    case keychainStatus(OSStatus)

    var errorDescription: String? {
        switch self {
        case .invalidStoredPassword:
            return "Lino couldn't decode the stored password."
        case .invalidCredentialOrigin:
            return "Lino can only save passwords for web origins."
        case .vaultEncryptionFailed:
            return "Lino couldn't encrypt the local password vault."
        case let .keychainStatus(status):
            if let message = SecCopyErrorMessageString(status, nil) as String? {
                return message
            }
            return "Keychain error \(status)."
        }
    }
}
