# TailPhone

把一台 Android 手机变成通过你自己的 Tailnet 远程托管的 **被控端（Host）**：读取与发送短信、
拨打与接听电话，并在 **主控端（Controller）** 上镜像并直接操作它的屏幕 —— 语音通道端到端加密，
并带生物识别应用锁。

项目是一个 Flutter 应用（Android + Web 预览），包含 Kotlin/Java 原生层，以及以 gomobile AAR
形式发布的 Go `tsnet` 桥接层。

---

## 特性

| 方面 | 说明 |
| --- | --- |
| 传输 | 设备间经 Tailnet 直连 —— 可用系统 Tailnet，也可用应用内置的 `tsnet` 节点；没有自建的中转服务器。 |
| 配对 | 主控端扫描被控端二维码完成配对；每次配对绑定节点身份与公钥。 |
| 设备信息 | 被控端真实的 SIM 配置、信号/电量/网络状态与存储信息。 |
| 短信 | 全量分页收件箱（按设备 / SIM / 号码独立归档）、发送短信、送达回执。 |
| 通话 | 拨号、接听、挂断、实时通话状态、通话记录。 |
| 语音 | 远程通话的加密语音：WebRTC + PCMU，走被控端自身 Tailnet 地址上的 TURN（relay-only）、DTLS-SRTP。 |
| 隐私 | 生物识别应用锁（冷启动 / 后台超过 60 秒 / 灭屏后必须验证）与无内容横幅通知：短信横幅不含正文与号码。 |
| 远程控制 | MediaCodec 硬件编解码的 H.264 屏幕镜像，渲染到原生 `SurfaceView`，支持点击、拖动、返回/Home/最近任务与 ASCII 文本输入。 |
| 多语言 | 简体中文 / 英文界面。 |

## 演示截图

| 主控端 — 统一收件箱 | 被控端 — 托管概览 |
| --- | --- |
| ![收件箱](docs/screenshots/zh/04_client_inbox.png) | ![托管概览](docs/screenshots/zh/10_host_overview_live.png) |

| 主控端 — 已配对设备 | 被控端 — 授权二维码 |
| --- | --- |
| ![设备](docs/screenshots/zh/02_client_devices_incoming.png) | ![授权](docs/screenshots/zh/11_host_authorization_qr.png) |

英文界面： [`docs/screenshots/en`](docs/screenshots/en)（同样 4 个界面）。
所有截图都由应用内置的演示数据集生成，**不含任何真实设备数据**。

## 工作原理

```
主控端 App ── Tailnet（系统或内置 tsnet）──► 被控端 App
                                              │
                        Go tsnet 桥接（gomobile AAR）── 控制面 :8443
                                                     ─ 屏幕通道 :8444
                                              │
                    Kotlin/Java 原生层 ─ 特权电话桥
                                       ─ MediaCodec 屏幕编码 / 输入注入
```

- **`app/`** —— Flutter 应用（领域状态机、界面、本地化、Web 预览）。
- **`app/android/`** —— Android 原生层：电话桥、角色/前台服务、应用锁、通知、远程控制编码器与视频平台视图。
- **`bridge/telephony/`** —— Android 层共用的 Java 电话核心。
- **`mobile/tailbridge/`** —— Go 模块：`tsnet` 节点封装、Direct v3 控制协议、设备侧 TURN + WebRTC 语音、远程屏幕 WebSocket 服务端、gomobile 门面。

被控端的特权能力（读短信、注入输入、镜像屏幕）位于一次**显式激活**之后：ADB instrumentation、
Shizuku 或 root。未激活时应用退回到公开 API 子集，并在界面上明确说明。

## 构建

依赖：Flutter 3.x、JDK 17、Android SDK（compile SDK 36，构建 Go AAR 需要 NDK）、带 `gomobile` 的 Go 1.2x。

```powershell
# 1) Flutter 应用
cd app
flutter pub get
flutter analyze
flutter build apk --release --target-platform android-arm64 --dart-define=TAILPHONE_DEMO=false
flutter build web --release        # 可选：Web 预览

# 2) Go 桥接层（仅在改动 mobile/tailbridge 后需要）
cd ..\mobile\tailbridge
gomobile bind -target=android/arm64 -androidapi 26 -trimpath `
  -ldflags="-s -w" -javapkg app.tailphone -o ..\..\app\android\app\libs\tailbridge.aar .\gomobile

# 3) Android 原生层
cd ..\..\app\android
.\gradlew.bat :app:assembleRelease
```

`--dart-define=TAILPHONE_DEMO=false` 构建真实应用；默认构建带的是用于截图的演示数据集。

## 使用流程

1. **激活被控端** —— 在应用里开启托管，然后用 ADB（`am instrument`）、Shizuku 或 root
   完成一次特权桥激活。应用会给出确切命令并显示当前特权状态。
2. **配对** —— 被控端打开「授权」页显示二维码，用主控端扫描，并按需授予权限。
3. **使用** —— 主控端可读收件箱、拨打电话、发起加密语音、进入远程控制页；被控端随时可暂停托管。

## 隐私与安全

- 配对绑定节点身份与公钥；所有命令都在被控端授权，权限变更立即生效。
- 应用锁用不透明遮罩盖住界面直到生物识别通过；通知横幅不含正文、号码或验证码。
- 远程屏幕通道需要经鉴权控制面下发的一次性票据，被控端侧的 loopback 视频服务端还需要每会话随机 token。
- 没有第三方中转：流量始终留在你的 Tailnet 内。

## 版权与第三方

- 应用源码为本项目原创。迁移自上游的 Java 电话核心文件保留其原始来源与许可声明
  （见 `bridge/telephony` 下各文件头部）。
- 字体（Manrope、JetBrains Mono、Noto Sans SC）采用 SIL OFL 许可，许可文件位于 `app/assets/fonts`。
- Flutter 依赖（riverpod、go_router、shared_preferences、qr_flutter、mobile_scanner、material_ui、
  flutter_webrtc）与 Go 依赖（tailscale.com、pion/turn、coder/websocket、gomobile 等）各自遵循其开源许可。
