// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "FanPilot",
    platforms: [.macOS("27.0")],
    products: [
        .executable(name: "FanPilot", targets: ["FanPilot"]),
        .executable(name: "FanPilotHelper", targets: ["FanPilotHelper"])
    ],
    targets: [
        .target(name: "CSMC", linkerSettings: [.linkedFramework("IOKit")]),
        .target(name: "FanPilotCore", dependencies: ["CSMC"]),
        .executableTarget(name: "FanPilot", dependencies: ["FanPilotCore"]),
        .executableTarget(name: "FanPilotHelper", dependencies: ["FanPilotCore", "CSMC"]),
        .testTarget(name: "FanPilotCoreTests", dependencies: ["FanPilotCore", "CSMC"]),
        .testTarget(name: "FanPilotAppTests", dependencies: ["FanPilot", "FanPilotCore"]),
        .testTarget(name: "FanPilotHelperTests", dependencies: ["FanPilotHelper", "FanPilotCore"])
    ]
)
