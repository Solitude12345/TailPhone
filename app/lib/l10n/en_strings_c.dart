/// 英文整句词条（第三批：状态、角色切换、诊断与品牌）。
const Map<String, String> kEnExactC = <String, String>{
  '无法回拨。': 'Unable to call back.',
  '无法接听这通来电。': 'Unable to answer this call.',
  '无法连接控制平面。': 'Cannot reach the control plane.',
  '无法生成配对码。': 'Cannot generate a pairing code.',
  '无法识别这枚二维码，请确认它来自 TailPhone 的被控端。':
      'This QR code is not recognized. Make sure it comes from a TailPhone Host.',
  '无法选择角色。': 'Cannot select a role.',
  '无法重试。': 'Cannot retry.',
  '无效的角色切换目标': 'Invalid role switch target',
  '下一步': 'Next',
  '先固定发信线路，再写下内容': 'Pin the sending line first, then write',
  '先加入 Tailnet': 'Join the Tailnet first',
  '先完成 ADB 激活': 'Complete ADB activation first',
  '先完成 ADB 激活并开启托管': 'Complete ADB activation and start sharing first',
  '先验证媒体就绪，再提交拨号；不会把网络 JSON 直接交给电话桥。':
      'Media readiness is verified before dialing; raw network JSON is never handed to the telephony bridge.',
  '现在不能切换': 'Cannot switch right now',
  '现在不能生成新的配对码。已授权列表保留，开启托管后可以继续管理。':
      'No new pairing code can be generated now. Authorizations are kept and can be managed after sharing starts.',
  '线路': 'Lines',
  '线路标识 hostId': 'Line identity hostId',
  '线路不可用 · 请重新选择': 'Line unavailable · choose again',
  '限时二维码配对': 'Time-limited QR pairing',
  '限时配对': 'Time-limited pairing',
  '限时配对码': 'Time-limited pairing code',
  '限时配对中': 'Pairing window open',
  '相机不可用或二维码在另一块屏幕上时，可以把被控端导出的配对内容粘贴到这里。':
      'If the camera is unavailable or the code is on another screen, paste the pairing content exported by the Host here.',
  '相机暂不可用': 'Camera unavailable',
  '协议 v3': 'Protocol v3',
  '写入统一收件箱并增加该线路未读数，不影响其他设备':
      'Written to the unified inbox and counted for that line only; other devices are unaffected',
  '新的主力机': 'New main phone',
  '新短信到达后，会保留设备和卡标识出现在这里。':
      'New messages appear here with their device and SIM identity preserved.',
  '新短信已存入统一收件箱。': 'The new message was added to the unified inbox.',
  '新建短信': 'New message',
  '新命令会被立即拒绝，当前配对二维码失效，远程媒体会话会关闭。已授权设备列表与 Tailnet 节点登录会保留。':
      'New commands are refused immediately, the current pairing QR code is invalidated and remote media closes. Authorized devices and the Tailnet node login are kept.',
  '新增': 'New',
  '信息': 'Messages',
  '需要 ADB 激活': 'ADB activation required',
  '需要激活': 'Activation required',
  '需要至少一台在线的备用机、一个活动 SIM，以及拨号与通话语音授权。':
      'Requires at least one online spare phone, an active SIM, and calling plus call-audio permission.',
  '选定后固定在草稿里；切换设备页、收到其他短信或接听电话都不会更改它':
      'Once chosen it is pinned in the draft; switching tabs, new messages or calls never change it',
  '选择发信线路': 'Choose sending line',
  '选择呼出线路': 'Choose outgoing line',
  '选择回复线路': 'Choose reply line',
  '选择设备与 SIM': 'Choose device and SIM',
  '选择线路': 'Choose line',
  '选择线路后发送': 'Choose a line, then send',
  '选择一路接听；其余来电会继续保留，不会相互覆盖':
      'Pick one call to answer; the others stay waiting and never overwrite each other',
  '选择这台手机的角色': 'Choose this phone\'s role',
  '验证码': 'Verification code',
  '验证码已复制': 'Verification code copied',
  '业务已注册': 'Service registered',
  '一个 APK  ·  同一签名  ·  同一版本': 'One APK  ·  one signature  ·  one version',
  '一个 APK，同时做主控与被控。\n把备用机的号码，带到主力机手边。':
      'One APK for both controller and Host.\nBring spare-phone numbers to your main phone.',
  '一个节点连接所有已配对备用机': 'One node connects every paired spare phone',
  '一个应用，两种角色——无需额外服务器。':
      'One app, two roles — no extra server required.',
  '一控多': 'One-to-many',
  '已保存。': 'Saved.',
  '已撤销。': 'Revoked.',
  '已撤销该设备的全部权限。': 'All permissions for that device were revoked.',
  '已撤销授权。': 'Authorization revoked.',
  '已撤销授权并清除本地缓存。': 'Authorization revoked and local cache cleared.',
  '已单独停用': 'Individually disabled',
  '已断开远程会话并停用特权桥；重新启用托管前需要再次激活。':
      'Remote sessions closed and the privileged bridge disabled; activation is required before sharing again.',
  '已发送': 'Sent',
  '已复制': 'Copied',
  '已更新家用机连接状态。': 'Home-phone connection state updated.',
  '已更新托管状态。': 'Sharing state updated.',
  '已关闭': 'Off',
  '已恢复持久化节点身份，无需重新登录。':
      'Persisted node identity restored; no new login needed.',
  '已激活': 'Activated',
  '已交给设备，但未取得运营商送达回执。':
      'Handed to the device, but no carrier delivery receipt yet.',
  '已接听': 'Answered',
  '已结束主控监听与媒体资源，保留本机 Tailnet 节点登录。':
      'Controller listeners and media released; this phone stays logged in to the Tailnet.',
  '已静音': 'Muted',
  '已就绪，等待开启托管': 'Ready, waiting to start sharing',
  '已拒接': 'Declined',
  '已拒接。': 'Declined.',
  '已拒绝。': 'Declined.',
  '已拒绝配对请求，当前二维码同时失效。':
      'Pairing request declined; the current QR code is now invalid.',
  '已拒绝配对请求。': 'Pairing request declined.',
  '已开启远程托管，仅已授权主控可连接。':
      'Remote sharing started; only authorized controllers can connect.',
  '已配对设备': 'Paired devices',
  '已切换为主控。现在可以管理其他手机。':
      'Switched to Controller. You can now manage other phones.',
  '已取消': 'Cancelled',
  '已确认没有进行中的通话、切卡或未决短信。':
      'Confirmed no calls, SIM switches or unresolved SMS in progress.',
  '已生成一次性配对码，有效期 2 分钟。':
      'Single-use pairing code generated; valid for 2 minutes.',
  '已收到配对请求，请在本机确认授权范围。':
      'Pairing request received; confirm the permission scope on this phone.',
  '已收到配对请求。': 'Pairing request received.',
  '已授权主控': 'Authorized controllers',
  '已送达': 'Delivered',
  '已提交': 'Submitted',
  '已提交后设备离线，未取得运营商回执，不会自动重发。':
      'The device went offline after submission, so no carrier receipt arrived; nothing is resent automatically.',
  '已停用': 'Disabled',
  '已退出 Tailnet，本地节点登录状态已清理。':
      'Left the Tailnet; local node login state cleared.',
  '已退出 Tailnet，业务配对保持不变。': 'Left the Tailnet; pairings are unchanged.',
  '已退出 Tailnet。': 'Left the Tailnet.',
  '已退出 Tailnet。业务配对信息保留，加入后可重新连接。':
      'Left the Tailnet. Pairing data is kept; rejoin to reconnect.',
  '已选择主控角色，远程托管保持关闭。':
      'Controller role selected; remote sharing stays off.',
  '已隐藏号码': 'Number hidden',
  '已有待确认请求': 'Pending request exists',
  '已有一条待确认的配对请求。': 'There is already a pending pairing request.',
  '已允许': 'Allowed',
  '已暂停远程托管，拒绝新命令并关闭远程会话。':
      'Remote sharing paused; new commands are refused and remote sessions closed.',
  '已重新提交。': 'Resubmitted.',
  '已作为新请求重新提交。': 'Resubmitted as a new request.',
  '音频不落盘 · 空闲时关闭媒体资源': 'Audio never hits disk · media released while idle',
  '音频焦点、媒体资源与上行采集均已释放。\n记录已写入通话历史。':
      'Audio focus, media and uplink capture are released.\nThe call was added to history.',
  '应用版本': 'App version',
  '应用标识': 'Application ID',
  '用主控扫描此二维码': 'Scan this QR code with the controller',
  '有活动中的操作尚未完成。': 'An active operation has not finished.',
  '有线耳机': 'Wired headset',
  '有效期 2 分钟 · 仅可绑定一台主控 · 不含 Tailnet 私钥':
      'Valid 2 minutes · binds one controller · never contains the Tailnet private key',
  '与业务配对分开管理，退出节点不等于撤销设备授权':
      'Managed separately from pairing; leaving the node is not revoking a device',
  '语音 —': 'Voice —',
  '语音 ✓': 'Voice ✓',
  '语音未注册': 'Voice not registered',
  '语音已注册': 'Voice registered',
  '语音与音频门控': 'Voice and audio gating',
  '预览模式：点击“模拟主控扫码”会在本机生成一条待确认请求，不会连接真实另一台手机。':
      'Preview mode: "Simulate controller scan" creates a pending request locally and never connects a real second phone.',
  '预览模式：模拟扫描会添加一台“新备用机”（Pixel 9 / 中国移动）。':
      'Preview mode: the simulated scan adds a "new spare phone" (Pixel 9 / China Mobile).',
  '预览模式：已生成交互登录地址。真实设备会在系统浏览器中打开该地址。':
      'Preview mode: an interactive sign-in URL was generated. A real device opens it in the system browser.',
  '预览模式不连接真实特权桥。“模拟完成”只用于体验后续授权与托管流程。':
      'Preview mode does not reach a real privileged bridge. "Simulate complete" only demonstrates the authorization and sharing flow.',
  '预览模式未连接真实特权桥。运行 ADB 激活后，在真机上由系统回报激活状态。':
      'Preview mode has no real privileged bridge. On a device, the system reports activation after ADB activation.',
  '预览事件': 'Preview events',
  '预览数据': 'Preview data',
  '原 SIM 卡不存在，请重新选择线路。': 'The original SIM no longer exists. Choose a line again.',
  '原被叫线路已失效，无法接听这通来电。':
      'The original called line is no longer valid, so this call cannot be answered.',
  '原号码不可用': 'Original number unavailable',
  '原卡回复': 'Reply from original SIM',
  '原来电已结束，已错过；不会操作同一设备的下一通电话。':
      'The original call ended, so it was missed; the next call on that device is not touched.',
  '原设备或 SIM 卡已被移除，草稿不会发送到其他线路。':
      'The original device or SIM was removed, so the draft is never sent on another line.',
  '原生角色服务拒绝启用目标角色，本机已回退为未托管。':
      'The native role service refused the target role; this phone fell back to unmanaged.',
  '原生角色服务未能启用所选角色，本机保持未托管。':
      'The native role service could not enable the selected role; this phone stays unmanaged.',
  '原生桥不可用': 'Native bridge unavailable',
  '原生托管服务未能应用该状态，远程托管保持原状。':
      'The native sharing service did not apply that state; remote sharing is unchanged.',
  '原线路当前不可用，草稿已保留。': 'The original line is unavailable; your draft is kept.',
  '远程授权范围': 'Remote permission scope',
  '远程托管保持关闭。请在概览页重新确认 ADB 激活与授权范围后再开启。':
      'Remote sharing stays off. Reconfirm ADB activation and scope on the Overview tab before starting.',
  '运行模式': 'Run mode',
  '在备用机上选择“托管本机”，完成激活后生成配对二维码，再回到这里扫码。':
      'On the spare phone choose "Share this phone", activate it, generate the pairing QR code, then scan it here.',
  '在另一台手机选择“主控”，扫描这里的配对码，然后回到本机确认授权。':
      'On the other phone choose "Controller", scan this pairing code, then come back here to approve.',
  '在浏览器完成 Tailscale 登录': 'Complete the Tailscale sign-in in your browser',
  '在浏览器中授权': 'Authorize in the browser',
  '在线': 'Online',
  '在线设备': 'Online devices',
  '在已确认后切换活动号码': 'Switch the active line after confirming',
  '在这里输入短信内容…': 'Type your message here…',
  '在主控上扫码后，配对请求会先出现在这里。只有你确认设备与授权范围后才会生效。':
      'After the controller scans, the request appears here first. It only takes effect once you confirm the device and scope.',
  '暂不切换': 'Not now',
  '暂停托管': 'Pause sharing',
  '暂停远程托管？': 'Pause remote sharing?',
  '暂无事件': 'No events yet',
  '粘贴配对码': 'Paste pairing code',
  '找不到该设备。': 'That device was not found.',
  '找不到这台设备': 'Device not found',
  '这个 hostId 对应的节点身份已经变化。已暂停连接，请先移除旧设备再重新配对。':
      'The node identity for this hostId changed. The connection is paused; remove the old device and pair again.',
  '这个节点身份已绑定到另一条线路，请先核对设备列表。':
      'This node identity is bound to another line; check the device list first.',
  '这个页面走丢了': 'This page is missing',
  '这里还没有会话': 'No conversations here yet',
  '这台设备上有正在进行的通话或待接来电。停用会结束它的媒体会话并取消对应通知，其他设备不受影响。':
      'This device has an active or ringing call. Disabling ends its media session and cancels those notifications; other devices are unaffected.',
  '这台设备已经配对，无需重复添加。': 'This device is already paired; no need to add it again.',
  '这台设备暂时没有可显示的短信。': 'This device has no messages to show right now.',
  '这通电话已挂断、被拒接或超时。\n旧通知上的接听按钮不会再作用于下一通来电。':
      'This call was hung up, declined or timed out.\nThe answer button on the old notification will not affect the next call.',
  '这通电话已结束或已被处理。': 'This call already ended or was handled.',
  '这通来电已结束，无需重复操作。': 'This call has ended; no further action is needed.',
  '诊断': 'Diagnostics',
  '诊断信息已复制。内容不包含号码、短信正文、验证码或节点私钥。':
      'Diagnostics copied. It contains no numbers, message bodies, codes or node private keys.',
  '正式构建会调用 Android 原生节点与电话桥。':
      'Production builds call the Android native node and telephony bridge.',
  '正在呼叫…': 'Calling…',
  '正在检查当前状态…': 'Checking current state…',
  '正在检查特权进程、签名与 Binder 状态…':
      'Checking the privileged process, signature and Binder state…',
  '正在检查特权进程…': 'Checking the privileged process…',
  '正在检查特权桥': 'Checking the privileged bridge',
  '正在检查特权桥…': 'Checking the privileged bridge…',
  '正在建立加密语音…': 'Establishing encrypted voice…',
  '正在接通': 'Connecting',
  '正在结束通话…': 'Ending the call…',
  '正在来电': 'Incoming call',
  '正在切换，请保持本机解锁并停留在前台':
      'Switching; keep this phone unlocked and in the foreground',
  '正在切换…': 'Switching…',
  '正在切换号码，请稍候…': 'Switching line, please wait…',
  '正在切换角色，请稍候。': 'Switching roles, please wait.',
  '正在提交…': 'Submitting…',
  '正在通话': 'On a call',
  '正在通话中，请先结束当前通话。': 'A call is in progress. End it first.',
  '正在通话中。请先结束当前通话再拨打下一通。':
      'A call is in progress. End it before dialing the next one.',
  '正在托管': 'Sharing',
  '正在向 Tailscale 控制平面申请节点登录地址…':
      'Requesting a node login URL from the Tailscale control plane…',
  '正在校验节点密钥与 Tailnet 设备批准状态…':
      'Verifying the node key and Tailnet device approval…',
  '正在校验证书与一次性凭据…': 'Verifying certificates and the single-use credential…',
  '正在准备加密语音…': 'Preparing encrypted voice…',
  '之后可切换': 'Switch later',
  '之后若需要恢复，必须重新扫码并由你再次确认。':
      'To restore it later, scan again and confirm once more.',
  '之后若要再次使用，必须在备用机上重新生成配对码并确认授权。':
      'To use it again, regenerate a pairing code on the spare phone and approve it.',
  '直接连接': 'Direct connection',
  '只播放一份铃声，只接通一路双向语音。其余来电会继续保留，直到处理或自行挂断。':
      'One ringtone and one two-way audio session. Other calls stay waiting until handled or ended.',
  '只改变主控上的显示别名，不会修改备用机本身。':
      'Only changes the display name on the controller; the spare phone is untouched.',
  '只共享你确认过的权限': 'Only the permissions you approved are shared',
  '只能重试自己发出的短信。': 'Only messages you sent can be retried.',
  '只托管本机。关闭远程托管后，不会接受任何主控连接。':
      'Shares this phone only. With remote sharing off, no controller can connect.',
  '只影响家用机；其未决短信记为结果未知，其他 Host 保持正常':
      'Affects the home phone only; its unresolved SMS are marked unknown and other Hosts stay normal',
  '只有被控角色可生成配对码。': 'Only the Host role can generate a pairing code.',
  '只有被控角色可以检查特权桥。': 'Only the Host role can check the privileged bridge.',
  '只有被控角色可以开启托管。': 'Only the Host role can start sharing.',
  '只有被控角色可以切换本机号码。': 'Only the Host role can switch this phone\'s line.',
  '只有列表中的设备能连接本机，权限变更立即生效':
      'Only listed devices can connect, and permission changes apply immediately',
  '只有主控可以发起远端拨号。': 'Only the controller can start a remote call.',
  '只有主控可以发送远程短信。': 'Only the controller can send a remote SMS.',
  '只有主控可以接收远端短信。': 'Only the controller can receive remote SMS.',
  '只有主控可以接听远端来电。': 'Only the controller can answer remote calls.',
  '只有主控可以添加备用机。': 'Only the controller can add spare phones.',
  '只展示技术状态与计数，不记录号码、短信正文、验证码或凭据':
      'Shows technical state and counters only; no numbers, message bodies, codes or credentials',
  '中国电信': 'China Telecom',
  '中国广电': 'China Broadnet',
  '中国联通': 'China Unicom',
  '中国移动': 'China Mobile',
  '重复事件已忽略。': 'Duplicate event ignored.',
  '重连被中断。': 'Reconnect interrupted.',
  '重连完成。': 'Reconnect complete.',
  '重命名': 'Rename',
  '重命名设备': 'Rename device',
  '重启手机或进程后，需要重新通过 USB 执行 ADB 激活。':
      'After a reboot or process restart, ADB activation must be run again over USB.',
  '重新登录': 'Sign in again',
  '重新检查激活状态': 'Recheck activation',
  '重新连接': 'Reconnect',
  '重新连接家用机': 'Reconnect home phone',
  '重新启用后需要重新同步快照': 'Re-enabling requires a fresh snapshot sync',
  '重新生成配对二维码': 'Regenerate pairing QR code',
  '重新提交': 'Resubmit',
  '周末聚餐定在老地方，收到请回复。': 'Weekend dinner at the usual place; please reply.',
  '周末小组': 'Weekend group',
  '主控': 'Controller',
  '主控 · 管理其他手机': 'Controller · Manage other phones',
  '主控不能把本机授权转授给第三台设备。撤销或暂停托管后，旧会话、候选与通知动作全部失效。':
      'A controller cannot pass this phone\'s authorization to a third device. Revoking or pausing sharing invalidates old sessions, candidates and notification actions.',
  '主控不启动特权进程，也不会接受其他手机的控制请求。':
      'The controller never starts the privileged process and never accepts control requests from other phones.',
  '主控台': 'Controller console',
  '主控同一时间只保留一路双向语音': 'The controller keeps one two-way audio session at a time',
  '主控同一时间只保留一路双向语音，其他来电会继续显示，直到被处理或自行挂断。':
      'The controller keeps one two-way audio session; other calls stay visible until handled or ended.',
  '主控同一时间只能进行一通语音。请先结束当前通话，或拒接这通来电。':
      'The controller handles one call at a time. End the current call or decline this one.',
  '主控未获授予发信权限，请在被控端重新确认授权。':
      'The controller has no SMS-send permission. Reconfirm it on the Host.',
  '主力机 · Xiaomi 15': 'Main phone · Xiaomi 15',
  '主题模式': 'Theme',
  '资料已收到，谢谢！': 'Got the files, thanks!',
  '最近事件': 'Recent events',
  '昨天': 'Yesterday',
  'ADB 激活命令已复制，请在连接本机的电脑终端运行。':
      'ADB activation command copied. Run it in a terminal on the connected computer.',
  'ADB 特权桥检查通过，可以开启托管。':
      'ADB privileged bridge check passed; sharing can start.',
  'Android 原生 Tailnet 桥不可用，无法启动节点。':
      'The Android native Tailnet bridge is unavailable, so the node cannot start.',
  'Direct 协议': 'Direct protocol',
  'DTLS-SRTP · 空闲时无媒体流': 'DTLS-SRTP · no media while idle',
  'LIVE · 托管中': 'LIVE · sharing',
  'PAUSED · 未托管': 'PAUSED · unmanaged',
  'READY · 已激活': 'READY · activated',
  'SIM 已停用': 'SIM disabled',
  'SIM 与号码': 'SIM and lines',
  'Tailnet 节点': 'Tailnet node',
  'Tailnet 节点不在线，无法生成有效访问地址。':
      'The Tailnet node is offline, so no valid address can be generated.',
  'Tailnet 节点登录状态已复用，已配对的备用机重新可用；主控不会启动被控特权进程。':
      'Tailnet node login reused and paired spare phones are available again; the controller never starts the Host privileged process.',
  'Tailnet 节点启动失败，请检查诊断信息。':
      'The Tailnet node failed to start. Check diagnostics.',
  'Tailnet 节点启动失败。': 'The Tailnet node failed to start.',
  'Tailnet 节点已上线。': 'Tailnet node is online.',
  'Tailnet 节点已在线。': 'Tailnet node is online.',
  'Tailnet 节点在线，特权桥已激活。远程托管当前关闭，不会接受任何主控连接。':
      'Tailnet node online and privileged bridge activated. Remote sharing is off and no controller can connect.',
  'Tailnet 在线': 'Tailnet online',
  'TailPhone 标志': 'TailPhone logo',
  'WhoIs 已验证': 'WhoIs verified',
  '语言': 'Language',
  '界面语言': 'App language',
  '默认跟随手机系统语言；仅提供简体中文与英文':
      'Follows the phone\'s system language by default; only Chinese and English are provided',
  '当前系统语言：': 'Current system language: ',
  '已固定为': 'Pinned to ',
  '管理本机角色 · 当前主控': 'Manage this phone\'s role · current controller',
  '管理本机角色 · 当前被控': 'Manage this phone\'s role · current host',
  '无法连接到该被控手机，请确认它在 Tailnet 内且已开启托管。':
      'Cannot reach that Host phone. Make sure it is on the same Tailnet and sharing is on.',
  '被控手机未能拨出，请检查激活与号码状态。':
      'The Host phone could not place the call. Check its activation and active line.',
  '被控手机未能提交短信，草稿已保留。':
      'The Host phone could not submit the message; your draft is kept.',
  '无法在 Tailnet 上启动控制面，托管保持关闭。':
      'Could not start the control plane over the Tailnet, so sharing stays off.',
  '无法生成配对码，请确认托管已开启。':
      'Could not generate a pairing code. Confirm sharing is on.',
  '授权未能生效，请重新生成配对码。':
      'Authorization did not take effect. Generate a new pairing code.',
  'Android · 节点已校验': 'Android · node verified',
  '后台存活': 'Background survival',
  '国产 ROM 会限制后台与息屏网络，这里集中处理能自动完成的部分':
      'Chinese ROMs restrict background work and screen-off networking; the automatable parts are handled here',
  '保持通话与托管不被系统清理': 'Keep calls and sharing alive',
  '通话或托管期间会持有 Wi-Fi 高性能锁与部分唤醒锁，并在网络切换时让节点重新枚举网卡；':
      'During calls or sharing the app holds a high-performance Wi-Fi lock and a partial wake lock, and re-enumerates interfaces when the network changes;',
  '电池优化白名单与厂商自启动开关需要你在系统设置里手动放行。':
      'the battery whitelist and vendor auto-start switch still need manual approval in system settings.',
  '已加入电池优化白名单。': 'Added to the battery optimization whitelist.',
  '已打开系统设置，请选择“不受限制”。': 'System settings opened; choose "Unrestricted".',
  '电池优化白名单': 'Battery whitelist',
  '未找到厂商自启动页，已打开应用详情；请手动允许自启动与后台运行。':
      'No vendor auto-start page found; app details opened. Allow auto-start and background running manually.',
  '已打开厂商自启动设置，请允许 TailPhone 自启动。':
      'Vendor auto-start settings opened. Allow TailPhone to auto-start.',
  '厂商自启动设置': 'Vendor auto-start',
  'ColorOS 等系统可能在退到后台约 5 秒后冻结整个应用并断掉它的网络，'
      '即使有前台服务、唤醒锁和电池优化白名单，主控也会收不到通知。'
      '请点“后台行为设置”，把“耗电行为控制”改为“完全允许后台行为”。'
      '后台通知只保留 15 秒一次轻量心跳和本地事件轮询，'
      '不持 Wi-Fi 高性能锁、不播放静音音频、不轮询状态或短信历史。':
      'On ColorOS and similar ROMs the system may freeze the app and cut its network about five seconds after it goes to the background; even a foreground service, wake lock, and battery whitelist may not help, so the controller stops receiving notifications. Tap "Background behavior" and set "Power behavior control" to "Allow all background behavior". Background notifications keep only a lightweight heartbeat every 15 seconds and local event polling; no high-performance Wi-Fi lock, silent audio, or status/SMS-history polling.',
  '后台行为设置': 'Background behavior',
  '请选择“完全允许后台行为”。': 'Choose "Allow all background behavior".',
  '请在应用详情 → 耗电管理 → 耗电行为控制 选择“完全允许后台行为”。':
      'Open App info → Battery management → Power behavior control and choose "Allow all background behavior".',
  '被控手机号码状态已更新。': 'The Host phone line state was updated.',
  '未知号码': 'Unknown number',
  '被控手机未能接听，请检查激活状态。':
      'The Host phone could not answer. Check its activation state.',
  '已清除 authKey，下次加入 Tailnet 走浏览器授权。': 'Auth key cleared; the next Tailnet join uses browser authorization.',
  '已保存 authKey，下次加入 Tailnet 将直接注册。': 'Auth key saved; the next Tailnet join enrolls directly.',
  '留空则加入 Tailnet 时走浏览器授权；填入 tskey-auth-… 则直接注册，适合无人值守。key 只保存在本机，不随 APK 分发。': 'Leave empty to authorize in the browser when joining. Paste a tskey-auth-... key to enroll unattended; the key stays on this device and is never shipped in the APK.',
  '已清除 authKey，下次走浏览器授权。': 'Auth key cleared; browser authorization is used next time.',
  '已保存 authKey。': 'Auth key saved.',
  '填写 authKey': 'Set auth key',
  'authKey 已保存': 'Auth key saved',
  '已切到局域网直连模式，托管不再依赖 Tailnet。': 'Switched to LAN direct mode; sharing no longer needs a Tailnet.',
  '已切回 Tailnet 模式。': 'Switched back to Tailnet mode.',
  '无法连接到该被控手机，请确认两台手机在同一局域网且已开启托管。': 'Cannot reach that Host phone. Make sure both phones are on the same LAN and sharing is on.',
  '局域网直连': 'LAN direct',
  '跳过 Tailnet，托管直接监听 TCP 8443；适合有 subnet router 或同一局域网。': 'Skip the Tailnet and listen on TCP 8443 directly; use it with a subnet router or on the same LAN.',
  // 运行时拼出的时间文案：数字由调用方代入，这里只负责整句的英文形态。
  '{0} 分钟前': '{0} min ago',
  '{0} 天前': '{0} days ago',
  '{0} 月 {1} 日': '{0}/{1}',
  '{0} 年 {1} 月 {2} 日': '{0}/{1}/{2}',
  // 语言偏好与无障碍标签同样是运行时拼出的整句。
  '当前系统语言：{0}': 'System language: {0}',
  '已固定为{0}': 'Pinned to {0}',
  '电量 {0}%': 'Battery {0}%',
  '电量 {0}%，正在充电': 'Battery {0}%, charging',
  // 进程重启后重建原生节点时的状态文案。
  '节点身份已恢复并回到在线。': 'Node identity restored and back online.',
  '节点身份已恢复，正在重连 Tailnet。': 'Node identity restored; reconnecting to the Tailnet.',
  '节点身份已恢复，正在等待 Tailnet 授权。': 'Node identity restored; waiting for Tailnet authorization.',
  // 电话能力分级、三条激活通道与公开 API 模式文案。
  '公开 API 模式': 'Public API mode',
  '公开 API 模式已就绪': 'Public API mode is ready',
  '公开 API 模式已就绪，通话语音与切卡不可用': 'Public API mode is ready; call audio and SIM switching are unavailable',
  '公开 API 模式已就绪，等待你开启托管': 'Public API mode is ready; waiting for you to start sharing',
  '公开 API 模式不可切卡': 'Public API mode cannot switch SIM',
  '公开 API 模式无法切卡：切换 SIM 配置需要 root 或 ADB 特权激活。':
      'Public API mode cannot switch SIM cards: switching SIM profiles requires root or ADB privileged activation.',
  '公开 API 模式无法切换 SIM 配置，请先完成 root 或 ADB 特权激活。':
      'Public API mode cannot switch SIM profiles; complete root or ADB privileged activation first.',
  '公开 API 模式支持短信收发、拨号、接听/挂断与通话记录；通话语音和切卡必须使用 root 或 ADB 特权激活。':
      'Public API mode covers SMS, dialing, answering/hanging up and call history; call audio and SIM switching require root or ADB privileged activation.',
  '公开 API 模式：短信、拨号与接听可用，通话语音与切卡不可用。':
      'Public API mode: SMS, dialing and answering work; call audio and SIM switching do not.',
  '短信、拨号与接听可用，通话语音与切卡不可用。远程托管当前关闭，不会接受任何主控连接。':
      'SMS, dialing and answering work; call audio and SIM switching do not. Remote sharing is off and accepts no controller connections.',
  'PUBLIC API · 能力受限': 'PUBLIC API · LIMITED',
  '设备与通话状态': 'Device and call status',
  '短信与通话记录': 'SMS and call history',
  '切换 SIM 配置': 'Switch SIM profile',
  '通话语音采集': 'Call audio capture',
  '停止通话语音采集': 'Stop call audio capture',
  '通话语音与切卡不可用': 'Call audio and SIM switching unavailable',
  '电话能力分级': 'Telephony capability tiers',
  '电话能力清单已更新。': 'Telephony capability list updated.',
  '电话能力已就绪。': 'Telephony capabilities are ready.',
  '尚未获得可用的电话能力。': 'No usable telephony capability yet.',
  '尚未获得电话能力': 'No telephony capability yet',
  '尚未获得电话能力，可先授权公开 API，或用 root/ADB 激活特权通道。':
      'No telephony capability yet. Grant the public API permissions first, or activate a privileged channel with root/ADB.',
  '尚未获得电话能力，请先完成公开 API 授权或特权激活。':
      'No telephony capability yet. Complete public API authorization or privileged activation first.',
  '尚未获得电话能力，当前不能发起切卡。请先在概览页完成公开 API 授权或特权激活。':
      'No telephony capability yet, so a SIM switch cannot start. Complete public API authorization or privileged activation on the Overview tab first.',
  '无法读取电话能力清单，原生接口不可用。': 'Cannot read the telephony capability list; the native interface is unavailable.',
  '原生权限接口不可用。': 'The native permission interface is unavailable.',
  '原生 root 探测接口不可用。': 'The native root probe interface is unavailable.',
  '原生激活接口不可用。': 'The native activation interface is unavailable.',
  '原生 Shizuku 接口不可用。': 'The native Shizuku interface is unavailable.',
  '托管只依赖可用的电话能力，不再强制要求 ADB 激活':
      'Sharing only needs an available telephony capability; ADB activation is no longer required',
  '当前可用能力': 'Currently available capabilities',
  '尚未读取到可用电话能力。': 'No available telephony capability has been read yet.',
  '提升能力': 'Upgrade capabilities',
  '授予短信/电话权限': 'Grant SMS/phone permissions',
  '通道状态来自原生探测；状态未知时先探测，再决定是否激活。':
      'Channel status comes from native probing; probe first when the status is unknown, then decide whether to activate.',
  '请按上方通道完成激活，然后点击“重新检查激活状态”。':
      'Complete activation through a channel above, then tap "Recheck activation".',
  '检测 root': 'Probe root',
  '重新检测 root': 'Probe root again',
  '用 root 激活': 'Activate with root',
  '显示 ADB 命令': 'Show ADB command',
  '授权 Shizuku': 'Authorize Shizuku',
  'Shizuku 未安装，无法授权。': 'Shizuku is not installed, so authorization is unavailable.',
  'Shizuku 授权已生效。': 'Shizuku authorization is active.',
  'Shizuku 授权未通过。': 'Shizuku authorization failed.',
  '未获得 Shizuku 授权。': 'Shizuku authorization was not granted.',
  '已获得 Shizuku 授权。': 'Shizuku authorization granted.',
  'root 自动激活': 'Automatic root activation',
  '手机已 root 时由 App 自行激活，重启后无需电脑。':
      'When the phone is rooted the app activates itself; no computer is needed after a reboot.',
  'ADB 激活': 'ADB activation',
  '在电脑上执行一次 ADB 命令激活；设备或应用重启后需要重跑。':
      'Run one ADB command from a computer; rerun it after a device or app restart.',
  '一次无线调试授权即可；但拿不到通话语音。':
      'One wireless debugging authorization is enough, but call audio stays unavailable.',
  '系统公开接口即可完成短信与通话控制，重启后依然有效。':
      'Public system APIs cover SMS and call control, and keep working after a reboot.',
  '检测到可用的 root，可以直接自动激活。': 'Usable root detected; automatic activation is available.',
  '未检测到可用的 root。': 'No usable root detected.',
  'root 探测通过，可以自动激活。': 'Root probe passed; automatic activation is available.',
  'root 探测未通过。': 'Root probe failed.',
  '特权已激活': 'Privileged activated',
  '特权激活请求已提交。': 'Privileged activation request submitted.',
  '已请求通过所选通道激活特权能力。': 'Requested privileged activation through the selected channel.',
  '已处理电话与短信权限申请。': 'The telephony and SMS permission request was handled.',
  '已申请短信与电话权限，电话能力清单已刷新。':
      'Requested SMS and telephony permissions; the capability list has been refreshed.',
  '已选择被控角色，等待电话能力授权与主控确认。':
      'Host role selected; waiting for telephony capability authorization and controller confirmation.',
  '已切换为被控。请确认电话能力状态，再开启托管。':
      'Switched to Host. Confirm telephony capabilities before starting sharing.',
  '切换角色后需要重新确认电话能力与授权范围。':
      'After switching roles, telephony capabilities and authorization scope must be confirmed again.',
  '只有被控角色可以申请电话与短信权限。': 'Only the Host role can request telephony and SMS permissions.',
  '只有被控角色可以检测 root。': 'Only the Host role can probe for root.',
  '只有被控角色可以激活特权能力。': 'Only the Host role can activate privileged capabilities.',
  '只有被控角色可以申请 Shizuku 授权。': 'Only the Host role can request Shizuku authorization.',
  '预览模式不会弹出系统权限框，请在真机上操作。':
      'Preview mode never opens the system permission dialog; use a real device.',
  '预览模式不探测真实 root。': 'Preview mode does not probe for real root.',
  '预览模式不会执行真实的特权激活。': 'Preview mode never performs real privileged activation.',
  '预览模式不会连接真实 Shizuku。': 'Preview mode does not connect to a real Shizuku.',
  '操作已完成。': 'Done.',
  '已在使用': 'In use',
  '未探测': 'Not probed',
  '可用': 'Available',
  '请先获得电话能力': 'Get telephony capability first',
  '请先在概览页获得电话能力并开启托管。': 'Get telephony capability and start sharing on the Overview tab first.',
  '请先在概览页完成公开 API 授权或特权激活，再开启托管并生成配对二维码。':
      'Complete public API authorization or privileged activation on the Overview tab, then start sharing and generate a pairing QR code.',
  '当前不能发起切卡，请稍后重试。': 'A SIM switch cannot start right now; try again later.',
  '开启托管需要先获得电话能力：公开 API 模式无需电脑，root 或 ADB 激活可获得全部能力。':
      'Starting sharing needs a telephony capability: public API mode needs no computer, while root or ADB activation unlocks everything.',
  '手机重启或应用进程被终止后，远程托管默认关闭；公开 API 模式的能力重启后依然有效，':
      'After a reboot or app kill, remote sharing stays off by default; public API capabilities survive a reboot,',
  'root 自动激活无需电脑，ADB 激活则需要重跑。不会自动接听、重拨或恢复旧命令。':
      'root activation needs no computer, while ADB activation must be rerun. Calls are never answered, redialed or replayed automatically.',
  '获得电话能力后，你还需要主动开启托管。': 'After getting telephony capability, you still start sharing yourself.',
  // 本机真实订阅（原生 getHostTelephonyStatus → subscriptions[]）。
  // 号码未知是常态：Android 通常不向普通应用暴露本机号码，界面必须如实显示未知。
  '尾号未知': 'number unknown',
  '号码未知': 'number unknown',
  '运营商未知': 'carrier unknown',
  '尚未读取到本机订阅；开启托管后可读取号码。':
      'No local subscription has been read yet; start sharing to read phone numbers.',
  '原生电话状态接口不可用。': 'The native telephony status interface is unavailable.',
  '无法读取本机订阅。': 'Cannot read this phone\'s subscriptions.',
  '原生未返回电话状态。': 'The native layer returned no telephony status.',
  '原生电话状态格式无法解析。': 'The native telephony status could not be parsed.',
  '原生未返回订阅列表。': 'The native layer returned no subscription list.',
  '本机被控状态尚未就绪。': 'This phone\'s host state is not ready yet.',
  '本机当前没有可用订阅。': 'This phone currently has no usable subscription.',
  '本机订阅已更新。': 'This phone\'s subscriptions were updated.',
  // 系统 Tailnet 直连（主控经系统级 tailnet 到达，无需 App 自行入网）
  '系统 Tailnet 直连': 'System Tailnet direct',
  '主控端经系统级 tailnet（如 Clash 内嵌 Tailscale）直达本机，无需主控 App 自行入网；仍用一次性配对码 + 设备公钥鉴权。':
      'The controller reaches this phone through a system-level tailnet (e.g. a tailnet embedded in Clash) without joining Tailnet itself; authentication still uses a one-time pairing code and the device key.',
  '已允许系统 Tailnet 主控直连（主控无需自行加入 Tailnet）。':
      'System-Tailnet controllers may connect directly (they no longer need to join Tailnet themselves).',
  '已关闭系统 Tailnet 直连。': 'System-Tailnet direct connections are off.',
  '无法连接到该被控手机：请确认系统 Tailnet 已连通、被控端已开启「系统 Tailnet 直连」并正在托管。':
      'Cannot reach that Host phone: make sure the system tailnet is up and the Host has enabled "System Tailnet direct" while sharing.',
  '已有系统 Tailnet？': 'Already on a system Tailnet?',
  '如果这台手机已经通过 Clash 等应用接入了同一个 tailnet，可以不把 App 自己加入 Tailnet，直接使用系统网络配对与连接。':
      'If this phone already reaches the same tailnet through an app such as Clash, you can skip joining the App to Tailnet and pair over the system network directly.',
  '使用系统 Tailnet（不加入）': 'Use system Tailnet (skip joining)',
  '已启用系统 Tailnet 直连（主控不自行入网）。': 'System-Tailnet direct enabled; this controller will not join Tailnet itself.',
  '已关闭系统 Tailnet 直连，恢复为 App 自行加入 Tailnet。': 'System-Tailnet direct disabled; the App joins Tailnet itself again.',
  '读取设备状态': 'Read device status',
  '读取 SIM 信息': 'Read SIM information',
  '同步设备型号、电量与网络': 'Sync device model, battery and network',
  '同步运营商、号码与信号': 'Sync carrier, phone number and signal',
  '未知': 'Unknown',
  '与被控手机的连接已关闭，正在尝试重连。':
      'The connection to the Host phone was closed; reconnecting.',
  '正在同步设备信息': 'Syncing device information',
  '本机': 'This phone',
  '这台设备缺少连接信息，请重新扫码配对。':
      'This device has no saved connection details. Pair it again by scanning a new code.',
  '无法连接到该设备，请确认被控端仍在托管。':
      'Could not connect to this device. Confirm the Host is still sharing.',
  '被控手机未能提交短信，原记录已保留。':
      'The Host phone could not submit the message; the original record is kept.',
  '正在打开 SIM 卡 STK 菜单并切换到目标配置…':
      'Opening the SIM STK menu and switching to the target profile…',
  '切卡未能完成，请核实当前活动号码。':
      'The SIM switch did not complete. Check which line is currently active.',
  '仅蜂窝通话（无语音通道）': 'Cellular call only (no voice channel)',
  '语音媒体通道未能建立；本次仅完成蜂窝接听，主控端无通话语音。':
      'The voice media channel could not be established; this call was only answered on the cellular side and has no voice on the controller.',
  '语音媒体通道未能建立；本次仅完成蜂窝拨号，主控端无通话语音。':
      'The voice media channel could not be established; this call was only dialed on the cellular side and has no voice on the controller.',
  // 应用锁与隐私通知（生物识别锁设置、通知权限、来电通知动作）
  '正在处理应用锁设置，请稍候。': 'App lock settings are being updated. Please wait.',
  '当前环境不支持应用锁。': 'App lock is not available in this environment.',
  '已开启应用锁：离开 60 秒后再次进入、冷启动或锁屏需要验证。':
      'App lock enabled: re-entering after 60 seconds away, cold start, or locking the screen requires verification.',
  '应用锁未开启。': 'App lock was not enabled.',
  '已取消验证，应用锁未开启。': 'Verification cancelled; app lock was not enabled.',
  '应用锁未开启，请重试。': 'App lock was not enabled. Try again.',
  '已关闭应用锁。': 'App lock disabled.',
  '应用锁未关闭。': 'App lock was not disabled.',
  '应用锁未关闭，请重试。': 'App lock was not disabled. Try again.',
  '当前环境无法请求通知权限。': 'Notification permission cannot be requested in this environment.',
  '通知内接听超时，已恢复应用锁。': 'Answering from the notification timed out; app lock was restored.',
  '通知接听失败，已恢复应用锁。': 'Answering from the notification failed; app lock was restored.',
  '原生未能确认强制回锁，已请求取消通话豁免作为兜底。':
      'Native did not confirm the forced lock; the call exemption was cancelled as a fallback.',
  '应用锁已开启。': 'App lock enabled.',
  '应用锁已关闭。': 'App lock disabled.',
  '尚未录入可用的强生物识别，请先在系统设置中录入指纹或人脸。':
      'No strong biometric is enrolled. Add a fingerprint or face in system settings first.',
  '应用锁设置未完成。': 'App lock settings were not updated.',
  '通知权限已授予。': 'Notification permission granted.',
  '通知权限已被拒绝，请在系统通知设置中开启。':
      'Notification permission was denied. Enable it in system notification settings.',
  '未授予通知权限。': 'Notification permission was not granted.',
  '隐私与应用锁': 'Privacy & app lock',
  '进入时用生物识别/锁屏凭据验证，系统横幅不显示短信正文或号码':
      'Verify with biometrics or device credentials on entry; system banners never show SMS content or numbers',
  '应用锁': 'App lock',
  '当前环境无法读取锁状态，仅正式原生桥可用。':
      'Lock status is unavailable in this environment; it requires the production native bridge.',
  '已开启 · 离开 60 秒后再次进入、冷启动或锁屏需验证':
      'On · verify when re-entering after 60 seconds away, on cold start, or after locking the screen',
  '未开启 · 进入应用时不会要求验证': 'Off · opening the app will not ask for verification',
  '离开 60 秒后再次进入、冷启动或锁屏需验证；通知内接听除外；可用锁屏凭据兜底。':
      'Re-entering after 60 seconds away, cold start, or locking the screen requires verification; answering from a notification is exempt; device screen-lock credentials can be used as a fallback.',
  '未授予通知权限，新短信与来电不会显示系统横幅。':
      'Notification permission is not granted, so new SMS and calls will not show system banners.',
  '开启通知': 'Enable notifications',
  '通知横幅已被系统关闭，请在系统通知设置中开启。':
      'System banners are turned off; enable them in system notification settings.',
  '通知设置': 'Notification settings',
  '通话结束需要重新验证，请重新进入后再接听。':
      'This call has ended and requires verification again. Re-enter before answering.',
  // ------------------------------------------------ 远程控制（屏幕 + 输入）
  '远程控制': 'Remote control',
  '远程控制 {0}': 'Remote control {0}',
  '{0} · {1} · 帧 {2} · {3} · {4} · {5}': '{0} · {1} · frame {2} · {3} · {4} · {5}',
  // H.264 视频通路（解码错误 / 回退 JPEG）
  '已切回 JPEG 画面': 'Switched back to JPEG',
  '视频通道已失效，已切回 JPEG 画面。':
      'The video channel stopped working; switched back to JPEG.',
  '视频通道已失效，已切回 JPEG 画面（{0}）。':
      'The video channel stopped working; switched back to JPEG ({0}).',
  '视频解码器初始化失败（{0}）：{1}': 'Video decoder failed to start ({0}): {1}',
  '视频解码出错，已尝试恢复画面（{0}）：{1}':
      'Video decoding error; recovery was attempted ({0}): {1}',
  '视频参数（SPS/PPS）无效，已忽略这一帧（{0}）：{1}':
      'Invalid video parameters (SPS/PPS); this frame was ignored ({0}): {1}',
  '视频解码出错（{0}）': 'Video decoding error ({0})',
  '远程控制屏幕': 'Remote screen control',
  '查看被控手机实时屏幕，并模拟点击、返回与输入':
      'View the Host screen live and simulate taps, Back, and text input',
  '查看被控手机实时屏幕并模拟点击、返回与输入':
      'View the Host screen live and simulate taps, Back, and text input',
  '这台设备上有正在进行的通话，通话结束后才能远程控制。':
      'This device has a call in progress; remote control is available after the call ends.',
  '这台设备上有正在进行的通话，暂时不能进入远程控制。':
      'This device has a call in progress; remote control cannot start right now.',
  '这台设备上有正在进行的通话，已停止远程控制。':
      'This device has a call in progress; remote control was stopped.',
  '已获得远程控制权限，可以打开实时屏幕。':
      'Remote control permission is granted; you can open the live screen.',
  '若被控端尚未在「已授权主控」里开启远程控制权限，进入后会提示未授权。':
      'If the Host has not enabled remote control under "Authorized controllers", '
          'entering will report that it is not authorized.',
  '与被控手机的连接已失效，请重连后再试。':
      'The connection to the Host is no longer valid; reconnect and retry.',
  '被控端版本过旧或未开启屏幕通道，请升级被控端后重试。':
      'The Host is too old or its screen channel is off; upgrade the Host and retry.',
  '被控端拒绝了远程控制请求。': 'The Host rejected the remote control request.',
  '正在申请远程控制票据…': 'Requesting a remote control ticket…',
  '正在连接屏幕通道…': 'Connecting to the screen channel…',
  '已连接，等待首帧…': 'Connected; waiting for the first frame…',
  '已停止': 'Stopped',
  '已断开': 'Disconnected',
  '连接失败': 'Connection failed',
  '实时画面': 'Live screen',
  '实时屏幕': 'Live screen',
  '被控端已锁屏': 'Host is locked',
  '被控端已锁屏，请在手机上解锁': 'The Host is locked. Unlock it on the phone.',
  '解锁后画面会自动恢复，输入在此期间不会下发。':
      'The screen resumes automatically after unlocking; input is not sent meanwhile.',
  '无法远程控制': 'Remote control unavailable',
  '重试': 'Retry',
  '找不到这台设备，它可能已被移除。': 'This device cannot be found; it may have been removed.',
  '这台设备缺少可用的直连地址，请重新配对后再试。':
      'This device has no usable direct address; pair it again and retry.',
  '被控端未授予远程控制权限': 'The Host has not granted remote control permission',
  '被控手机当前离线，无法建立远程屏幕通道。':
      'The Host phone is offline; the remote screen channel cannot be established.',
  '申请远程控制票据超时，请确认被控端仍在前台并已开启托管。':
      'Timed out requesting the remote control ticket; make sure the Host is in the foreground and sharing.',
  '申请远程控制票据超时，请确认被控端仍在前台。':
      'Timed out requesting the remote control ticket; make sure the Host is in the foreground.',
  '演示模式没有真实的远程屏幕通道，请在两台真机之间使用。':
      'Demo mode has no real remote screen channel; use two real devices.',
  '演示模式没有真实的远程屏幕通道。': 'Demo mode has no real remote screen channel.',
  '无法申请远程控制票据。': 'Unable to request a remote control ticket.',
  '被控端 5 秒内没有送来任何画面，请确认它仍在前台并已开启托管。':
      'The Host sent no frames within 5 seconds; make sure it is in the foreground and sharing.',
  '画面暂时没有更新，可能正在等待被控端响应。':
      'The screen has not updated yet; the Host may still be responding.',
  '发送文本到被控手机': 'Send text to the Host phone',
  '文本会输入到被控端当前获得焦点的输入框；MVP 只保证 ASCII 字符。':
      'The text is typed into the Host input that currently has focus; only ASCII is guaranteed for the MVP.',
  '要发送的文本': 'Text to send',
  '例如：hello': 'For example: hello',
  '发送': 'Send',
  '已发送文本输入。': 'Text input sent.',
  '最近任务': 'Recents',
  '会话已结束，请重新进入远程控制。':
      'This session has ended; enter remote control again.',
  '连接被控手机屏幕通道超时。': 'Timed out connecting to the Host screen channel.',
  '系统禁止明文网络连接，无法建立被控端屏幕通道。':
      'The system blocks cleartext networking; the Host screen channel cannot be established.',
  '被控端没有监听屏幕端口：可能被控端版本过旧、未开启托管，或屏幕通道启动失败。':
      'The Host is not listening on the screen port: it may be an older build, not sharing, '
          'or the screen channel failed to start.',
  '无法通过 Tailnet 到达被控端：请确认系统 Tailnet 已连通，且放行了被控端的 8444 端口。':
      'The Host cannot be reached over the Tailnet: check that the system Tailnet is up and '
          'that port 8444 is allowed for the Host.',
  '被控端拒绝了屏幕通道：票据可能已失效、远程控制权限被撤销，或已有其他主控在控制。':
      'The Host rejected the screen channel: the ticket may have expired, remote control may '
          'have been revoked, or another controller may be connected.',
  '被控端无法采集屏幕（特权桥不可用或截图失败）。请确认被控端已完成 ADB/root 激活并正在托管。':
      'The Host cannot capture the screen (privileged bridge unavailable or screenshot failed). '
          'Make sure the Host is activated via ADB/root and is sharing.',
  '被控端正在通话，通话结束后才能远程控制。':
      'The Host is in a call; remote control is available after the call ends.',
  '被控端已撤销这台主控的远程控制权限。':
      'The Host revoked remote control permission for this controller.',
  '这台主控的授权已被被控端撤销。': 'The Host revoked this controller authorization.',
  '已有新的屏幕会话接管，本次远程控制已结束。':
      'A newer screen session took over; this remote control session has ended.',
  '长时间没有操作，屏幕通道已自动关闭。':
      'The screen channel closed automatically after a long idle period.',
  '被控端已停止托管，屏幕通道已关闭。':
      'The Host stopped sharing; the screen channel is closed.',
  '屏幕通道出现协议错误，已关闭。': 'The screen channel hit a protocol error and closed.',
  '被控端返回的远程控制票据不完整。': 'The Host returned an incomplete remote control ticket.',
  '远程控制票据已过期，请重试。': 'The remote control ticket expired; try again.',
  '应用状态已释放，请重新进入。': 'App state was released; enter again.',
  '应用状态已释放。': 'App state was released.',
  '只有主控可以发起远程控制。': 'Only the controller can start remote control.',
  '找不到这台设备，请返回设备列表重试。':
      'This device cannot be found; go back to the device list and retry.',
  '该设备的授权已撤销，请重新配对。':
      'Authorization for this device was revoked; pair it again.',
  '该设备已被单独停用，请先启用。': 'This device is individually disabled; enable it first.',
  '已发起新的远程控制请求。': 'A newer remote control request was started.',
  '无法向被控端申请远程控制票据。': 'Unable to request a remote control ticket from the Host.',
  '授权范围未能生效，请在被控端重试。':
      'The authorization change did not take effect; retry on the Host.',
  '授权范围未能生效。': 'The authorization change did not take effect.',
  '至少要保留一项权限；要完全取消这台主控的访问，请使用「撤销授权」。':
      'Keep at least one permission; to remove this controller entirely, use "Revoke".',
  // 存储信息、系统通话记录、节点私钥保护与 Web 预览占位说明。
  '存储': 'Storage',
  '已用 {0} / 共 {1}': '{0} used / {1} total',
  'Keystore 保护': 'Keystore protected',
  '软件文件（Keystore 不可用）': 'Software file (Keystore unavailable)',
  '节点私钥保护': 'Node key protection',
  '节点私钥由 Android Keystore 内的 AES-256-GCM 密钥加密，明文不落盘。':
      'The node key is encrypted with an AES-256-GCM key inside the Android Keystore; '
          'plaintext never touches disk.',
  'Keystore 不可用：节点私钥以软件文件形式保存，安全性已降级。':
      'Keystore unavailable: the node key is kept in a software file, which is a security downgrade.',
  '尚未探测到节点私钥的保护方式。': 'The node key protection mode has not been detected yet.',
  '已接来电': 'Answered call',
  '呼出': 'Outgoing',
  '方向未知': 'Unknown direction',
  '读取被控端的系统通话记录': 'Read the Host system call log',
  '来自被控端系统通话记录': 'From the Host system call log',
  '仅本机会话内记录': 'Local session records only',
  '还没有系统通话记录': 'No system call log yet',
  '被控端的系统通话记录为空，或读取通话记录权限尚未授予。':
      'The Host system call log is empty, or the call log permission has not been granted.',
  '无法读取系统通话记录。': 'Unable to read the system call log.',
  '被控手机当前离线，无法读取系统通话记录。':
      'The Host is offline; the system call log cannot be read.',
  '预览模式没有真实的系统通话记录。': 'Preview mode has no real system call log.',
  '只有主控可以读取被控端的系统通话记录。': 'Only the Controller can read the Host system call log.',
  '尚未连接被控手机。': 'No Host is connected yet.',
  'Web 预览不支持远程屏幕控制': 'Remote screen control is not supported in the Web preview',
  'Web 预览不支持远程屏幕控制，请在 Android 主控端使用该功能。':
      'Remote screen control is not supported in the Web preview; use it from the Android controller.',
  '远程屏幕需要 Android 主控端的原生 WebSocket 与 WebRTC 解码通道，请在 Android 主控端使用该功能。':
      'Remote screen needs the native WebSocket and WebRTC decode path of the Android controller; '
          'use it from the Android controller.',
  // 局域网直连的明文风险提示（LAN 模式无 TLS），以及锁屏下的接听确认软结果。
  '跳过 Tailnet，托管直接监听 TCP 8443；明文直连（无 TLS），仅限可信局域网，不会经过 Tailnet 加密。':
      'Skips the Tailnet and listens on TCP 8443. Plaintext direct connection (no TLS), trusted LANs '
          'only; traffic is not encrypted by the Tailnet.',
  '开启局域网直连？': 'Enable LAN direct connection?',
  '局域网直连会跳过 Tailnet，控制面直接监听 TCP 8443，而且没有 TLS：'
      '配对码与信令都以明文在局域网内传输，同网段的其他人可能读到或抢注。'
      '仅在你信任当前网络（例如家里的 Wi-Fi）时开启；公共 Wi-Fi、公司或访客网络下请保持关闭。':
      'LAN direct connection skips the Tailnet and listens on TCP 8443 without TLS: the pairing code '
          'and signalling travel in plaintext across the LAN, so others on the same network may read '
          'or hijack them. Enable it only on a network you trust (for example your home Wi-Fi); keep '
          'it off on public, corporate or guest Wi-Fi.',
  '仍然开启': 'Enable anyway',
  '已开启局域网直连（明文，无 TLS）；仅限可信局域网。':
      'LAN direct connection is on (plaintext, no TLS); trusted LANs only.',
  '设备仍处于锁屏，解锁后将自动进入通话界面。':
      'The device is still locked; the call screen opens automatically after you unlock it.',
  // 身份保护三态、迁移残留与诊断字段；应用锁/横幅文案的准确性修正。
  '身份不可用': 'Identity unavailable',
  '节点身份当前不可用：旧明文身份尚未迁移，或 Keystore 密文无法解密。':
      'The node identity is currently unavailable: the old plaintext identity has not been migrated, '
          'or the Keystore ciphertext cannot be decrypted.',
  '旧的明文身份文件未能删除：磁盘上可能同时存在密文与明文私钥。请卸载重装或手动清理该文件后再继续使用。':
      'The old plaintext identity file could not be deleted: both the encrypted and the plaintext key '
          'may exist on disk. Reinstall the app or remove that file manually before continuing.',
  '身份错误详情': 'Identity error detail',
  '身份迁移': 'Identity migration',
  '明文身份文件未删除': 'Plaintext identity file not deleted',
  '已完成': 'Completed',
  '进入时用生物识别/锁屏凭据验证，系统横幅不含正文、号码或验证码':
      'Unlocks with biometrics or your screen lock; system banners never include message text, '
          'numbers or verification codes',
  '离开 60 秒后再次进入、冷启动或锁屏需验证；锁屏状态下从通知接听不会解除应用锁，设备已解锁时才会进入通话界面。':
      'Verification is required after 60 seconds away, on cold start or when the screen is locked. '
          'Answering from a notification while the device is locked does not unlock the app; the call '
          'screen opens only once the device is unlocked.',
  '上次从通知接听时设备仍处于锁屏，应用锁没有解除；解锁后会重新确认一次。':
      'The device was still locked when you answered from the notification, so the app lock stayed on; '
          'it is confirmed again after you unlock.',

  // ---- 应用内更新（版本更新）、关于信息与使用帮助页面（中文原文即键） ----
  '查询更新失败。':
      'Update check failed.',
  '下载中断，请重试。':
      'Download interrupted. Please try again.',
  '安装更新 v{0}':
      'Install update v{0}',
  '系统会弹出安装确认。\n1. 如果提示「未知来源应用」，请允许 TailPhone 安装应用；\n2. 在系统安装界面点击「安装」，等待完成；\n3. 安装完成后打开新版即可，原有配对与设置会保留。\n\n更新包需与当前安装使用同一签名；若安装被拒绝，请确认安装包来自本项目的 GitHub Releases。':
      'The system will ask you to confirm the install.\n1. If prompted about unknown source apps, allow TailPhone to install apps.\n2. Tap Install in the system installer and wait for it to finish.\n3. Open the new version when done; your pairings and settings are kept.\n\nThe package must be signed the same way as the installed app; if installation is refused, make sure the package came from this project\'s GitHub Releases.',
  '继续安装':
      'Continue install',
  '已打开系统安装界面，请按提示完成安装。':
      'The system installer is open; follow its prompts to finish.',
  '需要允许安装未知应用':
      'Allow installing unknown apps',
  'Android 需要你允许 TailPhone 安装应用，才能完成本次更新。点击「去设置」打开对应开关，允许后返回此处再次点击「安装更新」。':
      'Android needs your permission for TailPhone to install apps before this update can finish. Tap Open settings to switch it on, then come back and tap Install update again.',
  '去设置':
      'Open settings',
  '安装包已被清理，请重新检查更新。':
      'The downloaded package has been cleared. Check for updates again.',
  '无法启动系统安装程序，请稍后重试。':
      'Could not launch the system installer. Please try again.',
  '打开发布页':
      'Open release page',
  '预览构建':
      'Preview build',
  '正式构建':
      'Production build',
  '版本更新':
      'Software update',
  '从 GitHub Releases 获取最新版本，自动匹配构建类型与 CPU 架构后下载并引导安装':
      'Fetch the latest version from GitHub Releases, match your build type and CPU architecture, then download and guide the install',
  '检查中…':
      'Checking…',
  '下载中…':
      'Downloading…',
  '检查更新':
      'Check for updates',
  '安装更新':
      'Install update',
  '查看发布页':
      'View release page',
  '更新包来自本项目的 GitHub Releases。下载会先写入应用私有缓存并校验大小/摘要；安装由 Android 系统安装器完成，需你确认并允许「安装未知应用」。':
      'Update packages come from this project\'s GitHub Releases. Downloads go to the app\'s private cache and are checked for size and digest; installation is handled by the Android system installer, so you must confirm and allow install unknown apps.',
  '正在读取版本信息…':
      'Reading version info…',
  '当前为预览构建或 Web 预览，不支持应用内更新。请在 Android 正式构建中使用；正式版可从 GitHub Releases 获取。':
      'This is a preview build or the Web preview, where in-app updates are unavailable. Use an Android production build; official releases are published on GitHub Releases.',
  '正在从 GitHub 检查最新版本…':
      'Checking GitHub for the latest version…',
  '已是最新版本。':
      'You are on the latest version.',
  '发现新版本 v{0}，但没有适配当前设备（{1} · {2}）的安装包。':
      'New version v{0} is available, but no package matches this device ({1} · {2}).',
  '发现新版本 v{0}，正在下载…':
      'New version v{0} found; downloading…',
  '新版本 v{0} 已下载，可以安装。':
      'New version v{0} has been downloaded and is ready to install.',
  '更新失败。':
      'Update failed.',
  '同一 APK 既能做主控，也能做被控：被控端共享短信、通话与屏幕，主控端远程收发与操作。':
      'One APK works as both Controller and Host: the Host shares SMS, calls and its screen; the Controller reads, sends and operates them remotely.',
  '传输：Tailnet 直连（内置 tsnet 节点或系统 Tailnet），也支持同局域网内的明文直连。':
      'Transport: direct over a Tailnet (built-in tsnet node or system Tailnet), or a plaintext LAN link on the same network.',
  '短信：全量分页收件箱，按设备 / SIM / 号码归档；发送短信并接收送达回执。':
      'SMS: a fully paginated inbox grouped by device / SIM / number; send SMS and receive delivery receipts.',
  '通话：拨号、接听、挂断、实时通话状态，以及来自被控端系统的通话记录。':
      'Calls: dial, answer, hang up, live call state, and a call log sourced from the Host system.',
  '语音：WebRTC + PCMU，主控端固定为 relay-only ICE，经被控端自身 Tailnet TURN 中继，DTLS-SRTP 加密。':
      'Voice: WebRTC + PCMU; the Controller is pinned to relay-only ICE and traverses the TURN server on the Host\'s own Tailnet address, encrypted with DTLS-SRTP.',
  '远程控制：H.264 屏幕镜像（MediaCodec，优先硬件编码并支持软件回退）、点击 / 拖动 / 导航键与 ASCII 文本输入。':
      'Remote control: H.264 screen mirroring (MediaCodec; hardware preferred, with software fallback), tap / drag / navigation keys and ASCII text input.',
  '隐私：生物识别应用锁（冷启动 / 后台超过 60 秒 / 灭屏）与无内容通知；锁屏接听不会解除应用锁。':
      'Privacy: biometric app lock (cold start / more than 60 s in the background / screen-off) and content-free notifications; answering from a lock-screen notification never unlocks the app.',
  '配对绑定被控端公钥与由其派生的节点身份；内置 Tailnet 传输下还会校验 tsnet 的 WhoIs 节点身份。':
      'Pairing binds the Host public key and the node identity derived from it; on the built-in Tailnet transport the tsnet WhoIs node identity is verified as well.',
  '每条命令都在被控端按当前权限集逐条校验；撤销配对或改权限立即生效。':
      'Every command is authorised on the Host against the current permission set; revoking a pairing or changing permissions takes effect immediately.',
  '设备私钥由 Android Keystore 加密保存；Keystore 不可用时会显式降级并在诊断页提示。':
      'The device private key is encrypted by the Android Keystore; if the Keystore is unavailable the app degrades explicitly and reports it on the diagnostics page.',
  '局域网直连没有 TLS，仅限可信局域网；公共 Wi-Fi 下请使用 Tailnet。':
      'LAN direct connections have no TLS and are for trusted LANs only; use the Tailnet on public Wi-Fi.',
  '应用内更新只从本项目的 GitHub Releases 读取版本信息并下载安装包，校验大小与（发布提供的）SHA-256 摘要。':
      'In-app updates only read version data and download packages from this project\'s GitHub Releases, checking size and the SHA-256 digest when the release provides one.',
  'TailPhone 应用源码为本项目原创，版权所有 © 2026 TailPhone，受仓库根 LICENSE 约束。':
      'TailPhone application source is original to this project, Copyright © 2026 TailPhone, and governed by the LICENSE at the repository root.',
  '字体：Manrope、JetBrains Mono、Noto Sans SC，均采用 SIL Open Font License 1.1。':
      'Fonts: Manrope, JetBrains Mono, Noto Sans SC, licensed under the SIL Open Font License 1.1.',
  'Flutter 依赖：flutter_riverpod、go_router、shared_preferences、qr_flutter、mobile_scanner、material_ui、flutter_webrtc、crypto。':
      'Flutter packages: flutter_riverpod, go_router, shared_preferences, qr_flutter, mobile_scanner, material_ui, flutter_webrtc, crypto.',
  'Go 依赖：tailscale.com、pion/turn、pion/webrtc、pion/ice、coder/websocket、golang.org/x/mobile 等。':
      'Go modules: tailscale.com, pion/turn, pion/webrtc, pion/ice, coder/websocket, golang.org/x/mobile and others.',
  '完整第三方组件与许可说明见仓库根目录的 THIRD_PARTY_NOTICES.md。':
      'See THIRD_PARTY_NOTICES.md at the repository root for the complete list of third-party components and licences.',
  '项目地址':
      'Project address',
  '第三方与许可':
      'Third-party and licences',
  '版本与构建':
      'Version and build',
  '构建类型':
      'Build type',
  'CPU 架构':
      'CPU architecture',
  '系统':
      'System',
  '更新来源':
      'Update source',
  '它能做什么':
      'What it can do',
  '一个 APK 覆盖主控与被控两种角色':
      'One APK covers both the Controller and the Host roles',
  '隐私与安全':
      'Privacy and security',
  '关键安全属性的实现方式':
      'How the key security properties are implemented',
  '帮助与许可':
      'Help and licences',
  '使用帮助':
      'Help',
  '激活、配对、功能说明与常见问题':
      'Activation, pairing, feature guide and FAQ',
  '打开项目主页':
      'Open project home',
  '字体、Flutter 与 Go 依赖许可摘要':
      'Licence summary for fonts, Flutter and Go dependencies',
  '版权所有 © 2026 TailPhone · 应用源码为本项目原创，第三方组件遵循各自许可。':
      'Copyright © 2026 TailPhone. Application source is original to this project; third-party components remain under their own licences.',
  '按下面的顺序完成准备、托管与配对，就可以在主控端使用短信、通话、加密语音与屏幕控制。':
      'Follow the steps below to prepare the devices, start hosting and pair them; then the Controller can use SMS, calls, encrypted voice and screen control.',
  '1. 开始之前':
      '1. Before you start',
  '需要两台 Android 12 及以上、arm64-v8a 的手机，并安装同一个 TailPhone APK。同一 APK 同时具备「主控端」与「被控端」两种角色。':
      'You need two Android 12+ phones with arm64-v8a and the same TailPhone APK. One APK serves both as the Controller and as the Host.',
  '两台设备需要能互相访问：可分别登录同一个内置 tsnet Tailnet，也可由主控端通过系统 Tailnet 直连，或只使用同一可信局域网内的明文直连。':
      'Both devices must be able to reach each other: join both to the same built-in tsnet tailnet, or let the Controller connect over a system Tailnet, or use plaintext direct LAN on the same trusted network.',
  '被控端建议完成一次特权激活（ADB、Shizuku 或 root）；未激活时会退回公开 API 子集：可收发短信、拨号、接听、挂断、读取通话记录，但没有通话语音，也不能切卡。':
      'On the Host, do the one-time privileged activation (ADB, Shizuku or root) if you can; without it the app falls back to the public API subset: SMS send/receive, dial, answer, hang up and call log, but no call voice and no SIM switching.',
  '2. 第 1 步：配置被控端 Host':
      '2. Step 1: set up the Host',
  '打开 TailPhone，选择「被控端 Host」。':
      'Open TailPhone and choose Host.',
  '在 Tailnet 页面登录内置 tsnet 节点（浏览器授权，或填写 Tailnet 的 authKey）；也可以在设置 → 内置 Tailnet 里改用系统 Tailnet 直连或局域网直连。':
      'On the Tailnet page, sign in to the built-in tsnet node (browser login, or paste a Tailnet authKey). You can also switch to system Tailnet or direct LAN under Settings → Built-in Tailnet.',
  '在概览页开启「托管」。被控端可随时暂停托管；暂停后立即拒绝新命令，并关闭远程会话与媒体。':
      'Turn on Hosting on the overview page. The Host can pause hosting at any time; pausing immediately rejects new commands and closes remote sessions and media.',
  '在「授权」页可以查看特权激活状态与当前可用能力；按提示授予通知、电话等运行时权限。':
      'The Authorization page shows the privileged activation state and current capabilities; grant notification, telephony and other runtime permissions when prompted.',
  '3. 第 2 步：激活特权桥（推荐）':
      '3. Step 2: activate the privileged bridge (recommended)',
  'ADB：在能力面板复制激活命令，在电脑上通过 USB 执行一次（am instrument 命令会给出完整参数）。设备重启后需要重新执行。':
      'ADB: copy the activation command from the capability panel and run it once from a computer over USB (the am instrument command includes all arguments). It must be run again after a device reboot.',
  'Shizuku：安装并启动 Shizuku，授权 TailPhone；Shizuku 可提供多数电话能力，但无法采集通话语音。':
      'Shizuku: install and start Shizuku, then authorize TailPhone. Shizuku provides most telephony capabilities but cannot capture call audio.',
  'root：在能力面板点击 root 自动激活，重启后无需电脑。':
      'root: tap root activation in the capability panel; after a reboot no computer is needed.',
  '没有特权时，界面会明确标注处于公开 API 模式以及缺失的能力，不会假装已激活。':
      'Without privileges the UI clearly marks public API mode and the missing capabilities; it never pretends to be activated.',
  '4. 第 3 步：配对':
      '4. Step 3: pair',
  '在被控端「授权」页生成二维码：一次性配对码，默认 2 分钟有效，过期请重新生成。':
      'On the Host authorization page, generate the QR code: a single-use pairing code valid for 2 minutes by default; regenerate it when it expires.',
  '在主控端「设备」页点击 +，扫描二维码（也可以粘贴二维码文本）。':
      'On the Controller Devices page tap + and scan the QR code (or paste its text).',
  '被控端会收到待确认的配对请求。核对设备名称，勾选要授予的权限后点击批准；主控端随后会自动完成配对。':
      'The Host receives a pending pairing request. Check the device name, tick the permissions to grant and tap Approve; the Controller then completes pairing automatically.',
  '配对绑定被控端的公钥（以及由公钥派生的节点身份）；内置 tsnet 传输还会与 Tailscale 的 WhoIs 节点身份强绑定。':
      'Pairing binds the Host public key (and the node identity derived from it); the built-in tsnet transport is additionally pinned to the Tailscale WhoIs node identity.',
  '权限按需授予：短信读取、短信发送、通话控制、通话语音、远程屏幕控制、通话记录等。可在设备详情随时修改权限或撤销配对。':
      'Grant permissions as needed: SMS read, SMS send, call control, call voice, screen control, call log and more. You can change permissions or revoke a pairing from the device details at any time.',
  '5. 日常使用':
      '5. Day-to-day use',
  '短信：主控端底部「信息」标签。收件箱按设备、SIM 与号码归档，支持搜索、发送与送达回执；长短信由系统自动分段。':
      'SMS: the Messages tab on the Controller. The inbox is grouped by device, SIM and number; it supports search, sending and delivery receipts; long SMS is split by the system automatically.',
  '通话：底部「电话」拨号盘或设备详情拨出；被控端来电会出现在主控端，可接听或拒接，并支持实时通话状态、挂断与通话记录。':
      'Calls: dial from the Phone tab or from device details; incoming calls on the Host appear on the Controller for answering or declining, with live call state, hang-up and call log.',
  '通话记录：来自被控端的系统通话记录，需要授予 call.log 权限；没有该权限或旧版被控端时，只显示本次会话内的本地记录。':
      'Call log: sourced from the Host system call log and requires the call.log permission; without it, or on an older Host, only local records from this session are shown.',
  '加密语音：通话时使用 WebRTC + PCMU，媒体只走被控端自身 Tailnet 地址上的 TURN（主控端固定为 relay-only ICE），并以 DTLS-SRTP 加密。需要授予「通话语音」权限。':
      'Encrypted voice: calls use WebRTC + PCMU; media only goes through the TURN server on the Host\'s own Tailnet address (the Controller is pinned to relay-only ICE) and is encrypted with DTLS-SRTP. Requires the call voice permission.',
  '远程控制：设备详情 → 远程控制。主控端通过 H.264 镜像被控端屏幕（优先硬件编码，缺失时自动回退软件编码并显示当前编码器），支持点击、拖动、返回 / Home / 最近任务与 ASCII 文本输入；需要授予 screen.control 权限。':
      'Remote control: device details → Remote control. The Controller mirrors the Host screen over H.264 (hardware encoder preferred; falls back to software when unavailable and shows the active codec), and supports tap, drag, back / Home / recents keys and ASCII text input; requires the screen.control permission.',
  '应用锁与隐私：在设置中开启应用锁。冷启动、离开超过 60 秒或灭屏后需要生物识别 / 锁屏凭据；锁屏时从通知接听不会解除应用锁。系统通知横幅不含短信正文、号码或验证码，也不含来电号码。':
      'App lock and privacy: enable the app lock in Settings. A cold start, more than 60 seconds away, or screen-off requires biometric / lock-screen credentials; answering from a notification while locked does not unlock the app. Notification banners never carry SMS text, numbers or verification codes, nor incoming-call numbers.',
  'Web 预览只是演示壳：没有语音、没有远程控制、没有应用锁与通知，所有数据都是内置演示数据。':
      'The Web preview is a demo shell only: no voice, no remote control, no app lock or notifications; all data is built-in demo data.',
  '6. 版本更新与帮助':
      '6. Updates and help',
  '设置 → 版本更新：自动从本项目的 GitHub Releases 查询最新版本，按当前构建类型（正式 / 预览）与 CPU 架构匹配对应安装包，发现新版本后自动下载并引导安装。':
      'Settings → Software update checks this project\'s GitHub Releases for the latest version, matches the package to the current build type (production / preview) and CPU architecture, then downloads it and guides the install.',
  '安装时 Android 会请求「安装未知应用」权限；允许 TailPhone 安装应用后返回重试即可。更新包必须与已安装版本使用同一签名。':
      'During installation Android asks for the install unknown apps permission; allow TailPhone to install apps, then come back and try again. The update package must be signed like the installed version.',
  '应用内更新不会影响已有的配对、角色与设置；升级完成后两端应保持同一版本。':
      'An in-app update keeps existing pairings, roles and settings; after upgrading, both ends should stay on the same version.',
  '协议采用严格校验：请同时升级被控端与主控端，否则新字段可能导致旧端拒绝整条响应。':
      'The protocol is strictly validated: upgrade the Host and the Controller together, otherwise new fields may make an old peer reject an entire response.',
  '7. 常见问题':
      '7. FAQ',
  '「Tailnet 离线」或无法连接？先确认被控端已开启托管并在线；主控端需已加入同一 Tailnet，或在设置中开启系统 Tailnet 直连 / 局域网直连。':
      'Tailnet offline or cannot connect? Make sure the Host has hosting enabled and is online; the Controller must be on the same Tailnet, or enable system Tailnet direct / LAN direct in Settings.',
  '为什么没有通话语音？公开 API 模式没有语音通道，且需授予「通话语音」权限、被控端 Tailnet 地址上的 TURN 可达。':
      'Why is there no call voice? Public API mode has no voice channel; you also need the call voice permission and a reachable TURN on the Host Tailnet address.',
  '收不到新短信通知？检查系统通知权限是否被关闭；公开 API 模式下新短信通过轮询发现，可能比特权模式慢几秒。':
      'Not getting new SMS notifications? Check that system notification permission is enabled; in public API mode new SMS is found by polling and may lag a few seconds behind privileged mode.',
  '远程控制黑屏或没有画面？确认已授予 screen.control；被控端处于锁屏时不会注入输入；Web 预览不支持远程控制。':
      'Remote control is black or has no picture? Confirm the screen.control permission; input is not injected while the Host screen is locked; the Web preview has no remote control.',
  '后台经常断开？在设置 → 后台存活中把 TailPhone 加入电池优化白名单，并允许厂商自启动。':
      'Disconnecting in the background? Add TailPhone to the battery optimisation allowlist under Settings → Background survival, and allow vendor auto-start.',
  '应用更新失败？确认网络能访问 GitHub；若提示未知来源请按引导授权；摘要或大小校验失败时删除后重新下载。':
      'Update failed? Make sure the network can reach GitHub; allow unknown sources if prompted; delete and download again if the digest or size check fails.',
  '应用锁无法验证？应用锁使用系统 BiometricPrompt，也接受设备锁屏凭据（PIN / 图案 / 密码）。':
      'Cannot verify the app lock? It uses the system BiometricPrompt and also accepts the device screen-lock credential (PIN / pattern / password).',
  '8. 安全建议':
      '8. Security tips',
  '只在可信设备与可信网络中配对；一次性配对码不要截图分享给他人。':
      'Pair only with devices and networks you trust; do not share a screenshot of a single-use pairing code.',
  '局域网直连是明文 TCP、没有 TLS，配对令牌也在明文链路上传输；只在可信局域网中使用，公共 Wi-Fi 下请使用 Tailnet。':
      'LAN direct uses plaintext TCP without TLS, and the pairing token travels over it in plaintext; use it only on a trusted LAN, and use the Tailnet on public Wi-Fi.',
  '定期检查已授权主控并撤销不再使用的主控端；被控端不用时暂停托管。':
      'Review authorised Controllers from time to time and revoke any you no longer use; pause hosting on the Host when it is not needed.',
  '只从本项目的 GitHub Releases 安装更新；不要安装来源不明的 APK，也不要向任何人透露 authKey。':
      'Install updates only from this project\'s GitHub Releases; do not install APKs from unknown sources, and never reveal your authKey.',
  'TailPhone · 一个 APK，同时做主控与被控。':
      'TailPhone · one APK, both Controller and Host.',
  'GitHub API 请求受限（未登录时每小时最多 60 次），请稍后再试。':
      'GitHub API rate limit reached (60 requests per hour without signing in). Please try again later.',
  '查询 GitHub 失败（HTTP {0}）。':
      'GitHub request failed (HTTP {0}).',
  'GitHub 返回了无法解析的数据。':
      'GitHub returned data that could not be parsed.',
  '仓库还没有发布任何版本。':
      'The repository has not published any releases yet.',
  '连接 GitHub 超时，请稍后重试。':
      'Connecting to GitHub timed out. Please try again.',
  '无法连接 GitHub，请检查网络后重试。':
      'Cannot reach GitHub. Check your network and try again.',
  '下载安装包失败（HTTP {0}）。':
      'Downloading the package failed (HTTP {0}).',
  '安装包大小校验失败，请重试。':
      'Package size check failed. Please try again.',
  '安装包校验失败，请重试。':
      'Package digest check failed. Please try again.',
  '写入下载文件失败，请检查存储空间。':
      'Could not write the download file. Check free storage.',
  '帮助与关于':
      'Help and about',
  '快速上手、常见问题与版本信息':
      'Quick start, FAQ and version information',
  '版本信息、隐私安全与第三方许可':
      'Version information, privacy and third-party licences',
  '安装包无效或与本应用不匹配，请重新检查更新。':
      'The package is invalid or does not match this app. Check for updates again.',
  '该安装包版本不高于当前版本，无需更新。':
      'This package is not newer than the installed version; no update is needed.',
  '直连': 'Direct',
  'DERP 中继': 'DERP relay',
  '系统 Tailscale': 'System Tailscale',
  '同一 Tailnet 节点': 'Same Tailnet node',
  '主控通过系统 Tailscale 连接已配对备用机':
      'The Controller reaches paired phones through System Tailscale',
  '连接方式': 'Connection',
  '已连接被控手机': 'Connected to Host',
  '等待连接被控手机': 'Waiting for Host connection',
  '主控不加入内置 tsnet 节点；系统 Tailscale 负责底层路由，应用使用端到端延迟。':
      'The Controller does not join the built-in tsnet node; System Tailscale chooses the route and the app uses end-to-end latency.',
  '系统 Tailscale 已启用，随时接听与回复。':
      'System Tailscale is enabled. Answer and reply anytime.',
  '连接路径': 'Connection path',
  '本机 IP': 'Local IP',
  '对端 IP': 'Peer IP',
  '测量中…': 'Measuring…',
  '系统 Tailscale 负责底层路由，直连或 DERP 中继由系统选择，应用只能测量端到端延迟。':
      'System Tailscale chooses the underlying direct or DERP relay path; the app can only measure end-to-end latency.',
  '局域网明文 TCP 直连，不经过 Tailnet。':
      'Plaintext TCP direct on the LAN, bypassing Tailnet.',
  '流量经 DERP 中继；当前仅显示端到端往返延迟。':
      'Traffic relays through DERP; only end-to-end round-trip latency is available.',
  '直连路径；当前仅显示端到端往返延迟。':
      'Direct path; only end-to-end round-trip latency is available.',
  '尚未取得该连接的直连/DERP 类型与分段延迟。':
      'The direct/DERP type and per-segment latency are not available for this connection.',
  '拨打电话与接听挂断': 'Calls: dial, answer and hang up',
  '发起、接听、拒接与结束通话': 'Place, answer, reject and end calls',
  '全屏': 'Fullscreen',
  '退出全屏': 'Exit fullscreen',
  '屏幕通道暂时中断，正在自动重连（第 {0} 次）…': 'Screen channel interrupted; reconnecting automatically (attempt {0})…',
  '开启托管后会记住托管意图：应用进程重启或手机重启后，公开 API 模式或 root 自动激活会自动恢复托管；只有手动暂停托管或 ADB 激活失效时才需要重新操作。不会自动接听、重拨或恢复旧命令。':
      'Once hosting is enabled, TailPhone remembers that intent: after an app or phone restart, public-API mode or root auto-activation restores hosting automatically; re-enable it only after manually pausing hosting or losing ADB activation. Calls are never auto-answered, redialed or restored.',
  // 被控端设置页 · 测试通知
  '测试通知': 'Test notifications',
  '向已连接主控广播真实信令，验证主动通知能及时、正确地到达通知栏':
      'Broadcast real signaling to connected controllers and verify that proactive notifications arrive promptly and correctly in the notification shade',
  '新短信通知': 'New SMS notification',
  '广播 sms_received；主控应显示「TailPhone 新短信」隐私横幅':
      'Broadcasts sms_received; the controller should show the "TailPhone New SMS" privacy alert',
  '来电响铃通知': 'Incoming call ringing notification',
  '广播 call_state ringing；主控应响铃并显示测试来电，约 10 秒后自动结束':
      'Broadcasts call_state ringing; the controller should ring and show a test call, ending automatically after about 10 seconds',
  '并发来电（静音）': 'Concurrent call (silent)',
  '连续两通测试来电；第二通应进入静音高优先级渠道':
      'Two test calls in a row; the second should use the silent high-priority channel',
  '未接来电通知': 'Missed call notification',
  '响铃后自动结束且未接听；主控应保留「TailPhone 未接来电」历史提醒':
      'Rings, then ends unanswered; the controller should keep a "TailPhone Missed Call" history alert',
  '结束测试来电': 'End test call',
  '结束所有仍由本页触发的测试来电（不影响真实通话）':
      'End all test calls still ringing from this page (real calls are unaffected)',
  '已广播新短信测试通知；主控在线时会立即收到。':
      'New SMS test notification broadcast; an online controller will receive it immediately.',
  '已广播来电响铃测试通知，约 10 秒后自动结束；主控在线时会立即收到。':
      'Ringing test notification broadcast; it ends automatically after about 10 seconds. An online controller will receive it immediately.',
  '已广播两通并发测试来电，第二通走静音高优先级渠道，约 10 秒后自动结束。':
      'Two concurrent test calls broadcast; the second uses the silent high-priority channel and both end after about 10 seconds.',
  '已广播未接来电测试通知，响铃约 3 秒后自动结束并保留未接来电提醒。':
      'Missed-call test notification broadcast; it rings for about 3 seconds, ends, and keeps a missed-call history alert.',
  '已结束进行中的测试来电。': 'Ended the active test call.',
  '当前没有进行中的测试来电。': 'There is no active test call.',
  '测试通知已发送。': 'Test notification sent.',
  '请先开启远程托管，再发送测试通知。': 'Turn on remote hosting before sending test notifications.',
  '测试通知发送失败，请确认原生桥可用。':
      'Could not send the test notification. Check that the native bridge is available.',
  '测试通知发送失败。': 'Could not send the test notification.',
  // 设备详情 · 同步状态（精确到秒的相对时间）
  '{0}秒前': '{0}s ago',
  '{0}分钟前': '{0} min ago',
};
