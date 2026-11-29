// swift-tools-version: 6.4
//
// One target per language (SwiftPM can't mix them):
//   (Fabric view, ObjC++: podspec only)
//     ├─ TurboImageCore (C++20)
//     ├─ TurboImageLoaderAPI (ObjC seam)
//     └─ TurboImageNuke (Swift) → LoaderAPI, TINuke, TINukeUI
//
// Only for adapter tests and tvOS; apps use CocoaPods (ADR 0015).
// TODO: support apps once React Native's SwiftPM leaves preview.

import PackageDescription

// MARK: - Platforms
//
// Nuke 14's floor (above React Native's 15.1). Must match the podspec.
let iosDeploymentTarget = "16.0"
let tvosDeploymentTarget = iosDeploymentTarget

// MARK: - Targets

var targets: [Target] = [
  .target(
    name: "TurboImageCore",
    path: "cpp",
    exclude: ["tests", "CMakeLists.txt"],
    sources: ["src"],
    publicHeadersPath: "include"
  ),
  .target(
    name: "TurboImageLoaderAPI",
    path: "ios/LoaderAPI",
    publicHeadersPath: "include",
    linkerSettings: [.linkedFramework("UIKit")]
  ),
  .target(
    name: "TurboImageNuke",
    dependencies: [
      "TurboImageLoaderAPI",
      "TINuke",
      // Animated-image player.
      "TINukeUI",
    ],
    path: "ios/Nuke",
    swiftSettings: [.swiftLanguageMode(.v6)]
  ),
  .target(
    name: "TurboImageLiveText",
    dependencies: ["TurboImageLoaderAPI"],
    path: "ios/LiveText",
    swiftSettings: [.swiftLanguageMode(.v6)],
    // tvOS has no VisionKit; the source compiles to nothing there.
    linkerSettings: [.linkedFramework("VisionKit", .when(platforms: [.iOS]))]
  ),
]

// Nuke and NukeUI, renamed: the xcframeworks the podspec ships, built by
// scripts/build-nuke-xcframework.sh at native-versions.env's tag (RFC rules
// 6 and 7), so the tests run the binary apps get. Run `bun run vendor:nuke`
// first; to evaluate another tag, pass it to that script.
targets += [
  .binaryTarget(name: "TINuke", path: "ios/vendor/TINuke.xcframework"),
  .binaryTarget(name: "TINukeUI", path: "ios/vendor/TINukeUI.xcframework"),
]

let productTargets = [
  "TurboImageCore", "TurboImageLoaderAPI", "TurboImageNuke", "TurboImageLiveText",
]

// Covers what the smoke suite can't see, e.g. animation.
targets.append(
  .testTarget(
    name: "TurboImageNukeTests",
    dependencies: [
      "TurboImageNuke",
      "TurboImageLoaderAPI",
      "TINukeUI",
    ],
    path: "ios/Tests/NukeAdapterTests",
    swiftSettings: [.swiftLanguageMode(.v6)]
  )
)

let package = Package(
  name: "TurboImage",
  platforms: [.iOS(iosDeploymentTarget), .tvOS(tvosDeploymentTarget)],
  products: [
    .library(name: "TurboImage", targets: productTargets)
  ],
  targets: targets,
  cxxLanguageStandard: .cxx20
)
