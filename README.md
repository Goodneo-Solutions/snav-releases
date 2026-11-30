# sNav SDK

In-app turn-by-turn navigation for driver apps: a whole delivery run guided continuously in the run's own order,
drawn on the sMap SDK, with voice guidance in the device's language and live traffic where Superroute has it.

This repository holds the released packages only; the SDK's source is private.

## Install

| Platform | Package |
|---|---|
| Flutter | `snav: ^0.1.0` in `pubspec.yaml` ([pub.dev](https://pub.dev/packages/snav)), with `smap_flutter: ^1.6.18` |
| Native libraries | [Releases](https://github.com/Goodneo-Solutions/snav-releases/releases): `snav_core.xcframework.zip` (iOS devices and simulators), `snav-android-jniLibs.zip` (arm64-v8a, armeabi-v7a, x86_64), `snav.h` (the C interface), `SHA256SUMS` |

Android 7.0 (API 24) and later; iOS 15 and later. Android, iOS, Web, React Native and Windows packages of their
own will follow over the same core.

## Versions

- **0.1.1** (2026-11-30): see [the release](https://github.com/Goodneo-Solutions/snav-releases/releases/tag/0.1.1).
- **0.1.0** (2026-11-30): first release — a whole run guided in its own order, rerouting, spoken guidance in 14
  languages, arrival, stops skipped or changed, faster routes with live traffic; the Flutter guidance screen over the
  sMap SDK.

## Licence

Superroute SDK License — see [LICENSE](LICENSE).
