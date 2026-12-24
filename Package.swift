// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "PulseBar",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "PulseBar", targets: ["PulseBar"])
    ],
    targets: [
        .executableTarget(
            name: "PulseBar",
            path: "Sources/PulseBar",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("IOBluetooth"),
                .linkedFramework("Carbon"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("CoreWLAN"),
                .linkedFramework("Network"),
                .linkedFramework("UserNotifications")
            ]
        )
    ]
)
