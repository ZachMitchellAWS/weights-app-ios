// swift-tools-version: 5.9
import PackageDescription
let package = Package(name: "BullMuscleMap", platforms: [.iOS(.v16)], products: [
    .library(name: "BullMuscleMap", targets: ["BullMuscleMap"])
], targets: [.target(name: "BullMuscleMap", resources: [.process("Resources")])])
