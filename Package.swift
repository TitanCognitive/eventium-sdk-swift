// swift-tools-version: 5.9
//
// Copyright 2026 Titan Virtual Corp.
// SPDX-License-Identifier: Apache-2.0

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
