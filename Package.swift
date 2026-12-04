// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "PersonalBots",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "BotsCore", targets: ["BotsCore"]), .executable(name: "PersonalBots", targets: ["PersonalBots"])],
    targets: [
        .target(name: "BotsCore"),
        .executableTarget(name: "PersonalBots", dependencies: ["BotsCore"], resources: [.process("Resources")]),
        .testTarget(name: "BotsCoreTests", dependencies: ["BotsCore"], resources: [.copy("Fixtures")]),
        .testTarget(name: "AppModelTests", dependencies: ["PersonalBots", "BotsCore"])
    ]
)
