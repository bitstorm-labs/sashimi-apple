// swift-tools-version: 5.9
import PackageDescription

// Dependency manifest only, not a buildable package. The apps are built by
// Xcode from project.yml (XcodeGen): that file attaches Nuke/NukeUI to
// both the tvOS app and SashimiMobile, and MPVKit to the tvOS app, so SwiftPM has no
// targets to compile here and `swift build` is not a build check.
//
// It exists so Dependabot has a manifest to bump and Package.resolved to
// refresh. Keep the pins identical to project.yml; scripts/check-package-pins.rb
// fails CI when they drift. MPVKit is pinned only in project.yml, deliberately
// out of Dependabot's reach.
let package = Package(
    name: "Sashimi",
    platforms: [
        .iOS(.v17),
        .tvOS(.v17)
    ],
    dependencies: [
        .package(url: "https://github.com/kean/Nuke.git", exact: "13.2.3"),
    ],
    targets: []
)
