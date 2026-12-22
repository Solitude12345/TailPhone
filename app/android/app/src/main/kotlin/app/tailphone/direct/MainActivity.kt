package app.tailphone.direct

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.app.KeyguardManager
import android.os.Build
import android.os.Bundle
import android.os.PowerManager
import android.util.Log
import android.view.WindowManager
import app.tailphone.direct.lock.AppLockManager
import app.tailphone.direct.notify.CallActionReceiver
import app.tailphone.direct.notify.CallNotificationIdentity
import app.tailphone.direct.notify.CallNotificationManager
import app.tailphone.direct.role.RoleManager
import app.tailphone.direct.screen.RemoteVideoViewFactory
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

/**
 * 唯一 Flutter Activity，显式运行在普通进程 app.tailphone.direct。
 *
 * 除注册 app.tailphone.direct/native 通道外，这里还是应用锁的生命周期宿主：
 *  - onCreate：始终 FLAG_SECURE；安装原生 opaque overlay 并处理冷启动锁；
 *  - onStart/onStop：60s 后台计时与进入判断；屏幕 OFF 由动态接收器立即锁定；
 *  - 只允许带有 CallNotificationManager 一次性 answer grant 的 ACTION_OPEN_CALL answer 进入免验证接听；
 *  - overlay 与 FlutterView 的可见性完全由 AppLockManager 单点控制。
 */
class MainActivity : FlutterActivity() {
    private var channel: TailPhoneChannel? = null
    private var screenOffReceiverRegistered = false

    private val screenOffReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (intent?.action == Intent.ACTION_SCREEN_OFF) {
                AppLockManager.onScreenOff()
            }
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // 应用内始终禁止系统截图/最近任务缩略图展示内容；锁 overlay 之外再兜一层。
        window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        if (Build.VERSION.SDK_INT >= 33) {
            try {
                setRecentsScreenshotEnabled(false)
            } catch (_: Throwable) {
            }
        }
        // 必须在首帧绘制前安装 opaque overlay、隐藏 FlutterView，并判定冷启动锁。
        AppLockManager.onActivityCreated(this)
        registerScreenOffReceiver()
        captureCallAction(intent)
        RoleManager.get(applicationContext).ensureInitialized()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val registered = TailPhoneChannel(applicationContext, flutterEngine.dartExecutor.binaryMessenger)
        channel = registered
        registered.attachActivity(this)
        // 主控端 H.264 平台视图：viewType 见 RemoteVideoViewFactory.VIEW_TYPE。
        RemoteVideoViewFactory.register(flutterEngine)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        // 若 Activity 已在后台/前台：有效 answer grant 会立刻切到「正在接听…」opaque overlay。
        captureCallAction(intent)
    }

    override fun onStart() {
        super.onStart()
        AppLockManager.onActivityStarted(this)
    }

    override fun onResume() {
        super.onResume()
        // 处于前台时恢复主控常驻通知 / 刷新被控激活状态；不会自动开启托管。
        RoleManager.get(applicationContext).onUiForeground()
        AppLockManager.onActivityResumed(this)
    }

    override fun onPause() {
        super.onPause()
        AppLockManager.onActivityPaused(this)
    }

    override fun onStop() {
        // ACTION_SCREEN_OFF 动态接收器是主路径；部分 ROM 可能在 receiver 送达前先走 onStop，
        // 这里用 keyguard/screen 状态再兜一次「屏幕锁定立即锁」，不依赖 60s 计时。
        try {
            val keyguard = getSystemService(KeyguardManager::class.java)?.isKeyguardLocked == true
            val screenOff = getSystemService(PowerManager::class.java)?.isInteractive == false
            if (keyguard || screenOff) AppLockManager.onScreenOff()
        } catch (_: Throwable) {
        }
        AppLockManager.onActivityStopped(this)
        super.onStop()
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        // 电话权限与 POST_NOTIFICATIONS 的申请都由 TailPhoneChannel 发起并挂起 Result。
        channel?.onRequestPermissionsResult(requestCode)
    }

    override fun onDestroy() {
        unregisterScreenOffReceiver()
        // 先让 AppLock 收尾（取消进行中的 prompt 并回填失败结果），再释放 Dart 通道。
        AppLockManager.onActivityDestroyed(this)
        channel?.detachActivity(this)
        channel?.release()
        channel = null
        super.onDestroy()
    }

    @Deprecated("Deprecated in Java")
    override fun onBackPressed() {
        // 锁定 / 正在接听：只退到后台，绝不清除 overlay，也不弹一次新的验证；
        // 仅解锁状态才交回 Flutter 路由/默认退出行为。
        if (AppLockManager.handleBackPressed(this)) return
        @Suppress("DEPRECATION")
        super.onBackPressed()
    }

    /**
     * 只接受 CallNotificationManager 校验 ANSWER 后签发的 answer（带一次性 grant）。
     * 其余任何外部 Intent（无 grant、action=open/decline、host/call 不匹配、过期）一律忽略：
     * 不会设置 pendingCallAction、不会解除锁、也不会调用 AppLockManager.beginAnswering。
     */
    private fun captureCallAction(intent: Intent?) {
        if (intent == null || intent.action != ACTION_OPEN_CALL) return
        val action = intent.getStringExtra(EXTRA_CALL_ACTION) ?: return
        if (action != CallNotificationIdentity.ACTION_ANSWER) return
        val hostId = intent.getStringExtra(EXTRA_HOST_ID) ?: return
        val callId = intent.getStringExtra(EXTRA_CALL_ID) ?: return
        val sessionId = intent.getStringExtra(CallActionReceiver.EXTRA_SESSION_ID)
        val grant = intent.getStringExtra(CallNotificationManager.EXTRA_ANSWER_GRANT) ?: return
        if (!CallNotificationManager.consumeAnswerGrant(grant, hostId, callId, sessionId)) {
            Log.w(TAG, "Rejected answer intent without a valid one-time grant")
            return
        }
        AppLockManager.beginAnswering(hostId, callId, sessionId)
    }

    private fun registerScreenOffReceiver() {
        if (screenOffReceiverRegistered) return
        try {
            val filter = IntentFilter(Intent.ACTION_SCREEN_OFF)
            if (Build.VERSION.SDK_INT >= 33) {
                registerReceiver(screenOffReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
            } else {
                registerReceiver(screenOffReceiver, filter)
            }
            screenOffReceiverRegistered = true
        } catch (error: Throwable) {
            Log.w(TAG, "screen_off_receiver_register_failed ${error.javaClass.simpleName}")
        }
    }

    private fun unregisterScreenOffReceiver() {
        if (!screenOffReceiverRegistered) return
        screenOffReceiverRegistered = false
        try {
            unregisterReceiver(screenOffReceiver)
        } catch (_: Throwable) {
        }
    }

    companion object {
        private const val TAG = "TailPhoneMainActivity"
        const val ACTION_OPEN_CALL = "app.tailphone.direct.action.OPEN_CALL"
        const val EXTRA_HOST_ID = "hostId"
        const val EXTRA_CALL_ID = "callId"
        const val EXTRA_CALL_ACTION = "callAction"
    }
}
