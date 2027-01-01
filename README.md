# sNav SDK

In-app turn-by-turn navigation for driver apps: a whole delivery run guided continuously in the run's own order,
drawn on the sMap SDK, with voice guidance in the device's language and live traffic where Superroute has it. One
navigation core (Rust) under every platform; one version for all of them.

This repository holds the released packages only; the SDK's source is private. Documentation:
https://open.superroute.ca/developer/snav

## Install

| Platform | Install |
|---|---|
| iOS 15+ and macOS 12+ (Swift Package Manager) | `.package(url: "https://github.com/Goodneo-Solutions/snav-releases", from: "<version>")`, product `SNav` |
| Android 6.0+ (API 23, Gradle) | repository `https://goodneo-solutions.github.io/snav-releases/maven`; `implementation("ca.superroute:snav:<version>")`, Compose: `ca.superroute:snav-compose`, Android Auto: `ca.superroute:snav-car` |
| Web (JavaScript) | `npm install @superrouteca/snav @superrouteca/smap` |
| React | `npm install @superrouteca/snav-react @superrouteca/snav @superrouteca/smap` |
| React Native | `npm install @superrouteca/snav-react-native` |
| Flutter | `snav: ^<version>` in `pubspec.yaml` ([pub.dev](https://pub.dev/packages/snav)), with `smap_flutter` |
| Windows (.NET 8) | `dotnet add package Superroute.SNav.Wpf` or `dotnet add package Superroute.SNav.WinForms` (core: `Superroute.SNav`) |
| Native libraries | [Releases](https://github.com/Goodneo-Solutions/snav-releases/releases): `snav_core.xcframework.zip`, `snav-android-jniLibs.zip`, `snav.h` (the C interface), `snav.wasm`, the npm and NuGet packages, `SHA256SUMS` |

### Swift Package Manager

```swift
.package(url: "https://github.com/Goodneo-Solutions/snav-releases", from: "<version>")
// target dependency:
.product(name: "SNav", package: "snav-releases")
```

`SNavCore` (the navigation core) is the XCFramework attached to each GitHub Release, checked by its checksum; the
package brings the sMap SDK as its own dependency.

### Gradle

```kotlin
// settings.gradle.kts
dependencyResolutionManagement {
    repositories {
        google()
        mavenCentral()
        maven { url = uri("https://goodneo-solutions.github.io/smap-sdk-releases/maven") }
        maven { url = uri("https://goodneo-solutions.github.io/snav-releases/maven") }
    }
}

// app/build.gradle.kts
dependencies {
    implementation("ca.superroute:snav:<version>")
}
```

## What is here

- `Package.swift`, `Sources/SNav`: the Swift package of the latest release.
- `maven/`: the Android artifacts of every release, served by GitHub Pages.
- Every release's files on its [GitHub Release](https://github.com/Goodneo-Solutions/snav-releases/releases).

All of it is written by sNav's release workflow; nothing here is edited by hand.

## Versions

- **0.5.8** (2027-01-01): see [the release](https://github.com/Goodneo-Solutions/snav-releases/releases/tag/0.5.8).
- **0.5.7** (2027-01-01): see [the release](https://github.com/Goodneo-Solutions/snav-releases/releases/tag/0.5.7).
- **0.5.6** (2027-01-01): see [the release](https://github.com/Goodneo-Solutions/snav-releases/releases/tag/0.5.6).
- **0.5.5** (2027-01-01): see [the release](https://github.com/Goodneo-Solutions/snav-releases/releases/tag/0.5.5).
- **0.5.2** (2026-12-31): see [the release](https://github.com/Goodneo-Solutions/snav-releases/releases/tag/0.5.2).
- **0.5.1** (2026-12-30): see [the release](https://github.com/Goodneo-Solutions/snav-releases/releases/tag/0.5.1).
- **0.2.59** (2026-12-29): see [the release](https://github.com/Goodneo-Solutions/snav-releases/releases/tag/0.2.59).
- **0.2.58** (2026-12-27): see [the release](https://github.com/Goodneo-Solutions/snav-releases/releases/tag/0.2.58).
- **0.2.57** (2026-12-26): see [the release](https://github.com/Goodneo-Solutions/snav-releases/releases/tag/0.2.57).
- **0.2.56** (2026-12-25): see [the release](https://github.com/Goodneo-Solutions/snav-releases/releases/tag/0.2.56).
- **0.2.55** (2026-12-25): see [the release](https://github.com/Goodneo-Solutions/snav-releases/releases/tag/0.2.55).
- **0.2.52** (2026-12-25): see [the release](https://github.com/Goodneo-Solutions/snav-releases/releases/tag/0.2.52).
- **0.2.51** (2026-12-24): see [the release](https://github.com/Goodneo-Solutions/snav-releases/releases/tag/0.2.51).
- **0.2.29** (2026-12-24): see [the release](https://github.com/Goodneo-Solutions/snav-releases/releases/tag/0.2.29).
- **0.2.28** (2026-12-22): see [the release](https://github.com/Goodneo-Solutions/snav-releases/releases/tag/0.2.28).
- **0.2.27** (2026-12-22): see [the release](https://github.com/Goodneo-Solutions/snav-releases/releases/tag/0.2.27).
- **0.2.26** (2026-12-22): see [the release](https://github.com/Goodneo-Solutions/snav-releases/releases/tag/0.2.26).
- **0.2.25** (2026-12-21): see [the release](https://github.com/Goodneo-Solutions/snav-releases/releases/tag/0.2.25).
- **0.2.22** (2026-12-21): see [the release](https://github.com/Goodneo-Solutions/snav-releases/releases/tag/0.2.22).
- **0.2.21** (2026-12-21): see [the release](https://github.com/Goodneo-Solutions/snav-releases/releases/tag/0.2.21).
- **0.2.20** (2026-12-21): see [the release](https://github.com/Goodneo-Solutions/snav-releases/releases/tag/0.2.20).
- **0.2.19** (2026-12-21): see [the release](https://github.com/Goodneo-Solutions/snav-releases/releases/tag/0.2.19).
- **0.2.18** (2026-12-21): see [the release](https://github.com/Goodneo-Solutions/snav-releases/releases/tag/0.2.18).
- **0.2.17** (2026-12-21): see [the release](https://github.com/Goodneo-Solutions/snav-releases/releases/tag/0.2.17).
- **0.2.16** (2026-12-19): see [the release](https://github.com/Goodneo-Solutions/snav-releases/releases/tag/0.2.16).
- **0.2.15** (2026-12-19): see [the release](https://github.com/Goodneo-Solutions/snav-releases/releases/tag/0.2.15).
- **0.2.12** (2026-12-19): see [the release](https://github.com/Goodneo-Solutions/snav-releases/releases/tag/0.2.12).
- **0.2.11** (2026-12-06): see [the release](https://github.com/Goodneo-Solutions/snav-releases/releases/tag/0.2.11).
- **0.2.10** (2026-12-05): see [the release](https://github.com/Goodneo-Solutions/snav-releases/releases/tag/0.2.10).
- **0.2.9** (2026-12-05): see [the release](https://github.com/Goodneo-Solutions/snav-releases/releases/tag/0.2.9).
- **0.2.8** (2026-12-04): see [the release](https://github.com/Goodneo-Solutions/snav-releases/releases/tag/0.2.8).
- **0.2.7** (2026-12-03): see [the release](https://github.com/Goodneo-Solutions/snav-releases/releases/tag/0.2.7).
- **0.2.6** (2026-12-01): see [the release](https://github.com/Goodneo-Solutions/snav-releases/releases/tag/0.2.6).
- **0.2.5** (2026-12-01): see [the release](https://github.com/Goodneo-Solutions/snav-releases/releases/tag/0.2.5).
- **0.2.1** (2026-12-01): see [the release](https://github.com/Goodneo-Solutions/snav-releases/releases/tag/0.2.1).
- **0.2.0** (2026-12-01): see [the release](https://github.com/Goodneo-Solutions/snav-releases/releases/tag/0.2.0).
- **0.1.1** (2026-11-30): see [the release](https://github.com/Goodneo-Solutions/snav-releases/releases/tag/0.1.1).
- **0.1.0** (2026-11-30): first release — a whole run guided in its own order, rerouting, spoken guidance in 14
  languages, arrival, stops skipped or changed, faster routes with live traffic; the Flutter guidance screen over the
  sMap SDK.

## Licence

Superroute SDK License — see [LICENSE](LICENSE).
