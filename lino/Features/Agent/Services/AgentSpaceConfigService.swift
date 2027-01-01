import Foundation

/// Handles hot Space creation, deletion, full parameter configuration, and Proxy node management
/// over the Agent UDS RPC bridge — applying every change live in-process without restarting Lino.
@MainActor
enum AgentSpaceConfigService {
    // MARK: - Space Inspection

    static func spaceDetailPayload(
        for container: TabContainer,
        tabManager: TabManager
    ) -> [String: Any] {
        let settings = SettingsStore.shared
        let env = settings.environmentSettings(for: container.id)
        let privacy = settings.privacySettings(for: container.id)
        let isActive = tabManager.activeContainer?.id == container.id
        let preset = MacDevicePreset.preset(withId: env.devicePresetId)

        let proxyDict = serializeProxyBinding(
            env.proxyBinding,
            customNodes: settings.customProxyNodes,
            savedProxies: settings.savedProxies
        )

        let timezoneModeStr: String
        let timezoneCustom: String
        switch env.timezoneMode {
        case .followProxy:
            timezoneModeStr = "follow-proxy"
            timezoneCustom = ""
        case .system:
            timezoneModeStr = "system"
            timezoneCustom = ""
        case .custom(let tz):
            timezoneModeStr = "custom"
            timezoneCustom = tz
        }

        let languageModeStr: String
        let languageCustom: [String]
        switch env.languageMode {
        case .followTimezone:
            languageModeStr = "match-ip"
            languageCustom = []
        case .system:
            languageModeStr = "system"
            languageCustom = []
        case .custom(let langs):
            languageModeStr = "custom"
            languageCustom = langs
        }

        let startupURLs: [[String: Any]] = env.startupURLs.map { item in
            [
                "id": item.id.uuidString,
                "url": item.urlString,
                "enabled": item.isEnabled
            ]
        }

        let envDict: [String: Any] = [
            "isolation": env.isIsolationEnabled,
            "device": env.devicePresetId,
            "device_name": preset?.displayName ?? env.devicePresetId,
            "ephemeral": env.isEphemeral,
            "proxy": proxyDict,
            "timezone_mode": timezoneModeStr,
            "timezone": timezoneCustom,
            "effective_timezone": env.effectiveTimezone ?? "",
            "language_mode": languageModeStr,
            "languages": languageCustom,
            "effective_languages": env.effectiveLanguages ?? [],
            "font_isolation": env.fontIsolationEnabled,
            "webrtc_block": env.preventWebRTCLeak,
            "startup_urls": startupURLs,
            "resolved_proxy_timezone": env.resolvedProxyTimezone ?? "",
            "resolved_proxy_country_code": env.resolvedProxyCountryCode ?? ""
        ]

        let privacyDict: [String: Any] = [
            "block_trackers": privacy.blockThirdPartyTrackers,
            "block_fingerprinting": privacy.blockFingerprinting,
            "cookies": cookiesPolicySlug(privacy.cookiesPolicy),
            "cookies_raw": privacy.cookiesPolicy.rawValue,
            "adblock": privacy.adBlock.enabled,
            "adblock_regional": privacy.adBlock.blockRegional,
            "adblock_annoyances": privacy.adBlock.blockAnnoyances,
            "adblock_advanced": privacy.adBlock.advancedBlocking,
            "adblock_allowed_domains": privacy.adBlock.allowedDomains
        ]

        let defaultsDict: [String: Any] = [
            "default_search": settings.defaultSearchEngineId(for: container.id) ?? "",
            "default_ai": settings.defaultAIEngineId(for: container.id) ?? "",
            "auto_clear": autoClearSlug(settings.autoClearTabsAfter(for: container.id)),
            "auto_clear_raw": settings.autoClearTabsAfter(for: container.id).rawValue,
            "show_in_private_mode": settings.showInPrivateMode(for: container.id)
        ]

        let spaceGroup = SpaceGroupStore.shared.group(for: container.id)
        return [
            "id": container.id.uuidString,
            "name": container.name,
            "emoji": container.emoji,
            "group": spaceGroup?.name ?? "",
            "group_id": spaceGroup?.id.uuidString ?? "",
            "tabs": container.tabs.count,
            "active": isActive,
            "ephemeral": container.isEphemeral,
            "defaults": defaultsDict,
            "environment": envDict,
            "privacy": privacyDict
        ]
    }

    static func formatSpaceDetailText(for container: TabContainer, tabManager: TabManager) -> String {
        let settings = SettingsStore.shared
        let env = settings.environmentSettings(for: container.id)
        let privacy = settings.privacySettings(for: container.id)
        let proxyName = env.proxyBinding.resolvedDisplayName(
            customNodes: settings.customProxyNodes,
            savedProxies: settings.savedProxies
        )
        let deviceLabel = MacDevicePreset.preset(withId: env.devicePresetId)?.displayName ?? env.devicePresetId
        let groupLabel = SpaceGroupStore.shared.group(for: container.id)?.name ?? "ungrouped"
        let lines: [String] = [
            "Space: \(container.emoji) \(container.name) (id=\(container.id.uuidString))",
            "  group=\(groupLabel) | ephemeral=\(container.isEphemeral) | tabs=\(container.tabs.count) | active=\(tabManager.activeContainer?.id == container.id)",
            "  defaults: search=\(settings.defaultSearchEngineId(for: container.id) ?? "global") | ai=\(settings.defaultAIEngineId(for: container.id) ?? "global") | auto_clear=\(settings.autoClearTabsAfter(for: container.id).rawValue) | show_in_private=\(settings.showInPrivateMode(for: container.id))",
            "  environment: isolation=\(env.isIsolationEnabled) | device=\(env.devicePresetId) (\(deviceLabel)) | proxy=\(proxyName)",
            "  locale: timezone=\(env.timezoneMode.displayLabel) (effective=\(env.effectiveTimezone ?? "system")) | language=\(env.languageMode.displayLabel) (effective=\((env.effectiveLanguages ?? []).joined(separator: ",")))",
            "  hardening: font_isolation=\(env.fontIsolationEnabled) | webrtc_block=\(env.preventWebRTCLeak) | startup_urls=\(env.startupURLs.map(\.urlString).joined(separator: ", "))",
            "  privacy: trackers=\(privacy.blockThirdPartyTrackers) | fingerprinting=\(privacy.blockFingerprinting) | cookies=\(privacy.cookiesPolicy.rawValue)",
            "  adblock: enabled=\(privacy.adBlock.enabled) | regional=\(privacy.adBlock.blockRegional) | annoyances=\(privacy.adBlock.blockAnnoyances) | advanced=\(privacy.adBlock.advancedBlocking) | allowed=\(privacy.adBlock.allowedDomains.joined(separator: ","))"
        ]
        return lines.joined(separator: "\n")
    }

    // MARK: - Hot Space Config Application

    /// Applies any subset of Space identity, default, environment, proxy, and privacy parameters
    /// to `container` and immediately triggers Lino's in-process hot-reload hooks.
    @discardableResult
    static func applyConfiguration(
        params: [String: Any],
        to container: TabContainer,
        tabManager: TabManager,
        isNewSpace: Bool = false
    ) throws -> [String] {
        let settings = SettingsStore.shared
        var changedFields: [String] = []
        var modelMutated = false

        // 1. Identity (name, emoji, ephemeral)
        if !isNewSpace {
            if let rawName = stringParam(params, keys: ["new_name", "name"]), !rawName.isEmpty, rawName != container.name {
                container.name = rawName
                modelMutated = true
                changedFields.append("name")
            }
            if let rawEmoji = stringParam(params, keys: ["emoji"]), !rawEmoji.isEmpty, rawEmoji != container.emoji {
                container.emoji = rawEmoji
                modelMutated = true
                changedFields.append("emoji")
            }
        }

        // 2. Per-space Defaults
        if let rawSearch = rawOptionalStringParam(params, keys: ["default_search", "defaultSearch"]) {
            let normalized = rawSearch.trimmingCharacters(in: .whitespacesAndNewlines)
            let value: String? = (normalized.isEmpty || normalized.lowercased() == "global" || normalized.lowercased() == "default") ? nil : normalized
            settings.setDefaultSearchEngineId(value, for: container.id)
            changedFields.append("default_search")
        }
        if let rawAI = rawOptionalStringParam(params, keys: ["default_ai", "defaultAI"]) {
            let normalized = rawAI.trimmingCharacters(in: .whitespacesAndNewlines)
            let value: String? = (normalized.isEmpty || normalized.lowercased() == "global" || normalized.lowercased() == "default") ? nil : normalized
            settings.setDefaultAIEngineId(value, for: container.id)
            changedFields.append("default_ai")
        }
        if let rawAutoClear = stringParam(params, keys: ["auto_clear", "autoClear", "auto_clear_tabs_after"]) {
            let parsed = try parseAutoClear(rawAutoClear)
            settings.setAutoClearTabsAfter(parsed, for: container.id)
            changedFields.append("auto_clear")
        }
        if let showPrivate = boolParam(params, keys: ["show_in_private_mode", "showInPrivateMode"]) {
            settings.setShowInPrivateMode(showPrivate, for: container.id)
            changedFields.append("show_in_private_mode")
        }
        if let rawGroup = rawOptionalStringParam(params, keys: ["group", "group_name", "group_id", "space_group"]) {
            let trimmed = rawGroup.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.lowercased() == "none" || trimmed.lowercased() == "ungrouped" {
                SpaceGroupStore.shared.assignSpace(container.id, to: nil)
            } else if let gid = UUID(uuidString: trimmed),
                      SpaceGroupStore.shared.group(withID: gid) != nil
            {
                SpaceGroupStore.shared.assignSpace(container.id, to: gid)
            } else {
                let group = SpaceGroupStore.shared.findOrCreateGroup(name: trimmed)
                SpaceGroupStore.shared.assignSpace(container.id, to: group.id)
            }
            changedFields.append("group")
        }

        // 3. SpaceEnvironmentSettings
        var env = settings.environmentSettings(for: container.id)
        let originalEnv = env
        let explicitIsolation = boolParam(params, keys: ["isolation", "is_isolation_enabled", "isIsolationEnabled"])

        if let eph = boolParam(params, keys: ["ephemeral", "is_ephemeral", "isEphemeral"]) {
            if container.isEphemeral != eph {
                container.isEphemeral = eph
                modelMutated = true
                changedFields.append("ephemeral")
            }
            if env.isEphemeral != eph {
                env.isEphemeral = eph
            }
        }

        if let rawDevice = stringParam(params, keys: ["device", "device_preset", "devicePresetId"]) {
            let preset = try resolveDevicePreset(rawDevice)
            env.devicePresetId = preset.id
            if explicitIsolation == nil {
                env.isIsolationEnabled = true
            }
            changedFields.append("device")
        }

        if let explicitIsolation {
            env.isIsolationEnabled = explicitIsolation
            changedFields.append("isolation")
        }

        if let rawProxy = stringParam(params, keys: ["proxy", "proxy_binding"]) {
            let defaultKind = ManualProxyConfiguration.Kind(
                rawValue: (stringParam(params, keys: ["proxy_protocol"]) ?? "socks5").lowercased()
            ) ?? .socks5
            let proxyName = stringParam(params, keys: ["proxy_name"])
            let binding = try resolveOrCreateProxyBinding(
                spec: rawProxy,
                preferredName: proxyName,
                defaultKind: defaultKind
            )
            if env.proxyBinding != binding {
                env.proxyBinding = binding
                env.resolvedProxyTimezone = nil
                env.resolvedProxyCountryCode = nil
            }
            changedFields.append("proxy")
        }

        if let rawTimezone = stringParam(params, keys: ["timezone", "timezone_mode"]) {
            let tzMode = try parseTimezoneMode(rawTimezone)
            if env.timezoneMode != tzMode {
                env.timezoneMode = tzMode
                if case .followProxy = tzMode {
                    env.resolvedProxyTimezone = nil
                }
            }
            changedFields.append("timezone")
        }

        if let rawLangArray = params["languages"] as? [String] ?? params["language"] as? [String] {
            let cleaned = rawLangArray.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            env.languageMode = cleaned.isEmpty ? .followTimezone : .custom(cleaned)
            changedFields.append("language")
        } else if let rawLang = stringParam(params, keys: ["language", "language_mode", "languages"]) {
            let langMode = try parseLanguageMode(rawLang)
            if env.languageMode != langMode {
                env.languageMode = langMode
                if case .followTimezone = langMode {
                    env.resolvedProxyCountryCode = nil
                }
            }
            changedFields.append("language")
        }

        if let fontIso = boolParam(params, keys: ["font_isolation", "fontIsolationEnabled"]) {
            env.fontIsolationEnabled = fontIso
            changedFields.append("font_isolation")
        }

        if let webrtc = boolParam(params, keys: ["webrtc_block", "prevent_webrtc_leak", "preventWebRTCLeak"]) {
            env.preventWebRTCLeak = webrtc
            changedFields.append("webrtc_block")
        }

        if let startupRaw = params["startup_urls"] ?? params["startupURLs"] {
            env.startupURLs = try parseStartupURLs(startupRaw)
            changedFields.append("startup_urls")
        }

        if env != originalEnv {
            settings.applyEnvironmentSettings(env, for: container.id)
        } else if isNewSpace, env.needsGeoIPResolution {
            settings.resolveProxyTimezoneIfNeeded(for: container.id, reloadTabs: false)
        }

        // 4. SpacePrivacySettings
        var privacy = settings.privacySettings(for: container.id)
        let originalPrivacy = privacy

        if let v = boolParam(params, keys: ["block_trackers", "blockThirdPartyTrackers"]) {
            privacy.blockThirdPartyTrackers = v
            changedFields.append("block_trackers")
        }
        if let v = boolParam(params, keys: ["block_fingerprinting", "blockFingerprinting"]) {
            privacy.blockFingerprinting = v
            changedFields.append("block_fingerprinting")
        }
        if let rawCookies = stringParam(params, keys: ["cookies", "cookies_policy", "cookiesPolicy"]) {
            privacy.cookiesPolicy = try parseCookiesPolicy(rawCookies)
            changedFields.append("cookies")
        }
        if let v = boolParam(params, keys: ["adblock", "ad_blocking", "adBlocking"]) {
            privacy.adBlock.enabled = v
            changedFields.append("adblock")
        }
        if let v = boolParam(params, keys: ["adblock_regional", "blockRegional"]) {
            privacy.adBlock.blockRegional = v
            changedFields.append("adblock_regional")
        }
        if let v = boolParam(params, keys: ["adblock_annoyances", "blockAnnoyances"]) {
            privacy.adBlock.blockAnnoyances = v
            changedFields.append("adblock_annoyances")
        }
        if let v = boolParam(params, keys: ["adblock_advanced", "advancedBlocking"]) {
            privacy.adBlock.advancedBlocking = v
            changedFields.append("adblock_advanced")
        }
        if let rawDomains = params["adblock_allowed_domains"] ?? params["allowedDomains"] {
            let domains = parseStringList(rawDomains)
            privacy.adBlock.allowedDomains = SpaceAdBlockSettings.normalizedDomains(domains)
            changedFields.append("adblock_allowed_domains")
        }
        if let allowDomain = stringParam(params, keys: ["adblock_allow_domain"]) {
            privacy.adBlock.setDomainAllowed(true, host: allowDomain)
            changedFields.append("adblock_allowed_domains")
        }
        if let disallowDomain = stringParam(params, keys: ["adblock_disallow_domain"]) {
            privacy.adBlock.setDomainAllowed(false, host: disallowDomain)
            changedFields.append("adblock_allowed_domains")
        }

        if privacy != originalPrivacy {
            let reloadTabs = boolParam(params, keys: ["reload_tabs"]) ?? !isNewSpace
            settings.setPrivacySettings(privacy, for: container.id)
            settings.notifySpacePrivacySettingsChanged(for: container.id, reloadTabs: reloadTabs)
        }

        if modelMutated {
            try? tabManager.modelContext.save()
            tabManager.refreshOrderedContainers(broadcast: !tabManager.isPrivateWindow, forcePublish: true)
            tabManager.objectWillChange.send()
        }

        return changedFields
    }

    // MARK: - Space Clear Data

    static func clearSpaceData(
        container: TabContainer,
        params: [String: Any],
        tabManager: TabManager
    ) async -> [String] {
        let explicitCache = boolParam(params, keys: ["cache"])
        let explicitCookies = boolParam(params, keys: ["cookies"])
        let explicitHistory = boolParam(params, keys: ["history"])
        let allDefault = (explicitCache == nil && explicitCookies == nil && explicitHistory == nil)

        var cleared: [String] = []
        if explicitCache == true || allDefault {
            await withCheckedContinuation { cont in
                PrivacyService.clearCache(container) { cont.resume() }
            }
            cleared.append("cache")
        }
        if explicitCookies == true || allDefault {
            await withCheckedContinuation { cont in
                PrivacyService.clearCookies(container) { cont.resume() }
            }
            cleared.append("cookies")
        }
        if explicitHistory == true || allDefault {
            _ = await HistoryManager.clearHistory(
                for: container.id,
                modelContainer: tabManager.modelContainer
            )
            cleared.append("history")
        }
        return cleared
    }

    // MARK: - Proxy Management RPCs

    static func listProxiesPayload() -> [String: Any] {
        let settings = SettingsStore.shared
        let customNodes = settings.customProxyNodes.map(serializeProxyNode)
        let savedChains: [[String: Any]] = settings.savedProxies.map { profile in
            [
                "id": profile.id.uuidString,
                "name": profile.name,
                "primary": serializeProxyNode(profile.primaryNode),
                "has_pre_hop": profile.preHop != nil
            ]
        }
        let subscriptions: [[String: Any]] = settings.proxySubscriptions.map { sub in
            [
                "id": sub.id.uuidString,
                "name": sub.name,
                "source_url": sub.sourceURL,
                "node_count": sub.nodes.count,
                "nodes": sub.nodes.map(serializeProxyNode)
            ]
        }

        var lines: [String] = []
        if !customNodes.isEmpty {
            lines.append("Custom Nodes (\(settings.customProxyNodes.count)):")
            for node in settings.customProxyNodes {
                lines.append("  [\(node.protocolBadge)] \(node.name) | \(node.endpointSummary) | id=\(node.id.uuidString)")
            }
        }
        if !savedChains.isEmpty {
            lines.append("Saved Chains (\(settings.savedProxies.count)):")
            for chain in settings.savedProxies {
                lines.append("  [Chain] \(chain.name) | primary=\(chain.primaryNode.endpointSummary) | id=\(chain.id.uuidString)")
            }
        }
        if !subscriptions.isEmpty {
            lines.append("Subscriptions (\(settings.proxySubscriptions.count)):")
            for sub in settings.proxySubscriptions {
                lines.append("  \(sub.name) (\(sub.nodes.count) nodes)")
            }
        }
        if lines.isEmpty {
            lines.append("(no custom proxy nodes or subscriptions configured)")
        }

        return [
            "custom_nodes": customNodes,
            "saved_chains": savedChains,
            "subscriptions": subscriptions,
            "text": lines.joined(separator: "\n")
        ]
    }

    static func addProxyNode(params: [String: Any]) throws -> [String: Any] {
        guard let spec = stringParam(params, keys: ["spec", "url", "proxy"]), !spec.isEmpty else {
            throw AgentError(code: .invalidParams, message: "Missing proxy 'spec' parameter.")
        }
        let defaultKind = ManualProxyConfiguration.Kind(
            rawValue: (stringParam(params, keys: ["protocol"]) ?? "socks5").lowercased()
        ) ?? .socks5
        let preferredName = stringParam(params, keys: ["name"])
        let parsed = ProxySubscriptionParser.parseBulkText(spec, defaultManualKind: defaultKind)
        guard var node = parsed.nodes.first else {
            throw AgentError(code: .invalidParams, message: "Could not parse proxy specification: \(spec)")
        }
        if let preferredName, !preferredName.isEmpty {
            node.name = preferredName
        }

        let stored = upsertCustomProxyNode(node)
        return [
            "node": serializeProxyNode(stored),
            "text": "Saved proxy node [\(stored.protocolBadge)] \(stored.name) (\(stored.endpointSummary), id=\(stored.id.uuidString))"
        ]
    }

    static func removeProxyNode(params: [String: Any]) throws -> [String: Any] {
        guard let query = stringParam(params, keys: ["proxy", "id", "name"]), !query.isEmpty else {
            throw AgentError(code: .invalidParams, message: "Missing 'proxy' (id or name) parameter.")
        }
        let settings = SettingsStore.shared
        let uuid = UUID(uuidString: query)
        if let idx = settings.customProxyNodes.firstIndex(where: {
            (uuid != nil && $0.id == uuid) || $0.name.caseInsensitiveCompare(query) == .orderedSame
        }) {
            let removed = settings.customProxyNodes.remove(at: idx)
            return [
                "removed_id": removed.id.uuidString,
                "text": "Removed proxy node \(removed.name) (\(removed.id.uuidString))"
            ]
        }
        if let idx = settings.savedProxies.firstIndex(where: {
            (uuid != nil && $0.id == uuid) || $0.name.caseInsensitiveCompare(query) == .orderedSame
        }) {
            let removed = settings.savedProxies.remove(at: idx)
            return [
                "removed_id": removed.id.uuidString,
                "text": "Removed saved proxy chain \(removed.name) (\(removed.id.uuidString))"
            ]
        }
        throw AgentError(code: .invalidParams, message: "Proxy node or chain '\(query)' not found.")
    }

    static func testProxy(params: [String: Any]) async throws -> [String: Any] {
        let spec = stringParam(params, keys: ["proxy", "spec", "url"]) ?? "system"
        let defaultKind = ManualProxyConfiguration.Kind(
            rawValue: (stringParam(params, keys: ["protocol"]) ?? "socks5").lowercased()
        ) ?? .socks5
        let binding = try resolveProxyBindingWithoutSaving(spec: spec, defaultKind: defaultKind)
        let settings = SettingsStore.shared
        let result = await SingBoxManager.shared.testConnection(
            for: binding,
            customNodes: settings.customProxyNodes,
            savedProxies: settings.savedProxies
        )
        guard let result else {
            throw AgentError(code: .executionFailed, message: "Proxy connection test failed for '\(spec)'.")
        }
        return [
            "exit_ip": result.exitIP,
            "country_code": result.countryCode ?? "",
            "timezone": result.timezone ?? "",
            "latency_ms": result.latencyMs,
            "text": "Proxy OK: ip=\(result.exitIP) | country=\(result.countryCode ?? "?") | tz=\(result.timezone ?? "?") | latency=\(result.latencyMs)ms"
        ]
    }

    static func presetsPayload() -> [String: Any] {
        let items: [[String: Any]] = MacDevicePreset.allPresets.map { p in
            [
                "id": p.id,
                "name": p.displayName,
                "category": p.category.rawValue,
                "resolution": p.resolutionLabel,
                "cores": p.hardwareConcurrency,
                "memory_gb": p.deviceMemory
            ]
        }
        let lines = MacDevicePreset.allPresets.map { p in
            "\(p.id) | \(p.displayName) | \(p.resolutionLabel) | \(p.hardwareConcurrency)c/\(p.deviceMemory)GB"
        }
        return [
            "presets": items,
            "text": lines.joined(separator: "\n")
        ]
    }

    // MARK: - Parsers & Resolvers

    private static func resolveDevicePreset(_ raw: String) throws -> MacDevicePreset {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.lowercased() == "random" {
            return MacDevicePreset.allPresets.randomElement() ?? MacDevicePreset.allPresets[0]
        }
        if let exact = MacDevicePreset.preset(withId: trimmed) {
            return exact
        }
        if let byName = MacDevicePreset.allPresets.first(where: {
            $0.displayName.caseInsensitiveCompare(trimmed) == .orderedSame
                || $0.id.caseInsensitiveCompare(trimmed) == .orderedSame
        }) {
            return byName
        }
        throw AgentError(
            code: .invalidParams,
            message: "Unknown device preset '\(trimmed)'. Run `space presets` to list valid IDs or use 'random'."
        )
    }

    private static func resolveOrCreateProxyBinding(
        spec raw: String,
        preferredName: String?,
        defaultKind: ManualProxyConfiguration.Kind
    ) throws -> SpaceProxyBinding {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        if lower == "system" { return .system }
        if lower == "direct" { return .direct(bypassSystemProxy: false) }
        if lower == "direct-bypass" || lower == "direct_bypass" || lower == "direct-tun" {
            return .direct(bypassSystemProxy: true)
        }

        let settings = SettingsStore.shared

        if lower.hasPrefix("chain:") {
            let query = String(trimmed.dropFirst("chain:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
            let uuid = UUID(uuidString: query)
            if let chain = settings.savedProxies.first(where: {
                (uuid != nil && $0.id == uuid) || $0.name.caseInsensitiveCompare(query) == .orderedSame
            }) {
                return .savedProxy(chain.id)
            }
            throw AgentError(code: .invalidParams, message: "Saved proxy chain '\(query)' not found.")
        }

        // Match existing custom node by UUID or exact name
        let uuid = UUID(uuidString: trimmed)
        if let existing = settings.customProxyNodes.first(where: {
            (uuid != nil && $0.id == uuid) || $0.name.caseInsensitiveCompare(trimmed) == .orderedSame
        }) {
            return .customNode(existing.id)
        }

        // Match existing subscription node by UUID or exact name
        for sub in settings.proxySubscriptions {
            if let subNode = sub.nodes.first(where: {
                (uuid != nil && $0.id == uuid) || $0.name.caseInsensitiveCompare(trimmed) == .orderedSame
            }) {
                return .node(subNode)
            }
        }

        // Parse link / host:port:user:pass / sing-box JSON and upsert into customProxyNodes
        let parsed = ProxySubscriptionParser.parseBulkText(trimmed, defaultManualKind: defaultKind)
        guard var node = parsed.nodes.first else {
            throw AgentError(
                code: .invalidParams,
                message: "Invalid proxy spec '\(trimmed)'. Use system, direct, direct-bypass, chain:<name|id>, an existing node name/id, or a proxy URL/host:port:user:pass."
            )
        }
        if let preferredName, !preferredName.isEmpty {
            node.name = preferredName
        }
        let stored = upsertCustomProxyNode(node)
        return .customNode(stored.id)
    }

    private static func resolveProxyBindingWithoutSaving(
        spec raw: String,
        defaultKind: ManualProxyConfiguration.Kind
    ) throws -> SpaceProxyBinding {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        if lower == "system" { return .system }
        if lower == "direct" { return .direct(bypassSystemProxy: false) }
        if lower == "direct-bypass" || lower == "direct_bypass" || lower == "direct-tun" {
            return .direct(bypassSystemProxy: true)
        }
        let settings = SettingsStore.shared
        let uuid = UUID(uuidString: trimmed)
        if lower.hasPrefix("chain:") {
            let query = String(trimmed.dropFirst("chain:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
            let cid = UUID(uuidString: query)
            if let chain = settings.savedProxies.first(where: {
                (cid != nil && $0.id == cid) || $0.name.caseInsensitiveCompare(query) == .orderedSame
            }) {
                return .savedProxy(chain.id)
            }
        }
        if let existing = settings.customProxyNodes.first(where: {
            (uuid != nil && $0.id == uuid) || $0.name.caseInsensitiveCompare(trimmed) == .orderedSame
        }) {
            return .customNode(existing.id)
        }
        for sub in settings.proxySubscriptions {
            if let subNode = sub.nodes.first(where: {
                (uuid != nil && $0.id == uuid) || $0.name.caseInsensitiveCompare(trimmed) == .orderedSame
            }) {
                return .node(subNode)
            }
        }
        let parsed = ProxySubscriptionParser.parseBulkText(trimmed, defaultManualKind: defaultKind)
        guard let node = parsed.nodes.first else {
            throw AgentError(code: .invalidParams, message: "Invalid proxy spec '\(trimmed)'.")
        }
        return .node(node)
    }

    private static func upsertCustomProxyNode(_ node: ProxyNode) -> ProxyNode {
        let settings = SettingsStore.shared
        if let existing = settings.customProxyNodes.first(where: {
            $0.protocolType == node.protocolType
                && $0.server == node.server
                && $0.port == node.port
                && ($0.username ?? "") == (node.username ?? "")
                && ($0.password ?? "") == (node.password ?? "")
                && ($0.uuid ?? "") == (node.uuid ?? "")
                && ($0.rawOutboundJSON ?? "") == (node.rawOutboundJSON ?? "")
        }) {
            return existing
        }
        var nodes = settings.customProxyNodes
        nodes.append(node)
        settings.customProxyNodes = nodes
        return node
    }

    private static func parseTimezoneMode(_ raw: String) throws -> TimezoneMode {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        switch trimmed.lowercased() {
        case "follow-proxy", "follow_proxy", "followproxy", "proxy", "auto":
            return .followProxy
        case "system", "default":
            return .system
        default:
            guard TimeZone(identifier: trimmed) != nil else {
                throw AgentError(
                    code: .invalidParams,
                    message: "Invalid timezone '\(trimmed)'. Use 'follow-proxy', 'system', or a valid IANA timezone (e.g. 'Europe/Paris')."
                )
            }
            return .custom(trimmed)
        }
    }

    private static func parseLanguageMode(_ raw: String) throws -> LanguageMode {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        switch trimmed.lowercased() {
        case "match-ip", "match_ip", "follow-timezone", "follow_timezone", "followtimezone", "auto":
            return .followTimezone
        case "system", "default":
            return .system
        default:
            let langs = trimmed
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            guard !langs.isEmpty else {
                throw AgentError(code: .invalidParams, message: "Invalid language value '\(trimmed)'.")
            }
            return .custom(langs)
        }
    }

    private static func parseCookiesPolicy(_ raw: String) throws -> CookiesPolicy {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let exact = CookiesPolicy(rawValue: trimmed) {
            return exact
        }
        switch trimmed.lowercased().replacingOccurrences(of: "_", with: "-") {
        case "allow-all", "allow", "all":
            return .allowAll
        case "block-third-party", "third-party", "3p":
            return .blockThirdParty
        case "block-all", "block", "none":
            return .blockAll
        default:
            throw AgentError(
                code: .invalidParams,
                message: "Invalid cookies policy '\(trimmed)'. Expected: allow-all, block-third-party, or block-all."
            )
        }
    }

    private static func parseAutoClear(_ raw: String) throws -> AutoClearTabsAfter {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let exact = AutoClearTabsAfter(rawValue: trimmed) {
            return exact
        }
        switch trimmed.lowercased().replacingOccurrences(of: "_", with: "-") {
        case "never", "off", "none", "0":
            return .never
        case "1h", "1-hour", "1hour", "hour":
            return .oneHour
        case "1d", "1-day", "1day", "day":
            return .oneDay
        case "1w", "1-week", "1week", "week":
            return .oneWeek
        default:
            throw AgentError(
                code: .invalidParams,
                message: "Invalid auto_clear value '\(trimmed)'. Expected: never, 1h, 1d, or 1w."
            )
        }
    }

    private static func parseStartupURLs(_ raw: Any) throws -> [StartupTabItem] {
        if let strings = raw as? [String] {
            return strings
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .map { StartupTabItem(urlString: $0, isEnabled: true) }
        }
        if let objs = raw as? [[String: Any]] {
            return objs.compactMap { obj in
                guard let url = (obj["url"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !url.isEmpty
                else { return nil }
                let enabled = (obj["enabled"] as? Bool) ?? true
                return StartupTabItem(urlString: url, isEnabled: enabled)
            }
        }
        if let single = raw as? String {
            let trimmed = single.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.lowercased() == "none" || trimmed.lowercased() == "clear" {
                return []
            }
            return trimmed
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .map { StartupTabItem(urlString: $0, isEnabled: true) }
        }
        throw AgentError(code: .invalidParams, message: "Invalid startup_urls format.")
    }

    // MARK: - Serialization Helpers

    private static func serializeProxyBinding(
        _ binding: SpaceProxyBinding,
        customNodes: [ProxyNode],
        savedProxies: [SavedProxyProfile]
    ) -> [String: Any] {
        let label = binding.resolvedDisplayName(customNodes: customNodes, savedProxies: savedProxies)
        switch binding {
        case .system:
            return ["mode": "system", "label": label]
        case .direct(let bypass):
            return ["mode": bypass ? "direct-bypass" : "direct", "label": label, "bypass_system_proxy": bypass]
        case .node(let node):
            return [
                "mode": "node",
                "label": label,
                "node": serializeProxyNode(node)
            ]
        case .customNode(let id):
            var dict: [String: Any] = ["mode": "custom_node", "node_id": id.uuidString, "label": label]
            if let node = customNodes.first(where: { $0.id == id }) {
                dict["node"] = serializeProxyNode(node)
            }
            return dict
        case .savedProxy(let id):
            var dict: [String: Any] = ["mode": "saved_chain", "chain_id": id.uuidString, "label": label]
            if let chain = savedProxies.first(where: { $0.id == id }) {
                dict["primary"] = serializeProxyNode(chain.primaryNode)
            }
            return dict
        }
    }

    private static func serializeProxyNode(_ node: ProxyNode) -> [String: Any] {
        [
            "id": node.id.uuidString,
            "name": node.name,
            "protocol": node.protocolType.rawValue,
            "badge": node.protocolBadge,
            "server": node.server,
            "port": node.port,
            "endpoint": node.endpointSummary,
            "has_auth": node.hasAuthentication,
            "tls": node.tlsEnabled
        ]
    }

    private static func cookiesPolicySlug(_ policy: CookiesPolicy) -> String {
        switch policy {
        case .allowAll: return "allow-all"
        case .blockThirdParty: return "block-third-party"
        case .blockAll: return "block-all"
        }
    }

    private static func autoClearSlug(_ value: AutoClearTabsAfter) -> String {
        switch value {
        case .never: return "never"
        case .oneHour: return "1h"
        case .oneDay: return "1d"
        case .oneWeek: return "1w"
        }
    }

    // MARK: - Generic Param Extractors

    private static func stringParam(_ params: [String: Any], keys: [String]) -> String? {
        for key in keys {
            if let str = params[key] as? String {
                let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            }
        }
        return nil
    }

    private static func rawOptionalStringParam(_ params: [String: Any], keys: [String]) -> String? {
        for key in keys {
            if let str = params[key] as? String {
                return str
            }
            if params[key] is NSNull {
                return ""
            }
        }
        return nil
    }

    private static func boolParam(_ params: [String: Any], keys: [String]) -> Bool? {
        for key in keys {
            if let b = params[key] as? Bool { return b }
            if let n = params[key] as? Int { return n != 0 }
            if let s = params[key] as? String {
                switch s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
                case "1", "true", "on", "yes", "enable", "enabled": return true
                case "0", "false", "off", "no", "disable", "disabled": return false
                default: break
                }
            }
        }
        return nil
    }

    private static func parseStringList(_ raw: Any) -> [String] {
        if let arr = raw as? [String] {
            return arr.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        }
        if let str = raw as? String {
            let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.lowercased() == "none" || trimmed.lowercased() == "clear" {
                return []
            }
            return trimmed
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        }
        return []
    }
}
