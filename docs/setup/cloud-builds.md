# iOS and Mac builds on Linux cloud workers

Claude cloud sessions run on Linux without Xcode. They compile every package and its tests for iOS (`arm64-apple-ios`) with [xtool](https://github.com/xtool-org/xtool)'s Darwin SDK, so package work can leave the Mac (ADR-017). They compile the app's packages for Mac Catalyst too (`arm64-apple-ios27.0-macabi`, ADR-032), so a change that breaks the Mac app fails the check. Linux has no iOS simulator, and xtool doesn't have one either. So cloud sessions run the tests of the packages that also build for Linux, natively: MailCore, GmailProvider, IMAPProvider, OutlookProvider, MailStore, PlaneGame and FieldDiagnostics. The Mac's `scripts/check` runs everything, including MailUI's tests and the app's launch tests.

## In a cloud session

Nothing to do. Setup runs on its own, in two ways:

- When a session starts inside this repository, the SessionStart hook (`.claude/hooks/session-start.sh`) runs it.
- A session with several repositories attached, such as this one and `goodmail-sdk`, starts in their parent folder, and Claude Code doesn't load this repository's hooks there. So `scripts/check` and `scripts/ios-build` run `scripts/cloud/ensure` first, and that runs setup when something is missing.

Setup also enables the tracked git hooks. Its first run in a fresh container takes about two minutes. Later runs find everything installed and return at once. The setup log is at `/tmp/goodmail-cloud-setup.log`. `ensure` clears the variables git sets for hooks, so a setup that a commit's hook starts can't write `goodmail-sdk`'s clone into the commit, and it holds a lock, so checks in parallel worktrees wait for one setup instead of replacing the SDK under each other's builds. In a multi-repository session, run `scripts/check --lint` once before your first commit, so the git hooks are in place before you commit or push.

- `scripts/ios-build [Package …]` compiles packages and their tests for iOS, then the same packages, without their tests, for Mac Catalyst. With no arguments it compiles all of them, then type-checks the Xcode targets that SwiftPM can't build (the app, NotificationService, WidgetsExtension and ShareExtension) against those package builds, once for each platform. The type-check uses the project's Debug Swift settings, which are listed in the script, so update them there when the project's settings change. The Catalyst pass uses the macOS SDK from `goodmail-sdk`, with the UIKit frameworks and Swift modules under its `System/iOSSupport`. Its packages build into `.build/catalyst-packages`, apart from the iOS ones. Every package the app links lists `.macCatalyst("27.0")` in its manifest. The watch-only packages don't. Both passes catch compile errors, but they don't link, compile assets or String Catalogs, or check entitlements. Only the Mac's build does those.
- MailIntents doesn't build on Linux: its entities and intents adopt the `.mail` app schemas through Apple's `@AppEntity(schema:)` and `@AppIntent(schema:)` macros, whose implementation ships only as a macOS compiler plugin. `scripts/ios-build` skips it, and the app's code that uses it sits behind `#if canImport(MailIntents)`, so the app still type-checks. The Mac's `scripts/check` builds and tests it.
- MailSense imports FoundationModels and DataDetection, which Linux lacks, so it builds for iOS and Mac Catalyst only and its tests run on the Mac. Its logic that needs neither, choosing a model, the request lanes and smart snooze's times, lives in MailCore and is tested here.
- `scripts/check` on Linux runs the lint, the line cap, `scripts/ios-build`, and `swift test` for MailCore, GmailProvider, IMAPProvider, OutlookProvider, MailStore, PlaneGame and FieldDiagnostics. The pre-push hook runs it.
- `swift test --package-path Packages/MailStore` runs one package's tests natively.

## In CI

`.github/workflows/check.yml` runs the same `scripts/check` on main after each push, on an Ubuntu runner inside the `swift:6.4.3-noble` image. It checks `goodmail-sdk` out next to this repository with the `GOODMAIL_SDK_DEPLOY_KEY` secret, a read-only deploy key on goodmail-sdk, and builds the Darwin SDK fresh each run. A newer push cancels the run of an older one. Without that secret it runs only `scripts/check --lint` and warns. To create it, on the Mac: `dir=$(mktemp -d) && ssh-keygen -q -t ed25519 -N "" -C goodmail-ci -f "$dir/key" && gh repo deploy-key add "$dir/key.pub" -R shinycake/goodmail-sdk --title "goodmail CI (read-only)" && gh secret set GOODMAIL_SDK_DEPLOY_KEY -R shinycake/goodmail < "$dir/key"; rm -rf "$dir"`. After a Swift update, change the image tag along with `SWIFT_VERSION`.

## Mac Catalyst in the cloud

- Where the iOS SDK has an API that Catalyst lacks, MailUI fences it with `#if targetEnvironment(macCatalyst)` and a one-line reason. The list is in ADR-032. A new fence needs the same reason.
- A Catalyst build of a package with resources runs SwiftBuild's `ProcessProductPackagingDER` step, which spawns Apple's `derq`. `scripts/cloud/setup` installs `scripts/cloud/derq` as `/usr/bin/derq`: it only creates the file named by `-o`. CI gets it the same way, since the workflow runs setup.
- `RGBColor` is also a QuickDraw type in the Mac SDK, so MailUI writes `MailCore.RGBColor`.

## Keeping the logic packages Linux-testable

MailCore, GmailProvider, IMAPProvider, OutlookProvider, MailStore, MailWrist, MailWristHost, PlaneGame and FieldDiagnostics stay free of UIKit and SwiftUI. Where they need an Apple-only API, it is fenced with `#if canImport(…)`, so Linux test builds compile without it:

- `Keychain` exists only where Security does. Callers pass a `SecretStore`, which tests replace with memory.
- Charset lookup uses CoreFoundation on Apple platforms. Linux's Foundation has no windows-1255, so that one test is skipped there.
- `SharedContainer.directoryURL` is `nil` on Linux, because there are no App Groups.
- PlaneGame's geometry types come with Foundation on both. On Apple platforms their `Equatable` conformances live in CoreGraphics, so its files import CoreGraphics behind `#if canImport(CoreGraphics)`.
- MailCore, GmailProvider and OutlookProvider import `FoundationNetworking` for `URLSession`. MailCore's PKCE falls back to a small SHA-256, because CryptoKit doesn't exist on Linux.
- IMAPProvider's transport is a URLSession stream task, which FoundationNetworking on Linux lacks. Its IMAP and SMTP code talks to a `MailTransport`, which the tests replay transcripts through, so it builds and tests on Linux without the transport.
- MailWrist's `WristChannel` exists only where WatchConnectivity does. The snapshot and the watch's view models are plain Foundation and Observation, and those are what the tests cover.
- `ChangeSignal` uses Darwin notifications between processes. On Linux it signals within the process only, which is what the tests exercise. Both reach only the databases on the sender's file, by a name made the same way on each (`ChangeSignal.Name`).
- FieldDiagnostics reads MetricKit, and logs with OSLog, only where they exist. Its summaries, archive and retention are plain Foundation, and those are what the tests cover.

A new Apple-only import in these packages breaks the Linux tests in `scripts/check`, which catches the regression in a cloud session.

## The Apple Watch app builds only on the Mac

`goodmail-sdk` holds the iOS and macOS SDKs and no watchOS SDK, so Linux can't compile the `GoodmailWatch` target or its widget extension, `GoodmailWatchWidgets`. They stay thin: the app hands the screens their models, and the extension hands the watch face the stored mailbox. Everything else lives in MailWrist, which is tested on Linux, and MailWristUI, which builds for iOS as well as watchOS so `scripts/ios-build` type-checks it. The Mac's `scripts/check` builds both, because the `Goodmail` scheme embeds them.

The watch also syncs Gmail and Outlook itself (ADR-023), so MailCore, MailStore, GmailProvider, OutlookProvider, MailWrist and MailWristHost build for watchOS too. Only the Mac's `scripts/check` compiles them for it (`WATCH_BUILT_PACKAGES`). In the cloud, keep them free of UIKit and of anything else watchOS lacks; the Mac catches what slips through.

## What setup installs

| Piece | Where from | Where to |
| --- | --- | --- |
| Swift 6.4.3, for Xcode 27.3 | The official `swift:6.4.3-noble` Docker image, because cloud workers can't reach download.swift.org. Xcode 27.3 ships Swift 6.4.4, but Docker has no 6.4.4 image yet, and 6.4.3 compiles against its SDK. `scripts/cloud/fetch-docker-layer.py` downloads its toolchain layer and checks the digest. It tries Google's mirror of Docker's official images (mirror.gcr.io) first, then Amazon ECR Public, then Docker Hub, three times each, because Docker Hub rate-limits anonymous pulls. | `/opt/swift`, plus `swift` and `swiftc` in `/usr/local/bin` |
| xtool 1.24.0 | GitHub release AppImage, checked against its pinned SHA-256 and unpacked because containers have no FUSE | `/opt/xtool`, plus `xtool` in `/usr/local/bin` |
| `derq` stand-in | `scripts/cloud/derq`, for Mac Catalyst resource bundles | `/usr/bin/derq` |
| Darwin SDK | Built by `xtool sdk build` from the Xcode subset in the private [`shinycake/goodmail-sdk`](https://github.com/shinycake/goodmail-sdk) repository: the checkout next to this one, or a fresh clone | `~/.swiftpm/swift-sdks/darwin.artifactbundle` |

Two adjustments make swift-build work on Linux:

- The SDK's platform `Info.plist` files set `SWIFT_STDLIB_TOOL_STRIP_BITCODE = NO`. Embedding Swift libraries in a test bundle otherwise calls Apple's `bitcode_strip`, which Linux doesn't have.
- `scripts/cloud/xcstringstool` stands in for Apple's String Catalog compiler. The catalog stays uncompiled, which is harmless because cloud builds only compile.

## After an Xcode update

The SDK has to come from the Xcode the Mac builds with. Xcode.xip downloads need an Apple sign-in, so cloud workers never download Xcode themselves. On the Mac:

```bash
brew install zstd   # once
gh repo clone shinycake/goodmail-sdk ../goodmail-sdk
scripts/cloud/export-xcode-sdk /Applications/Xcode-<version>.app ../goodmail-sdk
cd ../goodmail-sdk && git add -A && git commit -m "Xcode <version> SDK subset" && git push
```

Then raise `XCODE_VERSION` in `scripts/cloud/setup`, and `SWIFT_VERSION` to the Swift that ships with that Xcode, or the newest patch release Docker has an image for. The export is about 245 MB, stored in parts under GitHub's 100 MB file limit. The repository must stay private, because Apple's Xcode license doesn't allow redistribution.
