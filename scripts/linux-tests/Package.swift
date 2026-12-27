// swift-tools-version: 5.10
// The kit's modules that need no Apple framework, built for Linux. run.py copies this next to the
// sources it prepares and sets KIT_MODULES; nothing here is part of the app.
import Foundation
import PackageDescription

let modules = (ProcessInfo.processInfo.environment["KIT_MODULES"] ?? "").split(separator: ",").map(String.init)
let shims: [String] = ["AudioToolbox", "CommonCrypto", "CoreGraphics", "CryptoKit", "LinuxShims", "Network", "Security", "os"]
let shimTargets: [Target.Dependency] = shims.map { .target(name: $0) }
// Every file sees LinuxShims: Foundation's networking and XML are modules of their own on Linux.
let settings: [SwiftSetting] = [.unsafeFlags(["-Xfrontend", "-import-module", "-Xfrontend", "LinuxShims"])]
let siblings: [String: [Target.Dependency]] = ["BitChordCore": [], "Connect": ["BitChordCore", "PlaybackQueue"]]

var targets: [Target] = shims.map { name in
    let crypto: [Target.Dependency] = name == "CryptoKit" ? [.product(name: "Crypto", package: "swift-crypto")] : []
    return .target(name: name, dependencies: crypto, path: "Shims/\(name)")
}
targets.append(.target(name: "BitChordTestSupport", dependencies: ["BitChordCore"], path: "Sources/BitChordTestSupport", swiftSettings: settings))
for name in modules {
    let own: [Target.Dependency] = siblings[name] ?? ["BitChordCore"]
    targets.append(.target(name: name, dependencies: own + shimTargets, path: "Sources/\(name)", swiftSettings: settings))
    let tested: [Target.Dependency] = [.target(name: name), "BitChordTestSupport"]
    targets.append(.testTarget(name: "\(name)Tests", dependencies: tested + shimTargets, path: "Tests/\(name)Tests",
                               resources: [.copy("Fixtures")], swiftSettings: settings))
}

let package = Package(name: "BitChordKitOnLinux", defaultLocalization: "en",
                      dependencies: [.package(url: "https://github.com/apple/swift-crypto.git", from: "3.12.3")],
                      targets: targets)
