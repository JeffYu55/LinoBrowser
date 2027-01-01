// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Lino",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .executable(name: "Lino", targets: ["Lino"])
    ],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.6.0"),
        .package(url: "https://github.com/krzysztofzablocki/Inject", from: "1.5.2"),
        .package(url: "https://github.com/AdguardTeam/SafariConverterLib", from: "4.3.4"),
        .package(url: "https://github.com/will-lumley/FaviconFinder", from: "5.1.5"),
    ],
    targets: [
        .executableTarget(
            name: "Lino",
            dependencies: [
                .product(name: "Sparkle", package: "Sparkle"),
                .product(name: "Inject", package: "Inject"),
                .product(name: "ContentBlockerConverter", package: "SafariConverterLib"),
                .product(name: "FaviconFinder", package: "FaviconFinder"),
            ],
            path: "lino",
            exclude: [
                "Assets",
                "Info",
                "Preview Content",
                "Resources",
                "Shared/EmojiPicker/emoji-set.json",
            ],
            swiftSettings: [
                .unsafeFlags(["-I", "lino/Resources/lib"]),
            ],
            linkerSettings: [
                .unsafeFlags([
                    "-L", "lino/Resources/lib",
                    "-llino_cable",
                    "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks",
                ]),
                .linkedFramework("WebKit"),
                .linkedFramework("AuthenticationServices"),
                .linkedFramework("Network"),
                .linkedFramework("LocalAuthentication"),
                .linkedFramework("CoreBluetooth"),
                .linkedFramework("Security"),
            ]
        ),
    ],
    swiftLanguageModes: [.v5]
)
