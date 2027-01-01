import AppKit
import Combine
import Observation
import SwiftData
import SwiftUI

enum TabType: String, Codable {
    case pinned
    case fav
    case normal
}

struct URLUpdate: Codable {
    let href: String
    let title: String
    let favicon: String?
}

final class TabNavigationState: ObservableObject {
    @Published var isLoading: Bool = false
    @Published var canGoBack: Bool = false
    @Published var canGoForward: Bool = false

    func update(isLoading: Bool, canGoBack: Bool, canGoForward: Bool) {
        if self.isLoading != isLoading { self.isLoading = isLoading }
        if self.canGoBack != canGoBack { self.canGoBack = canGoBack }
        if self.canGoForward != canGoForward { self.canGoForward = canGoForward }
    }
}

final class TabHoverState: ObservableObject {
    @Published var hoveredLinkURL: String?
}

/// Isolated from `Tab` so focusing/blurring webpage inputs never triggers `Tab.objectWillChange`
/// or rebuilds `URLBar` on the input-focus frame.
final class TabPasswordOverlayState: ObservableObject {
    @Published var passwordOverlayState: PasswordAutofillOverlayState?
    @Published var passwordTriggerOverlayState: PasswordAutofillOverlayState?
}

/// Holds truly `weak` transient references outside SwiftData's persistent storage
/// so closed windows never retain `TabManager`, `HistoryManager`, or `DownloadManager`.
private final class TabWeakRefs {
    weak var openerTab: Tab?
    weak var historyManager: HistoryManager?
    weak var downloadManager: DownloadManager?
    weak var tabManager: TabManager?
}

// MARK: - Tab

final class Tab: ObservableObject, Identifiable, PersistentModel, Observable {
    private var _$backingData: any SwiftData.BackingData<Tab> = Tab.createBackingData()
    public var persistentBackingData: any SwiftData.BackingData<Tab> {
        get { _$backingData }
        set { _$backingData = newValue }
    }

    private let _$observationRegistrar = Observation.ObservationRegistrar()

    static var schemaMetadata: [SwiftData.Schema.PropertyMetadata] {
        [
            SwiftData.Schema.PropertyMetadata(name: "id", keypath: \Tab.id, defaultValue: nil, metadata: nil),
            SwiftData.Schema.PropertyMetadata(name: "url", keypath: \Tab.url, defaultValue: nil, metadata: nil),
            SwiftData.Schema.PropertyMetadata(name: "urlString", keypath: \Tab.urlString, defaultValue: nil, metadata: nil),
            SwiftData.Schema.PropertyMetadata(name: "savedURL", keypath: \Tab.savedURL, defaultValue: nil, metadata: nil),
            SwiftData.Schema.PropertyMetadata(name: "title", keypath: \Tab.title, defaultValue: nil, metadata: nil),
            SwiftData.Schema.PropertyMetadata(name: "favicon", keypath: \Tab.favicon, defaultValue: nil, metadata: nil),
            SwiftData.Schema.PropertyMetadata(name: "createdAt", keypath: \Tab.createdAt, defaultValue: nil, metadata: nil),
            SwiftData.Schema.PropertyMetadata(name: "lastAccessedAt", keypath: \Tab.lastAccessedAt, defaultValue: nil, metadata: nil),
            SwiftData.Schema.PropertyMetadata(name: "type", keypath: \Tab.type, defaultValue: nil, metadata: nil),
            SwiftData.Schema.PropertyMetadata(name: "order", keypath: \Tab.order, defaultValue: nil, metadata: nil),
            SwiftData.Schema.PropertyMetadata(name: "faviconLocalFile", keypath: \Tab.faviconLocalFile, defaultValue: nil, metadata: nil),
            SwiftData.Schema.PropertyMetadata(name: "backgroundColorHex", keypath: \Tab.backgroundColorHex, defaultValue: "", metadata: nil),
            SwiftData.Schema.PropertyMetadata(
                name: "container",
                keypath: \Tab.container,
                defaultValue: nil,
                metadata: SwiftData.Schema.Relationship(inverse: \TabContainer.tabs)
            )
        ]
    }

    required init(backingData: any SwiftData.BackingData<Tab>) {
        _$backingData = backingData
    }

    var id: UUID {
        get {
            _$observationRegistrar.access(self, keyPath: \.id)
            return getValue(forKey: \.id)
        }
        set {
            _$observationRegistrar.withMutation(of: self, keyPath: \.id) {
                setValue(forKey: \.id, to: newValue)
            }
        }
    }

    var url: URL {
        get {
            _$observationRegistrar.access(self, keyPath: \.url)
            return getValue(forKey: \.url)
        }
        set {
            _$observationRegistrar.withMutation(of: self, keyPath: \.url) {
                setValue(forKey: \.url, to: newValue)
            }
        }
    }

    var urlString: String {
        get {
            _$observationRegistrar.access(self, keyPath: \.urlString)
            return getValue(forKey: \.urlString)
        }
        set {
            _$observationRegistrar.withMutation(of: self, keyPath: \.urlString) {
                setValue(forKey: \.urlString, to: newValue)
            }
        }
    }

    var savedURL: URL? {
        get {
            _$observationRegistrar.access(self, keyPath: \.savedURL)
            return getValue(forKey: \.savedURL)
        }
        set {
            _$observationRegistrar.withMutation(of: self, keyPath: \.savedURL) {
                setValue(forKey: \.savedURL, to: newValue)
            }
        }
    }

    var title: String {
        get {
            _$observationRegistrar.access(self, keyPath: \.title)
            return getValue(forKey: \.title)
        }
        set {
            _$observationRegistrar.withMutation(of: self, keyPath: \.title) {
                setValue(forKey: \.title, to: newValue)
            }
        }
    }

    var favicon: URL? {
        get {
            _$observationRegistrar.access(self, keyPath: \.favicon)
            return getValue(forKey: \.favicon)
        }
        set {
            _$observationRegistrar.withMutation(of: self, keyPath: \.favicon) {
                setValue(forKey: \.favicon, to: newValue)
            }
        }
    }

    var createdAt: Date {
        get {
            _$observationRegistrar.access(self, keyPath: \.createdAt)
            return getValue(forKey: \.createdAt)
        }
        set {
            _$observationRegistrar.withMutation(of: self, keyPath: \.createdAt) {
                setValue(forKey: \.createdAt, to: newValue)
            }
        }
    }

    var lastAccessedAt: Date? {
        get {
            _$observationRegistrar.access(self, keyPath: \.lastAccessedAt)
            return getValue(forKey: \.lastAccessedAt)
        }
        set {
            _$observationRegistrar.withMutation(of: self, keyPath: \.lastAccessedAt) {
                setValue(forKey: \.lastAccessedAt, to: newValue)
            }
        }
    }

    var type: TabType {
        get {
            _$observationRegistrar.access(self, keyPath: \.type)
            return getValue(forKey: \.type)
        }
        set {
            _$observationRegistrar.withMutation(of: self, keyPath: \.type) {
                setValue(forKey: \.type, to: newValue)
            }
        }
    }

    var order: Int {
        get {
            _$observationRegistrar.access(self, keyPath: \.order)
            return getValue(forKey: \.order)
        }
        set {
            _$observationRegistrar.withMutation(of: self, keyPath: \.order) {
                setValue(forKey: \.order, to: newValue)
            }
        }
    }

    var faviconLocalFile: URL? {
        get {
            _$observationRegistrar.access(self, keyPath: \.faviconLocalFile)
            return getValue(forKey: \.faviconLocalFile)
        }
        set {
            _$observationRegistrar.withMutation(of: self, keyPath: \.faviconLocalFile) {
                setValue(forKey: \.faviconLocalFile, to: newValue)
            }
        }
    }

    var backgroundColorHex: String {
        get {
            _$observationRegistrar.access(self, keyPath: \.backgroundColorHex)
            return getValue(forKey: \.backgroundColorHex)
        }
        set {
            _$observationRegistrar.withMutation(of: self, keyPath: \.backgroundColorHex) {
                setValue(forKey: \.backgroundColorHex, to: newValue)
            }
        }
    }

    /// Deterministic sidebar order: higher `order` first, then newer `createdAt`, then stable `id`.
    static func sidebarSortOrder(_ lhs: Tab, _ rhs: Tab) -> Bool {
        if lhs.order != rhs.order { return lhs.order > rhs.order }
        if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
        return lhs.id.uuidString < rhs.id.uuidString
    }

    private let weakRefs = TabWeakRefs()
    var isPlayingMedia: Bool = false
    var isPopupTab: Bool = false
    var openerTab: Tab? {
        get { weakRefs.openerTab }
        set { weakRefs.openerTab = newValue }
    }
    var isLoading: Bool = false
    @Published var backgroundColor: Color = Color(nsColor: .windowBackgroundColor)
    private(set) var isDarkBackgroundColor: Bool = false
    var historyManager: HistoryManager? {
        get { weakRefs.historyManager }
        set { weakRefs.historyManager = newValue }
    }
    var downloadManager: DownloadManager? {
        get { weakRefs.downloadManager }
        set { weakRefs.downloadManager = newValue }
    }
    var tabManager: TabManager? {
        get { weakRefs.tabManager }
        set { weakRefs.tabManager = newValue }
    }
    /// Strongly retains live `Tab` instances while they hold a live `BrowserPage` so SwiftData's
    /// weak uniquing table never deallocates a background Space's active tab after `modelContext.save()`.
    @MainActor private static var retainedLiveTabs: [UUID: Tab] = [:]

    var browserPage: BrowserPage?
    var pageDelegate: TabBrowserPageDelegate?
    var isWebViewReady: Bool {
        get { _isWebViewReady }
        set {
            if _isWebViewReady != newValue {
                _isWebViewReady = newValue
            }
        }
    }
    var isFrozen: Bool {
        browserPage?.isFrozenOrSuspending ?? false
    }
    @Published private var _isWebViewReady: Bool = false
    var webViewReadyPublisher: AnyPublisher<Bool, Never> {
        $_isWebViewReady.removeDuplicates().eraseToAnyPublisher()
    }
    var loadingProgress: Double = 10.0
    @Published var colorUpdated = false
    var maybeIsActive = false
    @Published var hasNavigationError: Bool = false
    @Published var navigationError: Error?
    @Published var failedURL: URL?
    private var pendingRetryURL: URL?
    private var activeReloadRequestGeneration: UInt64?
    let hoverState = TabHoverState()
    var hoveredLinkURL: String? {
        get { hoverState.hoveredLinkURL }
        set {
            if hoverState.hoveredLinkURL != newValue {
                hoverState.hoveredLinkURL = newValue
            }
        }
    }
    var isPrivate: Bool = false
    var isAgentControlled: Bool = false
    var isAgentLiteMode: Bool = false
    var agentViewportSize: CGSize?
    private var headerColorWorkItem: DispatchWorkItem?
    private var lastFaviconDomain: String?
    private var lastRequestedFaviconURL: URL?
    var faviconVersion: Int = 0
    var savedInteractionState: Any?
    var navigationState = TabNavigationState()
    var passwordCoordinator: PasswordAutofillCoordinator?
    let passwordOverlayModel = TabPasswordOverlayState()
    var passwordOverlayState: PasswordAutofillOverlayState? {
        get { passwordOverlayModel.passwordOverlayState }
        set {
            if passwordOverlayModel.passwordOverlayState != newValue {
                passwordOverlayModel.passwordOverlayState = newValue
            }
        }
    }
    var passwordTriggerOverlayState: PasswordAutofillOverlayState? {
        get { passwordOverlayModel.passwordTriggerOverlayState }
        set {
            if passwordOverlayModel.passwordTriggerOverlayState != newValue {
                passwordOverlayModel.passwordTriggerOverlayState = newValue
            }
        }
    }
    @Published var pendingPasswordSave: PendingPasswordSaveState?
    @Published var isPasswordSavePopoverPresented: Bool = false
    @Published var pendingUserscriptInstall: PendingUserscriptInstallState?
    @Published var isUserscriptInstallPopoverPresented: Bool = false
    @Published var pageZoom: CGFloat = 1.0
    @Published var userscriptMenuCommands: [UserscriptMenuCommand] = []
    private var lastAppliedZoomHost: String?

    var container: TabContainer {
        get {
            _$observationRegistrar.access(self, keyPath: \.container)
            return getValue(forKey: \.container)
        }
        set {
            _$observationRegistrar.withMutation(of: self, keyPath: \.container) {
                setValue(forKey: \.container, to: newValue)
            }
        }
    }

    /// Whether this tab is considered alive (recently accessed)
    var isAlive: Bool {
        guard let lastAccessed = lastAccessedAt else { return false }
        let timeout = SettingsStore.shared.tabAliveTimeout
        return Date().timeIntervalSince(lastAccessed) < timeout
    }

    init(
        id: UUID = UUID(),
        url: URL,
        title: String,
        favicon: URL? = nil,
        container: TabContainer,
        type: TabType = .normal,
        isPlayingMedia: Bool = false,
        order: Int,
        historyManager: HistoryManager? = nil,
        downloadManager: DownloadManager? = nil,
        tabManager: TabManager? = nil,
        isPrivate: Bool
    ) {
        let nowDate = Date()
        _$backingData.setValue(forKey: \.id, to: id)
        _$backingData.setValue(forKey: \.url, to: url)
        _$backingData.setValue(forKey: \.urlString, to: url.absoluteString)
        _$backingData.setValue(forKey: \.savedURL, to: nil as URL?)
        _$backingData.setValue(forKey: \.faviconLocalFile, to: nil as URL?)
        _$backingData.setValue(forKey: \.backgroundColorHex, to: "")
        _$backingData.setValue(forKey: \.title, to: title)
        _$backingData.setValue(forKey: \.favicon, to: favicon)
        _$backingData.setValue(forKey: \.createdAt, to: nowDate)
        _$backingData.setValue(forKey: \.lastAccessedAt, to: nowDate as Date?)
        _$backingData.setValue(forKey: \.type, to: type)
        self.isPlayingMedia = isPlayingMedia
        _$backingData.setValue(forKey: \.container, to: container)
        _$backingData.setValue(forKey: \.order, to: order)
        self.historyManager = historyManager
        self.downloadManager = downloadManager
        self.tabManager = tabManager
        self.isPrivate = isPrivate
        self.passwordCoordinator = PasswordAutofillCoordinator(tab: self)
        self.isWebViewReady = false
    }

    var hasCustomBackgroundColor: Bool {
        colorUpdated || !backgroundColorHex.isEmpty
    }

    private static func computeIsDarkColor(_ color: Color) -> Bool {
        let nsColor = NSColor(color)
        if let srgb = nsColor.usingColorSpace(.sRGB) {
            let luminance = 0.299 * srgb.redComponent + 0.587 * srgb.greenComponent + 0.114 * srgb.blueComponent
            return luminance < 0.5
        }
        return false
    }

    func syncBackgroundColorFromHex() {
        if backgroundColorHex.isEmpty {
            let defaultColor = Color(nsColor: .windowBackgroundColor)
            backgroundColor = defaultColor
            isDarkBackgroundColor = Self.computeIsDarkColor(defaultColor)
        } else {
            let parsed = Color(hex: backgroundColorHex)
            backgroundColor = parsed
            isDarkBackgroundColor = Self.computeIsDarkColor(parsed)
        }
    }

    /// Call this whenever the color is set
    func updateBackgroundColor(_ color: Color) {
        let nextHex = color.toHex() ?? ""
        if colorUpdated && nextHex == backgroundColorHex {
            return
        }
        backgroundColor = color
        isDarkBackgroundColor = Self.computeIsDarkColor(color)
        if backgroundColorHex != nextHex {
            backgroundColorHex = nextHex
        }
    }

    func updateURL(_ newURL: URL) {
        let nextString = newURL.absoluteString
        if url == newURL && urlString == nextString {
            return
        }
        let oldKey = FaviconService.cacheKey(for: url)
        let newKey = FaviconService.cacheKey(for: newURL)
        if url != newURL {
            url = newURL
        }
        if urlString != nextString {
            urlString = nextString
        }
        if oldKey != newKey {
            lastRequestedFaviconURL = nil
            lastFaviconDomain = nil
            if isPrivate || container.isEphemeral {
                faviconLocalFile = nil
            } else {
                faviconLocalFile = FaviconService.shared.cachedFaviconFileURL(for: newURL)
            }
            if let currentFavicon = favicon, FaviconService.isLikelyDirectIconURL(currentFavicon) {
                favicon = newURL.host.flatMap { FaviconService.shared.faviconURL(for: $0) }
            }
        }
    }

    func setFavicon(preferredURL: URL? = nil, allowNetworkFetch: Bool = true) {
        guard let host = self.url.host,
              let cacheKey = FaviconService.cacheKey(for: self.url)
        else { return }

        let domain = FaviconService.normalizedDomain(from: host)
        let domainChanged = lastFaviconDomain != cacheKey
        // `favicon` becomes the post-redirect URL after a fetch, so also compare against what we last requested;
        // otherwise every title/URL update re-downloads a redirecting icon.
        let hasNewPreferredIcon = preferredURL != nil && preferredURL != self.favicon
            && preferredURL != lastRequestedFaviconURL

        // Fast path: same host with a known fresh local icon — skip SettingsStore & FileManager entirely.
        var knownLocalFileStale: Bool?
        if !domainChanged, !hasNewPreferredIcon, let localFile = faviconLocalFile {
            let stale = FaviconService.shared.isSavedFaviconStale(at: localFile)
            if !stale {
                return
            }
            knownLocalFileStale = true
        }

        let effectivePrivate = isPrivate || container.isEphemeral
            || SettingsStore.shared.environmentSettings(for: container.id).isEphemeral

        let faviconDir = FileManager.default.faviconDirectory
        let saveURL = FaviconService.faviconSaveURL(forDomain: cacheKey, in: faviconDir)
        let filename = saveURL.lastPathComponent
        let isKnownOnDisk = !effectivePrivate
            && FaviconService.shared.isSavedFaviconKnownOnDisk(filename: filename, in: faviconDir)
        let isStaleOnDisk: Bool
        if isKnownOnDisk {
            if let knownLocalFileStale, saveURL == faviconLocalFile {
                isStaleOnDisk = knownLocalFileStale
            } else {
                isStaleOnDisk = FaviconService.shared.isSavedFaviconStale(at: saveURL)
            }
        } else {
            isStaleOnDisk = false
        }

        if !domainChanged, faviconLocalFile != nil, !hasNewPreferredIcon, !isStaleOnDisk {
            return
        }
        lastFaviconDomain = cacheKey

        // Preserve an already-known direct icon URL for the same host/port while a fetch is still in flight.
        let existingDirectIcon: URL? = (!domainChanged && self.favicon.map(FaviconService.isLikelyDirectIconURL) == true)
            ? self.favicon
            : nil
        guard let faviconURL = preferredURL ?? existingDirectIcon ?? FaviconService.shared.faviconURL(for: domain) else {
            return
        }
        if self.favicon != faviconURL {
            self.favicon = faviconURL
        }

        // Never persist favicons from Private or Ephemeral spaces to the shared disk cache
        if effectivePrivate {
            if self.faviconLocalFile != nil {
                self.faviconLocalFile = nil
            }
            return
        }

        if isKnownOnDisk {
            if self.faviconLocalFile != saveURL {
                LocalFavIconCache.clearMissing(saveURL)
                self.faviconLocalFile = saveURL
            }
            if !hasNewPreferredIcon, !isStaleOnDisk {
                return
            }
        } else if domainChanged, self.faviconLocalFile != nil {
            // Immediately drop the previous host's cached icon so we never display a stale icon from another site.
            self.faviconLocalFile = nil
        }

        guard allowNetworkFetch else { return }

        lastRequestedFaviconURL = faviconURL
        let pageURL = self.url
        let envSettings = SettingsStore.shared.environmentSettings(for: container.id)
        let proxyPort: Int? = envSettings.proxyBinding.requiresSingBox
            ? SingBoxManager.shared.runningPortIfMatching(for: container.id, binding: envSettings.proxyBinding)
            : nil

        FaviconService.shared
            .downloadAndSaveFavicon(
                for: domain,
                pageURL: pageURL,
                faviconURL: faviconURL,
                to: saveURL,
                isPrivate: false,
                socks5Port: proxyPort,
                forceRefresh: isStaleOnDisk
            ) { [weak self] sourceURL, success in
                if success {
                    DispatchQueue.main.async { [weak self] in
                        LocalFavIconCache.notifyUpdated(saveURL)
                        guard let self,
                              FaviconService.cacheKey(for: self.url) == cacheKey
                        else { return }
                        if self.faviconLocalFile != saveURL {
                            self.faviconLocalFile = saveURL
                        }
                        if let sourceURL, self.favicon != sourceURL {
                            self.favicon = sourceURL
                        }
                        self.faviconVersion &+= 1
                    }
                }
            }
    }

    func switchSections(from: Tab, to: Tab) {
        from.type = to.type
        switch to.type {
        case .pinned, .fav:
            from.savedURL = from.url
        case .normal:
            from.savedURL = nil
        }
    }

    func updateHeaderColor(delay: TimeInterval = 0.25) {
        if isAgentControlled, !maybeIsActive {
            return
        }
        headerColorWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            guard let self, let page = self.browserPage else { return }
            self.pageDelegate?.takeSnapshotAfterLoad(page)
        }
        headerColorWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
    }

    func updateHistory() {
        let effectivePrivate = isPrivate || container.isEphemeral
            || SettingsStore.shared.environmentSettings(for: container.id).isEphemeral
        guard !effectivePrivate else { return }
        if let historyManager = self.historyManager {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                historyManager.record(
                    title: self.title,
                    url: self.url,
                    faviconURL: self.favicon,
                    faviconLocalFile: self.faviconLocalFile,
                    container: self.container
                )
            }
        }
    }

    func maintainSnapShots() {
        if !self.colorUpdated, self.maybeIsActive, self.browserPage?.isLoading == false {
            self.updateHeaderColor(delay: 0.25)
        }
    }

    func setupBrowserPageDelegate(for page: BrowserPage) {
        let delegate = TabBrowserPageDelegate()
        delegate.tab = self
        delegate.mediaController = tabManager?.mediaController
        delegate.passwordCoordinator = passwordCoordinator
        page.delegate = delegate
        pageDelegate = delegate
    }

    func goForward() {
        lastAccessedAt = Date()
        pendingRetryURL = nil
        activeReloadRequestGeneration = nil
        if hasNavigationError {
            clearNavigationError()
        }
        browserPage?.goForward()
        updateHeaderColor()
    }

    func goBack() {
        lastAccessedAt = Date()
        pendingRetryURL = nil
        activeReloadRequestGeneration = nil
        if canDismissErrorToPreviousPage, let committedURL = browserPage?.currentURL {
            clearNavigationError()
            updateURL(committedURL)
            updateHeaderColor()
            return
        }
        if hasNavigationError {
            clearNavigationError()
        }
        browserPage?.goBack()
        updateHeaderColor()
    }

    func restoreTransientState(
        historyManager: HistoryManager,
        downloadManager: DownloadManager,
        tabManager: TabManager,
        isPrivate: Bool,
        initialLiteMode: Bool = false,
        deferInitialLoad: Bool = false
    ) {
        // Avoid double initialization
        if browserPage != nil { return }

        if passwordCoordinator == nil {
            passwordCoordinator = PasswordAutofillCoordinator(tab: self)
        }

        let engine = BrowserEngine.shared
        let envSettings = SettingsStore.shared.environmentSettings(for: container.id)
        let effectivePrivate = isPrivate || container.isEphemeral || envSettings.isEphemeral
        self.isPrivate = effectivePrivate
        let profile = engine.makeProfile(
            identifier: container.id,
            isPrivate: effectivePrivate
        )
        let privacySettings = SettingsStore.shared.privacySettings(for: container.id)
        let privacyScripts = envSettings.isIsolationEnabled
            ? []
            : BrowserPrivacyService.privacyScripts(for: privacySettings)
        let nativeTZ = engine.hasNativeTimeZoneOverride(for: envSettings.effectiveTimezone)
        let userScripts = LinoBrowserScripts.userScripts()
            + privacyScripts
            + BrowserEnvironmentScriptBuilder.userScripts(
                for: envSettings,
                fingerprintSeed: profile.fingerprintSeed,
                nativeTimeZoneApplied: nativeTZ
            )
        let restoredState = (!deferInitialLoad && type == .normal) ? savedInteractionState : nil
        savedInteractionState = nil
        let targetURL: URL? = (deferInitialLoad || restoredState != nil)
            ? nil
            : ((self.type != .normal ? self.savedURL : nil) ?? self.url)
        let page = engine.makePage(
            profile: profile,
            configuration: BrowserPageConfiguration.linoDefault(
                userScripts: userScripts,
                privacySettings: privacySettings,
                environmentSettings: envSettings,
                disableBackgroundSuspension: isAgentControlled
            ),
            delegate: nil,
            initialURL: targetURL,
            initialLiteMode: initialLiteMode
        )
        page.registerWithWebExtensionManager(tabID: id)
        isAgentLiteMode = initialLiteMode
        if isAgentControlled {
            page.ensureAgentRuntimeInstalled()
        }
        browserPage = page
        MainActor.assumeIsolated {
            Self.retainedLiveTabs[id] = self
        }

        self.historyManager = historyManager
        self.downloadManager = downloadManager
        self.tabManager = tabManager
        self.isWebViewReady = false
        self.setupBrowserPageDelegate(for: page)
        if let restoredState {
            page.interactionState = restoredState
        }
        self.applySavedZoomForCurrentURL(force: true)
        self.syncBackgroundColorFromHex()
        self.isWebViewReady = true
    }

    func attachExistingBrowserPage(
        _ page: BrowserPage,
        historyManager: HistoryManager,
        downloadManager: DownloadManager,
        tabManager: TabManager,
        isPrivate: Bool
    ) {
        if browserPage != nil { return }

        if passwordCoordinator == nil {
            passwordCoordinator = PasswordAutofillCoordinator(tab: self)
        }

        self.isPrivate = isPrivate
        self.browserPage = page
        MainActor.assumeIsolated {
            Self.retainedLiveTabs[id] = self
        }
        self.historyManager = historyManager
        self.downloadManager = downloadManager
        self.tabManager = tabManager
        self.setupBrowserPageDelegate(for: page)
        self.applySavedZoomForCurrentURL(force: true)
        self.syncBackgroundColorFromHex()
        self.isWebViewReady = true
    }

    // MARK: - Page Zoom

    func setPageZoom(_ zoom: CGFloat, persistForHost: Bool = true) {
        let clamped = BrowserPage.clampPageZoom(zoom)
        if abs(pageZoom - clamped) > 0.001 {
            pageZoom = clamped
        }
        browserPage?.setPageZoom(clamped)
        if persistForHost, !isPrivate {
            SettingsStore.shared.setSiteZoomLevel(clamped, for: browserPage?.currentURL ?? url)
        }
    }

    func zoomIn() {
        let current = browserPage?.pageZoom ?? pageZoom
        setPageZoom(BrowserPage.nextZoomIn(from: current))
    }

    func zoomOut() {
        let current = browserPage?.pageZoom ?? pageZoom
        setPageZoom(BrowserPage.nextZoomOut(from: current))
    }

    func resetPageZoom() {
        setPageZoom(1.0)
    }

    func applySavedZoomForCurrentURL(force: Bool = false) {
        let activeURL = browserPage?.currentURL ?? url
        let host = PasswordManagerService.normalizedHost(from: activeURL)
        guard force || host != lastAppliedZoomHost else { return }
        lastAppliedZoomHost = host

        let savedZoom: CGFloat = isPrivate ? 1.0 : SettingsStore.shared.siteZoomLevel(for: activeURL)
        if abs(pageZoom - savedZoom) > 0.001 {
            pageZoom = savedZoom
        }
        browserPage?.setPageZoom(savedZoom)
    }

    func stopMedia(completed: @escaping () -> Void) {
        guard let page = browserPage else {
            completed()
            return
        }

        var didFinish = false
        let finalize: () -> Void = { [weak self] in
            guard !didFinish else { return }
            didFinish = true
            let view = page.contentView
            if let host = view.superview as? BrowserPageHostView {
                host.detach(contentView: view)
            }
            page.teardown()
            if self?.browserPage === page {
                self?.browserPage = nil
                self?.pageDelegate = nil
            }
            completed()
        }

        // Skip CDP/JS roundtrip on tabs not playing media (avoids attaching DevTools to closing
        // OAuth popups and eliminates up to 300ms teardown stalls).
        guard isPlayingMedia else {
            finalize()
            return
        }

        // Guarantee teardown even if the WebContent process is hung or unresponsive
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: finalize)

        let js = """
        document.querySelectorAll('video, audio').forEach(el => {
            try {
                el.pause();
                el.src = '';
                el.load();
            } catch (e) {}
        });
        """
        page.evaluateJavaScript(js) { _, _ in
            page.closeMediaPresentations {
                DispatchQueue.main.async(execute: finalize)
            }
        }
    }

    func loadURL(_ urlString: String) {
        lastAccessedAt = Date()
        pendingRetryURL = nil
        activeReloadRequestGeneration = nil
        let input = urlString.trimmingCharacters(in: .whitespacesAndNewlines)

        // 1) Try to construct a direct URL (has scheme or valid domain+TLD/IP)
        if let directURL = constructURL(from: input) {
            browserPage?.load(URLRequest(url: directURL))
            return
        }

        // 1b) Hand off explicit external app URL schemes (e.g. googlegemini://, vscode://, slack://)
        if let candidateURL = URL(string: input),
           BrowserPage.isExternalAppURL(candidateURL),
           BrowserPage.openExternalURLIfHandled(candidateURL)
        {
            return
        }

        // 2) Otherwise, treat as a search query using the selected search engine
        let searchEngineService = SearchEngineService.shared
        if let engine = searchEngineService.getDefaultSearchEngine(for: self.container.id),
           let searchURL = searchEngineService.createSearchURL(for: engine, query: input)
        {
            browserPage?.load(URLRequest(url: searchURL))
            return
        }

        // 3) Fallback to Google if for some reason engine lookup fails
        if let fallbackURL = URL(string: "https://www.google.com/search?ie=UTF-8&oe=UTF-8&q="
            + (input.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")
        ) {
            browserPage?.load(URLRequest(url: fallbackURL))
        }
    }

    static let maxSavedInteractionStateBytes = 2 * 1024 * 1024

    /// Drops oversized serialized WebKit interactionState blobs so UI-process RAM stays bounded.
    static func boundedInteractionState(_ state: Any?, maxBytes: Int = maxSavedInteractionStateBytes) -> Any? {
        guard let state else { return nil }
        if let data = state as? Data, data.count > maxBytes {
            return nil
        }
        if let nsData = state as? NSData, nsData.length > maxBytes {
            return nil
        }
        return state
    }

    func destroyWebView(preserveInteractionState: Bool = true) {
        headerColorWorkItem?.cancel()
        headerColorWorkItem = nil
        // Only normal tabs restore `savedInteractionState`; skip pinning unused blobs on fav/pinned tabs.
        savedInteractionState = (preserveInteractionState && type == .normal)
            ? Self.boundedInteractionState(browserPage?.interactionState)
            : nil
        if let view = browserPage?.contentView, let host = view.superview as? BrowserPageHostView {
            host.detach(contentView: view)
        }
        browserPage?.teardown()
        browserPage = nil
        pageDelegate = nil
        pendingRetryURL = nil
        activeReloadRequestGeneration = nil
        isWebViewReady = false
        isLoading = false
        navigationState.update(isLoading: false, canGoBack: false, canGoForward: false)
        hoveredLinkURL = nil
        let tabID = id
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                Self.retainedLiveTabs.removeValue(forKey: tabID)
            }
        } else {
            DispatchQueue.main.async {
                Self.retainedLiveTabs.removeValue(forKey: tabID)
            }
        }
        DispatchQueue.main.async {
            AgentActivityTracker.shared.handleTabWebViewDestroyed(tabID: tabID)
        }
    }

    func setNavigationError(_ error: Error, for url: URL?) {
        DispatchQueue.main.async {
            self.hasNavigationError = true
            self.navigationError = error
            self.failedURL = url
            self.navigationState.update(
                isLoading: self.isLoading,
                canGoBack: self.canGoBack,
                canGoForward: self.canGoForward
            )
        }
    }

    func clearNavigationError() {
        let clear = {
            guard self.hasNavigationError || self.navigationError != nil || self.failedURL != nil || self.pendingRetryURL != nil else {
                return
            }
            self.hasNavigationError = false
            self.navigationError = nil
            self.failedURL = nil
            self.pendingRetryURL = nil
            self.navigationState.update(
                isLoading: self.isLoading,
                canGoBack: self.canGoBack,
                canGoForward: self.canGoForward
            )
        }
        if Thread.isMainThread {
            clear()
        } else {
            DispatchQueue.main.async(execute: clear)
        }
    }

    func retryNavigation() {
        guard hasNavigationError else { return }
        reload()
    }

    func continueToInsecureSite() {
        let url = failedURL ?? self.url
        guard let host = url.host else { return }
        pendingRetryURL = nil
        activeReloadRequestGeneration = nil
        browserPage?.bypassSSL(for: host)
        clearNavigationError()
        browserPage?.load(URLRequest(url: url))
    }

    var canDismissErrorToPreviousPage: Bool {
        guard hasNavigationError, let current = browserPage?.currentURL else {
            return false
        }
        return current != failedURL
    }

    var canGoBack: Bool {
        canDismissErrorToPreviousPage || (browserPage?.canGoBack ?? false)
    }

    var canGoForward: Bool {
        browserPage?.canGoForward ?? false
    }

    var currentPageURL: URL? {
        browserPage?.currentURL
    }

    var pageWindow: NSWindow? {
        browserPage?.window
    }

    func reload() {
        reload { page, isRetry, completion in
            let envSettings = SettingsStore.shared.environmentSettings(for: self.container.id)
            let savedProxies = SettingsStore.shared.savedProxies
            if envSettings.proxyBinding.requiresSingBox,
               isRetry || SingBoxManager.shared.runningPortIfMatching(
                   for: self.container.id,
                   binding: envSettings.proxyBinding,
                   savedProxies: savedProxies
               ) == nil
            {
                page.reapplyEnvironmentProxy(envSettings, savedProxies: savedProxies) {
                    DispatchQueue.main.async(execute: completion)
                }
            } else {
                completion()
            }
        }
    }

    /// Separates asynchronous proxy setup from the navigation it permits.
    func reload(prepareProxy: (BrowserPage, Bool, @escaping () -> Void) -> Void) {
        lastAccessedAt = Date()
        savedInteractionState = nil
        if browserPage == nil, let tabManager, let historyManager, let downloadManager {
            restoreTransientState(
                historyManager: historyManager,
                downloadManager: downloadManager,
                tabManager: tabManager,
                isPrivate: isPrivate
            )
            return
        }
        guard let page = browserPage else { return }
        let retryTarget: URL? = if hasNavigationError {
            failedURL ?? url
        } else if let pendingRetryURL {
            pendingRetryURL
        } else if page.currentURL == nil {
            url
        } else {
            nil
        }
        if hasNavigationError {
            clearNavigationError()
        }
        pendingRetryURL = retryTarget
        isLoading = true
        loadingProgress = 10.0
        navigationState.update(isLoading: true, canGoBack: canGoBack, canGoForward: canGoForward)

        let navigationGeneration = page.navigationGeneration
        let requestGeneration = page.beginNavigationRequest()
        activeReloadRequestGeneration = requestGeneration
        let performReload: () -> Void = { [weak self, weak page] in
            guard let self, let page, self.browserPage === page else { return }
            guard page.navigationGeneration == navigationGeneration,
                  page.navigationRequestGeneration == requestGeneration
            else {
                if self.activeReloadRequestGeneration == requestGeneration {
                    self.activeReloadRequestGeneration = nil
                    self.pendingRetryURL = nil
                    if !page.isLoading, self.isLoading {
                        self.isLoading = false
                        self.navigationState.update(
                            isLoading: false,
                            canGoBack: self.canGoBack,
                            canGoForward: self.canGoForward
                        )
                    }
                }
                return
            }
            self.activeReloadRequestGeneration = nil
            self.pendingRetryURL = nil
            if let retryTarget {
                page.load(URLRequest(url: retryTarget, cachePolicy: .reloadIgnoringLocalCacheData))
            } else {
                page.reload()
            }
        }

        prepareProxy(page, retryTarget != nil, performReload)
    }

    func refreshBrowserPageForPrivacySettings(reloadAfterApplying: Bool = false) {
        guard isWebViewReady,
              let page = browserPage,
              let historyManager,
              let downloadManager,
              let tabManager
        else {
            return
        }

        let envSettings = SettingsStore.shared.environmentSettings(for: container.id)
        let privacySettings = SettingsStore.shared.privacySettings(for: container.id)
        let effectivePrivate = isPrivate || container.isEphemeral || envSettings.isEphemeral

        // Recreate WebView whenever ephemeral/private storage mode changes, or when an explicit
        // reload-triggering settings update changes the native process-pool timezone override.
        // Passive background GeoIP / AdBlock refreshes (`reloadAfterApplying == false`) must never
        // destroy a live WebView and wipe out in-progress page or agent interactions.
        let desiredTimeZoneOverride = BrowserEngine.normalizedTimeZoneOverride(envSettings.effectiveTimezone)
        if effectivePrivate != page.isPrivate || (reloadAfterApplying && desiredTimeZoneOverride != page.processTimeZoneOverride) {
            self.isPrivate = effectivePrivate
            destroyWebView()
            restoreTransientState(
                historyManager: historyManager,
                downloadManager: downloadManager,
                tabManager: tabManager,
                isPrivate: effectivePrivate
            )
            if isAgentControlled, !maybeIsActive, let rebuilt = browserPage {
                MainActor.assumeIsolated {
                    rebuilt.setBackgroundSuspensionDisabled(true)
                    rebuilt.ensureOffscreenViewportIfNeeded(size: agentViewportSize ?? CGSize(width: 1280, height: 800))
                    AgentNativeInputService.shared.ensureBackgroundHosted(rebuilt)
                }
            }
            return
        }

        let profile = BrowserEngine.shared.makeProfile(
            identifier: container.id,
            isPrivate: effectivePrivate
        )
        let privacyScripts = envSettings.isIsolationEnabled
            ? []
            : BrowserPrivacyService.privacyScripts(for: privacySettings)
        let nativeTZ = desiredTimeZoneOverride == page.processTimeZoneOverride
            && BrowserEngine.shared.hasNativeTimeZoneOverride(for: envSettings.effectiveTimezone)
        let userScripts = LinoBrowserScripts.userScripts()
            + privacyScripts
            + BrowserEnvironmentScriptBuilder.userScripts(
                for: envSettings,
                fingerprintSeed: profile.fingerprintSeed,
                nativeTimeZoneApplied: nativeTZ
            )
        let effectiveUA = envSettings.effectivePreset?.userAgent ?? MacDevicePreset.defaultSafariUA

        page.applyUpdatedConfiguration(
            profile: profile,
            userScripts: userScripts,
            environmentSettings: envSettings,
            userAgent: effectiveUA
        ) { [weak self] in
            guard reloadAfterApplying, let self else { return }
            self.reload()
        }
    }

    func evaluateJavaScript(_ script: String, completion: ((Any?, Error?) -> Void)? = nil) {
        browserPage?.evaluateJavaScript(script, completion: completion)
    }

    func takeSnapshot(
        configuration: BrowserSnapshotConfiguration,
        completion: @escaping (NSImage?, Error?) -> Void
    ) {
        browserPage?.takeSnapshot(configuration: configuration, completion: completion)
    }

    func invokeUserscriptMenuCommand(_ command: UserscriptMenuCommand) {
        browserPage?.invokeUserscriptMenuCommand(scriptID: command.scriptID, commandID: command.commandID)
    }
}

extension FileManager {
    private static let cachedFaviconDirectory: URL = {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
            .appendingPathComponent("Favicons")
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }()

    var faviconDirectory: URL {
        Self.cachedFaviconDirectory
    }
}

extension NSColor {
    convenience init?(hex: String) {
        let hex = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: hex).scanHexInt64(&int)

        // swiftlint:disable:next identifier_name
        let r, g, b, a: Double
        switch hex.count {
        case 6:
            r = Double((int >> 16) & 0xFF) / 255
            g = Double((int >> 8) & 0xFF) / 255
            b = Double(int & 0xFF) / 255
            a = 1.0
        case 8:
            r = Double((int >> 24) & 0xFF) / 255
            g = Double((int >> 16) & 0xFF) / 255
            b = Double((int >> 8) & 0xFF) / 255
            a = Double(int & 0xFF) / 255
        default:
            return nil
        }

        self.init(calibratedRed: CGFloat(r), green: CGFloat(g), blue: CGFloat(b), alpha: CGFloat(a))
    }

    func toHex() -> String? {
        guard let color = usingColorSpace(.deviceRGB) else { return nil }
        // swiftlint:disable:next identifier_name
        let r = Int(color.redComponent * 255)
        // swiftlint:disable:next identifier_name
        let g = Int(color.greenComponent * 255)
        // swiftlint:disable:next identifier_name
        let b = Int(color.blueComponent * 255)
        // swiftlint:disable:next identifier_name
        let a = Int(color.alphaComponent * 255)

        return a < 255
            ? String(format: "#%02X%02X%02X%02X", r, g, b, a)
            : String(format: "#%02X%02X%02X", r, g, b)
    }
}
