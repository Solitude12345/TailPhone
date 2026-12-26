# TailPhone

**English** · [简体中文](README.zh-CN.md)

Turn an Android phone into a remotely managed **Host** over your own Tailnet: read and
send SMS, place and answer calls, and mirror + control its screen from a **Controller**
device — with an end-to-end encrypted voice channel and a biometric app lock.

The project is a Flutter application (Android + Web preview) with a Kotlin/Java native
layer and a Go `tsnet` bridge shipped as a gomobile AAR.

---

## Features

| Area | What it does |
| --- | --- |
| Transport | Direct device-to-device over a Tailnet — either the system Tailnet or the app's built-in `tsnet` node — or over a plaintext LAN link on the same network (see *LAN direct connection* below). No relay server of our own; Tailnet traffic is end-to-end encrypted, the LAN link is not. |
| Pairing | Controller pairs with the Host by scanning a QR code. Each pairing is bound to the Host's public key (and to the node identity derived from it); on the built-in `tsnet` transport it is additionally pinned to the tsnet `WhoIs` node identity. |
| Device data | Real SIM profiles, signal/battery/network state and storage of the Host. |
| SMS | Full paginated inbox (per device / SIM / number), send SMS, delivery receipts. |
| Calls | Place and answer calls, hang up, live call state, and a call log sourced from the Host's system call log (requires the `call.log` permission; falls back to in-session records). |
| Voice | Encrypted voice for remote calls: WebRTC with PCMU over a TURN server hosted on the Host's own Tailnet address, DTLS-SRTP. The Controller is pinned to relay-only ICE, so media always traverses that relay; the Host itself is the relay and therefore does not pin itself. |
| Privacy | Biometric app lock (cold start, background > 60 s, screen-off; answering from a notification while the device is still locked does **not** release the lock) and content-free notifications: banners never carry message bodies, numbers or verification codes (including incoming-call banners). |
| Notifications | The Controller posts private system notifications for new SMS, incoming calls and missed calls. Notification history survives process restarts and app updates; SMS missed while offline or while the process was dead are backfilled after reconnecting. The Host's **Settings → Test notifications** can fire SMS, ringing call, concurrent (silent) call, missed-call and end-test-call events on demand to verify delivery. |
| Remote control | H.264 screen mirroring via MediaCodec rendered to a native `SurfaceView` (hardware encoder preferred, automatic fallback to a software encoder with the active codec visible in the session status), plus touch, drag, back/home/recents and ASCII text input. |
| Localization | Simplified Chinese and English UI. |
| App updates | **Settings → Software update** queries this repository's GitHub Releases, matches the package to the current build type (production / preview) and CPU architecture, downloads it, verifies size/digest and guides you through the Android installer. Settings also includes a Help page and an About page. |

### Web preview limitations

The Flutter Web build is a **demo shell only**. `flutter build web --release`
succeeds, but the Web target cannot talk to the native layer:

- **No voice** — the WebRTC media path is built on `flutter_webrtc`, which ships
  no Web platform implementation (`mediaSupported` is false on Web).
- **No remote control** — the screen channel opens a `dart:io` WebSocket, which
  does not exist on Web.
- **No app lock and no notifications** — both are Android-native features.

Everything the Web build shows comes from the built-in demo dataset.

### LAN direct connection

TailPhone can also pair and talk over a direct LAN link, with no Tailnet at all
(`lanOnly`). Use it when the two devices have no Tailnet — same local network, a
lab, or a network reachable through a subnet router.

**The LAN transport is plaintext.** It is a plain TCP listener bound to
`0.0.0.0`, carrying `ws://` — there is **no TLS** and the connection is not
confidential. Treat it as usable only on a **trusted local network**.

What is still authenticated: after pairing, every command is authorized by the
paired Ed25519 device public key plus a signed one-time challenge.

What is exposed: the **pairing token travels over that plaintext link**. The
host's QR code carries a single-use token with a two-minute TTL, and the
controller sends it over the unencrypted connection. On the same network, an
attacker positioned in the path could capture it inside that window and enrol as
a controller. Complete the first pairing on a network you trust, and avoid
pairing over open or shared Wi-Fi.

Because of this, the statement that *all traffic is end-to-end encrypted inside
your Tailnet* applies **only to the Tailnet transports**. It does not hold for
the LAN link, and the app does not claim otherwise.

The system-Tailnet transport is a related case: it listens on the `tsnet` node
but performs no `WhoIs` check, and authenticates exactly like LAN mode (one-time
pairing code plus device-key signature, with the host public key pinned by the
QR code).

### Protocol compatibility

The Direct v3 wire protocol is validated **strictly**: unknown fields are
rejected, duplicate keys are rejected, and field types must match exactly. This
applies to both directions, including the host's status payload.

Consequence: **upgrade the Host and the Controller together.** A newer Host that
reports a field an older Controller does not know causes that Controller to
reject the *entire* status message, so device status and profile reads fail
rather than degrade. A newer Controller against an older Host is fine.

### In-app updates

**Settings → Software update** checks
`https://api.github.com/repos/Solitude12345/TailPhone/releases` (the project's own
GitHub Releases) and drives the whole update flow in the app:

1. Fetch the release list and keep only releases whose parsed version is newer
   than the installed one. Production builds only accept stable releases;
   preview (`demo`) builds also accept pre-releases.
2. Pick an asset from the release that matches the device and the build:
   - **CPU architecture** — `arm64-v8a`, `armeabi-v7a`, `x86_64` or `x86`
     appearing in the file name; a name without an ABI tag is treated as generic;
   - **build type** — `demo` / `preview` in the name matches preview builds only,
     `real` / `release` / `prod` / `stable` matches production builds only; a name
     without a type tag is generic.
   - Recommended asset name: `TailPhone-<version>-<abi>-<type>.apk`
     (for example `TailPhone-0.2.0-arm64-v8a-real.apk`); tag the release `v0.2.0`.
3. Download the APK into the app's private cache (`cache/updates`), showing
   progress. A file whose size matches is reused; a `.part` file is only renamed
   after the size check and, when GitHub provides a `digest`, the SHA-256 check
   pass.
4. Show an install guide and launch the Android system installer. The app declares
   `REQUEST_INSTALL_PACKAGES` and exposes only `cache/updates` through a
   non-exported `FileProvider`; Android additionally requires the user to allow
   "install unknown apps" for TailPhone (the app opens that settings page and you
   still confirm the system install dialog). The update must be signed with the
   same key as the installed build.
   Before handing the APK to the installer the Host checks that it is a valid
   package for this application and that its `versionCode` is higher than the
   installed one, so when cutting a release bump both `versionName` and
   `versionCode` in `app/pubspec.yaml`.

If a newer release has no asset matching this device, the app says so instead of
reporting "up to date". The About page shows the version, build type, ABI and
protocol; the Help page documents setup, activation, pairing, features and FAQ.

## Screenshots

| Controller — unified inbox | Host — hosting overview |
| --- | --- |
| ![Inbox](docs/screenshots/en/04_client_inbox.png) | ![Host overview](docs/screenshots/en/10_host_overview_live.png) |

| Controller — paired devices | Host — authorization QR |
| --- | --- |
| ![Devices](docs/screenshots/en/02_client_devices_incoming.png) | ![Authorization](docs/screenshots/en/11_host_authorization_qr.png) |

Chinese UI: [`docs/screenshots/zh`](docs/screenshots/zh) (same screens).
All screenshots are generated from the built-in demo dataset — no real device data.

## How it works

```
Controller app ── Tailnet (system or built-in tsnet) ──► Host app
                                                          │
                                    Go tsnet bridge (gomobile AAR) ─ control plane :8443
                                                                   ─ screen channel :8444
                                                          │
                        Kotlin/Java native layer ─ privileged telephony bridge
                                                 ─ MediaCodec screen encode / input inject
```

- **`app/`** — Flutter application (domain state machines, UI, localization, Web preview).
- **`app/android/`** — Android native layer: telephony bridge, role/foreground services,
  app lock, notifications, remote-control encoder and the video platform view.
- **`bridge/telephony/`** — shared Java telephony core used by the Android layer.
- **`mobile/tailbridge/`** — Go module: `tsnet` node wrapper, Direct v3 control protocol,
  on-device TURN + WebRTC voice, remote-screen WebSocket server, gomobile facade.

The Host's privileged capabilities (reading SMS, injecting input, mirroring the screen)
run behind an explicit activation step: ADB instrumentation, Shizuku, or root. Without
activation the app falls back to the public-API subset and reports that clearly.

## Build

Requirements: Flutter 3.x, JDK 17, Android SDK (compile SDK 36, NDK for the Go AAR),
Go 1.27.4 with `gomobile` (the version pinned in `mobile/tailbridge/go.mod`).

```powershell
# 1) Flutter app
cd app
flutter pub get
flutter analyze
flutter build apk --release --target-platform android-arm64 --dart-define=TAILPHONE_DEMO=false
flutter build web --release        # optional Web preview

# 2) Go bridge (only after changing mobile/tailbridge)
cd ..\mobile\tailbridge
gomobile bind -target=android/arm64 -androidapi 26 -trimpath `
  -ldflags="-s -w" -javapkg app.tailphone -o ..\..\app\android\app\libs\tailbridge.aar .\gomobile

# 3) Android native layer
cd ..\..\app\android
.\gradlew.bat :app:assembleRelease
```

Run `flutter pub get` before any Android build: it generates
`app/.flutter-plugins-dependencies`, which the Flutter Gradle plugin reads during
configuration. The Gradle wrapper (`gradlew`, `gradlew.bat`,
`gradle/wrapper/gradle-wrapper.jar`) ships with the repository, so
`.\gradlew.bat` works without a separate Gradle installation.

`TAILPHONE_DEMO` defaults to `auto`. A **release APK connects to the native
bridge by default** (real build); debug builds, `flutter run`, and the Web
preview default to the demo dataset used for screenshots. Pass
`--dart-define=TAILPHONE_DEMO=true` or `=false` to force either behaviour.

Release signing: the `release` build type currently reuses the **debug signing
config** with minification and resource shrinking disabled
(`app/android/app/build.gradle.kts`). Such a build is for local/internal
verification only and **must not be distributed**. Replace the signing config
with a real release keystore before any public release.

### Controller background notifications

In the background the Controller runs only the native event pump and a lightweight
heartbeat every 15 seconds. It holds no high-performance Wi-Fi lock, plays no silent
audio, and does not poll device status or SMS history, keeping extra traffic and
battery use minimal.

On ColorOS / Android 17, however, `OplusHansManager` freezes the whole app about five
seconds after it leaves the foreground, force-releases its wake locks, and tears down
its sockets; a foreground service and the ordinary battery-optimization whitelist do
not stop it, so notifications stop arriving. Open TailPhone's **Settings → Background
survival → Background behavior**, then choose **Allow all background behavior** under
the system's battery management. On other vendors this is the equivalent of “Allow
background running / Unrestricted”.

## Usage

1. **Activate the Host** — enable hosting in the app, then activate the privileged bridge
   once with ADB (`am instrument`), Shizuku, or root. The app shows the exact command and
   the current privilege state.
2. **Pair** — on the Host open *Authorization*, show the QR code, and scan it from the
   Controller. Grant the permissions that controller should have.
3. **Use** — the Controller can read the inbox, place calls, start the encrypted voice
   channel and open the remote-control page. The Host can pause hosting at any time.

## Privacy and security

- Every pairing is bound to the Host's public key (and the node identity derived from it);
  every command is authorized on the Host, and permission changes take effect immediately.
- The app lock hides the UI behind an opaque overlay until biometric verification
  (cold start, background > 60 s, screen-off). On Android, notification banners never
  contain message bodies, numbers or verification codes. Neither the app lock nor
  notifications exist in the Web preview.
- Answering a call from a notification while the device is still locked does not release
  the app lock: the overlay stays until the device itself is unlocked, and the call
  proceeds either way.
- The remote-screen channel requires a one-time ticket over the authenticated control
  channel, and the Host-side loopback video server requires a per-session random token.
- No relay server of our own: on the **Tailnet** transports all traffic is addressed
  and end-to-end encrypted inside your Tailnet. When two devices cannot establish a
  direct path, Tailscale's DERP relays may forward those **already-encrypted** packets;
  a relay cannot read their contents. This does not describe the plaintext LAN link —
  see *LAN direct connection* above.
- The LAN link carries `ws://` with no TLS, and the pairing token is sent over it; pair
  only on a trusted network.
- The wire protocol is strictly validated, so the Host and the Controller must be
  upgraded together; see *Protocol compatibility* above.

## License and third-party notices

**TailPhone is released under the MIT License.** Copyright (c) 2026 TailPhone.
You are free to use, copy, modify, merge, publish, distribute, sublicense and sell
copies of TailPhone's original code and assets, provided the copyright notice and
permission notice are retained in all copies or substantial portions. See
[`LICENSE`](LICENSE) for the full text.

| Part | License |
| --- | --- |
| TailPhone application source and original assets | MIT ([`LICENSE`](LICENSE)) |
| Fonts: Manrope, JetBrains Mono, Noto Sans SC | SIL Open Font License 1.1; license files ship in `app/assets/fonts/OFL-*.txt` |
| Flutter/Dart packages, Go modules and build tooling | Their respective licenses — see [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md) |
| `bridge/telephony/` Java telephony core | Included under the repository's MIT License; the files carry no copyright/license header and their upstream origin is unconfirmed (see section 4 of the notices) |

Third-party components remain under their own licenses; the MIT license does not
replace them, and nothing in [`LICENSE`](LICENSE) restricts the rights they grant.
The complete list, with license file paths, is in
[`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md).

TailPhone is an independent project and is not affiliated with or endorsed by Tailscale
Inc. "Tailscale" and other third-party names are trademarks of their respective owners.
