# Building and testing Sashimi

What to install, and the commands from a clean checkout to a tested build.

## Versions

| Tool | Version | Notes |
|------|---------|-------|
| Xcode, iPhone / iPad / Mac app | 27.3 | Xcode 27 (Swift 6.4) or later is required |
| Xcode, Apple TV app | 26.3 | What CI tests and ships with. It also builds with Xcode 27.3 |
| Oldest system the apps run on | tvOS 17, iOS / iPadOS 17 | Siri and Shortcuts actions need iOS 27 |
| XcodeGen | 2.44 or later | Not pinned. CI takes Homebrew's current version |
| SwiftLint | 0.63.0 | Pinned. Other versions report other problems |

These versions change. If this table and [`ci.yml`](../.github/workflows/ci.yml)
disagree, `ci.yml` is right: it has the Xcode table at the top and the SwiftLint
version in the `swiftlint` job. Why the Apple TV app is on an older Xcode is in
[RELEASING.md](RELEASING.md#toolchains--ci-builds-with-what-ships).

### If you only have Xcode 26

You can build, run and test the Apple TV app (the `Sashimi` scheme). The iPhone,
iPad and Mac app (`SashimiMobile`) stops with "SashimiMobile needs Xcode 27",
because its Siri and Shortcuts actions use the iOS 27 SDK. There is no reduced
build without them. If your change touches `Shared/`, say in the PR that you
couldn't build `SashimiMobile`; CI builds and tests it.

### Two Xcodes side by side

Choose one for the current terminal, without changing the default:

```bash
export DEVELOPER_DIR="/path/to/Xcode.app/Contents/Developer"
xcodebuild -version
```

### SwiftLint 0.63.0

`brew install swiftlint` gives the newest version. For the one CI uses, take
`portable_swiftlint.zip` from the
[0.63.0 release](https://github.com/realm/SwiftLint/releases/tag/0.63.0), or run
CI's container:

```bash
docker run --rm -v "$PWD:/work" -w /work ghcr.io/realm/swiftlint:0.63.0 swiftlint lint --strict
```

## From a clean checkout

```bash
git clone https://github.com/bitstorm-labs/sashimi-apple.git
cd sashimi-apple
brew install xcodegen
git config core.hooksPath .githooks
xcodegen generate
```

`./scripts/setup.sh` does the last two steps and checks your tools. Run
`xcodegen generate` again after a pull or when you add a file. The project file
is generated from `project.yml`, so don't edit it.

### iPhone and iPad (Xcode 27.3)

```bash
xcodebuild -downloadPlatform iOS        # once, if the iOS simulator is missing
xcrun simctl create sashimi-iphone "iPhone 17"

xcodebuild test -project Sashimi.xcodeproj -scheme SashimiMobile \
  -destination 'platform=iOS Simulator,name=sashimi-iphone' \
  CODE_SIGNING_ALLOWED=NO
```

### Apple TV (Xcode 26.3)

```bash
xcodebuild -downloadPlatform tvOS       # once, if the tvOS simulator is missing
xcrun simctl create sashimi-atv "Apple TV 4K (3rd generation)"

xcodebuild test -project Sashimi.xcodeproj -scheme Sashimi \
  -destination 'platform=tvOS Simulator,name=sashimi-atv' \
  CODE_SIGNING_ALLOWED=NO
```

To run one test class, add `-only-testing:SashimiTests/<class>` (Apple TV) or
`-only-testing:SashimiMobileTests/<class>` (iPhone).

### Mac (Xcode 27.3)

CI builds the Mac app and has no tests for it.

```bash
xcodebuild build -project Sashimi.xcodeproj -scheme SashimiMobile \
  -destination 'generic/platform=macOS,variant=Mac Catalyst' \
  -configuration Debug CODE_SIGNING_ALLOWED=NO
```

## Checking Siri and Shortcuts on iOS 27

The actions in `SashimiMobile/AppIntents/` only exist on iOS 27 and later. First
make sure that the simulator is on iOS 27, then build, install and open the app:

```bash
xcrun simctl list devices | grep -E -- '-- iOS|sashimi-iphone'

xcodebuild build -project Sashimi.xcodeproj -scheme SashimiMobile \
  -destination 'platform=iOS Simulator,name=sashimi-iphone' \
  -configuration Debug -derivedDataPath build/DerivedData

xcrun simctl boot sashimi-iphone
xcrun simctl install sashimi-iphone \
  build/DerivedData/Build/Products/Debug-iphonesimulator/SashimiMobile.app
xcrun simctl launch sashimi-iphone com.mondominator.sashimi
```

Leave signing on here: without it the app can't use the Keychain and your sign-in
isn't kept. Then sign in, open the Shortcuts app and look for Sashimi's actions.

Speaking to Siri has to be checked on a real iPhone or iPad with iOS 27. Choose
your own team under Signing & Capabilities and run the app from Xcode.

### Tests for these actions

`SashimiMobileTests/` calls the actions directly, with a stubbed server. That is
the supported way, and CI runs it on an iOS 27 simulator.

We don't use Apple's `AppIntentsTesting`. It runs an app's actions from outside
the app, and [Apple's guide](https://developer.apple.com/documentation/appintentstesting/testing-your-app-intents-code)
says that such tests belong in a UI testing bundle, signed by the same team as
the app. Sashimi has unit test bundles only, and CI builds without signing. Using
it would take a new test target and a signed-in app to test against.
