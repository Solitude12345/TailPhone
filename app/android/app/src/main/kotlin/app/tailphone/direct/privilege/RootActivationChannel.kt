package app.tailphone.direct.privilege

import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

/**
 * root 激活通道（Magisk / KernelSU / APatch 等）。
 *
 * 它和 ADB 通道做的是**同一件事**：让 shell 拉起 `:privileged` 里的 `HostInstrumentation`，
 * 由它 `adoptShellPermissionIdentity()` 借到 shell 权限，再通过 `PrivilegedBridge` 把能力交给普通进程。
 * 唯一的区别是「谁来拉起」：
 *  - ADB 通道：电脑上执行 `adb shell am instrument ...`；
 *  - root 通道：App 自己执行 `su -c "am instrument ..."`。
 *
 * 所以 root 通道**完整复用既有特权代码**，不需要重写 `ShellPlatform` / `TelephonyCore`，
 * 而且能在开机后由 App 自动完成激活 —— 普通用户（有 root 的）完全不需要电脑。
 *
 * 线程：所有方法都会阻塞（`su` 可能弹授权框、`am instrument` 需要时间），
 * **禁止在主线程调用**，请放到后台线程/Executor 上。
 */
object RootActivationChannel {
    const val ID = "root"

    /** 探测/激活的默认超时。首次 `su` 会弹 Magisk 授权框，所以给得宽一些。 */
    const val DEFAULT_PROBE_TIMEOUT_MS = 20_000L
    const val DEFAULT_ACTIVATE_TIMEOUT_MS = 25_000L

    @Volatile
    private var cachedAvailable: Boolean? = null

    @Volatile
    private var lastError: String? = null

    /** 上一次探测结果；null 表示还没探测过。 */
    val knownAvailable: Boolean? get() = cachedAvailable

    /**
     * root 是否可用。结果会被缓存，避免每次都弹授权框。
     * 传 `force = true` 可强制重新探测。
     */
    fun isAvailable(force: Boolean = false, timeoutMs: Long = DEFAULT_PROBE_TIMEOUT_MS): Boolean {
        cachedAvailable?.let { if (!force) return it }
        val result = runSu("id", timeoutMs)
        val available = result.exitCode == 0 && result.output.contains("uid=0")
        cachedAvailable = available
        if (!available) {
            lastError = result.output.ifBlank { "su 不可用（未安装 root 或用户拒绝授权）" }
        } else {
            lastError = null
        }
        return available
    }

    /**
     * 通过 root 激活特权桥（与 ADB 通道 `Activation.startCommand` 等价），
     * 但不依赖电脑。返回 true 表示 `su` 命令执行成功；调用方仍需轮询 BridgeProvider
     * 的 `activated` 状态来确认桥真的接上了。
     */
    fun activate(packageName: String, timeoutMs: Long = DEFAULT_ACTIVATE_TIMEOUT_MS): Boolean {
        val result = runSu(activationScript(packageName), timeoutMs)
        if (result.exitCode != 0) {
            lastError = result.output.ifBlank { "su 激活命令退出码 ${result.exitCode}" }
            return false
        }
        lastError = null
        return true
    }

    /** 通过 root 停用特权桥（用户关闭 root 通道时调用）。 */
    fun deactivate(packageName: String, timeoutMs: Long = DEFAULT_ACTIVATE_TIMEOUT_MS): Boolean {
        val result = runSu("content call --uri content://$packageName.bridge --method deactivate", timeoutMs)
        if (result.exitCode != 0) {
            lastError = result.output.ifBlank { "su 停用命令退出码 ${result.exitCode}" }
            return false
        }
        return true
    }

    fun diagnostics(): Map<String, Any?> = linkedMapOf(
        "id" to ID,
        "available" to cachedAvailable,
        "lastError" to lastError,
    )

    /**
     * 与 ADB 通道对齐：Doze 白名单 + 后台运行许可 + 拉起 PrivilegeAnchor + 启动 HostInstrumentation。
     *
     * 不能使用 `--no-restart`：Android 12 / MIUI 会忽略 Manifest 的 targetProcesses，
     * 把 instrumentation 放进主 UI 进程，失败时直接杀死 App。因此使用普通的
     * `am instrument -w` 让它落到 :privileged，随后由 root 脚本自动重新拉起 MainActivity，
     * 避免“点 root 激活后应用直接退出”的体验。
     */
    internal fun activationScript(packageName: String): String = buildString {
        append("pm grant ").append(packageName).append(" android.permission.POST_NOTIFICATIONS 2>/dev/null; ")
        append("dumpsys deviceidle whitelist +").append(packageName).append(" >/dev/null 2>&1; ")
        append("appops set ").append(packageName).append(" RUN_ANY_IN_BACKGROUND allow >/dev/null 2>&1; ")
        append("am startservice -n ").append(packageName).append("/.PrivilegeAnchor >/dev/null 2>&1; ")
        append("(nohup am instrument -w ").append(packageName)
        append("/.HostInstrumentation </dev/null >>/data/local/tmp/tailphone-host.log 2>&1 &); ")
        append("sleep 2; ")
        append("am start -n ").append(packageName).append("/.MainActivity >/dev/null 2>&1")
    }

    private class SuResult(val exitCode: Int, val output: String)

    /**
     * 执行 `su -c <command>`。
     *
     * 注意这里用的是参数数组形式，命令整体作为一个 argv 传给 `su -c`，
     * 因此不需要再对命令做 shell 转义，也避免把命令拼进 `sh -c` 带来的二次解析。
     */
    private fun runSu(command: String, timeoutMs: Long): SuResult {
        var process: Process? = null
        return try {
            process = ProcessBuilder("su", "-c", command)
                .redirectErrorStream(true)
                .start()
            // 必须把 stdout 读干，否则子进程可能因为管道写满而卡住。
            val sink = AtomicReference<String>("")
            val reader = Thread {
                try {
                    process.inputStream.bufferedReader().use { sink.set(it.readText()) }
                } catch (_: Throwable) {
                    // 读取失败不影响退出码判定。
                }
            }.apply { isDaemon = true; start() }
            val finished = process.waitFor(timeoutMs, TimeUnit.MILLISECONDS)
            if (!finished) {
                process.destroyForcibly()
                reader.join(500)
                return SuResult(-1, "su 超时（${timeoutMs}ms）")
            }
            reader.join(1_000)
            SuResult(process.exitValue(), sink.get().trim())
        } catch (error: Throwable) {
            SuResult(-1, "su 执行失败：${error.javaClass.simpleName}: ${error.message ?: ""}".trim())
        } finally {
            try {
                process?.destroy()
            } catch (_: Throwable) {
            }
        }
    }
}
