/// 英文整句词条（第一批：通用、主控、拨号与短信）。
const Map<String, String> kEnExactA = <String, String>{
  ' · 离线': ' · offline',
  '· 单机切卡至少间隔 15 秒，避免连续触发 SIM 卡 STK 菜单卡死。\n':
      '· Keep at least 15 seconds between SIM switches to avoid wedging the STK menu.\n',
  '· 分别报告“目标 ICCID 已激活”和“运营商业务已注册”，不把前者当作可通话。\n':
      '· Activation and carrier service registration are reported separately; activation alone is not call-ready.\n',
  '· 同一时间仅允许一个切卡操作，确认前会先核对当前没有通话占用。\n':
      '· Only one SIM switch runs at a time; it checks for active calls before starting.\n',
  '· 需要保持屏幕点亮并走系统 STK；不同运营商菜单与注册耗时可能不同。':
      '· The screen must stay on while the system STK menu runs; timing varies by carrier.',
  '【中国联通】话费余额提醒：当前可用余额 86.40 元。':
      '[China Unicom] Balance reminder: available balance CNY 86.40.',
  '【中国移动】您本月已使用 12.6 GB 流量。账户校验码 482913，5 分钟内有效，请勿转发他人。':
      '[China Mobile] You have used 12.6 GB this month. Verification code 482913, valid for 5 minutes. Do not share it.',
  '2 分钟内有效 · 被控端仍需确认': 'Valid for 2 minutes · the Host still has to confirm',
  '5G · 中国移动': '5G · China Mobile',
  '按 ICCID 与当前活动订阅核对，不凭卡槽或默认卡猜测':
      'Matched by ICCID and the active subscription, never guessed from a slot or the default SIM',
  '按钮': 'Button',
  '按通话会话启动 · 仅绑定 127.0.0.1 随机 UDP · 短期凭据不离开原生层':
      'Starts per call session · binds random UDP on 127.0.0.1 only · short-lived credentials never leave the native layer',
  '按项授权': 'Per-permission grants',
  '按需建立加密语音': 'Encrypted voice on demand',
  '按需就绪': 'Ready on demand',
  '按需开启': 'Enabled on demand',
  '把备用机留在家里，在主控上接听电话、收发短信。':
      'Keep a spare phone at home. Answer its calls and text from your main phone.',
  '把这台手机的电话和短信共享给已授权的主力机，随时可以暂停。':
      'Share this phone\'s calls and SMS with an authorized main phone, and pause any time.',
  '版本': 'Version',
  '保持当前通话': 'Keep current call',
  '保存': 'Save',
  '保存失败。': 'Could not save.',
  '保留设备': 'Keep device',
  '保留授权': 'Keep authorization',
  '备用机': 'Spare phone',
  '被控': 'Host',
  '被控 · 托管本机': 'Host · Share this phone',
  '被控端的模拟入口已分布在概览、授权与号码页：模拟 ADB 激活、模拟主控扫码与演示切卡。':
      'Host demo entry points live on the Overview, Authorization and Lines tabs: simulated ADB activation, simulated controller scan and demo SIM switching.',
  '被控服务运行中': 'Host service running',
  '被控台': 'Host console',
  '本地 TURN · 等待连通': 'Local TURN · waiting for connectivity',
  '本地 TURN · 发送静音帧，等待 DTLS': 'Local TURN · sending silent frames, waiting for DTLS',
  '本地 TURN · 准备静音媒体': 'Local TURN · preparing silent media',
  '本地业务库与请求去重': 'Local business store and request de-duplication',
  '本地优先': 'Local first',
  '本机号码': 'This phone\'s lines',
  '本机回环 TURN 适配器': 'On-device loopback TURN adapter',
  '本机角色': 'This phone\'s role',
  '本机权威': 'Device authoritative',
  '本机已在使用该角色。': 'This phone already uses that role.',
  '本机正在被托管': 'This phone is being managed',
  '拨打此号码': 'Call this number',
  '拨打电话': 'Call',
  '拨号': 'Dialer',
  '拨号键盘输入会作为 DTMF 音发送': 'Keypad input is sent as DTMF tones',
  '拨号已取消。': 'Call cancelled.',
  '不会自动挂断、重发或强制切换。Tailnet 节点登录状态会保留。':
      'Nothing is hung up, resent or force-switched automatically. The Tailnet node stays logged in.',
  '不会自动接听、重拨或恢复旧命令。': 'Nothing is answered, redialed or replayed automatically.',
  '不可用': 'Unavailable',
  '不同设备的号码分开显示，不会悄悄改用默认卡':
      'Numbers from different phones stay separate; the default SIM is never silently substituted',
  '不用安装独立 Tailscale，\n也不用自己部署中转服务器。':
      'No separate Tailscale app,\nand no relay server of your own.',
  '不用卸载，也不用重新下载 APK': 'No uninstall and no second APK download',
  '操作失败。': 'The operation failed.',
  '操作未完成。': 'The operation did not complete.',
  '草稿': 'Draft',
  '查看': 'View',
  '撤销': 'Revoke',
  '撤销配对与授权': 'Revoke pairing and authorization',
  '撤销失败。': 'Revoke failed.',
  '撤销授权': 'Revoke authorization',
  '持久化节点身份': 'Persistent node identity',
  '充电中': 'Charging',
  '此操作不可撤销。该设备的连接与来电会立即终止，主控上的短信、通话记录与草稿缓存也会清除。':
      'This cannot be undone. The device connection and its incoming calls stop immediately, and cached SMS, call logs and drafts on the controller are cleared.',
  '此设备的授权已撤销，请重新配对。': 'This device\'s authorization was revoked. Pair it again.',
  '打开手电筒': 'Turn on flashlight',
  '待机': 'Standby',
  '待接来电': 'Incoming calls',
  '待确认请求': 'Pending requests',
  '单台离线不会影响其他线路。': 'One offline phone does not affect the other lines.',
  '当前不可达': 'Currently unreachable',
  '当前不可用': 'Currently unavailable',
  '当前不是活动号码，主控不会用这张卡发信或拨号。请在被控端确认后再切换。':
      'This is not the active line, so the controller will not text or call with it. Confirm on the Host before switching.',
  '当前电量': 'Battery',
  '当前活动': 'Active',
  '当前活动号码': 'Active line',
  '当前角色': 'Current role',
  '当前没有可结束的通话。': 'There is no call to end.',
  '当前没有通话。': 'No active call.',
  '当前设备不支持特权电话桥。': 'This device does not support the privileged telephony bridge.',
  '当前实例': 'Current instance',
  '当前是交互预览模式：节点在线、激活状态与媒体路径为本地模拟，不代表真实 Android WebRTC、':
      'Interactive preview mode: node online state, activation and media paths are simulated locally and do not represent real Android WebRTC,',
  '当前通话继续保留，选择另一通前需先确认':
      'The current call stays active; confirm before choosing another one',
  '当前通话继续保留；其他来电只提示，不影响正在使用的声音':
      'The current call continues; other calls only notify and never take over the audio in use',
  '当前通话是否已结束尚未确认，已暂停切换。':
      'The current call\'s end is not confirmed yet, so switching is paused.',
  '当前为交互预览模式：不连接真实 Tailscale 控制平面，也不会拨出真实电话。':
      'Interactive preview mode: no real Tailscale control plane and no real calls are placed.',
  '当前无法切换角色。': 'The role cannot be switched right now.',
  '当前相机不支持手电筒控制。': 'The current camera does not support flashlight control.',
  '当前有活动中的通话、来电、切卡或未决短信。切换前需先处理，系统不会自动挂断或重发。':
      'There is an active call, incoming call, SIM switch or unresolved SMS. Resolve it first; nothing is hung up or resent automatically.',
  '当前有通话或待接来电。请先接听或拒接、结束通话，再切换角色。':
      'There is an active or ringing call. Answer, decline or end it before switching roles.',
  '当前有通话进行中，结束通话后才能拨打': 'A call is in progress; end it before dialing',
  '当前有一通正在进行的通话，请先结束通话。': 'A call is in progress. End it first.',
  '当前状态': 'Current state',
  '到楼下了吗？': 'Are you downstairs yet?',
  '登录同一个 Tailnet 后，只有你先确认配对的主控才能读取短信或操作电话。':
      'On the same Tailnet, only a controller you approve can read SMS or operate the phone.',
  '等待节点获得批准': 'Waiting for node approval',
  '等待节点批准': 'Waiting for node approval',
  '等待浏览器授权': 'Waiting for browser authorization',
  '等待设备批准': 'Waiting for device approval',
  '等待授权': 'Waiting for authorization',
  '等待网络注册': 'Waiting for network registration',
  '等待选择': 'Waiting for selection',
  '等待已授权主控连接 · 空闲时没有远端媒体会话':
      'Waiting for an authorized controller · no remote media session while idle',
  '等待注册': 'Waiting to register',
  '点击切换，立即生效': 'Tap to switch; takes effect immediately',
  '电话': 'Phone',
  '电量': 'Battery',
  '电量 · 充电中': 'Battery · charging',
  '读到的号码与活动订阅均绑定稳定 ICCID，不按卡槽猜测':
      'Numbers and the active subscription are bound to a stable ICCID, never inferred from a slot',
  '读取短信': 'Read SMS',
  '端到端语音': 'End-to-end voice',
  '短信会话': 'SMS conversation',
  '短信会话参数不完整': 'Incomplete SMS conversation parameters',
  '短信内容': 'Message',
  '短信未提交，草稿已保留。': 'The SMS was not submitted; your draft is kept.',
  '短信未提交。': 'The SMS was not submitted.',
  '短信正文需为 1–2000 个字符。': 'The message must be 1–2000 characters.',
  '二维码只含一次性凭据，有效期 2 分钟，不含 Tailnet 登录密钥。':
      'The QR code holds only a single-use credential valid for 2 minutes; it never contains the Tailnet login key.',
  '发送第一条短信开始这个会话。': 'Send the first message to start this conversation.',
  '发送短信': 'Send SMS',
  '发送后先显示“已提交”，取得运营商回执后才显示“已送达”。':
      'After sending it shows "submitted"; "delivered" appears only once the carrier receipt arrives.',
  '发送前会冻结这里的设备与 SIM，不从默认卡回退':
      'The device and SIM chosen here are frozen for sending; no fallback to the default SIM',
  '发送失败': 'Send failed',
  '发信线路': 'Sending line',
  '返回': 'Back',
  '返回处理': 'Back to actions',
  '返回角色选择': 'Back to role selection',
  '返回设备': 'Back to devices',
  '返回设备列表': 'Back to device list',
  '返回设置': 'Back to settings',
  '返回收件箱': 'Back to inbox',
  '返回应用': 'Back to app',
  '访问地址': 'Address',
  '非活动号码，需先切换': 'Not the active line; switch first',
  '分配中': 'Assigning',
  '复用 Tailnet 节点登录，按新角色恢复界面。':
      'Reuse the Tailnet node login and restore the UI for the new role.',
  '复制': 'Copy',
  '复制激活命令': 'Copy activation command',
  '复制诊断摘要': 'Copy diagnostics summary',
  '副作用命令按 requestId 记录尝试摘要；同 ID 不同参数拒绝，结果未知不自动重发。':
      'Side-effect commands record attempt summaries by requestId; a reused ID with different arguments is rejected and unknown results are never retried.',
  '该操作仅在预览模式中可用。': 'This action is only available in preview mode.',
  '该短信当前状态不能重试。': 'This SMS cannot be retried in its current state.',
  '该设备未获得拨号或通话语音权限。': 'This device has no calling or call-audio permission.',
  '该设备未获通话语音或接听权限。': 'This device has no call-audio or answer permission.',
  '该设备未授予读取短信权限。': 'This device has no SMS-read permission.',
  '该设备已被移除，请重新选择线路。': 'This device was removed. Choose a line again.',
  '该线路当前不可用。': 'This line is currently unavailable.',
  '该主控的连接会被立即断开，远程媒体会话与音频资源随之释放，旧公钥不能再重连。':
      'That controller is disconnected immediately, remote media and audio resources are released, and its old public key can no longer reconnect.',
  '改选线路': 'Change line',
  '概览': 'Overview',
  '刚刚': 'Just now',
  '跟随系统': 'System',
  '工作机': 'Work phone',
  '工作机当前不可用，无法模拟来电。': 'The work phone is unavailable, so no call can be simulated.',
  '工作机来电已加入待接列表；当前通话音频不会被抢占。':
      'The work-phone call joined the waiting list; the current call keeps its audio.',
  '工作机来电已响铃。返回设备页可选择接听或拒接。':
      'The work phone is ringing. Go back to Devices to answer or decline.',
  '工作机主号': 'Work phone main line',
  '固定在草稿': 'Pinned in draft',
  '挂断': 'Hang up',
  '挂断通话': 'Hang up',
  '挂断未确认。': 'Hang-up not confirmed.',
  '关闭': 'Close',
  '关闭手电筒': 'Turn off flashlight',
  '关闭搜索': 'Close search',
  '关闭只影响这一条线路，不注销主控节点':
      'Closing affects only this line; the controller node stays logged in',
  '关于 TailPhone': 'About TailPhone',
  '管理其他手机': 'Manage other phones',
  '还没有备用机': 'No spare phones yet',
  '还没有事件': 'No events yet',
  '还没有授权的主控': 'No authorized controllers yet',
  '还没有通话记录': 'No call history yet',
  '还没有消息': 'No messages yet',
  '还有未确认结果的短信。请等待回执或核实结果后再切换，系统不会自动重发。':
      'Some SMS still have unconfirmed results. Wait for the receipt or verify before switching; nothing is resent automatically.',
  '海外机': 'Overseas phone',
  '海外机号码': 'Overseas phone line',
  '海外机收到新的验证码短信。前往统一收件箱查看，原机和原卡归属保持不变。':
      'The overseas phone received a verification code. Open the unified inbox; the origin phone and SIM stay unchanged.',
  '号码': 'Lines',
  '号码格式': 'Number format',
  '号码切换被中断，请重新核实活动号码。': 'The SIM switch was interrupted. Verify the active line again.',
  '号码切换后未完成业务注册，请重新核实活动号码。':
      'Service registration did not finish after the SIM switch. Verify the active line again.',
  '号码已切换并完成注册。': 'The line switched and registration completed.',
  '号码已切换完成。': 'The line switch completed.',
  '号码与订阅': 'Lines and subscriptions',
  '号码正在切换中，请等待当前操作完成。': 'A SIM switch is running. Wait for it to finish.',
  '号码正在切换中，请等待激活与业务注册完成。':
      'A SIM switch is running. Wait for activation and service registration.',
  '号码正在切换中，请等待业务注册完成。': 'A SIM switch is running. Wait for service registration.',
  '号码正在切换中。请等待激活与业务注册结果后再切换角色。':
      'A SIM switch is running. Wait for activation and registration before switching roles.',
  '核对通话、来电、切卡与未决发信结果。':
      'Check active calls, incoming calls, SIM switching and unresolved sends.',
  '呼出线路 · 点击更换': 'Outgoing line · tap to change',
  '呼叫失败': 'Call failed',
  '换一个号码、联系人或关键词试试。筛选只影响展示，不会丢弃任何线路的缓存。':
      'Try another number, contact or keyword. Filtering only affects display and never drops cached lines.',
  '恢复在线并先同步快照；旧来电不会重新响铃':
      'Back online; it syncs a snapshot first and old calls do not ring again',
  '回拨默认沿用记录中的设备与 SIM；若原卡已停用或设备离线，会阻止拨出并提示重新选择。':
      'Call-back reuses the recorded device and SIM by default; if that SIM is disabled or the device is offline, dialing is blocked and you must choose again.',
  '回到 TailPhone': 'Back to TailPhone',
  '回环 TURN 或运营商网络。': 'loopback TURN or the carrier network.',
  '回收特权桥或主控监听资源': 'Release the privileged bridge or controller listener',
  '回收音频焦点、监听器与特权桥；旧回调不再生效。':
      'Release audio focus, listeners and the privileged bridge; old callbacks stop taking effect.',
  '会话已不可用': 'This conversation is no longer available',
  '活动号码': 'Active line',
  '激活、开启托管、配对与切卡等关键操作会显示在这里。':
      'Key actions such as activation, starting sharing, pairing and SIM switching appear here.',
  '激活、托管、配对与切卡会留下最小必要的审计记录。':
      'Activation, sharing, pairing and SIM switching leave a minimal audit trail.',
  '激活检查被角色切换中断。': 'The activation check was interrupted by a role switch.',
  '激活检查失败，请查看诊断并重新执行激活。':
      'The activation check failed. Review diagnostics and activate again.',
  '激活失败': 'Activation failed',
  '记录': 'Recents',
  '加密语音': 'Encrypted voice',
  '加密中继': 'Encrypted relay',
  '加入 Tailnet': 'Join Tailnet',
  '加入待接列表，不打断当前通话与音频路由':
      'Added to the waiting list without interrupting the current call or audio route',
  '加入同一个 Tailnet 后，才能发现并连接其他设备。':
      'Join the same Tailnet before other devices can be discovered and connected.',
  '加入同一个 Tailnet 后才能连接设备。': 'Join the same Tailnet before connecting devices.',
  '家庭 Wi-Fi': 'Home Wi-Fi',
  '家用机': 'Home phone',
  '家用机主号': 'Home phone main line',
  '检测到中断的角色切换，已安全回退为未托管状态。':
      'An interrupted role switch was detected and safely rolled back to unmanaged.',
  '检查活动操作': 'Check active operations',
  '检查通话、切卡与未决短信': 'Check calls, SIM switching and unresolved SMS',
  '检查中': 'Checking',
  '键盘': 'Keypad',
  '将二维码放入框内': 'Place the QR code inside the frame',
  '将亮屏并通过系统 STK 菜单启用目标配置。切卡期间蜂窝网络可能短暂断开，':
      'The screen stays on while the system STK menu enables the target profile. Cellular may drop briefly during the switch,',
  '将使用所选备用机与活动 SIM 原卡拨出': 'Dialed from the selected spare phone on its active SIM',
  '将使用所选备用机与活动 SIM 原卡拨出，不会自动换卡':
      'Dialed from the selected spare phone on its active SIM, with no automatic SIM change',
  '将停止这台设备的连接并拒绝新的远程操作。主控节点与其他备用机的连接不会重建；之后可以随时重新启用。':
      'This device\'s connection stops and new remote actions are refused. The controller node and other spare phones are not reconnected; you can re-enable it later.',
  '交互预览（本地模拟）': 'Interactive preview (local simulation)',
  '角色切换被中断，本机保持未托管状态。':
      'The role switch was interrupted; this phone stays unmanaged.',
  '角色切换完成。': 'Role switch complete.',
  '角色切换只由本机用户发起。切换前若存在通话、来电、切卡或未决短信，系统会阻止并等待你处理，':
      'Only this phone\'s user starts a role switch. If a call, incoming call, SIM switch or unresolved SMS exists, it is blocked until you resolve it,',
  '接听、拨出或拒接后，通话会按设备和原卡归位保存在这里。':
      'Answered, dialed and declined calls are kept here by device and original SIM.',
  '接听、拒接与结束通话': 'Answer, decline and end calls',
  '接听备用机来电，统一收发短信。所有号码，都在手边。':
      'Answer spare-phone calls and text from one inbox. Every number, within reach.',
  '接听来电': 'Answer call',
  '接听与挂断': 'Answer and hang up',
  '接听这通来电需要先结束当前通话；可以只拒接，不打断正在使用的音频。':
      'Answering this call requires ending the current one; you can also just decline without disturbing the audio in use.',
  '节点当前不在等待登录授权的状态。': 'The node is not waiting for login authorization.',
  '节点连接异常': 'Node connection error',
  '节点名称': 'Node name',
  '节点上线之后': 'After the node comes online',
  '节点尚未完成授权，请在浏览器登录并等待设备批准。':
      'The node is not authorized yet. Sign in from the browser and wait for device approval.',
  '节点身份': 'Node identity',
  '节点身份与登录状态从本机清除；重新加入 Tailnet 后才能继续连接。':
      'Node identity and login state are cleared from this phone; rejoin the Tailnet before connecting again.',
  '节点私钥保存在应用私有目录，不会出现在二维码或日志中。':
      'The node private key stays in the app\'s private directory and never appears in QR codes or logs.',
  '节点未上线，无法接受或发起信令连接。':
      'The node is offline, so no signaling connection can be accepted or started.',
  '节点稳定标识': 'Stable node identity',
  '节点已登录或正在完成授权。': 'The node is logged in or finishing authorization.',
  '节点已上线': 'Node online',
  '节点已在线': 'Node online',
  '节点在线': 'Node online',
  '节点在线，身份已持久化。': 'Node online; identity persisted.',
  '节点在线，身份已持久化。下次启动无需重新登录。':
      'Node online; identity persisted. No login needed on next start.',
  '节点状态、角色切换与诊断': 'Node state, role switching and diagnostics',
  '节点状态存在应用私有目录，下次启动无需再次登录。':
      'Node state lives in the app\'s private directory, so no second login on next start.',
  '结果未知': 'Result unknown',
  '结果未知时不会自动重发或改用其他设备。':
      'Unknown results are never resent or moved to another device.',
  '结束并接听': 'End and answer',
  '结束当前并接听': 'End current and answer',
  '今天': 'Today',
  '今天降温，穿厚点。': 'It is colder today, dress warmly.',
  '仅预览构建可用，用来验证多机并发与隔离行为':
      'Available in preview builds only, for verifying multi-device concurrency and isolation',
  '仅在本机记录角色、授权与号码切换等必要生命周期事件':
      'Only essential lifecycle events such as role, authorization and SIM switching are recorded on this phone',
  '进入被控概览': 'Open Host overview',
  '进入主控设备页': 'Open controller devices',
  '禁止': 'Blocked',
  '静音': 'Mute',
  '静音中': 'Muted',
  '旧二维码不能再用于配对。重新生成后，原凭据会立即失效。':
      'The old QR code can no longer pair. Regenerating it invalidates the previous credential immediately.',
  '拒接': 'Decline',
  '拒接失败。': 'Decline failed.',
  '拒绝': 'Decline',
  '拒绝后当前二维码会同时失效，需要重新生成并让主控重新扫码。':
      'Declining also invalidates the current QR code; generate a new one and scan it again.',
  '拒绝请求': 'Decline request',
  '开启后，已授权的主控可以通过 Tailnet 使用以下能力：':
      'Once enabled, authorized controllers can use the following over the Tailnet:',
  '开启前会再次显示授权范围，由你明确确认。':
      'The permission scope is shown again before enabling, for your explicit confirmation.',
  '开启托管不会自动授权新设备。每次配对仍需你在本机核对名称、公钥与权限范围。':
      'Starting sharing never authorizes new devices. Every pairing still needs you to check the name, public key and scope on this phone.',
  '开始配对': 'Start pairing',
  '开始托管': 'Start sharing',
  '开始托管这台手机？': 'Start sharing this phone?',
  '可被主控使用': 'Usable by the controller',
  '可复制给开发者的去敏感诊断摘要': 'Redacted diagnostics you can copy for developers',
  '可管理': 'Manageable',
  '空闲': 'Idle',
  '空闲时关闭 · 仅在通话预留成功后按需创建':
      'Off while idle · created on demand only after a call reservation succeeds',
};
