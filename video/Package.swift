// swift-tools-version:6.4
import PackageDescription

// scripts/render-video.sh assembles this package in build/video/ with links to the
// checkout. Compile the app as a library of real views and inert debug fixtures.
// Its AppDelegate and entry point are deliberately absent.
let package = Package(
    name: "Tour",
    platforms: [.macOS("26.0")],
    targets: [
        .target(name: "AiTermCore", path: "App/AiTermCore",
                linkerSettings: [.linkedFramework("CoreWLAN"), .linkedFramework("IOKit"), .linkedFramework("CoreLocation")]),
        .target(name: "AiTermUI", path: "App/AiTermUI", exclude: ["README.md"]),
        .target(name: "AiTerm", dependencies: ["AiTermCore", "AiTermUI"], path: "App/AiTerm",
                exclude: ["Resources", "AiTermApp.swift"]),
        .executableTarget(name: "Tour", dependencies: ["AiTerm", "AiTermUI", "AiTermCore"], path: "Sources")
    ])
