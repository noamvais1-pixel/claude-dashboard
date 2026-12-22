// swift-tools-version:6.0
import PackageDescription

// Command Line Tools only (no Xcode): swift-testing lives outside the default
// search paths, so the test target points at it explicitly (harmless with Xcode).
let cltDev = "/Library/Developer/CommandLineTools/Library/Developer"
let testingFlags: [String] = ["-F", "\(cltDev)/Frameworks"]
let testingLinker: [String] = [
    "-F", "\(cltDev)/Frameworks",
    "-Xlinker", "-rpath", "-Xlinker", "\(cltDev)/Frameworks",
    "-Xlinker", "-rpath", "-Xlinker", "\(cltDev)/usr/lib",
]

let package = Package(
    name: "ClaudeDashboard",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "ClaudeDashboard", targets: ["ClaudeDashboard"]),
    ],
    targets: [
        .target(name: "DashboardCore"),
        .executableTarget(
            name: "ClaudeDashboard",
            dependencies: ["DashboardCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "DashboardCoreTests",
            dependencies: ["DashboardCore"],
            swiftSettings: [.unsafeFlags(testingFlags)],
            linkerSettings: [.unsafeFlags(testingLinker)]
        ),
    ]
)
