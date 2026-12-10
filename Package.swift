// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Hop",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "Hop",
            path: "Hop",
            // Bundled into Hop.app by scripts/build-app.sh, not by SwiftPM.
            exclude: ["Resources", "Info.plist"]
        ),
        .executableTarget(
            name: "hop-forwarder",
            path: "Forwarder"
        ),
    ]
)
