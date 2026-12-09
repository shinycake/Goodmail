// swift-tools-version: 6.2

import PackageDescription

// What tests in any package need to control: a clock that moves only when the test moves it, and answers that come
// when the test says. The standard library only, so tests on Linux use it too; no app target links it.
//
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
    name: "TestSupport",
    platforms: [.iOS("27.0"), .watchOS("27.0"), .macCatalyst("27.0")],
    products: [.library(name: "TestSupport", targets: ["TestSupport"])],
    targets: [.target(name: "TestSupport", swiftSettings: strictSwift)],
    swiftLanguageModes: [.v6]
)
