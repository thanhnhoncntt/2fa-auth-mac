// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "TwoFAAuth",
    platforms: [.macOS(.v14)],
    targets: [
        // Logic without UI (Base32, TOTP, otpauth links, the account list, the local API), fully unit-tested.
        .target(name: "TwoFACore"),
        // The menu bar app: status item, popover, global shortcuts, screen QR scan, Keychain.
        .executableTarget(name: "TwoFAAuth", dependencies: ["TwoFACore"]),
        .testTarget(name: "TwoFACoreTests", dependencies: ["TwoFACore"]),
    ]
)
