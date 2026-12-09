// swift-tools-version: 5.10
//
// Copyright 2026 Titan Virtual Corp.
// SPDX-License-Identifier: Apache-2.0
//
// The floor is 5.10, not 5.9: `Client.testProtocolClasses` is declared
// `nonisolated(unsafe)` (Client.swift), which the Swift 5.9 compiler rejects
// with "'nonisolated' can not be applied to stored properties". That is the
// only post-5.9 construct in the package — audited across Sources, Tests and
// Examples — so 5.10 is the exact floor the code needs, verified by building,
// not inferred from the one line. A floor declared below what the source uses
// is a package that does not build on the toolchain it advertises.

import PackageDescription

let package = Package(
    name: "eventium-swift",
    // The floors are what async/await and the concurrency checking below
    // need. A platform in this list that nothing builds against is a claim
    // nobody checked; CI builds on Linux, and the Apple platforms are
    // declared from the language features used rather than tested, which
    // the README says plainly.
    platforms: [
        .macOS(.v12),
        .iOS(.v15),
        .tvOS(.v15),
        .watchOS(.v8),
    ],
    products: [
        .library(name: "Eventium", targets: ["Eventium"]),
    ],
    // No dependencies. Transport is URLSession and JSON is JSONSerialization,
    // both from Foundation; adding AsyncHTTPClient would impose SwiftNIO on
    // every consumer to gain nothing this SDK needs.
    dependencies: [],
    targets: [
        .target(
            name: "Eventium",
            dependencies: [],
            // The pinned contract, shipped with the package so
            // Contract.version needs no network call.
            resources: [.copy("openapi.json")],
            swiftSettings: [
                .enableUpcomingFeature("ExistentialAny"),
                .enableExperimentalFeature("StrictConcurrency"),
            ]
        ),
        // Worked examples, compiled by CI. A README snippet that nothing
        // builds stops compiling the first time an API changes, and nobody
        // finds out until a developer copies it.
        .executableTarget(
            name: "EventiumExamples",
            dependencies: ["Eventium"],
            path: "Examples"
        ),
        // No test resources: every fixture in this suite is built inline, so
        // a declared Fixtures directory would be a resource nothing reads --
        // the same empty claim as a platform nothing builds against.
        .testTarget(
            name: "EventiumTests",
            dependencies: ["Eventium"]
        ),
    ]
)
