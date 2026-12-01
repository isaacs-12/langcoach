// swift-tools-version: 5.9
//
// This package exists only to unit-test the app's platform-independent core
// (`LangCoach/LangCoach/Core`) with `swift test` — on macOS or Linux, no Xcode
// project or simulator needed. The app itself is built by the Xcode project,
// which compiles the very same source files as part of the app target.
import PackageDescription

let package = Package(
    name: "LangCoachCore",
    targets: [
        .target(name: "LangCoachCore", path: "LangCoach/LangCoach/Core"),
        .testTarget(name: "LangCoachCoreTests", dependencies: ["LangCoachCore"], path: "Tests/LangCoachCoreTests"),
    ]
)
