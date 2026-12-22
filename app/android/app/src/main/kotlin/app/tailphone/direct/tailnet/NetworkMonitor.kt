package app.tailphone.direct.tailnet

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.util.Log

/**
 * 网络变化监听：息屏断网、Wi-Fi↔5G 切换、飞行模式恢复后，
 * 让 Go 侧的 tsnet 重新枚举网卡（netmon.Poll），避免节点"看起来在线但收不到包"。
 *
 * 只做一件事：节流地触发 refresh，不持有唤醒锁，不改变连接策略。
 */
class NetworkMonitor private constructor(context: Context) {

    private val manager = context.applicationContext.getSystemService(ConnectivityManager::class.java)
    private var callback: ConnectivityManager.NetworkCallback? = null
    private var lastRefreshAt = 0L
    @Volatile
    private var refreshCount = 0
    @Volatile
    private var lastError: String? = null

    @Synchronized
    fun start() {
        if (callback != null || manager == null) return
        val request = NetworkRequest.Builder()
            .addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
            .build()
        val cb = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) = refresh("available")
            override fun onLost(network: Network) = refresh("lost")
            override fun onCapabilitiesChanged(network: Network, caps: NetworkCapabilities) =
                refresh("capabilities")
        }
        callback = cb
        try {
            manager.registerNetworkCallback(request, cb)
        } catch (error: Throwable) {
            callback = null
            lastError = error.message
            Log.w(TAG, "registerNetworkCallback failed", error)
        }
    }

    @Synchronized
    fun stop() {
        val cb = callback ?: return
        callback = null
        try {
            manager?.unregisterNetworkCallback(cb)
        } catch (_: Throwable) {
        }
    }

    fun diagnostics(): Map<String, Any?> = linkedMapOf(
        "watching" to (callback != null),
        "refreshCount" to refreshCount,
        "lastRefreshAt" to lastRefreshAt,
        "lastError" to lastError,
    )

    /** 网络事件可能密集触发，2 秒内只刷新一次。 */
    private fun refresh(reason: String) {
        val now = System.currentTimeMillis()
        if (now - lastRefreshAt < 2000) return
        lastRefreshAt = now
        refreshCount++
        val driver = TailnetDrivers.resolve() as? TailbridgeDriver
        if (driver == null) {
            lastError = "tailbridge driver unavailable"
            return
        }
        try {
            driver.refreshNetwork()
        } catch (error: Throwable) {
            lastError = error.message
            Log.w(TAG, "refreshNetwork($reason) failed", error)
        }
    }

    companion object {
        private const val TAG = "TailPhoneNetwork"

        @Volatile
        private var instance: NetworkMonitor? = null

        @JvmStatic
        fun get(context: Context): NetworkMonitor {
            instance?.let { return it }
            return synchronized(this) {
                instance ?: NetworkMonitor(context.applicationContext).also { instance = it }
            }
        }
    }
}
