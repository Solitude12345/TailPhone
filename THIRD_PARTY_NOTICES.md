# Third-party notices

TailPhone itself is proprietary (see [`LICENSE`](LICENSE)). It bundles, links
against, or is built with the third-party components listed below. Each one
remains under its own license; nothing in the TailPhone license restricts the
rights those licenses grant you.

This file records what the repository actually contains. Where a component's
license file is missing or its provenance is unverified, that is stated as such
instead of being guessed.

---

## 1. Bundled fonts

The three variable fonts are shipped inside the Flutter application
(`app/assets/fonts/`) and are licensed under the **SIL Open Font License 1.1**.
The license text for each font is committed next to it.

| Font | Asset | License | License file |
| --- | --- | --- | --- |
| Manrope | `app/assets/fonts/Manrope-Variable.ttf` | SIL OFL 1.1 | `app/assets/fonts/OFL-Manrope.txt` |
| JetBrains Mono | `app/assets/fonts/JetBrainsMono-Variable.ttf` | SIL OFL 1.1 | `app/assets/fonts/OFL-JetBrainsMono.txt` |
| Noto Sans SC | `app/assets/fonts/NotoSansSC-Variable.ttf` | SIL OFL 1.1 | `app/assets/fonts/OFL-NotoSansSC.txt` |

The OFL permits bundling and redistribution of the font files (including inside
an application) provided the font is not sold on its own and the license notice
travels with it. The reserved font names are not used for modified versions.

## 2. Flutter / Dart packages

Declared in `app/pubspec.yaml`. Each package is fetched from
[pub.dev](https://pub.dev); the license below is the one shipped in the resolved
package's own `LICENSE` file (read from the local pub cache for the versions
pinned by `app/pubspec.lock`).

| Package | Declared in `pubspec.yaml` | Resolved in `pubspec.lock` | License (package `LICENSE`) |
| --- | --- | --- | --- |
| `flutter` / `flutter_test` (SDK) | Flutter SDK | Flutter SDK | BSD-3-Clause (see the `LICENSE` file in the Flutter SDK) |
| `cupertino_icons` | `^1.0.8` | `1.0.9` | MIT (Copyright (c) 2016 Vladimir Kharlampidi) |
| `material_ui` | `^1.13.0` | `1.14.0` | BSD-3-Clause (Copyright 2013 The Flutter Authors) |
| `flutter_riverpod` | `2.6.1` | `2.6.1` | MIT (Copyright (c) 2020 Remi Rousselet) |
| `go_router` | `16.2.4` | `16.2.4` | BSD-3-Clause (Copyright 2013 The Flutter Authors) |
| `shared_preferences` | `2.5.3` | `2.5.3` | BSD-3-Clause (Copyright 2013 The Flutter Authors) |
| `qr_flutter` | `4.1.0` | `4.1.0` | BSD-3-Clause (Copyright (c) 2020, Luke Freeman) |
| `mobile_scanner` | `7.1.2` | `7.1.2` | BSD-3-Clause (Copyright (c) 2022, Julian Steenbakker) |
| `flutter_webrtc` | `^1.8.0` | `1.8.0` | MIT (Copyright (c) 2018, the flutter-webrtc authors) |
| `crypto` | `^3.0.8` | `3.0.8` | BSD-3-Clause (Copyright 2015, the Dart project authors) |
| `flutter_lints` (dev) | `^6.0.0` | `6.0.0` | BSD-3-Clause (Copyright 2013 The Flutter Authors) |

Transitive Dart dependencies are not enumerated here; they are resolved by
`flutter pub get` and carry their own licenses.

## 3. Go modules

Declared in `mobile/tailbridge/go.mod`; the full transitive set (including the
`// indirect` block) is pinned by `go.mod` / `go.sum`. Direct dependencies, with
the license text shipped in each module's own source tree:

| Module | Version | License |
| --- | --- | --- |
| `tailscale.com` | `v1.106.7` | BSD-3-Clause |
| `github.com/coder/websocket` | `v1.8.15` | ISC |
| `github.com/pion/ice/v4` | `v4.4.10` | MIT |
| `github.com/pion/logging` | `v0.2.4` | MIT |
| `github.com/pion/rtp` | `v1.10.6` | MIT |
| `github.com/pion/turn/v5` | `v5.1.4` | MIT |
| `github.com/pion/webrtc/v4` | `v4.2.30` | MIT |
| `golang.org/x/mobile` | `v0.0.0-20261210021432-8278c22f72ca` | BSD-3-Clause |

`github.com/coder/websocket` ships the ISC license text (Copyright (c) 2025
Coder); it is ISC despite the slightly shortened permission wording. The
remaining entries in `go.mod` are indirect dependencies of the modules above;
their license texts are distributed inside each module's own source tree.

### 3.1 Vendored `github.com/wlynxg/anet`

`go.mod` replaces `github.com/wlynxg/anet` with the in-repository copy at
`mobile/tailbridge/third_party/anet` (upstream v0.0.5 plus an Android linker
patch; the patch and its rationale are documented in
`mobile/tailbridge/third_party/anet/README.tailbridge.md`).

- License file: `mobile/tailbridge/third_party/anet/LICENSE`
- **That file contains the BSD 3-Clause License** (Copyright (c) 2023, wlynxg).
- Note: `README.tailbridge.md` describes the same file as "MIT". The committed
  `LICENSE` text is authoritative; the README line is inaccurate and is recorded
  here rather than silently repeated.

## 4. `bridge/telephony` — Java telephony core

`bridge/telephony/` contains 8 Java files used by the Android layer:

`AudioCounters.java`, `AudioPolicyRoute.java`, `CallAudio.java`,
`CallState.java`, `ShellPlatform.java`, `StkProfileSwitcher.java`,
`TelephonyCore.java`, `Wire.java`.

Status of their provenance and licensing, as verified in this repository:

- Every file's first line is `package app.tailphone.direct.telephony;`.
- **None of the 8 files carries a copyright header, an SPDX identifier, or any
  other license statement.**
- The upstream project these files were migrated from is **not recorded** in the
  repository.

Therefore: no license is asserted here for these files, and no claim is made
that a license notice is present in their file headers. If an upstream origin is
identified later, the corresponding copyright and license text must be added to
this section and, where required, to the files themselves. Until then these
files should be treated as first-party code of this repository, subject to
`LICENSE`, with their origin **to be confirmed**.

## 5. Build tooling

The Android build uses the Gradle Wrapper, whose `gradle-wrapper.jar` and
launcher scripts are committed under `app/android/` and distributed under the
Apache License 2.0 (Gradle, Inc.). Gradle itself, the Android Gradle Plugin, the
Android SDK, the NDK, the JDK and the Flutter SDK are build-time tools obtained
separately and are not redistributed in this repository.

---

## Reporting an omission

If you believe a component is missing from this file, or that a license
statement here is wrong, open an issue with the exact path and the license you
expect. Corrections to the provenance of `bridge/telephony/` are especially
welcome.
