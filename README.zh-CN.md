# TailPhone

[English](README.md) · **简体中文**

把一台 Android 手机变成通过你自己的 Tailnet 远程托管的 **被控端（Host）**：读取与发送短信、
拨打与接听电话，并在 **主控端（Controller）** 上镜像并直接操作它的屏幕 —— 语音通道端到端加密，
并带生物识别应用锁。

项目是一个 Flutter 应用（Android + Web 预览），包含 Kotlin/Java 原生层，以及以 gomobile AAR
形式发布的 Go `tsnet` 桥接层。

---

## 特性

| 方面 | 说明 |
| --- | --- |
| 传输 | 设备间直连 —— 可用系统 Tailnet 或应用内置的 `tsnet` 节点，也可在同一局域网内走明文 LAN 链路（见下文「局域网直连（LAN）」）；没有自建的中转服务器。Tailnet 流量端到端加密，LAN 链路不是。 |
| 配对 | 主控端扫描被控端二维码完成配对；每次配对绑定被控端公钥（以及由该公钥派生的节点身份），在内置 `tsnet` 传输下还会与 tsnet 的 `WhoIs` 节点身份强绑定。 |
| 设备信息 | 被控端真实的 SIM 配置、信号/电量/网络状态与存储信息。 |
| 短信 | 全量分页收件箱（按设备 / SIM / 号码独立归档）、发送短信、送达回执。 |
| 通话 | 拨号、接听、挂断、实时通话状态；通话记录取自被控端系统通话记录（需要 `call.log` 权限，取不到时回退到本次会话内的本地记录）。 |
| 语音 | 远程通话的加密语音：WebRTC + PCMU，走被控端自身 Tailnet 地址上的 TURN、DTLS-SRTP。主控端被固定为 relay-only ICE，因此媒体始终经过该 TURN 中继；被控端本身就是中继，所以不对自己施加该策略。 |
| 隐私 | 生物识别应用锁（冷启动 / 后台超过 60 秒 / 灭屏后必须验证；设备仍处于锁屏时从通知接听**不会**解除应用锁）与无内容横幅通知：横幅不含正文、号码或验证码（来电横幅同样不含号码）。 |
| 通知 | 主控端收到新短信、来电、未接来电时发系统隐私通知；通知历史跨进程重启与应用升级保留，离线或进程未运行时错过的新短信重连后补发。被控端 **设置 → 测试通知** 可逐类手动触发短信、来电响铃、并发来电、未接来电与结束测试来电，验证主控端能否及时收到。 |
| 远程控制 | MediaCodec 的 H.264 屏幕镜像，渲染到原生 `SurfaceView`（优先硬件编码器，无硬件时自动回退软件编码器，当前编码器在会话状态中可见），支持点击、拖动、返回/Home/最近任务与 ASCII 文本输入。 |
| 多语言 | 简体中文 / 英文界面。 |
| 应用内更新 | **设置 → 版本更新** 会查询本仓库的 GitHub Releases，按当前构建类型（正式 / 预览）与 CPU 架构匹配安装包，自动下载、校验大小/摘要，并引导完成 Android 系统安装。设置中还提供「使用帮助」与「关于 TailPhone」页面。 |

### Web 预览的能力边界

Flutter Web 构建**只是演示壳**。`flutter build web --release` 可以成功，但 Web 目标无法访问原生层：

- **没有语音** —— WebRTC 媒体通路基于 `flutter_webrtc`，该插件没有 Web 平台实现（Web 上 `mediaSupported` 为 false）。
- **没有远程控制** —— 屏幕通道用 `dart:io` 的 WebSocket，Web 上不存在该 API。
- **没有应用锁、没有通知** —— 两者都是 Android 原生能力。

Web 构建里显示的一切都来自内置演示数据集。

### 局域网直连（LAN）

TailPhone 也可以完全不用 Tailnet，直接走局域网链路配对与通信（`lanOnly`）。
适用场景：两台设备都没有 Tailnet、处于同一局域网，或该网络可经 subnet router 到达。

**LAN 链路是明文传输。** 它是一个绑定 `0.0.0.0` 的普通 TCP 监听，承载 `ws://`，
**没有 TLS**，连接不具备机密性。请只在**可信的局域网**中使用。

仍然具备的鉴权：配对完成后，每条命令都由已配对的 Ed25519 设备公钥加一次性签名挑战授权。

暴露面在于：**配对令牌正是经这条明文链路传输的**。被控端二维码携带的是一次性令牌
（2 分钟 TTL），主控端把它发过未加密的连接。同一网络中的在途攻击者可以在该窗口内
截获并抢先注册为一个主控端。请在你信任的网络上完成首次配对，不要在开放或共享 Wi-Fi 上配对。

因此，「所有流量都在 Tailnet 内端到端加密」这句话**只适用于 Tailnet 传输**，
不适用于 LAN 链路，应用也不作此声明。

系统 Tailnet 传输是一个相关情形：它监听在 `tsnet` 节点上但不做 `WhoIs` 校验，
鉴权方式与 LAN 模式完全相同（一次性配对码 + 设备公钥签名，被控端公钥由二维码固定）。

### 协议兼容性

Direct v3 协议是**严格校验**的：未知字段会被拒绝、重复键会被拒绝、字段类型必须精确匹配，
且对两个方向都生效，包括被控端发出的 status。

由此得出：**被控端与主控端必须一起升级。** 新版被控端一旦上报旧版主控端不认识的字段，
旧主控端会拒绝**整条** status 消息，表现为设备状态与资料读取失败，而不是降级显示。
反过来，新主控端 + 旧被控端是正常的。

### 应用内更新

**设置 → 版本更新** 会请求
`https://api.github.com/repos/Solitude12345/TailPhone/releases`（本项目自己的
GitHub Releases），并在应用内完成整条更新流程：

1. 拉取 Release 列表，只保留解析出的版本号高于当前已安装版本的 Release。
   正式构建只看正式版；预览（`demo`）构建也接受预发布版本。
2. 在同一 Release 的附件里挑选与设备和构建匹配的安装包：
   - **CPU 架构** —— 文件名中包含 `arm64-v8a`、`armeabi-v7a`、`x86_64` 或 `x86`；
     不带架构标签视为通用包；
   - **构建类型** —— 文件名含 `demo` / `preview` 只匹配预览构建；含
     `real` / `release` / `prod` / `stable` 只匹配正式构建；不带类型标签视为通用包。
   - 推荐命名：`TailPhone-<版本>-<架构>-<类型>.apk`，例如
     `TailPhone-0.2.0-arm64-v8a-real.apk`；Release 的 tag 建议用 `v0.2.0`。
3. 下载 APK 到应用私有缓存 `cache/updates` 并显示进度。已存在且大小一致的
   文件会复用；先写 `.part` 临时文件，大小校验通过、且（GitHub 提供 `digest` 时）
   SHA-256 摘要校验通过后才重命名为正式文件。
4. 展示安装引导并调起 Android 系统安装器。应用声明了 `REQUEST_INSTALL_PACKAGES`，
   只通过非导出的 `FileProvider` 暴露 `cache/updates`；Android 还要求用户允许
   TailPhone「安装未知应用」（应用会打开对应的系统设置页），最终仍需在系统安装
   界面确认。更新包必须与已安装版本使用同一签名。
   交给系统安装器之前，应用还会确认它是本应用的有效安装包、且 `versionCode`
   高于已安装版本；因此发布新版本时请同时递增 `app/pubspec.yaml` 的
   `versionName` 与 `versionCode`。

如果更新的 Release 没有适配当前设备的附件，界面会如实提示，而不是显示「已是最新」。
「关于 TailPhone」页展示版本、构建类型、ABI 与协议信息；「使用帮助」页说明准备、
激活、配对、各项功能与常见问题。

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

依赖：Flutter 3.x、JDK 17、Android SDK（compile SDK 36，构建 Go AAR 需要 NDK）、带 `gomobile` 的 Go 1.27.4（`mobile/tailbridge/go.mod` 中锁定的版本）。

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

任何 Android 构建之前都要先执行 `flutter pub get`：它会生成 `app/.flutter-plugins-dependencies`，
Flutter 的 Gradle 插件在配置阶段依赖该文件。Gradle wrapper（`gradlew`、`gradlew.bat`、
`gradle/wrapper/gradle-wrapper.jar`）已随仓库提供，因此无需另外安装 Gradle 即可直接运行 `.\gradlew.bat`。

`TAILPHONE_DEMO` 默认是 `auto`：**release APK 默认连接原生桥**（真实构建）；
debug 构建、`flutter run` 与 Web 预览默认使用用于截图的演示数据集。
可用 `--dart-define=TAILPHONE_DEMO=true|false` 显式覆盖。

发布签名：当前 `release` 构建类型复用的是 **debug 签名**，且关闭了混淆与资源压缩
（见 `app/android/app/build.gradle.kts`）。这种构建只用于本地/内部验证，**不可对外分发**；
正式发布前必须替换为正式签名。

### 主控后台实时通知

主控在后台只运行原生事件泵和每 15 秒一次的轻量心跳，不持 Wi-Fi 高性能锁、不播放
静音音频、不轮询状态或短信历史，额外流量和耗电都压到最低。

但在 ColorOS / Android 17 等系统上，退到后台约 5 秒后 `OplusHansManager` 会冻结整个
应用、强制释放唤醒锁并销毁它的 socket，前台服务和普通电池优化白名单都拦不住，
主控会收不到通知。请打开 TailPhone「设置 → 后台存活 → 后台行为设置」，在系统
「耗电管理 → 耗电行为控制」里选择 **完全允许后台行为**（其他厂商对应“允许后台运行 /
不受限制”）。

## 使用流程

1. **激活被控端** —— 在应用里开启托管，然后用 ADB（`am instrument`）、Shizuku 或 root
   完成一次特权桥激活。应用会给出确切命令并显示当前特权状态。
2. **配对** —— 被控端打开「授权」页显示二维码，用主控端扫描，并按需授予权限。
3. **使用** —— 主控端可读收件箱、拨打电话、发起加密语音、进入远程控制页；被控端随时可暂停托管。

## 隐私与安全

- 每次配对绑定被控端公钥（以及由该公钥派生的节点身份）；所有命令都在被控端授权，权限变更立即生效。
- 应用锁用不透明遮罩盖住界面直到生物识别通过（冷启动 / 后台超过 60 秒 / 灭屏）。
  Android 上通知横幅不含正文、号码或验证码；应用锁与通知在 Web 预览中都不存在。
- 设备仍处于锁屏时从通知接听不会解除应用锁：遮罩保持到设备本身解锁为止，通话本身不受影响。
- 远程屏幕通道需要经鉴权控制面下发的一次性票据，被控端侧的 loopback 视频服务端还需要每会话随机 token。
- 没有自建中转服务器：在 **Tailnet** 传输下，所有流量都在你的 Tailnet 内完成寻址与端到端加密。
  当两台设备无法建立直连时，Tailscale 的 DERP 中继可能转发这些**已加密**的数据包；
  中继无法读取其内容。这不适用于明文 LAN 链路 —— 见上文「局域网直连（LAN）」。
- LAN 链路承载的是 `ws://`，没有 TLS，配对令牌也经它传输；请只在可信网络中配对。
- 协议为严格校验，被控端与主控端必须一起升级；见上文「协议兼容性」。

## 版权与第三方

**TailPhone 以 MIT License 开源。** 版权所有 © 2026 TailPhone。
任何人都可以自由使用、复制、修改、合并、发布、分发、再许可和出售 TailPhone 的原创代码与资源，
只要在副本或实质性部分中保留版权声明与许可声明。完整条款见 [`LICENSE`](LICENSE)。

| 部分 | 许可 |
| --- | --- |
| TailPhone 应用源码与原创资源 | MIT（[`LICENSE`](LICENSE)） |
| 字体：Manrope、JetBrains Mono、Noto Sans SC | SIL Open Font License 1.1；许可文件位于 `app/assets/fonts/OFL-*.txt` |
| Flutter/Dart 依赖、Go 模块与构建工具 | 各自原有许可，见 [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md) |
| `bridge/telephony/` Java 电话核心 | 随仓库以 MIT License 提供；文件本身没有版权或许可头，上游来源尚待确认（见该清单第 4 节） |

第三方组件仍遵循各自原有许可；MIT License 不替代这些许可，[`LICENSE`](LICENSE) 中的任何内容
都不限制这些组件自身许可所赋予的权利。完整清单与许可文件路径见
[`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md)。

TailPhone 是独立项目，与 Tailscale Inc. 没有关联，也未获其背书；相关商标归各自权利人所有。
