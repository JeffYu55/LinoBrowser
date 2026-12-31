import Foundation

/// Exposes Lino's built-in Keychain-backed Password Manager (`PasswordManagerService`)
/// over the Agent UDS RPC bridge — supporting hot Space-isolated credential upsert,
/// lookup, deletion, CSV bulk import/export, strong password generation, and native
/// `NSEvent`-driven login form autofill without Touch ID prompts or window focus stealing.
@MainActor
enum AgentPasswordService {
    private static let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    // MARK: - Add / Upsert Credential

    static func setCredential(
        params: [String: Any],
        session: AgentSessionState,
        tabManager: TabManager
    ) throws -> [String: Any] {
        let manager = PasswordManagerService.shared
        guard let rawURL = stringParam(params, keys: ["url", "origin", "host", "site"]),
              let normalizedURL = PasswordManagerService.normalizeWebURL(from: rawURL),
              let normalizedOrigin = PasswordManagerService.normalizedOrigin(from: normalizedURL),
              let normalizedHost = PasswordManagerService.normalizedHost(from: normalizedURL)
        else {
            throw AgentError(
                code: .invalidParams,
                message: "Missing or invalid 'url' (e.g. 'https://www.vinted.fr' or 'vinted.fr')."
            )
        }

        let username = (params["username"] as? String ?? params["user"] as? String ?? params["account"] as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let shouldGenerate = boolParam(params, keys: ["generate"]) ?? false
        let providedPassword = (params["password"] as? String) ?? (params["pass"] as? String)
        let password: String
        if let providedPassword, !providedPassword.isEmpty {
            password = providedPassword
        } else if shouldGenerate {
            password = PasswordManagerService.generateStrongPassword()
        } else {
            throw AgentError(
                code: .invalidParams,
                message: "Missing non-empty 'password' (or pass --generate to auto-generate a strong password)."
            )
        }

        let notes = stringParam(params, keys: ["notes", "note"])
        let container = try AgentSessionStore.shared.resolveSpace(
            for: session,
            explicitSpace: params["space"] as? String,
            tabManager: tabManager
        )
        let containerID = container.id

        let existedBefore = manager.entries(for: containerID).contains(where: { entry in
            let originMatches = entry.origin == normalizedOrigin
            let legacyMatches = entry.origin == nil && PasswordManagerService.normalizeHost(entry.host) == normalizedHost
            return (originMatches || legacyMatches) && entry.username == username
        })

        do {
            try manager.upsertCredential(
                for: normalizedURL,
                username: username,
                password: password,
                notes: notes,
                containerID: containerID
            )
        } catch {
            throw AgentError(code: .executionFailed, message: "Failed to save password: \(error.localizedDescription)")
        }

        let saved = manager.entries(for: containerID).first(where: { entry in
            (entry.origin == normalizedOrigin || PasswordManagerService.normalizeHost(entry.host) == normalizedHost)
                && entry.username == username
        })

        let reveal = (boolParam(params, keys: ["reveal"]) ?? false) || shouldGenerate
        let spaceMap = containerMap(in: tabManager)
        let action = existedBefore ? "updated" : "added"
        let spaceLabel = "\(container.emoji) \(container.name)"
        var out: [String: Any] = [
            "action": action,
            "origin": normalizedOrigin,
            "host": normalizedHost,
            "username": username,
            "space_id": containerID.uuidString
        ]
        if let saved {
            out["entry"] = try serializeEntry(saved, spaceMap: spaceMap, reveal: reveal)
        }
        if shouldGenerate {
            out["generated_password"] = password
        }
        var summary = "Password \(action): \(normalizedOrigin) | user=\(username.isEmpty ? "(empty)" : username) | space=\(spaceLabel)"
        if let saved {
            summary += " | id=\(saved.id)"
        }
        if shouldGenerate {
            summary += "\nGenerated password: \(password)"
        }
        out["text"] = summary
        return out
    }

    // MARK: - List Credentials

    static func listCredentials(
        params: [String: Any],
        session: AgentSessionState,
        tabManager: TabManager
    ) throws -> [String: Any] {
        let manager = PasswordManagerService.shared
        manager.refresh()

        let allSpaces = boolParam(params, keys: ["all", "all_spaces"]) ?? false
        let globalOnly = boolParam(params, keys: ["global"]) ?? false
        let reveal = boolParam(params, keys: ["reveal"]) ?? false
        let urlFilter = stringParam(params, keys: ["url", "host", "query"])
        let userFilter = stringParam(params, keys: ["username", "user"])

        let container: TabContainer?
        if allSpaces || globalOnly {
            container = nil
        } else {
            container = try AgentSessionStore.shared.resolveSpace(
                for: session,
                explicitSpace: params["space"] as? String,
                tabManager: tabManager
            )
        }

        var items: [SavedPasswordSummary]
        if let urlFilter, let parsedURL = PasswordManagerService.normalizeWebURL(from: urlFilter) {
            if allSpaces {
                items = manager.matchingEntries(for: parsedURL, containerID: nil)
            } else if globalOnly {
                items = manager.matchingEntries(for: parsedURL, containerID: nil).filter { $0.containerID == nil }
            } else {
                items = manager.matchingEntries(for: parsedURL, containerID: container?.id)
            }
        } else {
            if allSpaces {
                items = manager.entries(for: nil)
            } else if globalOnly {
                items = manager.entries(for: nil).filter { $0.containerID == nil }
            } else {
                items = manager.entries(for: container?.id)
            }
            if let urlFilter, !urlFilter.isEmpty {
                let needle = urlFilter.lowercased()
                items = items.filter {
                    $0.host.lowercased().contains(needle)
                        || ($0.origin?.lowercased().contains(needle) ?? false)
                        || $0.username.lowercased().contains(needle)
                }
            }
        }

        if let userFilter, !userFilter.isEmpty {
            items = items.filter { $0.username.caseInsensitiveCompare(userFilter) == .orderedSame }
        }

        let spaceMap = containerMap(in: tabManager)
        let serialized = try items.map { try serializeEntry($0, spaceMap: spaceMap, reveal: reveal) }
        let scopeTitle: String = {
            if allSpaces { return "all Spaces" }
            if globalOnly { return "global scope" }
            if let container { return "Space \(container.emoji) \(container.name)" }
            return "current Space"
        }()

        let text: String
        if items.isEmpty {
            text = "(no saved passwords in \(scopeTitle))"
        } else {
            let lines = try items.map { entry -> String in
                let sp = entry.containerID.flatMap { spaceMap[$0] } ?? "Global"
                let originOrHost = entry.origin ?? "https://\(entry.host)"
                var line = "\(entry.id) | \(originOrHost) | user=\(entry.displayUsername) | space=\(sp)"
                if let notes = entry.notes, !notes.isEmpty {
                    line += " | notes=\(notes)"
                }
                if reveal {
                    let pwd = try manager.revealPassword(for: entry)
                    line += " | password=\(pwd)"
                }
                return line
            }
            text = "Saved Passwords (\(items.count) in \(scopeTitle)):\n" + lines.joined(separator: "\n")
        }

        return [
            "count": items.count,
            "entries": serialized,
            "text": text
        ]
    }

    // MARK: - Get Single Credential

    static func getCredential(
        params: [String: Any],
        session: AgentSessionState,
        tabManager: TabManager
    ) throws -> [String: Any] {
        let manager = PasswordManagerService.shared
        manager.refresh()

        guard let query = stringParam(params, keys: ["query", "id", "url", "host"]) else {
            throw AgentError(code: .invalidParams, message: "Missing '<id|url|host>' parameter.")
        }
        let username = stringParam(params, keys: ["username", "user"])
        let reveal = boolParam(params, keys: ["reveal"]) ?? false
        let allSpaces = boolParam(params, keys: ["all", "all_spaces"]) ?? false
        let globalOnly = boolParam(params, keys: ["global"]) ?? false

        // 1. Direct ID match across all entries
        if let exactByID = manager.entries(for: nil).first(where: { $0.id.caseInsensitiveCompare(query) == .orderedSame }) {
            let spaceMap = containerMap(in: tabManager)
            let dict = try serializeEntry(exactByID, spaceMap: spaceMap, reveal: reveal)
            return [
                "entry": dict,
                "text": formatSingleEntryText(exactByID, dict: dict, spaceMap: spaceMap, reveal: reveal)
            ]
        }

        let container: TabContainer? = (allSpaces || globalOnly)
            ? nil
            : try AgentSessionStore.shared.resolveSpace(
                for: session,
                explicitSpace: params["space"] as? String,
                tabManager: tabManager
            )

        var candidates: [SavedPasswordSummary]
        if let parsedURL = PasswordManagerService.normalizeWebURL(from: query) {
            if allSpaces {
                candidates = manager.matchingEntries(for: parsedURL, containerID: nil)
            } else if globalOnly {
                candidates = manager.matchingEntries(for: parsedURL, containerID: nil).filter { $0.containerID == nil }
            } else {
                candidates = manager.matchingEntries(for: parsedURL, containerID: container?.id)
            }
        } else {
            let pool = allSpaces ? manager.entries(for: nil) : (globalOnly ? manager.entries(for: nil).filter { $0.containerID == nil } : manager.entries(for: container?.id))
            candidates = pool.filter { $0.host.caseInsensitiveCompare(query) == .orderedSame }
        }

        if let username, !username.isEmpty {
            candidates = candidates.filter { $0.username.caseInsensitiveCompare(username) == .orderedSame }
        }

        guard let best = candidates.first else {
            throw AgentError(code: .invalidParams, message: "No saved password matching '\(query)'\(username.map { " (user=\($0))" } ?? "").")
        }

        let spaceMap = containerMap(in: tabManager)
        let dict = try serializeEntry(best, spaceMap: spaceMap, reveal: reveal)
        return [
            "entry": dict,
            "text": formatSingleEntryText(best, dict: dict, spaceMap: spaceMap, reveal: reveal)
        ]
    }

    // MARK: - Remove & Clear Credentials

    static func removeCredential(
        params: [String: Any],
        session: AgentSessionState,
        tabManager: TabManager
    ) throws -> [String: Any] {
        let manager = PasswordManagerService.shared
        manager.refresh()

        guard let query = stringParam(params, keys: ["query", "id", "url", "host"]) else {
            throw AgentError(code: .invalidParams, message: "Missing '<id|url|host>' parameter.")
        }
        let username = stringParam(params, keys: ["username", "user"])
        let force = boolParam(params, keys: ["force"]) ?? false
        let allSpaces = boolParam(params, keys: ["all", "all_spaces"]) ?? false
        let globalOnly = boolParam(params, keys: ["global"]) ?? false

        if let exactByID = manager.entries(for: nil).first(where: { $0.id.caseInsensitiveCompare(query) == .orderedSame }) {
            try manager.delete(exactByID)
            return [
                "removed_count": 1,
                "removed_ids": [exactByID.id],
                "text": "Deleted password \(exactByID.id) (\(exactByID.host) | user=\(exactByID.displayUsername))"
            ]
        }

        let container: TabContainer? = (allSpaces || globalOnly)
            ? nil
            : try AgentSessionStore.shared.resolveSpace(
                for: session,
                explicitSpace: params["space"] as? String,
                tabManager: tabManager
            )

        let pool: [SavedPasswordSummary] = {
            if allSpaces { return manager.entries(for: nil) }
            if globalOnly { return manager.entries(for: nil).filter { $0.containerID == nil } }
            return manager.entries(for: container?.id)
        }()

        let normalizedTargetOrigin = PasswordManagerService.normalizeWebURL(from: query)
            .flatMap { PasswordManagerService.normalizedOrigin(from: $0) }
        let normalizedTargetHost = PasswordManagerService.normalizeWebURL(from: query)
            .flatMap { PasswordManagerService.normalizedHost(from: $0) }
            ?? PasswordManagerService.normalizeHost(query)
        let alternateTargetHost = normalizedTargetHost.hasPrefix("www.")
            ? String(normalizedTargetHost.dropFirst(4))
            : "www.\(normalizedTargetHost)"
        let targetRegistrable = PasswordManagerService.registrableDomain(for: normalizedTargetHost)

        var matches = pool.filter { entry in
            if let normalizedTargetOrigin, entry.origin == normalizedTargetOrigin {
                return true
            }
            let entryHost = PasswordManagerService.normalizeHost(entry.host)
            if entryHost == normalizedTargetHost || entryHost == alternateTargetHost {
                return true
            }
            if !targetRegistrable.isEmpty,
               PasswordManagerService.registrableDomain(for: entryHost) == targetRegistrable
            {
                return true
            }
            return false
        }

        if let username, !username.isEmpty {
            matches = matches.filter { $0.username.caseInsensitiveCompare(username) == .orderedSame }
        }

        guard !matches.isEmpty else {
            throw AgentError(
                code: .invalidParams,
                message: "No saved password found matching '\(query)'\(username.map { " (user=\($0))" } ?? "")."
            )
        }

        if matches.count > 1, username == nil, !force {
            let users = matches.map { "\($0.displayUsername) (id=\($0.id))" }.joined(separator: ", ")
            throw AgentError(
                code: .invalidParams,
                message: "Multiple saved accounts match '\(query)': \(users). Specify <username>, delete by <id>, or pass --force to delete all \(matches.count) matches."
            )
        }

        var removedIDs: [String] = []
        for item in matches {
            try manager.delete(item)
            removedIDs.append(item.id)
        }

        return [
            "removed_count": removedIDs.count,
            "removed_ids": removedIDs,
            "text": "Deleted \(removedIDs.count) saved password(s) for \(normalizedTargetHost)"
        ]
    }

    static func clearCredentials(
        params: [String: Any],
        session: AgentSessionState,
        tabManager: TabManager
    ) throws -> [String: Any] {
        let manager = PasswordManagerService.shared
        manager.refresh()

        let allSpaces = boolParam(params, keys: ["all", "all_spaces"]) ?? false
        let force = boolParam(params, keys: ["force"]) ?? false

        if allSpaces {
            guard force else {
                throw AgentError(
                    code: .invalidParams,
                    message: "Clearing passwords across ALL Spaces requires --force."
                )
            }
            let all = manager.entries(for: nil)
            for item in all {
                try manager.delete(item)
            }
            return [
                "removed_count": all.count,
                "text": "Cleared all \(all.count) saved passwords across all Spaces"
            ]
        }

        let container = try AgentSessionStore.shared.resolveSpace(
            for: session,
            explicitSpace: params["space"] as? String,
            tabManager: tabManager
        )
        let countBefore = manager.entries(for: container.id).count
        try manager.deleteEntries(for: container.id)
        return [
            "space_id": container.id.uuidString,
            "removed_count": countBefore,
            "text": "Cleared \(countBefore) saved password(s) for Space \(container.emoji) \(container.name)"
        ]
    }

    // MARK: - CSV Bulk Import / Export

    static func importCSV(
        params: [String: Any],
        session: AgentSessionState,
        tabManager: TabManager
    ) throws -> [String: Any] {
        let csvText: String
        if let inlineCSV = params["csv"] as? String, !inlineCSV.isEmpty {
            csvText = inlineCSV
        } else if let rawPath = stringParam(params, keys: ["path", "file"]) {
            let expanded = (rawPath as NSString).expandingTildeInPath
            let fileURL = URL(fileURLWithPath: expanded)
            do {
                csvText = try PasswordCSVTransferHelper.readCSVText(from: fileURL)
            } catch {
                throw AgentError(code: .invalidParams, message: "Could not read CSV file '\(rawPath)': \(error.localizedDescription)")
            }
        } else {
            throw AgentError(code: .invalidParams, message: "Missing 'csv' content or 'path' parameter.")
        }

        let records: [ImportedPasswordRecord]
        do {
            records = try PasswordCSVCodec.parse(csvText)
        } catch {
            throw AgentError(code: .invalidParams, message: "CSV parse failed: \(error.localizedDescription)")
        }

        let container = try AgentSessionStore.shared.resolveSpace(
            for: session,
            explicitSpace: params["space"] as? String,
            tabManager: tabManager
        )

        let result: PasswordImportResult
        do {
            result = try PasswordManagerService.shared.importCredentials(records, into: container.id)
        } catch {
            throw AgentError(code: .executionFailed, message: "Password import failed: \(error.localizedDescription)")
        }

        let scopeLabel = "\(container.emoji) \(container.name)"
        return [
            "added": result.addedCount,
            "updated": result.updatedCount,
            "skipped": result.skippedCount,
            "space_id": container.id.uuidString,
            "text": "Imported passwords into \(scopeLabel): added=\(result.addedCount), updated=\(result.updatedCount), skipped=\(result.skippedCount)"
        ]
    }

    static func exportCSV(
        params: [String: Any],
        session: AgentSessionState,
        tabManager: TabManager
    ) throws -> [String: Any] {
        let manager = PasswordManagerService.shared
        manager.refresh()

        let allSpaces = boolParam(params, keys: ["all", "all_spaces"]) ?? false
        let container: TabContainer? = allSpaces
            ? nil
            : try AgentSessionStore.shared.resolveSpace(
                for: session,
                explicitSpace: params["space"] as? String,
                tabManager: tabManager
            )

        let count = manager.entries(for: container?.id).count
        let csv: String
        do {
            csv = try manager.exportCSV(for: container?.id)
        } catch {
            throw AgentError(code: .executionFailed, message: "CSV export failed: \(error.localizedDescription)")
        }

        if let rawOut = stringParam(params, keys: ["out", "path"]),
           (params["cli_writes_out"] as? Bool) != true
        {
            let expanded = (rawOut as NSString).expandingTildeInPath
            do {
                try csv.write(toFile: expanded, atomically: true, encoding: .utf8)
                return [
                    "count": count,
                    "path": expanded,
                    "csv": csv,
                    "text": "Exported \(count) password(s) to \(expanded)"
                ]
            } catch {
                throw AgentError(code: .executionFailed, message: "Failed to write CSV to '\(rawOut)': \(error.localizedDescription)")
            }
        }

        return [
            "count": count,
            "csv": csv,
            "text": csv.trimmingCharacters(in: .newlines)
        ]
    }

    // MARK: - Strong Password Generation

    static func generatePassword() -> [String: Any] {
        let pwd = PasswordManagerService.generateStrongPassword()
        return [
            "password": pwd,
            "text": pwd
        ]
    }

    // MARK: - Native Background Login Form Autofill

    static func autofillPage(
        params: [String: Any],
        session: AgentSessionState,
        tabManager: TabManager
    ) async throws -> [String: Any] {
        let store = AgentSessionStore.shared
        let manager = PasswordManagerService.shared
        manager.refresh()

        let container = try store.resolveSpace(for: session, explicitSpace: params["space"] as? String, tabManager: tabManager)
        let takeover = (params["takeover"] as? Bool) ?? false
        let tab = try store.resolveTab(
            for: session,
            container: container,
            explicitTabID: params["tab_id"] as? String,
            tabManager: tabManager,
            takeover: takeover
        )

        return try await store.tabQueue.withLock(for: tab.id) {
            guard let page = store.ensurePageReady(for: tab, tabManager: tabManager) else {
                throw AgentError(code: .executionFailed, message: "Page unavailable.")
            }
            tab.isAgentControlled = true
            AgentActivityTracker.shared.beginOperation(
                for: tab.id,
                status: "Autofilling…",
                agentLabel: session.displayLabel
            )
            defer { AgentActivityTracker.shared.endOperation(for: tab.id) }
            page.ensureAgentRuntimeInstalled()
            page.ensureOffscreenViewportIfNeeded()

            let targetURL: URL = {
                if let explicit = stringParam(params, keys: ["url"]),
                   let parsed = PasswordManagerService.normalizeWebURL(from: explicit)
                {
                    return parsed
                }
                return page.currentURL ?? tab.url
            }()

            var matches = manager.matchingEntries(for: targetURL, containerID: container.id)
            if matches.isEmpty {
                // Fallback to unscoped global entries if none exist in this Space
                matches = manager.matchingEntries(for: targetURL, containerID: nil).filter { $0.containerID == nil }
            }
            if let requestedUser = stringParam(params, keys: ["username", "user"]) {
                matches = matches.filter { $0.username.caseInsensitiveCompare(requestedUser) == .orderedSame }
            }

            guard let entry = matches.first else {
                throw AgentError(
                    code: .invalidParams,
                    message: "No saved password matches '\(targetURL.absoluteString)' in Space '\(container.name)'."
                )
            }

            let password: String
            do {
                password = try manager.revealPassword(for: entry)
            } catch {
                throw AgentError(code: .executionFailed, message: "Could not read password from Keychain: \(error.localizedDescription)")
            }

            let frameID = (params["frame"] as? String) ?? session.activeFrameID(for: tab.id)
            let explicitUserSel = stringParam(params, keys: ["user_selector", "username_selector"])
            let explicitPassSel = stringParam(params, keys: ["pass_selector", "password_selector"])
            let submit = boolParam(params, keys: ["submit"]) ?? false

            // Discover visible login inputs inside the target frame and assign temporary data attributes
            // so `AgentNativeInputService` can click & type into them with 100% native `isTrusted` NSEvents.
            let token = "lino_pm_" + String(UUID().uuidString.prefix(8)).lowercased()
            let detectJS = """
            const isVis = (el) => {
                if (!el || el.disabled || el.readOnly) return false;
                const s = getComputedStyle(el);
                if (s.display === 'none' || s.visibility === 'hidden') return false;
                const r = el.getBoundingClientRect();
                return r.width > 4 && r.height > 4;
            };
            let passEl = passSel ? document.querySelector(passSel) : null;
            if (!passEl) {
                const pwList = Array.from(document.querySelectorAll('input[type="password"]')).filter(isVis);
                passEl = pwList[0] || null;
            }
            let userEl = userSel ? document.querySelector(userSel) : null;
            if (!userEl) {
                const scope = (passEl && passEl.form) ? passEl.form : document;
                const candidates = Array.from(scope.querySelectorAll(
                    'input:not([type="password"]):not([type="hidden"]):not([type="checkbox"]):not([type="radio"]):not([type="submit"]):not([type="button"]):not([type="file"])'
                )).filter(isVis);
                const score = (el) => {
                    const ac = (el.getAttribute('autocomplete') || '').toLowerCase();
                    const ty = (el.getAttribute('type') || 'text').toLowerCase();
                    const meta = [el.name, el.id, el.placeholder, el.getAttribute('aria-label')].filter(Boolean).join(' ').toLowerCase();
                    if (ac.includes('username') || ac.includes('email')) return 100;
                    if (ty === 'email') return 90;
                    if (/user|email|login|account|mail|phone|tel/.test(meta)) return 80;
                    if (ty === 'text' || ty === 'tel') return 40;
                    return 0;
                };
                let best = null, bestScore = 0;
                for (const c of candidates) {
                    const sc = score(c);
                    if (sc > bestScore) { bestScore = sc; best = c; }
                }
                userEl = best;
            }
            if (userEl) userEl.setAttribute('data-lino-pm', tok + '_u');
            if (passEl) passEl.setAttribute('data-lino-pm', tok + '_p');
            return {
                hasUser: Boolean(userEl),
                hasPass: Boolean(passEl)
            };
            """

            let detected = try await AgentObservationService.shared.callWithRuntime(
                on: page,
                body: detectJS,
                arguments: [
                    "userSel": explicitUserSel ?? NSNull(),
                    "passSel": explicitPassSel ?? NSNull(),
                    "tok": token
                ],
                frameID: frameID
            ) as? [String: Any]

            let hasUser = (detected?["hasUser"] as? Bool) ?? false
            let hasPass = (detected?["hasPass"] as? Bool) ?? false

            let cleanupAttrs: () async -> Void = {
                _ = try? await AgentObservationService.shared.callWithRuntime(
                    on: page,
                    body: """
                    document.querySelectorAll('[data-lino-pm^="' + tok + '"]').forEach(el => el.removeAttribute('data-lino-pm'));
                    return true;
                    """,
                    arguments: ["tok": token],
                    frameID: frameID
                )
            }

            guard hasUser || hasPass else {
                await cleanupAttrs()
                throw AgentError(
                    code: .executionFailed,
                    message: "No visible username or password input found on page. Pass --user-selector / --pass-selector explicitly."
                )
            }

            var filledFields: [String] = []
            do {
                if hasUser, !entry.username.isEmpty {
                    _ = try await AgentNativeInputService.shared.executeStep(
                        [
                            "op": "fill",
                            "selector": "[data-lino-pm=\"\(token)_u\"]",
                            "text": entry.username
                        ],
                        page: page,
                        frameID: frameID
                    )
                    filledFields.append("username")
                }

                if hasPass {
                    _ = try await AgentNativeInputService.shared.executeStep(
                        [
                            "op": "fill",
                            "selector": "[data-lino-pm=\"\(token)_p\"]",
                            "text": password
                        ],
                        page: page,
                        frameID: frameID
                    )
                    filledFields.append("password")
                }

                if submit {
                    let targetSel = hasPass ? "[data-lino-pm=\"\(token)_p\"]" : "[data-lino-pm=\"\(token)_u\"]"
                    _ = try await AgentNativeInputService.shared.executeStep(
                        [
                            "op": "press",
                            "key": "Enter",
                            "selector": targetSel
                        ],
                        page: page,
                        frameID: frameID
                    )
                }
            } catch {
                await cleanupAttrs()
                throw error
            }

            await cleanupAttrs()
            manager.markUsed(entry)

            return [
                "entry_id": entry.id,
                "host": entry.host,
                "username": entry.username,
                "filled": filledFields,
                "submitted": submit,
                "text": "Autofilled \(filledFields.joined(separator: " + ")) for \(entry.host) (user=\(entry.displayUsername))\(submit ? " and pressed Enter" : "")"
            ]
        }
    }

    // MARK: - Helpers

    private static func containerMap(in tabManager: TabManager) -> [UUID: String] {
        var map: [UUID: String] = [:]
        for c in tabManager.fetchContainers() {
            map[c.id] = "\(c.emoji) \(c.name)"
        }
        return map
    }

    private static func serializeEntry(
        _ entry: SavedPasswordSummary,
        spaceMap: [UUID: String],
        reveal: Bool
    ) throws -> [String: Any] {
        var dict: [String: Any] = [
            "id": entry.id,
            "host": entry.host,
            "origin": entry.origin ?? "https://\(entry.host)",
            "username": entry.username,
            "space_id": entry.containerID?.uuidString ?? "",
            "space_name": entry.containerID.flatMap { spaceMap[$0] } ?? "Global",
            "notes": entry.notes ?? "",
            "created_at": isoFormatter.string(from: entry.createdAt),
            "updated_at": isoFormatter.string(from: entry.updatedAt),
            "last_used_at": entry.lastUsedAt.map { isoFormatter.string(from: $0) } ?? ""
        ]
        if reveal {
            dict["password"] = try PasswordManagerService.shared.revealPassword(for: entry)
        }
        return dict
    }

    private static func formatSingleEntryText(
        _ entry: SavedPasswordSummary,
        dict: [String: Any],
        spaceMap: [UUID: String],
        reveal: Bool
    ) -> String {
        let sp = entry.containerID.flatMap { spaceMap[$0] } ?? "Global"
        var lines = [
            "Password Entry: \(entry.id)",
            "  origin: \(entry.origin ?? "https://\(entry.host)") (host=\(entry.host))",
            "  username: \(entry.displayUsername)",
            "  space: \(sp)\(entry.containerID.map { " (\($0.uuidString))" } ?? "")"
        ]
        if let notes = entry.notes, !notes.isEmpty {
            lines.append("  notes: \(notes)")
        }
        if reveal, let pwd = dict["password"] as? String {
            lines.append("  password: \(pwd)")
        }
        return lines.joined(separator: "\n")
    }

    private static func stringParam(_ params: [String: Any], keys: [String]) -> String? {
        for key in keys {
            if let str = params[key] as? String {
                let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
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
}
