// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "TokenLedger",
    defaultLocalization: "en",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "TokenLedger", targets: ["TokenLedger"]),
        .executable(name: "ledger", targets: ["ledger"]),
    ],
    dependencies: [
        // Codex compresses its older logs with zstd
        .package(url: "https://github.com/facebook/zstd.git", exact: "1.5.7"),
    ],
    targets: [
        .target(name: "LedgerCore", dependencies: [.product(name: "libzstd", package: "zstd")], linkerSettings: [.linkedLibrary("sqlite3")]),
        .executableTarget(name: "TokenLedger", dependencies: ["LedgerCore"]),
        .executableTarget(name: "ledger", dependencies: ["LedgerCore"]),
        .testTarget(name: "LedgerCoreTests", dependencies: ["LedgerCore"]),
    ],
    swiftLanguageModes: [.v5]
)
