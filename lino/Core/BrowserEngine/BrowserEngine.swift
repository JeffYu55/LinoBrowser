import Foundation
@preconcurrency import WebKit

struct BrowserPageConfiguration {
    let userAgent: String?
    let allowsPictureInPicture: Bool
    let allowsJavaScript: Bool
    let allowsJavaScriptWindowsAutomatically: Bool
    let allowsAirPlayForMediaPlayback: Bool
    let allowsInspectableDebugging: Bool
    let allowsBackForwardNavigationGestures: Bool
    let mediaPlaybackRequiresUserAction: Bool
    let scriptMessageNames: [String]
    let userScripts: [BrowserUserScript]
    let privacySettings: SpacePrivacySettings
    let environmentSettings: SpaceEnvironmentSettings
    var disableBackgroundSuspension: Bool = false

    static func linoDefault(
        userScripts: [BrowserUserScript],
        privacySettings: SpacePrivacySettings,
        environmentSettings: SpaceEnvironmentSettings = SpaceEnvironmentSettings(),
        disableBackgroundSuspension: Bool = false
    ) -> BrowserPageConfiguration {
        let effectiveUA = environmentSettings.effectivePreset?.userAgent
            ?? MacDevicePreset.defaultSafariUA
        return BrowserPageConfiguration(
            userAgent: effectiveUA,
            allowsPictureInPicture: true,
            allowsJavaScript: true,
            allowsJavaScriptWindowsAutomatically: true,
            allowsAirPlayForMediaPlayback: true,
            allowsInspectableDebugging: SettingsStore.shared.webInspectorEnabled,
            allowsBackForwardNavigationGestures: true,
            mediaPlaybackRequiresUserAction: false,
            scriptMessageNames: ["listener", "mediaEvent", "themeColor", "networkActivity"],
            userScripts: userScripts,
            privacySettings: privacySettings,
            environmentSettings: environmentSettings,
            disableBackgroundSuspension: disableBackgroundSuspension
        )
    }
}

final class BrowserEngine {
    private struct ProfileKey: Hashable {
        let identifier: UUID
        let isPrivate: Bool
    }

    private struct ProcessPoolKey: Hashable {
        let isPrivate: Bool
        let timeZoneOverride: String
    }

    private struct CachedProfileEntry {
        let profile: BrowserEngineProfile
        var activePageCount: Int
        var lastAccessedAt: CFAbsoluteTime
        var lastBecameIdleAt: CFAbsoluteTime
    }

    static let shared = BrowserEngine()
    static let defaultIdleProfileTTL: TimeInterval = 3 * 60
    static var defaultMaxIdlePersistentProfiles: Int {
        let gb = ProcessInfo.processInfo.physicalMemory / (1024 * 1024 * 1024)
        return gb <= 8 ? 8 : 16
    }
    static var defaultMaxLivePersistentSpaces: Int {
        let gb = ProcessInfo.processInfo.physicalMemory / (1024 * 1024 * 1024)
        if gb <= 8 { return 24 }
        if gb <= 16 { return 36 }
        return 48
    }

    private let profileCacheLock = NSLock()
    private var profileCache: [ProfileKey: CachedProfileEntry] = [:]
    private var pinnedProtectedSpaceIDs: Set<UUID> = []
    var maxIdlePersistentProfiles: Int = BrowserEngine.defaultMaxIdlePersistentProfiles
    private let processPoolLock = NSLock()
    private var timeZoneProcessPools: [ProcessPoolKey: WKProcessPool] = [:]
    private var timeZoneProcessPoolOrder: [ProcessPoolKey] = []
    private static let maxTimeZoneProcessPools = 6
    private var hasPrewarmed = false

    /// Shared across non-private Spaces so WebKit can coalesce GPU / content processes
    /// instead of spawning a fresh helper stack per configuration.
    private let sharedProcessPool: WKProcessPool = BrowserEngine.makeConfiguredProcessPool(timeZone: nil)
    /// Isolated pool for private windows so ephemeral sessions never share workers.
    private let privateProcessPool: WKProcessPool = BrowserEngine.makeConfiguredProcessPool(timeZone: nil)

    static func normalizedTimeZoneOverride(_ timeZone: String?) -> String? {
        guard let tz = timeZone?.trimmingCharacters(in: .whitespacesAndNewlines),
              !tz.isEmpty,
              tz != TimeZone.current.identifier
        else {
            return nil
        }
        return tz
    }

    static let supportsNativeTimeZoneOverride: Bool = {
        guard let configClass = NSClassFromString("_WKProcessPoolConfiguration") as? NSObject.Type else {
            return false
        }
        return configClass.instancesRespond(to: NSSelectorFromString("setTimeZoneOverride:"))
            && WKProcessPool.instancesRespond(to: NSSelectorFromString("_initWithConfiguration:"))
    }()

    func hasNativeTimeZoneOverride(for timeZone: String?) -> Bool {
        Self.supportsNativeTimeZoneOverride && Self.normalizedTimeZoneOverride(timeZone) != nil
    }

    func processPool(isPrivate: Bool, timeZoneOverride: String? = nil) -> WKProcessPool {
        guard let normalizedTZ = Self.normalizedTimeZoneOverride(timeZoneOverride) else {
            return isPrivate ? privateProcessPool : sharedProcessPool
        }
        let key = ProcessPoolKey(isPrivate: isPrivate, timeZoneOverride: normalizedTZ)
        processPoolLock.lock()
        defer { processPoolLock.unlock() }
        if let cached = timeZoneProcessPools[key] {
            if let idx = timeZoneProcessPoolOrder.firstIndex(of: key) {
                timeZoneProcessPoolOrder.remove(at: idx)
            }
            timeZoneProcessPoolOrder.append(key)
            return cached
        }
        if let created = Self.makeTimeZoneProcessPool(timeZone: normalizedTZ) {
            if timeZoneProcessPools.count >= Self.maxTimeZoneProcessPools,
               let evicted = timeZoneProcessPoolOrder.first
            {
                timeZoneProcessPoolOrder.removeFirst()
                timeZoneProcessPools.removeValue(forKey: evicted)
            }
            timeZoneProcessPools[key] = created
            timeZoneProcessPoolOrder.append(key)
            return created
        }
        return isPrivate ? privateProcessPool : sharedProcessPool
    }

    /// Purges cached dead WebContent processes from every active WKProcessPool under memory pressure.
    func clearWebProcessCaches() {
        let selector = NSSelectorFromString("_clearWebProcessCache")
        let clearIfSupported: (WKProcessPool) -> Void = { pool in
            if pool.responds(to: selector) {
                _ = pool.perform(selector)
            }
        }
        clearIfSupported(sharedProcessPool)
        clearIfSupported(privateProcessPool)
        processPoolLock.lock()
        let pools = Array(timeZoneProcessPools.values)
        processPoolLock.unlock()
        for pool in pools {
            clearIfSupported(pool)
        }
    }

    /// Builds a `WKProcessPool` with Safari's process-swapping & aggressive memory-pressure
    /// suspension enabled, process cache disabled so evicted/swapped processes exit promptly,
    /// and an optional native timezone override.
    private static func makeConfiguredProcessPool(timeZone: String?) -> WKProcessPool {
        guard let configClass = NSClassFromString("_WKProcessPoolConfiguration") as? NSObject.Type else {
            return WKProcessPool()
        }
        let poolConfig = configClass.init()
        let setBool: (String, Bool) -> Void = { selectorName, value in
            let sel = NSSelectorFromString(selectorName)
            guard let method = class_getInstanceMethod(configClass, sel) else { return }
            typealias BoolSetter = @convention(c) (AnyObject, Selector, ObjCBool) -> Void
            let fn = unsafeBitCast(method_getImplementation(method), to: BoolSetter.self)
            fn(poolConfig, sel, ObjCBool(value))
        }
        setBool("setSuspendsWebProcessesAggressivelyOnMemoryPressure:", true)
        setBool("setProcessSwapsOnNavigation:", true)
        setBool("setUsesWebProcessCache:", false)
        setBool("setPrewarmsProcessesAutomatically:", true)
        if let timeZone {
            let setTZSel = NSSelectorFromString("setTimeZoneOverride:")
            guard poolConfig.responds(to: setTZSel) else { return WKProcessPool() }
            _ = poolConfig.perform(setTZSel, with: timeZone as NSString)
        }
        let allocSel = NSSelectorFromString("alloc")
        let initCfgSel = NSSelectorFromString("_initWithConfiguration:")
        guard WKProcessPool.responds(to: allocSel),
              let allocated = WKProcessPool.perform(allocSel)?.takeUnretainedValue() as? NSObject,
              allocated.responds(to: initCfgSel),
              let pool = allocated.perform(initCfgSel, with: poolConfig)?.takeRetainedValue() as? WKProcessPool
        else {
            return WKProcessPool()
        }
        return pool
    }

    /// Creates a WKProcessPool with `_WKProcessPoolConfiguration.setTimeZoneOverride:` so even
    /// `ServiceWorkerGlobalScope` (which cannot run WKUserScripts) inherits the Space's timezone natively.
    private static func makeTimeZoneProcessPool(timeZone: String) -> WKProcessPool? {
        guard supportsNativeTimeZoneOverride else { return nil }
        return makeConfiguredProcessPool(timeZone: timeZone)
    }

    @MainActor
    func initializeIfNeeded() {
        // Apple WebKit initializes lazily on demand; nothing required here.
    }

    @MainActor
    func shutdown() {
        profileCacheLock.lock()
        let removedEntries = Array(profileCache.values)
        profileCache.removeAll()
        pinnedProtectedSpaceIDs.removeAll()
        profileCacheLock.unlock()
        _ = removedEntries
        processPoolLock.lock()
        timeZoneProcessPools.removeAll()
        timeZoneProcessPoolOrder.removeAll()
        processPoolLock.unlock()
        hasPrewarmed = false
    }

    func makeProfile(
        identifier: UUID,
        isPrivate: Bool,
        now: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()
    ) -> BrowserEngineProfile {
        let key = ProfileKey(identifier: identifier, isPrivate: isPrivate)
        profileCacheLock.lock()
        if var existing = profileCache[key] {
            existing.lastAccessedAt = now
            profileCache[key] = existing
            let profile = existing.profile
            profileCacheLock.unlock()
            return profile
        }

        let profile = BrowserEngineProfile(identifier: identifier, isPrivate: isPrivate)
        profileCache[key] = CachedProfileEntry(
            profile: profile,
            activePageCount: 0,
            lastAccessedAt: now,
            lastBecameIdleAt: now
        )
        let evicted: [BrowserEngineProfile]
        if !isPrivate {
            evicted = evictOverflowIdlePersistentProfilesLocked(
                maxIdleKeep: maxIdlePersistentProfiles,
                protectedSpaceIDs: pinnedProtectedSpaceIDs,
                excluding: key
            )
        } else {
            evicted = []
        }
        profileCacheLock.unlock()
        _ = evicted
        return profile
    }

    /// Increments the live `BrowserPage` reference count for a Space profile so active,
    /// warm-hidden, deep-frozen, popup, and background Agent pages never lose their profile.
    func retainPage(
        for identifier: UUID,
        isPrivate: Bool,
        now: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()
    ) {
        let key = ProfileKey(identifier: identifier, isPrivate: isPrivate)
        profileCacheLock.lock()
        if var entry = profileCache[key] {
            entry.activePageCount += 1
            entry.lastAccessedAt = now
            profileCache[key] = entry
        }
        profileCacheLock.unlock()
    }

    /// Decrements the live `BrowserPage` reference count and trims overflow idle persistent
    /// profiles beyond `maxIdlePersistentProfiles` so hundreds of unloaded Spaces cannot
    /// exhaust `com.apple.WebKit.Networking` SQLite file descriptors.
    func releasePage(
        for identifier: UUID,
        isPrivate: Bool,
        now: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()
    ) {
        let key = ProfileKey(identifier: identifier, isPrivate: isPrivate)
        var evicted: [BrowserEngineProfile] = []
        profileCacheLock.lock()
        if var entry = profileCache[key] {
            entry.activePageCount = max(0, entry.activePageCount - 1)
            entry.lastAccessedAt = now
            if entry.activePageCount == 0 {
                entry.lastBecameIdleAt = now
            }
            profileCache[key] = entry
            if !isPrivate, entry.activePageCount == 0 {
                evicted = evictOverflowIdlePersistentProfilesLocked(
                    maxIdleKeep: maxIdlePersistentProfiles,
                    protectedSpaceIDs: pinnedProtectedSpaceIDs,
                    excluding: nil
                )
            }
        }
        profileCacheLock.unlock()
        _ = evicted
    }

    /// Updates the thread-safe snapshot of UI-active / download-active Space IDs so background
    /// opportunistic LRU trims never evict an active window's currently selected Space.
    func updateProtectedSpaceIDs(_ spaceIDs: Set<UUID>) {
        profileCacheLock.lock()
        pinnedProtectedSpaceIDs = spaceIDs
        profileCacheLock.unlock()
    }

    func protectedSpaceIDsSnapshot() -> Set<UUID> {
        profileCacheLock.lock()
        let copy = pinnedProtectedSpaceIDs
        profileCacheLock.unlock()
        return copy
    }

    /// Returns all Space IDs that currently have at least one live `BrowserPage`.
    func spaceIDsWithActivePages() -> Set<UUID> {
        profileCacheLock.lock()
        var result: Set<UUID> = []
        for (key, entry) in profileCache where entry.activePageCount > 0 {
            result.insert(key.identifier)
        }
        profileCacheLock.unlock()
        return result
    }

    /// Returns the number of distinct persistent Spaces that currently hold live `BrowserPage`s.
    func activePersistentSpaceCount() -> Int {
        profileCacheLock.lock()
        var count = 0
        for (key, entry) in profileCache where !key.isPrivate && entry.activePageCount > 0 {
            count += 1
        }
        profileCacheLock.unlock()
        return count
    }

    func isProfileCached(identifier: UUID, isPrivate: Bool) -> Bool {
        let key = ProfileKey(identifier: identifier, isPrivate: isPrivate)
        profileCacheLock.lock()
        let exists = profileCache[key] != nil
        profileCacheLock.unlock()
        return exists
    }

    func activePageCount(for identifier: UUID, isPrivate: Bool) -> Int {
        let key = ProfileKey(identifier: identifier, isPrivate: isPrivate)
        profileCacheLock.lock()
        let count = profileCache[key]?.activePageCount ?? 0
        profileCacheLock.unlock()
        return count
    }

    var cachedPersistentProfileCount: Int {
        profileCacheLock.lock()
        var count = 0
        for key in profileCache.keys where !key.isPrivate {
            count += 1
        }
        profileCacheLock.unlock()
        return count
    }

    /// Resets cached proxy state on idle profiles when `SingBoxManager` reclaims an idle
    /// `sing-box` daemon, ensuring the next navigation respawns and re-binds cleanly.
    func notifyIdleProxyStopped(for spaceID: UUID) {
        profileCacheLock.lock()
        let idleProfiles: [BrowserEngineProfile] = [false, true].compactMap { isPrivate in
            let key = ProfileKey(identifier: spaceID, isPrivate: isPrivate)
            guard let entry = profileCache[key], entry.activePageCount == 0 else { return nil }
            return entry.profile
        }
        profileCacheLock.unlock()
        for profile in idleProfiles {
            profile.invalidateAppliedProxyState()
        }
    }

    /// Reclaims idle persistent `BrowserEngineProfile` instances that have zero live `BrowserPage`s
    /// and either exceeded `minIdleSeconds` or exceed `maxIdleKeep` (LRU order).
    /// Ephemeral (`isPrivate == true`) profiles are never auto-evicted here because their
    /// `WKWebsiteDataStore.nonPersistent()` storage lives exclusively in memory.
    @discardableResult
    func reclaimIdleProfiles(
        minIdleSeconds: TimeInterval = BrowserEngine.defaultIdleProfileTTL,
        maxIdleKeep: Int? = nil,
        protectedSpaceIDs: Set<UUID>? = nil,
        now: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()
    ) -> [UUID] {
        let resolvedMaxKeep = max(0, maxIdleKeep ?? maxIdlePersistentProfiles)
        var evictedProfiles: [BrowserEngineProfile] = []
        var evictedSpaceIDs: [UUID] = []

        profileCacheLock.lock()
        let effectiveProtected = protectedSpaceIDs ?? pinnedProtectedSpaceIDs
        var survivingIdle: [(key: ProfileKey, lastAccessedAt: CFAbsoluteTime)] = []

        for (key, entry) in profileCache {
            guard !key.isPrivate,
                  entry.activePageCount == 0,
                  !effectiveProtected.contains(key.identifier)
            else {
                continue
            }
            let lastTouch = max(entry.lastAccessedAt, entry.lastBecameIdleAt)
            if now - lastTouch >= minIdleSeconds {
                if let removed = profileCache.removeValue(forKey: key) {
                    evictedProfiles.append(removed.profile)
                    evictedSpaceIDs.append(key.identifier)
                }
            } else {
                survivingIdle.append((key: key, lastAccessedAt: lastTouch))
            }
        }

        if survivingIdle.count > resolvedMaxKeep {
            survivingIdle.sort { $0.lastAccessedAt < $1.lastAccessedAt }
            let overflow = survivingIdle.count - resolvedMaxKeep
            for item in survivingIdle.prefix(overflow) {
                if let removed = profileCache.removeValue(forKey: item.key) {
                    evictedProfiles.append(removed.profile)
                    evictedSpaceIDs.append(item.key.identifier)
                }
            }
        }
        profileCacheLock.unlock()

        _ = evictedProfiles
        return evictedSpaceIDs
    }

    private func evictOverflowIdlePersistentProfilesLocked(
        maxIdleKeep: Int,
        protectedSpaceIDs: Set<UUID>,
        excluding excludedKey: ProfileKey?
    ) -> [BrowserEngineProfile] {
        var reservedSlots = 0
        if let excludedKey,
           !excludedKey.isPrivate,
           !protectedSpaceIDs.contains(excludedKey.identifier),
           let excludedEntry = profileCache[excludedKey],
           excludedEntry.activePageCount == 0
        {
            reservedSlots = 1
        }
        let remainingBudget = max(0, maxIdleKeep - reservedSlots)
        var candidates: [(key: ProfileKey, lastTouch: CFAbsoluteTime)] = []
        for (key, entry) in profileCache {
            guard !key.isPrivate,
                  key != excludedKey,
                  entry.activePageCount == 0,
                  !protectedSpaceIDs.contains(key.identifier)
            else {
                continue
            }
            candidates.append((key, max(entry.lastAccessedAt, entry.lastBecameIdleAt)))
        }
        guard candidates.count > remainingBudget else { return [] }
        candidates.sort { $0.lastTouch < $1.lastTouch }
        let overflow = candidates.count - remainingBudget
        var evicted: [BrowserEngineProfile] = []
        evicted.reserveCapacity(overflow)
        for candidate in candidates.prefix(overflow) {
            if let removed = profileCache.removeValue(forKey: candidate.key) {
                evicted.append(removed.profile)
            }
        }
        return evicted
    }

    /// Releases a cached Space profile (persistent or private) so its `WKWebsiteDataStore`
    /// and observers do not remain pinned in memory after the Space or window closes.
    func releaseProfile(identifier: UUID, isPrivate: Bool) {
        let key = ProfileKey(identifier: identifier, isPrivate: isPrivate)
        profileCacheLock.lock()
        let removed = profileCache.removeValue(forKey: key)
        profileCacheLock.unlock()
        _ = removed
    }

    /// Releases both persistent and ephemeral profiles for a permanently deleted Space.
    func releaseAllProfiles(for identifier: UUID) {
        profileCacheLock.lock()
        let removedPersistent = profileCache.removeValue(forKey: ProfileKey(identifier: identifier, isPrivate: false))
        let removedPrivate = profileCache.removeValue(forKey: ProfileKey(identifier: identifier, isPrivate: true))
        pinnedProtectedSpaceIDs.remove(identifier)
        profileCacheLock.unlock()
        _ = (removedPersistent, removedPrivate)
    }

    /// Releases the cached ephemeral data store when a private window/space closes.
    func releasePrivateProfile(identifier: UUID) {
        releaseProfile(identifier: identifier, isPrivate: true)
    }

    /// Prewarms the active Space profile and agent script cache once after launch.
    @MainActor
    func prewarmIfNeeded(spaceID: UUID?) {
        guard !hasPrewarmed else { return }
        hasPrewarmed = true
        AgentRuntimeScriptStore.precompile()
        DispatchQueue.global(qos: .utility).async {
            DuckDuckGoAutofillScriptBuilder.prewarm()
        }
        LinoPasskeyAuthenticator.prewarmPlatformAuthenticatorAvailability()
        if let spaceID {
            _ = makeProfile(identifier: spaceID, isPrivate: false)
            AdBlockEngine.shared.prewarm(for: SettingsStore.shared.privacySettings(for: spaceID))
        }
    }

    func makePage(
        profile: BrowserEngineProfile,
        configuration: BrowserPageConfiguration,
        delegate: BrowserPageDelegate?,
        initialURL: URL? = nil,
        initialLiteMode: Bool = false
    ) -> BrowserPage {
        BrowserPage(
            profile: profile,
            configuration: configuration,
            delegate: delegate,
            initialURL: initialURL,
            initialLiteMode: initialLiteMode
        )
    }
}
