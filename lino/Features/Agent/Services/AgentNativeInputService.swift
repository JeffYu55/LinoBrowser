import AppKit
import Carbon.HIToolbox
import Foundation
import WebKit

/// Dispatches genuine AppKit `NSEvent` mouse and keyboard events directly into a target `WKWebView`
/// in-process so web pages observe real `isTrusted === true` native input events WITHOUT activating
/// Lino, WITHOUT raising or focusing any window, and WITHOUT moving the user's real OS mouse cursor.
@MainActor
final class AgentNativeInputService {
    static let shared = AgentNativeInputService()

    private static let nativeOps: Set<String> = [
        "click", "dblclick", "contextmenu", "hover",
        "click_xy", "drag", "drag_xy",
        "fill", "type", "press", "check"
    ]
    private static let timerQueue = DispatchQueue(
        label: "com.linobrowser.agent.native-input-timer",
        qos: .userInteractive
    )

    private let backgroundHostWindows = NSMapTable<WKWebView, NSWindow>.weakToStrongObjects()
    private var lastPointerByWebView: [ObjectIdentifier: CGPoint] = [:]
    private var nextEventNumber: Int = 100

    private init() {}

    /// High-precision `.strict` timer sleep immune to macOS background App Nap timer coalescing.
    private func preciseSleepMs(_ ms: Int) async {
        guard ms > 0 else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let timer = DispatchSource.makeTimerSource(flags: .strict, queue: Self.timerQueue)
            timer.schedule(deadline: .now() + .milliseconds(ms), leeway: .nanoseconds(0))
            timer.setEventHandler {
                timer.cancel()
                continuation.resume()
            }
            timer.resume()
        }
    }

    nonisolated static func shouldHandleNatively(_ step: [String: Any]) -> Bool {
        if let explicit = step["native"] as? Bool, !explicit {
            return false
        }
        guard let op = step["op"] as? String else { return false }
        return nativeOps.contains(op)
    }

    // MARK: - Step Execution Entry Point

    /// Executes a single pointer/keyboard step using native AppKit `NSEvent`s.
    /// Returns the last pointer position (in WebView CSS coordinates) if a pointer action occurred.
    @discardableResult
    func executeStep(
        _ step: [String: Any],
        page: BrowserPage,
        frameID: String
    ) async throws -> CGPoint? {
        let op = (step["op"] as? String) ?? ""
        page.setBackgroundSuspensionDisabled(true)
        page.receivesPointerEvents = true
        let webView = page.agentWebView

        switch op {
        case "hover":
            let target = try await resolveElementCenter(step: step, page: page, frameID: frameID)
            try await withHostedWebView(webView) { window in
                await movePointerSmoothly(to: target.point, on: webView, window: window, steps: 5, durationMs: 35)
                await preciseSleepMs(20)
            }
            return target.point

        case "click":
            let target = try await resolveElementCenter(step: step, page: page, frameID: frameID)
            try await withHostedWebView(webView) { window in
                await performClick(at: target.point, on: webView, window: window, clickCount: 1, rightButton: false)
            }
            return target.point

        case "dblclick":
            let target = try await resolveElementCenter(step: step, page: page, frameID: frameID)
            try await withHostedWebView(webView) { window in
                await performClick(at: target.point, on: webView, window: window, clickCount: 2, rightButton: false)
            }
            return target.point

        case "contextmenu":
            let target = try await resolveElementCenter(step: step, page: page, frameID: frameID)
            page.setSuppressNativeContextMenu(true)
            defer { page.setSuppressNativeContextMenu(false) }
            try await withHostedWebView(webView) { window in
                await performClick(at: target.point, on: webView, window: window, clickCount: 1, rightButton: true)
                await preciseSleepMs(25)
            }
            return target.point

        case "click_xy":
            guard let rawX = numberParam(step["x"]), let rawY = numberParam(step["y"]) else {
                throw AgentError(code: .invalidParams, message: "click_xy requires numeric 'x' and 'y'.")
            }
            let offset = await resolveFrameOffset(frameID: frameID, page: page)
            let pt = CGPoint(x: rawX + offset.x, y: rawY + offset.y)
            try await withHostedWebView(webView) { window in
                await performClick(at: pt, on: webView, window: window, clickCount: 1, rightButton: false)
            }
            return pt

        case "drag", "drag_xy":
            let startPt: CGPoint
            let endPt: CGPoint
            let offset = await resolveFrameOffset(frameID: frameID, page: page)
            if let fx = numberParam(step["from_x"]), let fy = numberParam(step["from_y"]),
               let tx = numberParam(step["to_x"]), let ty = numberParam(step["to_y"])
            {
                startPt = CGPoint(x: fx + offset.x, y: fy + offset.y)
                endPt = CGPoint(x: tx + offset.x, y: ty + offset.y)
            } else {
                let fromTarget = try await resolveElementCenter(step: step, page: page, frameID: frameID)
                var toSpec: [String: Any] = [:]
                if let tr = step["to_ref"] { toSpec["ref"] = tr }
                if let ts = step["to_selector"] { toSpec["selector"] = ts }
                if let tf = step["to_find"] { toSpec["find"] = tf }
                let toTarget = try await resolveElementCenter(step: toSpec, page: page, frameID: frameID)
                startPt = fromTarget.point
                endPt = toTarget.point
            }
            let stepsCount = max(6, min((step["steps"] as? Int) ?? 20, 80))
            let durationMs = max(80, min((step["duration_ms"] as? Int) ?? 280, 4000))
            try await withHostedWebView(webView) { window in
                await performDrag(from: startPt, to: endPt, on: webView, window: window, steps: stepsCount, durationMs: durationMs)
            }
            return endPt

        case "check":
            let desired = (step["checked"] as? Bool) ?? true
            let target = try await resolveElementCenter(step: step, page: page, frameID: frameID)
            if target.checked != desired {
                try await withHostedWebView(webView) { window in
                    await performClick(at: target.point, on: webView, window: window, clickCount: 1, rightButton: false)
                }
            }
            return target.point

        case "fill":
            let text = (step["text"] as? String) ?? (step["value"] as? String) ?? ""
            let target = try await resolveElementCenter(step: step, page: page, frameID: frameID)
            let perCharMs = (step["delay_ms"] as? Int) ?? (text.count > 120 ? 2 : 12)
            try await withHostedWebView(webView) { window in
                await performClick(at: target.point, on: webView, window: window, clickCount: 1, rightButton: false)
                await preciseSleepMs(35)
                focusWebViewSilently(webView, in: window)
                webView.selectAll(nil)
                await preciseSleepMs(20)
                await sendNativeKey(chars: "\u{7F}", charsNoMods: "\u{7F}", keyCode: UInt16(kVK_Delete), modifiers: [], on: webView, window: window)
                await preciseSleepMs(20)
                await typeStringNatively(text, delayMs: perCharMs, on: webView, window: window)
            }
            return target.point

        case "type":
            let text = (step["text"] as? String) ?? (step["value"] as? String) ?? ""
            let perCharMs = max(0, min((step["delay_ms"] as? Int) ?? 24, 500))
            let hasTarget = step["ref"] != nil || step["selector"] != nil || step["find"] != nil
            var pointer: CGPoint? = nil
            if hasTarget {
                let target = try await resolveElementCenter(step: step, page: page, frameID: frameID)
                pointer = target.point
                try await withHostedWebView(webView) { window in
                    await performClick(at: target.point, on: webView, window: window, clickCount: 1, rightButton: false)
                    await preciseSleepMs(35)
                    focusWebViewSilently(webView, in: window)
                    await typeStringNatively(text, delayMs: perCharMs, on: webView, window: window)
                }
            } else {
                try await withHostedWebView(webView) { window in
                    focusWebViewSilently(webView, in: window)
                    await typeStringNatively(text, delayMs: perCharMs, on: webView, window: window)
                }
            }
            return pointer

        case "press":
            let keySpec = (step["key"] as? String) ?? "Enter"
            let hasTarget = step["ref"] != nil || step["selector"] != nil || step["find"] != nil
            var pointer: CGPoint? = nil
            if hasTarget {
                let target = try await resolveElementCenter(step: step, page: page, frameID: frameID)
                pointer = target.point
                try await withHostedWebView(webView) { window in
                    await performClick(at: target.point, on: webView, window: window, clickCount: 1, rightButton: false)
                    await preciseSleepMs(30)
                    focusWebViewSilently(webView, in: window)
                    await pressKeyCombo(keySpec, on: webView, window: window)
                }
            } else {
                try await withHostedWebView(webView) { window in
                    focusWebViewSilently(webView, in: window)
                    await pressKeyCombo(keySpec, on: webView, window: window)
                }
            }
            return pointer

        default:
            throw AgentError(code: .invalidParams, message: "Unsupported native input op: \(op)")
        }
    }

    // MARK: - Background Hosting (Zero Focus Stealing)

    /// Mounts a detached background agent `BrowserPage` into a genuine opaque `NSWindow` ordered
    /// directly underneath Lino's main browser window (never activating Lino, never stealing focus,
    /// never intercepting user clicks) so WebKit keeps a live compositor surface and never suspends.
    func ensureBackgroundHosted(_ page: BrowserPage) {
        page.setBackgroundSuspensionDisabled(true)
        page.receivesPointerEvents = true
        let webView = page.agentWebView
        if webView.isHidden,
           let host = webView.superview as? BrowserPageHostView,
           host.hostedContentView !== webView
        {
            host.detach(contentView: webView)
        }
        guard webView.window == nil else { return }
        webView.isHidden = false
        _ = ensureOpaqueBackgroundWindow(for: webView)
    }

    /// Detaches and closes the offscreen host `NSWindow` for a `WKWebView` being torn down
    /// so no retain cycle or orphan host window remains.
    func releaseBackgroundHost(for webView: WKWebView) {
        lastPointerByWebView.removeValue(forKey: ObjectIdentifier(webView))
        guard let win = backgroundHostWindows.object(forKey: webView) else { return }
        backgroundHostWindows.removeObject(forKey: webView)
        if webView.superview === win.contentView {
            webView.removeFromSuperview()
        }
        win.orderOut(nil)
        win.close()
    }

    private func withHostedWebView<T>(
        _ webView: WKWebView,
        operation: (NSWindow) async throws -> T
    ) async rethrows -> T {
        // If this tab was parked in BrowserPageHostView's warm hidden stack, detach it into our
        // opaque offscreen host window so AppKit/WebKit deliver genuine pointer & keyboard events.
        if webView.isHidden,
           let host = webView.superview as? BrowserPageHostView,
           host.hostedContentView !== webView
        {
            host.detach(contentView: webView)
        }
        if let existingWindow = webView.window {
            return try await operation(existingWindow)
        }
        webView.isHidden = false
        let host = ensureOpaqueBackgroundWindow(for: webView)
        return try await operation(host)
    }

    private func ensureOpaqueBackgroundWindow(for webView: WKWebView) -> NSWindow {
        let targetSize = CGSize(
            width: max(320, webView.bounds.width > 1 ? webView.bounds.width : 1280),
            height: max(240, webView.bounds.height > 1 ? webView.bounds.height : 800)
        )
        let mainBrowserWindow = NSApp.windows.first(where: { win in
            win.contentView != nil
                && win.canBecomeMain
                && !win.isExcludedFromWindowsMenu
                && win.identifier?.rawValue != "LinoAgentOffscreenHost"
                && win.identifier?.rawValue != "LinoSpaceHubWindow"
        })

        let win: NSWindow
        if let existing = backgroundHostWindows.object(forKey: webView) {
            win = existing
        } else {
            let origin: NSPoint
            if let mainFrame = mainBrowserWindow?.frame {
                origin = NSPoint(
                    x: mainFrame.minX + max(0, (mainFrame.width - targetSize.width) / 2),
                    y: mainFrame.minY + max(0, (mainFrame.height - targetSize.height) / 2)
                )
            } else {
                origin = NSScreen.main?.visibleFrame.origin ?? .zero
            }
            let created = NSWindow(
                contentRect: NSRect(origin: origin, size: targetSize),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            created.identifier = NSUserInterfaceItemIdentifier("LinoAgentOffscreenHost")
            created.isExcludedFromWindowsMenu = true
            created.isOpaque = true
            created.alphaValue = 1.0
            created.hasShadow = false
            created.ignoresMouseEvents = true
            created.isReleasedWhenClosed = false
            created.collectionBehavior = [.transient, .ignoresCycle]
            if let mainNum = mainBrowserWindow?.windowNumber, mainNum > 0 {
                created.order(.below, relativeTo: mainNum)
            } else {
                created.orderBack(nil)
            }
            backgroundHostWindows.setObject(created, forKey: webView)
            win = created
        }

        win.setContentSize(targetSize)
        webView.frame = CGRect(origin: .zero, size: targetSize)
        if webView.superview !== win.contentView {
            win.contentView?.addSubview(webView)
        }
        webView.layoutSubtreeIfNeeded()
        if let mainNum = mainBrowserWindow?.windowNumber, mainNum > 0 {
            win.order(.below, relativeTo: mainNum)
        } else {
            win.orderBack(nil)
        }
        return win
    }

    /// Sets `webView` as firstResponder inside its own window WITHOUT activating the app or raising the window.
    private func focusWebViewSilently(_ webView: WKWebView, in window: NSWindow) {
        if window.firstResponder !== webView {
            window.makeFirstResponder(webView)
        }
    }

    // MARK: - Element & Iframe Coordinate Resolution

    private struct ResolvedTarget {
        let point: CGPoint
        let checked: Bool?
        let tag: String
    }

    private func resolveElementCenter(
        step: [String: Any],
        page: BrowserPage,
        frameID: String
    ) async throws -> ResolvedTarget {
        var targetSpec: [String: Any] = [:]
        if let ref = step["ref"] { targetSpec["ref"] = ref }
        if let sel = step["selector"] { targetSpec["selector"] = sel }
        if let find = step["find"] { targetSpec["find"] = find }

        guard !targetSpec.isEmpty else {
            throw AgentError(code: .invalidParams, message: "Missing target ('ref', 'selector', or 'find').")
        }

        let obs = AgentObservationService.shared
        // Resolve element, scroll it into the viewport center, and read fresh rect in one call
        let js = """
        const info = window.__linoAgent.getInfo(spec);
        if (!info || !info.ref) { throw new Error('TARGET_NOT_FOUND'); }
        const r = window.__linoAgent.getElementRect(info.ref);
        return {
            ref: info.ref,
            tag: info.tag || '',
            disabled: Boolean(info.disabled),
            checked: info.checked === undefined ? null : info.checked,
            x: r.x + r.width / 2,
            y: r.y + r.height / 2,
            width: r.width,
            height: r.height
        };
        """
        let raw: Any?
        do {
            raw = try await obs.callWithRuntime(
                on: page,
                body: js,
                arguments: ["spec": targetSpec],
                frameID: frameID
            )
        } catch {
            let msg = error.localizedDescription
            if msg.contains("REF_STALE") {
                throw AgentError(code: .refStale, message: msg)
            }
            throw AgentError(code: .executionFailed, message: "Target resolution failed: \(msg)")
        }

        guard let dict = raw as? [String: Any],
              let x = numberParam(dict["x"]),
              let y = numberParam(dict["y"])
        else {
            throw AgentError(code: .executionFailed, message: "Could not locate element bounding box.")
        }

        let offset = await resolveFrameOffset(frameID: frameID, page: page)
        let center = CGPoint(x: x + offset.x, y: y + offset.y)
        let checked = dict["checked"] as? Bool
        let tag = (dict["tag"] as? String) ?? ""
        return ResolvedTarget(point: center, checked: checked, tag: tag)
    }

    private func resolveFrameOffset(frameID: String, page: BrowserPage) async -> CGPoint {
        guard frameID != "main" else { return .zero }
        guard let frame = page.listAgentFrames().first(where: { $0.frameID == frameID }) else {
            return .zero
        }
        let js = """
        const frames = Array.from(document.querySelectorAll('iframe'));
        for (const f of frames) {
            const src = f.src || '';
            let matches = (src && src === targetURL);
            if (!matches && targetOrigin && src) {
                try { matches = (new URL(src, location.href).origin === targetOrigin); } catch (_) {}
            }
            if (matches) {
                const r = f.getBoundingClientRect();
                return { x: r.left, y: r.top };
            }
        }
        return { x: 0, y: 0 };
        """
        let obs = AgentObservationService.shared
        if let dict = try? await obs.callWithRuntime(
            on: page,
            body: js,
            arguments: ["targetURL": frame.url, "targetOrigin": frame.origin],
            frameID: "main"
        ) as? [String: Any],
           let x = numberParam(dict["x"]),
           let y = numberParam(dict["y"])
        {
            return CGPoint(x: x, y: y)
        }
        return .zero
    }

    // MARK: - Low-Level AppKit Mouse Primitives

    private func toWindowPoint(cssPoint: CGPoint, on webView: WKWebView) -> NSPoint {
        let zoom = max(webView.pageZoom, 0.01)
        let localX = cssPoint.x * zoom
        let localY = webView.isFlipped
            ? (cssPoint.y * zoom)
            : (webView.bounds.height - cssPoint.y * zoom)
        return webView.convert(NSPoint(x: localX, y: localY), to: nil)
    }

    private func dispatchMouse(
        _ type: NSEvent.EventType,
        cssPoint: CGPoint,
        on webView: WKWebView,
        window: NSWindow,
        clickCount: Int = 1,
        modifiers: NSEvent.ModifierFlags = []
    ) {
        let winPt = toWindowPoint(cssPoint: cssPoint, on: webView)
        let ts = ProcessInfo.processInfo.systemUptime
        nextEventNumber &+= 1
        // WebKit macOS drops `mouseMoved:` on non-key background windows (`![window isKeyWindow]`),
        // whereas `mouseDragged:` unconditionally forwards `WebMouseEvent::Type::MouseMove` to WebContent
        // (with `buttons: 0` when no mouseDown is active, firing genuine `isTrusted` hover/mousemove events).
        let useDragForBackgroundHover = (type == .mouseMoved && !window.isKeyWindow)
        let effectiveType: NSEvent.EventType = useDragForBackgroundHover ? .leftMouseDragged : type
        let pressure: Float = (!useDragForBackgroundHover && (type == .leftMouseDown || type == .leftMouseDragged || type == .rightMouseDown)) ? 1.0 : 0.0
        guard let event = NSEvent.mouseEvent(
            with: effectiveType,
            location: winPt,
            modifierFlags: modifiers,
            timestamp: ts,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: nextEventNumber,
            clickCount: clickCount,
            pressure: pressure
        ) else { return }

        lastPointerByWebView[ObjectIdentifier(webView)] = cssPoint

        switch type {
        case .mouseMoved:
            if useDragForBackgroundHover {
                webView.mouseDragged(with: event)
            } else {
                webView.mouseMoved(with: event)
            }
        case .leftMouseDown:
            webView.mouseDown(with: event)
        case .leftMouseDragged:
            webView.mouseDragged(with: event)
        case .leftMouseUp:
            webView.mouseUp(with: event)
        case .rightMouseDown:
            webView.rightMouseDown(with: event)
        case .rightMouseUp:
            webView.rightMouseUp(with: event)
        default:
            break
        }
    }

    private func movePointerSmoothly(
        to target: CGPoint,
        on webView: WKWebView,
        window: NSWindow,
        steps: Int,
        durationMs: Int
    ) async {
        let key = ObjectIdentifier(webView)
        let start = lastPointerByWebView[key] ?? CGPoint(
            x: max(10, target.x - 40),
            y: max(10, target.y - 25)
        )
        let count = max(1, steps)
        let stepDelayMs = max(3, durationMs / count)
        for i in 1...count {
            let t = Double(i) / Double(count)
            // Ease-out cubic
            let eased = 1.0 - pow(1.0 - t, 3.0)
            let x = start.x + (target.x - start.x) * eased
            let y = start.y + (target.y - start.y) * eased
            dispatchMouse(.mouseMoved, cssPoint: CGPoint(x: x, y: y), on: webView, window: window, clickCount: 0)
            if i < count {
                await preciseSleepMs(stepDelayMs)
            }
        }
    }

    private func performClick(
        at point: CGPoint,
        on webView: WKWebView,
        window: NSWindow,
        clickCount: Int,
        rightButton: Bool
    ) async {
        await movePointerSmoothly(to: point, on: webView, window: window, steps: 5, durationMs: 30)
        await preciseSleepMs(15)

        if rightButton {
            dispatchMouse(.rightMouseDown, cssPoint: point, on: webView, window: window, clickCount: 1)
            await preciseSleepMs(30)
            dispatchMouse(.rightMouseUp, cssPoint: point, on: webView, window: window, clickCount: 1)
        } else {
            for c in 1...max(1, clickCount) {
                dispatchMouse(.leftMouseDown, cssPoint: point, on: webView, window: window, clickCount: c)
                await preciseSleepMs(Int.random(in: 24...48))
                dispatchMouse(.leftMouseUp, cssPoint: point, on: webView, window: window, clickCount: c)
                if c < clickCount {
                    await preciseSleepMs(35)
                }
            }
        }
        await preciseSleepMs(20)
    }

    private func performDrag(
        from start: CGPoint,
        to end: CGPoint,
        on webView: WKWebView,
        window: NSWindow,
        steps: Int,
        durationMs: Int
    ) async {
        await movePointerSmoothly(to: start, on: webView, window: window, steps: 6, durationMs: 40)
        await preciseSleepMs(25)

        dispatchMouse(.leftMouseDown, cssPoint: start, on: webView, window: window, clickCount: 1)
        await preciseSleepMs(45)

        let stepDelayMs = max(6, durationMs / max(1, steps))
        for i in 1...steps {
            let t = Double(i) / Double(steps)
            // Ease-in-out quad with subtle natural vertical variance on mid-flight
            let eased = t < 0.5 ? 2.0 * t * t : 1.0 - pow(-2.0 * t + 2.0, 2.0) / 2.0
            let arc = (i < steps) ? sin(t * .pi) * Double.random(in: -1.5...1.5) : 0.0
            let x = start.x + (end.x - start.x) * eased
            let y = start.y + (end.y - start.y) * eased + arc
            dispatchMouse(.leftMouseDragged, cssPoint: CGPoint(x: x, y: y), on: webView, window: window, clickCount: 1)
            await preciseSleepMs(stepDelayMs)
        }

        await preciseSleepMs(35)
        dispatchMouse(.leftMouseUp, cssPoint: end, on: webView, window: window, clickCount: 1)
        await preciseSleepMs(30)
    }

    // MARK: - Low-Level AppKit Keyboard Primitives

    private func typeStringNatively(
        _ text: String,
        delayMs: Int,
        on webView: WKWebView,
        window: NSWindow
    ) async {
        for ch in text {
            if ch == "\n" || ch == "\r" {
                await sendNativeKey(chars: "\r", charsNoMods: "\r", keyCode: UInt16(kVK_Return), modifiers: [], on: webView, window: window)
            } else if ch == "\t" {
                await sendNativeKey(chars: "\t", charsNoMods: "\t", keyCode: UInt16(kVK_Tab), modifiers: [], on: webView, window: window)
            } else {
                let s = String(ch)
                let info = keyInfo(forCharacter: ch)
                await sendNativeKey(
                    chars: s,
                    charsNoMods: info.unshifted,
                    keyCode: info.keyCode,
                    modifiers: info.modifiers,
                    on: webView,
                    window: window
                )
            }
            if delayMs > 0 {
                let jitter = delayMs >= 10 ? Int.random(in: -4...6) : 0
                let sleepMs = max(1, delayMs + jitter)
                await preciseSleepMs(sleepMs)
            }
        }
        await preciseSleepMs(25)
    }

    private func pressKeyCombo(
        _ rawCombo: String,
        on webView: WKWebView,
        window: NSWindow
    ) async {
        let parts = rawCombo.split(separator: "+").map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
        guard !parts.isEmpty else { return }

        var mods: NSEvent.ModifierFlags = []
        let mainKey = parts.last ?? "Enter"
        for mod in parts.dropLast() {
            switch mod.lowercased() {
            case "meta", "cmd", "command", "super": mods.insert(.command)
            case "ctrl", "control": mods.insert(.control)
            case "alt", "option", "opt": mods.insert(.option)
            case "shift": mods.insert(.shift)
            default: break
            }
        }

        // Handle standard macOS Cmd edit shortcuts via responder selectors so they work reliably in background windows
        if mods == [.command] {
            switch mainKey.lowercased() {
            case "a":
                webView.selectAll(nil)
                await preciseSleepMs(20)
                return
            case "c":
                NSApp.sendAction(#selector(NSText.copy(_:)), to: webView, from: nil)
                await preciseSleepMs(20)
                return
            case "v":
                NSApp.sendAction(#selector(NSText.paste(_:)), to: webView, from: nil)
                await preciseSleepMs(20)
                return
            case "x":
                NSApp.sendAction(#selector(NSText.cut(_:)), to: webView, from: nil)
                await preciseSleepMs(20)
                return
            default:
                break
            }
        }

        let resolved = namedKeyInfo(mainKey)
        let finalMods = mods.union(resolved.modifiers)
        await sendNativeKey(
            chars: resolved.chars,
            charsNoMods: resolved.unshifted,
            keyCode: resolved.keyCode,
            modifiers: finalMods,
            on: webView,
            window: window
        )
        await preciseSleepMs(20)
    }

    private func sendNativeKey(
        chars: String,
        charsNoMods: String,
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags,
        on webView: WKWebView,
        window: NSWindow
    ) async {
        let ts = ProcessInfo.processInfo.systemUptime
        if let kd = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: modifiers,
            timestamp: ts,
            windowNumber: window.windowNumber,
            context: nil,
            characters: chars,
            charactersIgnoringModifiers: charsNoMods,
            isARepeat: false,
            keyCode: keyCode
        ) {
            webView.keyDown(with: kd)
        }
        await preciseSleepMs(Int.random(in: 8...18))
        if let ku = NSEvent.keyEvent(
            with: .keyUp,
            location: .zero,
            modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            characters: chars,
            charactersIgnoringModifiers: charsNoMods,
            isARepeat: false,
            keyCode: keyCode
        ) {
            webView.keyUp(with: ku)
        }
    }

    // MARK: - macOS Virtual KeyCode Mapping

    private struct KeyInfo {
        let chars: String
        let unshifted: String
        let keyCode: UInt16
        let modifiers: NSEvent.ModifierFlags
    }

    private func namedKeyInfo(_ key: String) -> KeyInfo {
        switch key.lowercased() {
        case "enter", "return":
            return KeyInfo(chars: "\r", unshifted: "\r", keyCode: UInt16(kVK_Return), modifiers: [])
        case "tab":
            return KeyInfo(chars: "\t", unshifted: "\t", keyCode: UInt16(kVK_Tab), modifiers: [])
        case "escape", "esc":
            return KeyInfo(chars: "\u{1B}", unshifted: "\u{1B}", keyCode: UInt16(kVK_Escape), modifiers: [])
        case "backspace":
            return KeyInfo(chars: "\u{7F}", unshifted: "\u{7F}", keyCode: UInt16(kVK_Delete), modifiers: [])
        case "delete", "forwarddelete":
            return KeyInfo(chars: String(UnicodeScalar(NSDeleteFunctionKey)!), unshifted: String(UnicodeScalar(NSDeleteFunctionKey)!), keyCode: UInt16(kVK_ForwardDelete), modifiers: [])
        case "space", " ":
            return KeyInfo(chars: " ", unshifted: " ", keyCode: UInt16(kVK_Space), modifiers: [])
        case "arrowup", "up":
            let s = String(UnicodeScalar(NSUpArrowFunctionKey)!)
            return KeyInfo(chars: s, unshifted: s, keyCode: UInt16(kVK_UpArrow), modifiers: [.numericPad, .function])
        case "arrowdown", "down":
            let s = String(UnicodeScalar(NSDownArrowFunctionKey)!)
            return KeyInfo(chars: s, unshifted: s, keyCode: UInt16(kVK_DownArrow), modifiers: [.numericPad, .function])
        case "arrowleft", "left":
            let s = String(UnicodeScalar(NSLeftArrowFunctionKey)!)
            return KeyInfo(chars: s, unshifted: s, keyCode: UInt16(kVK_LeftArrow), modifiers: [.numericPad, .function])
        case "arrowright", "right":
            let s = String(UnicodeScalar(NSRightArrowFunctionKey)!)
            return KeyInfo(chars: s, unshifted: s, keyCode: UInt16(kVK_RightArrow), modifiers: [.numericPad, .function])
        case "home":
            let s = String(UnicodeScalar(NSHomeFunctionKey)!)
            return KeyInfo(chars: s, unshifted: s, keyCode: UInt16(kVK_Home), modifiers: [.function])
        case "end":
            let s = String(UnicodeScalar(NSEndFunctionKey)!)
            return KeyInfo(chars: s, unshifted: s, keyCode: UInt16(kVK_End), modifiers: [.function])
        case "pageup":
            let s = String(UnicodeScalar(NSPageUpFunctionKey)!)
            return KeyInfo(chars: s, unshifted: s, keyCode: UInt16(kVK_PageUp), modifiers: [.function])
        case "pagedown":
            let s = String(UnicodeScalar(NSPageDownFunctionKey)!)
            return KeyInfo(chars: s, unshifted: s, keyCode: UInt16(kVK_PageDown), modifiers: [.function])
        default:
            if let ch = key.first {
                return keyInfo(forCharacter: ch)
            }
            return KeyInfo(chars: key, unshifted: key, keyCode: 0, modifiers: [])
        }
    }

    private func keyInfo(forCharacter ch: Character) -> KeyInfo {
        let s = String(ch)
        let lower = s.lowercased()
        let isUpper = (s != lower)

        let letterCodes: [String: Int] = [
            "a": kVK_ANSI_A, "b": kVK_ANSI_B, "c": kVK_ANSI_C, "d": kVK_ANSI_D,
            "e": kVK_ANSI_E, "f": kVK_ANSI_F, "g": kVK_ANSI_G, "h": kVK_ANSI_H,
            "i": kVK_ANSI_I, "j": kVK_ANSI_J, "k": kVK_ANSI_K, "l": kVK_ANSI_L,
            "m": kVK_ANSI_M, "n": kVK_ANSI_N, "o": kVK_ANSI_O, "p": kVK_ANSI_P,
            "q": kVK_ANSI_Q, "r": kVK_ANSI_R, "s": kVK_ANSI_S, "t": kVK_ANSI_T,
            "u": kVK_ANSI_U, "v": kVK_ANSI_V, "w": kVK_ANSI_W, "x": kVK_ANSI_X,
            "y": kVK_ANSI_Y, "z": kVK_ANSI_Z
        ]
        if let code = letterCodes[lower] {
            return KeyInfo(chars: s, unshifted: lower, keyCode: UInt16(code), modifiers: isUpper ? [.shift] : [])
        }

        let directCodes: [Character: Int] = [
            "0": kVK_ANSI_0, "1": kVK_ANSI_1, "2": kVK_ANSI_2, "3": kVK_ANSI_3, "4": kVK_ANSI_4,
            "5": kVK_ANSI_5, "6": kVK_ANSI_6, "7": kVK_ANSI_7, "8": kVK_ANSI_8, "9": kVK_ANSI_9,
            " ": kVK_Space, "-": kVK_ANSI_Minus, "=": kVK_ANSI_Equal, "[": kVK_ANSI_LeftBracket,
            "]": kVK_ANSI_RightBracket, "\\": kVK_ANSI_Backslash, ";": kVK_ANSI_Semicolon,
            "'": kVK_ANSI_Quote, ",": kVK_ANSI_Comma, ".": kVK_ANSI_Period, "/": kVK_ANSI_Slash,
            "`": kVK_ANSI_Grave
        ]
        if let code = directCodes[ch] {
            return KeyInfo(chars: s, unshifted: s, keyCode: UInt16(code), modifiers: [])
        }

        let shiftedMap: [Character: (String, Int)] = [
            "!": ("1", kVK_ANSI_1), "@": ("2", kVK_ANSI_2), "#": ("3", kVK_ANSI_3),
            "$": ("4", kVK_ANSI_4), "%": ("5", kVK_ANSI_5), "^": ("6", kVK_ANSI_6),
            "&": ("7", kVK_ANSI_7), "*": ("8", kVK_ANSI_8), "(": ("9", kVK_ANSI_9),
            ")": ("0", kVK_ANSI_0), "_": ("-", kVK_ANSI_Minus), "+": ("=", kVK_ANSI_Equal),
            "{": ("[", kVK_ANSI_LeftBracket), "}": ("]", kVK_ANSI_RightBracket),
            "|": ("\\", kVK_ANSI_Backslash), ":": (";", kVK_ANSI_Semicolon),
            "\"": ("'", kVK_ANSI_Quote), "<": (",", kVK_ANSI_Comma),
            ">": (".", kVK_ANSI_Period), "?": ("/", kVK_ANSI_Slash), "~": ("`", kVK_ANSI_Grave)
        ]
        if let (base, code) = shiftedMap[ch] {
            return KeyInfo(chars: s, unshifted: base, keyCode: UInt16(code), modifiers: [.shift])
        }

        // Non-ASCII / Unicode characters (e.g. Chinese, accented letters, emoji)
        return KeyInfo(chars: s, unshifted: s, keyCode: 0, modifiers: [])
    }

    private func numberParam(_ raw: Any?) -> Double? {
        if let d = raw as? Double { return d }
        if let i = raw as? Int { return Double(i) }
        if let n = raw as? NSNumber { return n.doubleValue }
        if let s = raw as? String, let d = Double(s) { return d }
        return nil
    }
}
