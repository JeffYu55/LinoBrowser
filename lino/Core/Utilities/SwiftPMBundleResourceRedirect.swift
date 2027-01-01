import Foundation
import ObjectiveC.runtime

/// Redirects SwiftPM-generated `Bundle.module` lookups from `<App>.app/<name>.bundle`
/// to `<App>.app/Contents/Resources/<name>.bundle`.
///
/// When built with `swift build` instead of `xcodebuild`, SwiftPM's generated
/// `resource_bundle_accessor.swift` checks `Bundle.main.bundleURL` (the `.app` root)
/// and then falls back to the build machine's `.build/...` directory. On macOS,
/// placing resource bundles at the `.app` root violates strict code-signing/sealing
/// rules, so they live in `Contents/Resources/`. Without this redirect, dependencies
/// such as `swift-psl` (`swift-psl_PublicSuffixList.bundle`) trap with `fatalError`
/// (`EXC_BAD_INSTRUCTION`) on any machine that lacks the original `.build` directory.
enum SwiftPMBundleResourceRedirect {
    private static let installOnce: Void = {
        guard let original = class_getInstanceMethod(Bundle.self, #selector(Bundle.init(path:))),
              let swizzled = class_getInstanceMethod(Bundle.self, #selector(Bundle.init(lino_initWithRedirectedPath:)))
        else {
            return
        }
        method_exchangeImplementations(original, swizzled)
    }()

    static func install() {
        _ = installOnce
    }
}

private extension Bundle {
    private static let mainBundleRootPrefix: String = {
        let path = Bundle.main.bundleURL.standardizedFileURL.path
        return path.hasSuffix("/") ? path : path + "/"
    }()

    @objc dynamic convenience init?(lino_initWithRedirectedPath path: String) {
        if path.hasSuffix(".bundle"),
           path.hasPrefix(Self.mainBundleRootPrefix)
        {
            let relative = String(path.dropFirst(Self.mainBundleRootPrefix.count))
            if !relative.contains("/"),
               !FileManager.default.fileExists(atPath: path),
               let resourceURL = Bundle.main.resourceURL?.appendingPathComponent(relative),
               FileManager.default.fileExists(atPath: resourceURL.path)
            {
                self.init(lino_initWithRedirectedPath: resourceURL.path)
                return
            }
        }
        self.init(lino_initWithRedirectedPath: path)
    }
}
