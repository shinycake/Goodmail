// swift-tools-version: 6.2

import PackageDescription

// Apple Intelligence in Goodmail: the one engine every feature sends requests to Apple's Foundation Models through,
// choosing the on-device model or Private Cloud Compute for each, and smart snooze's reading of an email. It imports
// FoundationModels and DataDetection, which Linux lacks, so its pure logic lives in MailCore and is tested there.
// The strictest Swift the toolchain offers, the same in every manifest and the app targets (ADR-021). scripts/check
// fails when this list drifts from scripts/strict-swift.
let strictSwift: [SwiftSetting] = [
    .enableUpcomingFeature("ExistentialAny"),
    .enableUpcomingFeature("ImmutableWeakCaptures"),
    .enableUpcomingFeature("InferIsolatedConformances"),
    .enableUpcomingFeature("InternalImportsByDefault"),
    .enableUpcomingFeature("MemberImportVisibility"),
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableExperimentalFeature("Lifetimes"),
    .strictMemorySafety(),
    .treatAllWarnings(as: .error),
]

let package = Package(
    name: "MailSense",
    platforms: [.iOS("27.0"), .macCatalyst("27.0")],
    products: [.library(name: "MailSense", targets: ["MailSense"])],
    dependencies: [.package(path: "../MailCore")],
    targets: [
        .target(name: "MailSense", dependencies: ["MailCore"], swiftSettings: strictSwift),
        .testTarget(name: "MailSenseTests", dependencies: ["MailSense"], swiftSettings: strictSwift),
    ],
    swiftLanguageModes: [.v6]
)
