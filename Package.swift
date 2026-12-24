// swift-tools-version: 5.10
import PackageDescription
let package = Package(name: "GlassCore", platforms: [.macOS("26.0"), .iOS("26.0")],
  products: [.library(name: "GlassCore", targets: ["GlassCore"])],
  targets: [.target(name: "GlassCore", path: "Shared"),
            .testTarget(name: "GlassTests", dependencies: ["GlassCore"], path: "Tests")])
