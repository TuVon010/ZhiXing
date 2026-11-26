// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ZhiXing",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "SyncCore", targets: ["SyncCore"]),
               .executable(name: "ZhiXingApp", targets: ["ZhiXingApp"])],
    targets: [.target(name: "SyncCore"),
              .executableTarget(name: "ZhiXingApp", dependencies: ["SyncCore"])]
)
