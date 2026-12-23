// swift-tools-version: 6.0
import PackageDescription

#if os(Windows)
let package = Package(
    name: "Beepbar",
    products: [
        .library(name: "BeepbarCore", type: .dynamic, targets: ["BeepbarHeadlessSwift"]),
    ],
    dependencies: [.package(url: "https://github.com/apple/swift-crypto", from: "3.0.0")],
    targets: [
        .target(name: "CSQLite", linkerSettings: [.linkedLibrary("sqlite3")]),
        .target(name: "CWinHTTP", linkerSettings: [.linkedLibrary("winhttp")]),
        .target(name: "CWinFilesystem", linkerSettings: [
            .linkedLibrary("advapi32"), .linkedLibrary("ole32"), .linkedLibrary("shell32"), .linkedLibrary("uuid"),
        ]),
        .target(name: "BeepbarCore", dependencies: ["CSQLite", "CWinHTTP", "CWinFilesystem", .product(name: "Crypto", package: "swift-crypto")]),
        .target(name: "BeepbarEngine", dependencies: ["BeepbarCore"], linkerSettings: [.linkedLibrary("crypt32")]),
        .target(name: "BeepbarHeadlessSwift", dependencies: ["BeepbarEngine", "BeepbarCore"]),
        .testTarget(name: "BeepbarEngineTests", dependencies: ["BeepbarEngine", "BeepbarCore", "BeepbarHeadlessSwift", "CWinFilesystem"]),
        // Still excluded; each needs a Windows FileStore API (#509) unless noted:
        //  - FileStore test hooks (`counters`, `hashCount`, `beforeMove`/`syncDirectory`/`hardLink` init, `meansNoHardLinks`):
        //    CourseFolderRenamerTests, DirectoryTraversalProfileTests, ExistingRegularFilesSafetyTests,
        //    FileHashCancellationTests, FileStoreTests, InstallHashReuseTests, SyncCoordinatorEndToEndTests,
        //    TrashWithoutHardLinksTests, WorkCountersTests (also POSIX fsync/linkat/utimensat/geteuid fixtures);
        //  - RemoteDownloaderTests: BSD-socket loopback fixture and POSIX file calls need a Winsock port (#510).
        .testTarget(name: "BeepbarCoreTests", dependencies: ["BeepbarCore", .product(name: "Crypto", package: "swift-crypto")], exclude: [
            "CourseFolderRenamerTests.swift", "DirectoryTraversalProfileTests.swift", "ExistingRegularFilesSafetyTests.swift",
            "FileHashCancellationTests.swift", "FileStoreTests.swift", "InstallHashReuseTests.swift",
            "RemoteDownloaderTests.swift", "SyncCoordinatorEndToEndTests.swift", "TrashWithoutHardLinksTests.swift",
            "WorkCountersTests.swift",
        ]),
    ]
)
#elseif os(Linux)
// Linux builds run the BeepbarCore test suite (scripts/linux-core-tests.sh).
// The app, Sparkle and the benchmark harness need
// AppKit, WebKit and Mach APIs, so they are left out of the manifest here; macOS keeps the full
// package below, unchanged. CryptoKit is replaced by swift-crypto, which mirrors its API.
let package = Package(
    name: "Beepbar",
    products: [
        .library(name: "BeepbarCore", targets: ["BeepbarCore"]),
        .library(name: "BeepbarHeadless", type: .dynamic, targets: ["BeepbarHeadlessSwift"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-crypto", from: "3.0.0"),
    ],
    targets: [
        .target(
            name: "CSQLite",
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        // `renameat2` and friends, which Glibc's Swift overlay does not expose.
        .target(name: "CLinuxCompat"),
        .target(
            name: "BeepbarCore",
            dependencies: ["CSQLite", "CLinuxCompat", .product(name: "Crypto", package: "swift-crypto")]
        ),
        .target(name: "BeepbarEngine", dependencies: ["BeepbarCore"]),
        .target(name: "BeepbarHeadlessSwift", dependencies: ["BeepbarEngine", "BeepbarCore"]),
        .testTarget(name: "BeepbarCoreTests", dependencies: ["BeepbarCore"]),
        .testTarget(name: "BeepbarEngineTests", dependencies: ["BeepbarEngine", "BeepbarCore", "BeepbarHeadlessSwift"]),
    ]
)
#else
let package = Package(
    name: "Beepbar",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "BeepbarCore", targets: ["BeepbarCore"]),
        // The Xcode project links Swift package products; the pbxproj link is added with #464.
        .library(name: "BeepbarEngine", targets: ["BeepbarEngine"]),
        .library(name: "BeepbarHeadless", type: .dynamic, targets: ["BeepbarHeadlessSwift"]),
        .executable(name: "Beepbar", targets: ["BeepbarApp"]),
        // On-demand benchmarks (docs/benchmarks.md); never part of the app.
        .executable(name: "beepbar-bench", targets: ["BeepbarBenchmarks"]),
    ],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.10.0"),
    ],
    targets: [
        .target(
            name: "CSQLite",
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .target(name: "BeepbarCore", dependencies: ["CSQLite"]),
        .target(name: "BeepbarEngine", dependencies: ["BeepbarCore"]),
        .executableTarget(
            name: "BeepbarApp",
            dependencies: ["BeepbarCore", "BeepbarEngine", .product(name: "Sparkle", package: "Sparkle")],
            resources: [.copy("Resources/privacy-notice.md")],
            linkerSettings: [.linkedFramework("WebKit")]
        ),
        .target(name: "BeepbarBenchmarkKit", dependencies: ["BeepbarCore"]),
        .executableTarget(name: "BeepbarBenchmarks", dependencies: ["BeepbarBenchmarkKit"]),
        .target(name: "BeepbarHeadlessSwift", dependencies: ["BeepbarEngine", "BeepbarCore"]),
        .testTarget(name: "BeepbarCoreTests", dependencies: ["BeepbarCore"]),
        .testTarget(name: "BeepbarEngineTests", dependencies: ["BeepbarEngine", "BeepbarCore", "BeepbarHeadlessSwift"]),
        .testTarget(name: "BeepbarBenchmarkKitTests", dependencies: ["BeepbarBenchmarkKit", "BeepbarCore"]),
        .testTarget(name: "BeepbarAppTests", dependencies: ["BeepbarApp", "BeepbarEngine"]),
    ]
)
#endif
