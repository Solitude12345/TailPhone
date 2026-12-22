# TailPhone

Turn an Android phone into a remotely managed **Host** over your own Tailnet: read and
send SMS, place and answer calls, and mirror + control its screen from a **Controller**
device — with an end-to-end encrypted voice channel and a biometric app lock.

The project is a Flutter application (Android + Web preview) with a Kotlin/Java native
layer and a Go `tsnet` bridge shipped as a gomobile AAR.

---

## Features

| Area | What it does |
| --- | --- |
| Transport | Direct device-to-device over a Tailnet — either the system Tailnet or the app's built-in `tsnet` node. No relay server of our own. |
| Pairing | Controller pairs with the Host by scanning a QR code; each pairing is bound to a node identity and a public key. |
| Device data | Real SIM profiles, signal/battery/network state and storage of the Host. |
| SMS | Full paginated inbox (per device / SIM / number), send SMS, delivery receipts. |
| Calls | Place and answer calls, hang up, live call state, call log. |
| Voice | Encrypted voice for remote calls: WebRTC with PCMU over a TURN server hosted on the Host's own Tailnet address (relay-only), DTLS-SRTP. |
| Privacy | Biometric app lock (cold start, background > 60 s, screen-off) and content-free notifications: SMS banners never show the body or the number. |
| Remote control | H.264 screen mirroring via MediaCodec hardware encode/decode rendered to a native `SurfaceView`, plus touch, drag, back/home/recents and ASCII text input. |
| Localization | Simplified Chinese and English UI. |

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
Go 1.2x with `gomobile`.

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

`--dart-define=TAILPHONE_DEMO=false` builds the real application; the default build ships
the demo dataset used for screenshots.

## Usage

1. **Activate the Host** — enable hosting in the app, then activate the privileged bridge
   once with ADB (`am instrument`), Shizuku, or root. The app shows the exact command and
   the current privilege state.
2. **Pair** — on the Host open *Authorization*, show the QR code, and scan it from the
   Controller. Grant the permissions that controller should have.
3. **Use** — the Controller can read the inbox, place calls, start the encrypted voice
   channel and open the remote-control page. The Host can pause hosting at any time.

## Privacy and security

- Pairings are bound to node identities and public keys; every command is authorized on
  the Host, and permission changes take effect immediately.
- The app lock hides the UI behind an opaque overlay until biometric verification, and
  notification banners never contain message bodies, numbers or verification codes.
- The remote-screen channel requires a one-time ticket over the authenticated control
  channel, and the Host-side loopback video server requires a per-session random token.
- No third-party relay: traffic stays on your Tailnet.

## License and third parties

- Application source is original to this project. Migrated Java telephony-core files
  retain their upstream/baseline origin and license notices (see file headers under
  `bridge/telephony`).
- Fonts (Manrope, JetBrains Mono, Noto Sans SC) are licensed under SIL OFL with license
  files in `app/assets/fonts`.
- Flutter packages (riverpod, go_router, shared_preferences, qr_flutter, mobile_scanner,
  material_ui, flutter_webrtc) and Go dependencies (tailscale.com, pion/turn,
  coder/websocket, gomobile, …) remain under their respective open-source licenses.
