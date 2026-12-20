// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "DT2SampleManager", platforms: [.macOS(.v14)],
    products: [.executable(name: "DT2SampleManager", targets: ["DT2SampleManager"])],
    targets: [.executableTarget(name: "DT2SampleManager"),
              .testTarget(name: "DT2SampleManagerTests", dependencies: ["DT2SampleManager"])])
