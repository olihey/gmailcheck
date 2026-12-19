// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "GmailCheck",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(name: "GmailCheck", targets: ["GmailCheck"])
    ],
    targets: [
        .executableTarget(
            name: "GmailCheck",
            path: "Sources/GmailCheck",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("Security"),
                .linkedFramework("CryptoKit"),
                .linkedFramework("ServiceManagement")
            ]
        ),
        .testTarget(
            name: "GmailCheckTests",
            dependencies: ["GmailCheck"],
            path: "Tests/GmailCheckTests"
        )
    ]
)
