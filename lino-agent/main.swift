import Foundation

func parseFlags(_ args: [String]) -> (positional: [String], flags: [String: String], multiFlags: [String: [String]], boolFlags: Set<String>) {
    var positional: [String] = []
    var flags: [String: String] = [:]
    var multiFlags: [String: [String]] = [:]
    var boolFlags: Set<String> = []
    let knownBoolFlags: Set<String> = [
        "all", "snap", "snapshot", "no-snap", "no-diff", "read", "lite", "full",
        "focus", "ephemeral", "persistent", "json", "stdin", "enable", "disable",
        "links", "annotate", "full-page", "keep", "click", "unchecked", "arm", "takeover",
        "force", "no-bind", "no-reload", "cache", "history",
        "reveal", "generate", "submit"
    ]
    var i = 0
    while i < args.count {
        let arg = args[i]
        if arg.hasPrefix("--") {
            let key = String(arg.dropFirst(2))
            if knownBoolFlags.contains(key) {
                boolFlags.insert(key)
                i += 1
                continue
            }
            if i + 1 < args.count, !args[i + 1].hasPrefix("--") {
                flags[key] = args[i + 1]
                multiFlags[key, default: []].append(args[i + 1])
                i += 2
                continue
            } else {
                boolFlags.insert(key)
                i += 1
                continue
            }
        }
        positional.append(arg)
        i += 1
    }
    return (positional, flags, multiFlags, boolFlags)
}

func applySpaceConfigFlags(
    flags: [String: String],
    multiFlags: [String: [String]],
    bools: Set<String>,
    to params: inout [String: Any],
    isCreate: Bool
) {
    if let rawJSON = flags["config-json"],
       let data = rawJSON.data(using: .utf8),
       let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    {
        for (k, v) in obj {
            params[k] = v
        }
    }

    if let emoji = flags["emoji"] { params["emoji"] = emoji }
    if !isCreate, let newName = flags["name"] { params["new_name"] = newName }
    if bools.contains("persistent") {
        params["ephemeral"] = false
    } else if bools.contains("ephemeral") {
        params["ephemeral"] = true
    } else if isCreate {
        params["ephemeral"] = true
    }
    if bools.contains("focus") { params["focus"] = true }
    if bools.contains("no-bind") { params["bind"] = false }
    if bools.contains("no-reload") { params["reload_tabs"] = false }

    let directMap: [(flag: String, key: String)] = [
        ("isolation", "isolation"),
        ("device", "device"),
        ("proxy", "proxy"),
        ("proxy-protocol", "proxy_protocol"),
        ("proxy-name", "proxy_name"),
        ("timezone", "timezone"),
        ("language", "language"),
        ("font-isolation", "font_isolation"),
        ("webrtc-block", "webrtc_block"),
        ("default-search", "default_search"),
        ("default-ai", "default_ai"),
        ("auto-clear", "auto_clear"),
        ("show-in-private", "show_in_private_mode"),
        ("block-trackers", "block_trackers"),
        ("block-fingerprinting", "block_fingerprinting"),
        ("cookies", "cookies"),
        ("adblock", "adblock"),
        ("adblock-regional", "adblock_regional"),
        ("adblock-annoyances", "adblock_annoyances"),
        ("adblock-advanced", "adblock_advanced"),
        ("adblock-allowed-domains", "adblock_allowed_domains"),
        ("adblock-allow-domain", "adblock_allow_domain"),
        ("adblock-disallow-domain", "adblock_disallow_domain")
    ]
    for item in directMap {
        if let val = flags[item.flag] {
            params[item.key] = val
        }
    }

    if let urls = multiFlags["startup-url"], !urls.isEmpty {
        if urls.count == 1 && (urls[0].lowercased() == "none" || urls[0].lowercased() == "clear") {
            params["startup_urls"] = [] as [String]
        } else {
            params["startup_urls"] = urls
        }
    } else if let urlsRaw = flags["startup-urls"] {
        params["startup_urls"] = urlsRaw
    }
}

func runSetup() -> Never {
    let fm = FileManager.default
    let home = fm.homeDirectoryForCurrentUser
    let execURL = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()

    let localBinDir = home.appendingPathComponent(".local/bin", isDirectory: true)
    let symlinkURL = localBinDir.appendingPathComponent("lino-agent")
    do {
        try fm.createDirectory(at: localBinDir, withIntermediateDirectories: true)
        if fm.fileExists(atPath: symlinkURL.path) || (try? fm.destinationOfSymbolicLink(atPath: symlinkURL.path)) != nil {
            try fm.removeItem(at: symlinkURL)
        }
        try fm.createSymbolicLink(at: symlinkURL, withDestinationURL: execURL)
    } catch {
        fputs("Failed to link CLI at \(symlinkURL.path): \(error.localizedDescription)\n", stderr)
        exit(1)
    }

    // Remove stale legacy symlinks (~/.local/bin/llino-agent, vellum-agent) if they are symlinks
    for legacyName in AgentCLIContract.legacyCLINames {
        let legacyLink = localBinDir.appendingPathComponent(legacyName)
        if (try? fm.destinationOfSymbolicLink(atPath: legacyLink.path)) != nil {
            try? fm.removeItem(at: legacyLink)
        }
    }

    let skillResult = AgentCLIContract.installOrUpdateSkills(home: home)
    let installedSkills = skillResult.installed
    let removedLegacySkills = skillResult.removedLegacy

    var statusLine = "connected to Lino (v\(AgentCLIContract.cliVersion) parallel-ready — no restart needed for CLI)"
    var exitCode: Int32 = 0
    do {
        let resp = try UDSClient.send(
            payload: [
                "method": "health",
                "params": [
                    "client": "setup",
                    "cli_version": AgentCLIContract.cliVersion,
                    "protocol_version": AgentCLIContract.protocolVersion
                ]
            ],
            autoLaunch: true
        )
        if (resp["ok"] as? Bool) != true {
            let msg = (resp["message"] as? String) ?? "Lino returned an error."
            statusLine = "installed, but Lino check failed: \(msg)"
            exitCode = 1
        }
    } catch {
        statusLine = "installed, but Lino is not reachable yet (\(error.localizedDescription))"
        exitCode = 1
    }

    let pathEnv = ProcessInfo.processInfo.environment["PATH"] ?? ""
    let pathEntries = pathEnv.split(separator: ":").map(String.init)
    let inPath = pathEntries.contains { $0 == localBinDir.path || $0 == "~/.local/bin" }
    let cliHint = inPath ? "lino-agent (~/.local/bin/lino-agent)" : "~/.local/bin/lino-agent"

    // Warn if another lino-agent earlier in PATH shadows ~/.local/bin/lino-agent
    var shadowedBy: String?
    for dir in pathEntries {
        let expandedDir = (dir as NSString).expandingTildeInPath
        if expandedDir == localBinDir.path { break }
        let candidate = URL(fileURLWithPath: expandedDir).appendingPathComponent("lino-agent")
        if fm.isExecutableFile(atPath: candidate.path),
           candidate.resolvingSymlinksInPath().path != execURL.path
        {
            shadowedBy = candidate.path
            break
        }
    }

    print("Lino Browser Agent v\(AgentCLIContract.cliVersion) setup complete.")
    print("CLI: \(cliHint) -> \(execURL.path)")
    if let shadowedBy {
        print("Warning: \(shadowedBy) appears earlier in PATH and may shadow ~/.local/bin/lino-agent. Remove it or call ~/.local/bin/lino-agent directly.")
    }
    if !installedSkills.isEmpty {
        print("Skills updated: \(installedSkills.joined(separator: ", "))")
    }
    if !removedLegacySkills.isEmpty {
        print("Legacy skills removed: \(removedLegacySkills.joined(separator: ", "))")
    }
    print("Status: \(statusLine)")
    exit(exitCode)
}

func runMCPStdioBridge() -> Never {
    let conn = PersistentUDSConnection()
    while let line = readLine(strippingNewline: true) {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { continue }
        guard let data = trimmed.data(using: .utf8),
              let req = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            continue
        }
        let isNotification = req["id"] == nil
        do {
            if let resp = try conn.send(payload: req, expectResponse: !isNotification, autoLaunch: true),
               let out = try? JSONSerialization.data(withJSONObject: resp),
               let str = String(data: out, encoding: .utf8)
            {
                print(str)
                fflush(stdout)
            }
        } catch {
            guard !isNotification else { continue }
            let id = req["id"] ?? NSNull()
            let errObj: [String: Any] = [
                "jsonrpc": "2.0",
                "id": id,
                "error": ["code": -32000, "message": error.localizedDescription]
            ]
            if let out = try? JSONSerialization.data(withJSONObject: errObj),
               let str = String(data: out, encoding: .utf8)
            {
                print(str)
                fflush(stdout)
            }
        }
    }
    conn.disconnect()
    exit(0)
}

func printUsage() {
    print("""
    lino-agent v\(AgentCLIContract.cliVersion) — Parallel-safe, semantic, low-token CLI & MCP bridge for Lino Browser
    Commands:
      setup                               Install CLI symlink, overwrite v\(AgentCLIContract.cliVersion) Skills, verify Lino
      version                             Print CLI version and protocol version
      session new|info|close              Generate isolated session ID, inspect, or release leases
      spaces                              List available Lino Spaces
      space bind <name|id>                Bind session to a Space
      space get|show [name|id]            Show all parameters of a Space (defaults, env, proxy, privacy)
      space create <name> [--ephemeral|--persistent] [--emoji E] [--isolation on|off] [--device id|random]
                          [--proxy spec] [--timezone mode|IANA] [--language mode|tags]
                          [--font-isolation on|off] [--webrtc-block on|off] [--startup-url url]
                          [--default-search s] [--default-ai a] [--auto-clear never|1h|1d|1w]
                          [--show-in-private on|off] [--block-trackers on|off] [--block-fingerprinting on|off]
                          [--cookies allow-all|block-third-party|block-all] [--adblock on|off]
                          [--adblock-regional on|off] [--adblock-annoyances on|off] [--adblock-advanced on|off]
                          [--adblock-allowed-domains a,b] [--config-json '<json>'] [--focus] [--no-bind]
                                          Hot-create a new Space with full configuration (no restart)
      space config|set|update [name|id] [--name new] [all space flags above] [--no-reload]
                                          Hot-update any parameter of an existing Space (no restart)
      space delete|rm [name|id]           Hot-delete ANY Space (persistent or ephemeral, no restart)
      space close [name|id] [--force]     Close an ephemeral Agent Space (or persistent with --force)
      space clear [name|id] [--cache] [--cookies] [--history]
                                          Hot-clear cache, cookies, and/or history for a Space
      space presets                       List available Mac device presets
      proxy list|add|rm|test [...]        Hot-manage custom proxy nodes & test connectivity
      password set <url> <user> <pass> [--space <s|id>] [--notes <n>]
                                          Hot-save/update account & password in Lino Password Manager
      password list [--space <s|id>|--all] [--url <u|host>] [--reveal]
                                          List saved credentials for Space (or --all Spaces)
      password get <id|url> [user] [--space <s|id>|--all] [--reveal]
                                          Inspect a saved credential (pass --reveal for plaintext)
      password fill [user] [--url <u>] [--user-selector <s>] [--pass-selector <s>] [--submit]
                                          Native NSEvent login autofill from Lino Password Manager
      password import <csv_file> [--space <s|id>]
                                          Hot-import Chrome/Safari/1Password/Bitwarden CSV into Space
      password export [--out <csv_file>] [--space <s|id>|--all]
                                          Export saved credentials to CSV
      password rm <id|url> [user] [--space <s|id>|--all] [--force]
                                          Delete saved credential(s)
      password clear [--space <s|id>|--all --force]
                                          Clear all saved passwords in Space
      password generate                   Generate a strong random password
      tabs                                List tabs in bound Space (with lease owner)
      open <url> [--lite] [--focus] [--read|--no-snap] [--wait ready|load|idle|network_idle]
                                          Open dedicated leased tab (returns semantic snapshot)
      close [tab_id]                      Close tab
      switch <tab_id>                     Switch active agent tab
      focus [tab_id]                      Focus tab in Lino window
      handoff [reason]                    Focus tab, activate Lino & notify user for CAPTCHA/2FA/payment
      viewport <mobile|tablet|desktop|WxH>
                                          Resize offscreen agent tab viewport for responsive testing
      lite <on|off> [tab_id]              Toggle lite mode (block images/media)
      goto <url> [--read|--no-snap] [--wait ready|load|idle|network_idle]
                                          Navigate session tab (auto-opens fresh tab if none owned)
      back | forward | reload             History navigation
      wait <ready|load|idle|network_idle|selector|hidden|text|text_gone|url|fn|ms> [arg]
                                          Smart page/network/DOM/time wait (e.g. `wait 500`)
      snapshot|snap [--detail compact|interactive|full] [--all] [--scope <ref|css>] [--depth N] [--out path]
                                          Compact semantic tree snapshot (--out restricted to /tmp, ~/Downloads)
      diff [--detail compact|interactive|full]
                                          Incremental DOM diff since last snapshot
      read [--scope <ref|css>] [--links] [--offset N] [--max-chars N] [--out path]
                                          Full multi-article & table Markdown text
      get <ref|css>                       Un-truncated element text, value, href, rect & attributes
      screenshot|shot [--annotate] [--scope <ref|css>] [--full-page] [--out path] [--max-width N]
                                          JPEG screenshot (viewport, element, stitched full-page, or Set-of-Marks)
      downloads [--limit N]               List active and recent browser downloads
      upload <ref|css> <file1> [file2...] Upload file(s) from /tmp or ~/Downloads to a file input
      find <role|text|label|placeholder|testid> <query> [--name <n>] [--nth N] [--click|--fill <val>]
                                          Semantic element locator (optionally act directly)
      frames                              List main + cross-origin iframes
      frame <id|main>                     Switch active target frame
      dialog <accept [text]|dismiss|status|arm accept|dismiss>
                                          Handle or pre-arm JS alert/confirm/prompt dialogs
      click|dblclick|rightclick|hover <ref|css>
                                          Pointer action
      click-xy <x> <y>                    Native background coordinate click (no window activation)
      drag <from_ref|css> <to_ref|css>    Native background drag and drop between two elements
      drag-xy <x1> <y1> <x2> <y2> [--steps N] [--duration ms]
                                          Native background coordinate drag (no window activation)
      fill <ref|css> <val>                Set input/contentEditable value
      type <ref|css> <val> [--delay ms]   Append text (use --delay for autocomplete comboboxes)
      select <ref|css> <val>              Select dropdown option
      check <ref|css> [--unchecked]       Check or uncheck checkbox/switch
      press <key> [ref|css]               Key or combo (e.g. Meta+a, Shift+Enter, Escape)
      scroll <up|down|left|right|ref>     Scroll active container or bring element into view
      batch '<json>' | --stdin [--no-diff|--snapshot]
                                          Atomic multi-step actions + incremental diff
      logs [--enable|--disable] [--level error|warn|info|all] [--kind console|network|error|all] [--filter <q>] [--keep]
                                          Console & fetch/XHR diagnostics
      eval '<js>'                         Evaluate JS expression or statement block
      mcp                                 Run stdio MCP server (v\(AgentCLIContract.cliVersion), auto-isolated per connection)
      skill                               Print compact v\(AgentCLIContract.cliVersion) SKILL.md
    Global flags: --space <name|id> --session <id> --tab <id> --frame <id> --takeover --json
    """)
}

func assignTarget(_ target: String, to step: inout [String: Any]) {
    let normalized = target.hasPrefix("@") ? String(target.dropFirst()) : target
    if normalized.hasPrefix("e"), Int(normalized.dropFirst()) != nil {
        step["ref"] = normalized
    } else {
        step["selector"] = target
    }
}

func main() {
    let rawArgs = Array(CommandLine.arguments.dropFirst())
    guard let cmd = rawArgs.first else {
        printUsage()
        exit(0)
    }

    if cmd == "help" || cmd == "--help" || cmd == "-h" {
        printUsage()
        exit(0)
    }
    if cmd == "version" || cmd == "--version" || cmd == "-v" {
        print("lino-agent \(AgentCLIContract.cliVersion) (protocol \(AgentCLIContract.protocolVersion))")
        exit(0)
    }
    if cmd == "setup" || cmd == "install" {
        runSetup()
    }
    if cmd == "skill" {
        print(AgentCLIContract.skillPrompt)
        exit(0)
    }
    if cmd == "mcp" {
        runMCPStdioBridge()
    }

    let parsed = parseFlags(Array(rawArgs.dropFirst()))
    let pos = parsed.positional
    let flags = parsed.flags
    let multiFlags = parsed.multiFlags
    let bools = parsed.boolFlags

    if cmd == "session", (pos.first ?? "info") == "new" {
        print("s_" + String(UUID().uuidString.prefix(8)).lowercased())
        exit(0)
    }

    var params: [String: Any] = [
        "session_id": flags["session"] ?? UDSClient.defaultSessionID(),
        "client": flags["client"] ?? UDSClient.defaultClientName(),
        "cli_version": AgentCLIContract.cliVersion,
        "protocol_version": AgentCLIContract.protocolVersion
    ]
    if let space = flags["space"] { params["space"] = space }
    if let tab = flags["tab"] { params["tab_id"] = tab }
    if let frame = flags["frame"] { params["frame"] = frame }
    if let detail = flags["detail"] { params["detail"] = detail }
    if let scope = flags["scope"] { params["scope"] = scope }
    if let out = flags["out"] { params["out"] = out }
    if bools.contains("takeover") { params["takeover"] = true }
    if let maxCharsStr = flags["max-chars"], let maxChars = Int(maxCharsStr) {
        params["max_chars"] = maxChars
    }
    if let maxNodesStr = flags["max-nodes"], let maxNodes = Int(maxNodesStr) {
        params["max_nodes"] = maxNodes
    }
    if let depthStr = flags["depth"], let depth = Int(depthStr) {
        params["depth"] = depth
    }
    if let timeoutStr = flags["timeout"], let timeoutMs = Int(timeoutStr) {
        params["timeout_ms"] = timeoutMs
    }
    if let waitMode = flags["wait"] {
        params["until"] = waitMode
    }

    let method: String
    switch cmd {
    case "session":
        let sub = pos.first ?? "info"
        method = (sub == "close" || sub == "disconnect") ? "session.close" : "session.info"

    case "spaces":
        method = "space.list"

    case "space":
        let sub = pos.first ?? "list"
        if sub == "bind", pos.count >= 2 {
            method = "space.bind"
            params["space"] = pos[1]
        } else if sub == "get" || sub == "show" || sub == "info" {
            method = "space.get"
            if pos.count >= 2 { params["space"] = pos[1] }
        } else if sub == "create" {
            method = "space.create"
            if pos.count >= 2 { params["name"] = pos[1] }
            else if let n = flags["name"] { params["name"] = n }
            applySpaceConfigFlags(flags: flags, multiFlags: multiFlags, bools: bools, to: &params, isCreate: true)
        } else if sub == "config" || sub == "set" || sub == "update" {
            method = "space.config"
            if pos.count >= 2 { params["space"] = pos[1] }
            applySpaceConfigFlags(flags: flags, multiFlags: multiFlags, bools: bools, to: &params, isCreate: false)
        } else if sub == "delete" || sub == "rm" || sub == "remove" {
            method = "space.delete"
            if pos.count >= 2 { params["space"] = pos[1] }
        } else if sub == "close" {
            method = "space.close"
            if pos.count >= 2 { params["space"] = pos[1] }
            if bools.contains("force") { params["force"] = true }
        } else if sub == "clear" {
            method = "space.clear"
            if pos.count >= 2 { params["space"] = pos[1] }
            if bools.contains("cache") { params["cache"] = true }
            if bools.contains("cookies") { params["cookies"] = true }
            if bools.contains("history") { params["history"] = true }
        } else if sub == "presets" {
            method = "space.presets"
        } else {
            method = "space.list"
        }

    case "proxy":
        let sub = pos.first ?? "list"
        if sub == "add" {
            method = "proxy.add"
            guard pos.count >= 2 || flags["spec"] != nil || flags["url"] != nil else {
                fputs("Usage: lino-agent proxy add <spec> [--name <name>] [--protocol socks5|http]\n", stderr)
                exit(2)
            }
            if pos.count >= 2 { params["spec"] = pos[1] }
            if let s = flags["spec"] { params["spec"] = s }
            if let u = flags["url"] { params["url"] = u }
            if let n = flags["name"] { params["name"] = n }
            if let p = flags["protocol"] { params["protocol"] = p }
        } else if sub == "rm" || sub == "remove" || sub == "delete" {
            method = "proxy.remove"
            guard pos.count >= 2 else {
                fputs("Usage: lino-agent proxy rm <id|name>\n", stderr)
                exit(2)
            }
            params["proxy"] = pos[1]
        } else if sub == "test" {
            method = "proxy.test"
            if pos.count >= 2 { params["proxy"] = pos[1] }
            if let p = flags["protocol"] { params["protocol"] = p }
        } else {
            method = "proxy.list"
        }

    case "password", "passwords":
        let sub = (pos.first ?? "list").lowercased()
        if bools.contains("all") { params["all"] = true }
        if bools.contains("reveal") { params["reveal"] = true }
        if bools.contains("force") { params["force"] = true }
        if let u = flags["url"] { params["url"] = u }
        if let usr = flags["user"] ?? flags["username"] { params["username"] = usr }
        if let n = flags["notes"] ?? flags["note"] { params["notes"] = n }

        switch sub {
        case "set", "add", "upsert", "save":
            method = "password.set"
            let gen = bools.contains("generate")
            if gen { params["generate"] = true }
            if pos.count >= 4 {
                params["url"] = pos[1]
                params["username"] = pos[2]
                params["password"] = pos[3]
            } else if pos.count == 3, gen || flags["password"] != nil {
                params["url"] = pos[1]
                params["username"] = pos[2]
                if let pw = flags["password"] { params["password"] = pw }
            } else if pos.count == 3, flags["user"] != nil || flags["username"] != nil {
                params["url"] = pos[1]
                params["password"] = pos[2]
            } else if flags["url"] != nil, (flags["password"] != nil || gen) {
                if let pw = flags["password"] { params["password"] = pw }
            } else {
                fputs("Usage: lino-agent password set <url> <username> <password> [--space <name|id>] [--notes <text>]\n       lino-agent password set <url> <username> --generate [--space <name|id>]\n", stderr)
                exit(2)
            }

        case "get", "show", "info":
            method = "password.get"
            guard pos.count >= 2 || flags["url"] != nil || flags["id"] != nil else {
                fputs("Usage: lino-agent password get <id|url> [username] [--space <name|id>|--all] [--reveal]\n", stderr)
                exit(2)
            }
            if pos.count >= 2 { params["query"] = pos[1] }
            if pos.count >= 3 { params["username"] = pos[2] }
            if let id = flags["id"] { params["id"] = id }

        case "rm", "remove", "delete", "del":
            method = "password.remove"
            guard pos.count >= 2 || flags["url"] != nil || flags["id"] != nil else {
                fputs("Usage: lino-agent password rm <id|url> [username] [--space <name|id>|--all] [--force]\n", stderr)
                exit(2)
            }
            if pos.count >= 2 { params["query"] = pos[1] }
            if pos.count >= 3 { params["username"] = pos[2] }
            if let id = flags["id"] { params["id"] = id }

        case "clear":
            method = "password.clear"
            if pos.count >= 2, params["space"] == nil { params["space"] = pos[1] }

        case "import", "import-csv":
            method = "password.import"
            let rawFile: String? = (pos.count >= 2 ? pos[1] : nil) ?? flags["file"] ?? flags["path"]
            if bools.contains("stdin") {
                let data = FileHandle.standardInput.readDataToEndOfFile()
                params["csv"] = String(data: data, encoding: .utf8) ?? ""
            } else if let rawFile {
                let expanded = (rawFile as NSString).expandingTildeInPath
                guard let csvText = try? String(contentsOfFile: expanded, encoding: .utf8) else {
                    fputs("Error: Could not read CSV file at '\(rawFile)'\n", stderr)
                    exit(1)
                }
                params["csv"] = csvText
            } else {
                fputs("Usage: lino-agent password import <csv_file> [--space <name|id>]\n", stderr)
                exit(2)
            }

        case "export", "export-csv":
            method = "password.export"
            if pos.count >= 2, params["out"] == nil {
                params["out"] = pos[1]
            }
            if params["out"] != nil {
                params["cli_writes_out"] = true
            }

        case "generate", "gen":
            method = "password.generate"

        case "fill", "autofill":
            method = "password.fill"
            if pos.count >= 2 { params["username"] = pos[1] }
            if let us = flags["user-selector"] ?? flags["username-selector"] { params["user_selector"] = us }
            if let ps = flags["pass-selector"] ?? flags["password-selector"] { params["pass_selector"] = ps }
            if bools.contains("submit") { params["submit"] = true }

        default:
            method = "password.list"
            if sub != "list" && sub != "ls" {
                params["url"] = pos[0]
            } else if pos.count >= 2 {
                params["url"] = pos[1]
            }
        }

    case "tabs":
        method = "tab.list"

    case "open":
        method = "tab.open"
        params["url"] = pos.first ?? "about:blank"
        if bools.contains("lite") { params["lite"] = true }
        if bools.contains("focus") { params["focus"] = true }
        if bools.contains("read") { params["observe"] = "read" }
        else if bools.contains("no-snap") { params["observe"] = "none" }
        else { params["observe"] = "snapshot" }

    case "close":
        method = "tab.close"
        if let t = pos.first { params["tab_id"] = t }

    case "switch":
        method = "tab.switch"
        if let t = pos.first { params["tab_id"] = t }

    case "focus":
        method = "tab.focus"
        if let t = pos.first { params["tab_id"] = t }

    case "handoff":
        method = "tab.handoff"
        if !pos.isEmpty { params["reason"] = pos.joined(separator: " ") }

    case "viewport":
        method = "tab.viewport"
        let spec = (pos.first ?? "desktop").lowercased()
        if ["mobile", "iphone", "tablet", "ipad", "desktop"].contains(spec) {
            params["preset"] = spec
        } else if spec.contains("x") {
            let parts = spec.split(separator: "x")
            if parts.count == 2, let w = Int(parts[0]), let h = Int(parts[1]) {
                params["width"] = w
                params["height"] = h
            }
        } else if pos.count >= 2, let w = Int(pos[0]), let h = Int(pos[1]) {
            params["width"] = w
            params["height"] = h
        } else {
            fputs("Usage: lino-agent viewport <mobile|tablet|desktop|WxH>\n", stderr)
            exit(2)
        }

    case "lite":
        method = "tab.lite"
        params["enabled"] = (pos.first ?? "on") != "off"
        if pos.count >= 2 { params["tab_id"] = pos[1] }

    case "goto":
        method = "nav.goto"
        params["url"] = pos.first ?? ""
        if bools.contains("read") { params["observe"] = "read" }
        else if bools.contains("no-snap") { params["observe"] = "none" }
        else { params["observe"] = "snapshot" }

    case "back":
        method = "nav.back"
    case "forward":
        method = "nav.forward"
    case "reload":
        method = "nav.reload"

    case "wait":
        method = "nav.wait"
        let until = pos.first ?? "network_idle"
        if let msVal = Int(until) {
            params["until"] = "ms"
            params["ms"] = msVal
        } else {
            params["until"] = until
            if pos.count >= 2 {
                switch until {
                case "text", "text_gone":
                    params["text"] = pos[1]
                case "url":
                    params["url"] = pos[1]
                case "fn":
                    params["expression"] = pos[1]
                case "ms":
                    if let msVal = Int(pos[1]) { params["ms"] = msVal }
                default:
                    params["selector"] = pos[1]
                }
            }
        }

    case "snapshot", "snap":
        method = "snapshot.capture"
        if bools.contains("all") { params["viewport"] = false }

    case "diff":
        method = "snapshot.diff"
        if bools.contains("all") { params["viewport"] = false }

    case "read":
        method = "inspect.read"
        if bools.contains("links") { params["links"] = true }
        if let offsetStr = flags["offset"], let offset = Int(offsetStr) {
            params["offset"] = offset
        }

    case "get":
        method = "inspect.get"
        guard let target = pos.first else {
            fputs("Usage: lino-agent get <ref|css>\n", stderr)
            exit(2)
        }
        assignTarget(target, to: &params)

    case "screenshot", "shot":
        method = "inspect.screenshot"
        if bools.contains("annotate") { params["annotate"] = true }
        if bools.contains("full-page") { params["full_page"] = true }
        if let mw = flags["max-width"], let mwInt = Int(mw) { params["max_width"] = mwInt }
        if let fmt = flags["format"] { params["format"] = fmt }

    case "find":
        guard pos.count >= 2 else {
            fputs("Usage: lino-agent find <role|text|label|placeholder|testid> <query> [--name <n>] [--nth N] [--click|--fill <val>]\n", stderr)
            exit(2)
        }
        let kind = pos[0].lowercased()
        let queryVal = pos[1]
        var locator: [String: Any] = [kind: queryVal]
        if let nameFlag = flags["name"] { locator["name"] = nameFlag }
        if let nthStr = flags["nth"], let nth = Int(nthStr) { locator["nth"] = nth }

        if bools.contains("click") {
            method = "act.run"
            params["steps"] = [["op": "click", "find": locator]]
        } else if let fillVal = flags["fill"] {
            method = "act.run"
            params["steps"] = [["op": "fill", "find": locator, "text": fillVal]]
        } else {
            method = "inspect.find"
            for (k, v) in locator { params[k] = v }
        }

    case "frames":
        method = "frame.list"

    case "frame":
        method = "frame.use"
        params["frame"] = pos.first ?? "main"

    case "dialog":
        method = "dialog.handle"
        let sub = pos.first ?? "status"
        if sub == "arm" {
            params["action"] = "arm"
            params["accept"] = (pos.count >= 2 ? pos[1].lowercased() : "accept") != "dismiss"
            if pos.count >= 3 { params["prompt_text"] = pos[2] }
        } else {
            params["action"] = sub
            if pos.count >= 2 { params["prompt_text"] = pos[1] }
            if bools.contains("arm") { params["arm"] = true }
        }

    case "downloads":
        method = "inspect.downloads"
        if let limStr = flags["limit"], let lim = Int(limStr) { params["limit"] = lim }

    case "upload":
        method = "act.run"
        guard pos.count >= 2 else {
            fputs("Usage: lino-agent upload <ref|css> <file1> [file2...]\n", stderr)
            exit(2)
        }
        var step: [String: Any] = ["op": "upload", "files": Array(pos.dropFirst())]
        assignTarget(pos[0], to: &step)
        params["steps"] = [step]

    case "logs":
        method = "inspect.logs"
        if bools.contains("enable") { params["enable"] = true }
        else if bools.contains("disable") { params["enable"] = false }
        if bools.contains("keep") { params["clear"] = false }
        if let lvl = flags["level"] { params["level"] = lvl }
        if let kind = flags["kind"] { params["kind"] = kind }
        if let flt = flags["filter"] { params["filter"] = flt }

    case "click", "dblclick", "hover", "rightclick", "contextmenu":
        method = "act.run"
        guard let target = pos.first else {
            fputs("Missing <ref|css> for \(cmd)\n", stderr)
            exit(2)
        }
        let opName = (cmd == "rightclick") ? "contextmenu" : cmd
        var step: [String: Any] = ["op": opName]
        assignTarget(target, to: &step)
        params["steps"] = [step]

    case "click-xy":
        method = "act.run"
        guard pos.count >= 2, let x = Double(pos[0]), let y = Double(pos[1]) else {
            fputs("Usage: lino-agent click-xy <x> <y>\n", stderr)
            exit(2)
        }
        params["steps"] = [["op": "click_xy", "x": x, "y": y]]

    case "drag":
        method = "act.run"
        guard pos.count >= 2 else {
            fputs("Usage: lino-agent drag <from_ref|css> <to_ref|css>\n", stderr)
            exit(2)
        }
        var step: [String: Any] = ["op": "drag"]
        assignTarget(pos[0], to: &step)
        let normTo = pos[1].hasPrefix("@") ? String(pos[1].dropFirst()) : pos[1]
        if normTo.hasPrefix("e"), Int(normTo.dropFirst()) != nil {
            step["to_ref"] = normTo
        } else {
            step["to_selector"] = pos[1]
        }
        if let s = flags["steps"], let si = Int(s) { step["steps"] = si }
        if let d = flags["duration"], let di = Int(d) { step["duration_ms"] = di }
        params["steps"] = [step]

    case "drag-xy":
        method = "act.run"
        guard pos.count >= 4,
              let x1 = Double(pos[0]), let y1 = Double(pos[1]),
              let x2 = Double(pos[2]), let y2 = Double(pos[3])
        else {
            fputs("Usage: lino-agent drag-xy <x1> <y1> <x2> <y2> [--steps N] [--duration ms]\n", stderr)
            exit(2)
        }
        var step: [String: Any] = ["op": "drag_xy", "from_x": x1, "from_y": y1, "to_x": x2, "to_y": y2]
        if let s = flags["steps"], let si = Int(s) { step["steps"] = si }
        if let d = flags["duration"], let di = Int(d) { step["duration_ms"] = di }
        params["steps"] = [step]

    case "fill", "type", "select":
        method = "act.run"
        guard pos.count >= 2 else {
            fputs("Usage: lino-agent \(cmd) <ref|css> <text>\n", stderr)
            exit(2)
        }
        var step: [String: Any] = ["op": cmd, "text": pos[1]]
        if cmd == "select" { step["value"] = pos[1] }
        if cmd == "type", let delayStr = flags["delay"], let delayMs = Int(delayStr) {
            step["delay_ms"] = delayMs
        }
        assignTarget(pos[0], to: &step)
        params["steps"] = [step]

    case "check":
        method = "act.run"
        guard let target = pos.first else {
            fputs("Usage: lino-agent check <ref|css> [--unchecked]\n", stderr)
            exit(2)
        }
        var step: [String: Any] = ["op": "check", "checked": !bools.contains("unchecked")]
        assignTarget(target, to: &step)
        params["steps"] = [step]

    case "press":
        method = "act.run"
        var step: [String: Any] = ["op": "press", "key": pos.first ?? "Enter"]
        if pos.count >= 2 { assignTarget(pos[1], to: &step) }
        params["steps"] = [step]

    case "scroll":
        method = "act.run"
        var step: [String: Any] = ["op": "scroll"]
        if let dxStr = flags["dx"], let dx = Int(dxStr) { step["dx"] = dx }
        if let dyStr = flags["dy"], let dy = Int(dyStr) { step["dy"] = dy }
        if let arg = pos.first {
            if ["up", "down", "left", "right"].contains(arg) {
                step["direction"] = arg
            } else {
                assignTarget(arg, to: &step)
            }
        } else if step["dx"] == nil && step["dy"] == nil {
            step["direction"] = "down"
        }
        params["steps"] = [step]

    case "batch":
        method = "act.run"
        let jsonStr: String
        if bools.contains("stdin") {
            let data = FileHandle.standardInput.readDataToEndOfFile()
            jsonStr = String(data: data, encoding: .utf8) ?? "[]"
        } else {
            jsonStr = pos.first ?? "[]"
        }
        guard let data = jsonStr.data(using: .utf8),
              let steps = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        else {
            fputs("Invalid JSON steps array\n", stderr)
            exit(2)
        }
        params["steps"] = steps
        if bools.contains("no-diff") { params["return"] = "none" }
        else if bools.contains("snap") || bools.contains("snapshot") { params["return"] = "snapshot" }

    case "eval":
        method = "eval"
        params["expression"] = pos.first ?? ""

    default:
        fputs("Unknown command: \(cmd)\n", stderr)
        printUsage()
        exit(2)
    }

    do {
        let resp = try UDSClient.send(payload: ["method": method, "params": params], autoLaunch: true)
        if bools.contains("json") {
            let out = try JSONSerialization.data(withJSONObject: resp, options: [.prettyPrinted, .sortedKeys])
            print(String(data: out, encoding: .utf8) ?? "{}")
        } else if let ok = resp["ok"] as? Bool, ok {
            if method == "password.export",
               let outPath = (flags["out"] ?? (pos.count >= 2 ? pos[1] : nil)),
               let csv = resp["csv"] as? String
            {
                let expanded = (outPath as NSString).expandingTildeInPath
                try csv.write(toFile: expanded, atomically: true, encoding: .utf8)
                let cnt = (resp["count"] as? Int) ?? 0
                print("Exported \(cnt) password(s) to \(expanded)")
            } else if let text = resp["text"] as? String {
                print(text)
            } else {
                print("ok")
            }
        } else {
            let code = resp["code"] as? String ?? "ERROR"
            let msg = resp["message"] as? String ?? "Failed"
            print("[\(code)] \(msg)")
            if let spaces = resp["spaces"] as? [[String: Any]] {
                for s in spaces {
                    let emoji = s["emoji"] as? String ?? ""
                    let name = s["name"] as? String ?? ""
                    let id = s["id"] as? String ?? ""
                    let tabs = s["tabs"] as? Int ?? 0
                    print("  \(emoji) \(name) (id=\(id), tabs=\(tabs))")
                }
            }
            exit(1)
        }
    } catch {
        fputs("Error: \(error.localizedDescription)\n", stderr)
        exit(1)
    }
}

main()
