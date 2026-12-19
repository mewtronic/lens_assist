// swift-tools-version:5.9
// BuddyCore: Buddy's decision logic (routing, privacy, memory, safety, cost), kept free of
// iOS frameworks so `swift test` runs it on a Mac in seconds.
import PackageDescription

let package = Package(
    name: "BuddyCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "BuddyCore", targets: ["BuddyCore"])],
    targets: [
        .target(name: "BuddyCore"),
        // Evaluation suite as a plain executable: `swift run buddy-eval` (no Xcode needed).
        .executableTarget(name: "buddy-eval", dependencies: ["BuddyCore"]),
    ]
)
