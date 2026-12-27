// swift-tools-version: 5.9

// ONNX Runtime for Automix, assembled here because Microsoft took down both of its sources in
// late 2026: the microsoft/onnxruntime-swift-package-manager repository and the
// download.onnxruntime.ai pod archives its manifest pointed at.
//
// The same two pieces, from sources Microsoft still publishes, put in place by
// scripts/vendor-onnxruntime.sh (nothing but this manifest is committed):
//   objectivec/              the Objective-C bindings from microsoft/onnxruntime at v1.24.2 —
//                            the same tree (4f2470ea) the Swift package's 1.24.2 carried
//   onnxruntime.xcframework  the iOS xcframework from Microsoft's Microsoft.ML.OnnxRuntime
//                            1.24.2 NuGet package, which the pod archive was built from
//
// Otherwise this is that package's own manifest (MIT, Copyright (c) Microsoft Corporation), less
// its ONNX Runtime Extensions product, which nothing here uses.

import PackageDescription

let package = Package(
    name: "onnxruntime",
    platforms: [.iOS(.v15),
                .macOS(.v14)],
    products: [
        .library(name: "onnxruntime",
                 type: .static,
                 targets: ["OnnxRuntimeBindings"]),
    ],
    dependencies: [],
    targets: [
        .target(name: "OnnxRuntimeBindings",
                dependencies: ["onnxruntime"],
                path: "objectivec",
                exclude: ["ReadMe.md", "format_objc.sh", "test", "docs",
                            "ort_checkpoint.mm",
                            "ort_checkpoint_internal.h",
                            "ort_training_session_internal.h",
                            "ort_training_session.mm",
                            "include/ort_checkpoint.h",
                            "include/ort_training_session.h",
                            "include/onnxruntime_training.h"],
                cxxSettings: [
                    .define("SPM_BUILD"),
                ]),
        .binaryTarget(name: "onnxruntime", path: "onnxruntime.xcframework"),
    ],
    cxxLanguageStandard: .cxx17
)
