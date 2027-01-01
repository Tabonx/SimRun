// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Kit",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [.library(name: "Kit", targets: ["Kit"]), .library(name: "Words", type: .dynamic, targets: ["Words"])],
    targets: [.target(name: "Kit", resources: [.process("Motto.txt")]), .target(name: "Words")]
)
