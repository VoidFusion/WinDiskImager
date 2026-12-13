// swift-tools-version: 6.0
//
// WinDiskImager - Windows USB installer creator for macOS
// Copyright (C) 2026 WinDiskImager contributors
// Based on WinDiskWriter, Copyright (C) 2023 TechUnRestricted
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published by
// the Free Software Foundation, either version 3 of the License, or
// (at your option) any later version. See LICENSE.

import PackageDescription

let package = Package(
    name: "WinDiskImager",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "WinDiskImager", targets: ["WinDiskImagerApp"]),
        .executable(name: "windiskimager-cli", targets: ["windiskimager-cli"]),
        .library(name: "WinDiskImagerCore", targets: ["WinDiskImagerCore"]),
    ],
    targets: [
        // wimlib 1.14.5 (https://wimlib.net), vendored. GPLv3+ / LGPLv2.1+.
        .target(
            name: "CWimlib",
            path: "Sources/CWimlib",
            sources: ["src"],
            publicHeadersPath: "include",
            cSettings: [
                .headerSearchPath("internal"),
                .define("HAVE_CONFIG_H"),
                .define("BUILDING_WIMLIB"),
                .unsafeFlags([
                    "-std=gnu99",
                    "-fno-common",
                    "-fvisibility=hidden",
                    "-Wno-everything",
                    "-fno-modules",
                ]),
            ]
        ),
        .target(
            name: "WinDiskImagerCore",
            dependencies: ["CWimlib"],
            path: "Sources/WinDiskImagerCore"
        ),
        .executableTarget(
            name: "windiskimager-cli",
            dependencies: ["WinDiskImagerCore"],
            path: "Sources/windiskimager-cli"
        ),
        .executableTarget(
            name: "WinDiskImagerApp",
            dependencies: ["WinDiskImagerCore"],
            path: "Sources/WinDiskImagerApp"
        ),
        .testTarget(
            name: "WinDiskImagerCoreTests",
            dependencies: ["WinDiskImagerCore", "CWimlib"],
            path: "Tests/WinDiskImagerCoreTests"
        ),
    ]
)
