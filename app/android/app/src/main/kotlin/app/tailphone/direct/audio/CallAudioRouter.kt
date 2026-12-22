package app.tailphone.direct.audio

import android.content.Context
import android.media.AudioDeviceInfo
import android.media.AudioManager

/**
 * 主控通话音频路由适配（AudioManager）。
 *
 * 音频路由只作用于系统已有的通话音频会话，因此：
 *  - 仅当系统已经处于 MODE_IN_CALL / MODE_IN_COMMUNICATION（说明存在活动通话音频会话）时才真正改路由；
 *  - 否则安全 no-op，只记录期望的 muted/speakerOn，并明确返回 applied=false 与原因；
 *  - 绝不为了“应用设置”而把 AudioManager 切进通话模式，也不在非通话状态改动系统音量/音频模式；
 *  - 关闭免提时按 BLE/SCO/有线/USB 的优先级挑选设备，最后才回退到听筒。
 */
object CallAudioRouter {
    private val lock = Any()

    @Volatile
    private var desiredMuted: Boolean = false

    @Volatile
    private var desiredSpeakerOn: Boolean = false

    @Volatile
    private var appliedInSession: Boolean = false

    fun set(context: Context, muted: Boolean, speakerOn: Boolean): Map<String, Any?> {
        synchronized(lock) {
            desiredMuted = muted
            desiredSpeakerOn = speakerOn
        }
        val manager = context.getSystemService(AudioManager::class.java)
            ?: return result(muted, speakerOn, applied = false, audioMode = "unavailable", reason = "audio_manager_unavailable")
        val mode = try {
            manager.mode
        } catch (error: Throwable) {
            return result(muted, speakerOn, applied = false, audioMode = "unknown", reason = "audio_mode_unreadable")
        }
        val modeName = when (mode) {
            AudioManager.MODE_IN_CALL -> "in_call"
            AudioManager.MODE_IN_COMMUNICATION -> "in_communication"
            AudioManager.MODE_RINGTONE -> "ringtone"
            AudioManager.MODE_NORMAL -> "normal"
            else -> "mode_$mode"
        }
        val activeSession = mode == AudioManager.MODE_IN_CALL || mode == AudioManager.MODE_IN_COMMUNICATION
        if (!activeSession) {
            return result(
                muted = muted,
                speakerOn = speakerOn,
                applied = false,
                audioMode = modeName,
                reason = "no_active_call_session",
                extra = linkedMapOf(
                    "note" to "未检测到活动通话音频会话，已安全 no-op；期望状态已记录，待真实通话建立后再应用。",
                ),
            )
        }
        return try {
            if (mode == AudioManager.MODE_IN_COMMUNICATION) {
                val devices = manager.availableCommunicationDevices
                val target = if (speakerOn) {
                    pick(devices, AudioDeviceInfo.TYPE_BUILTIN_SPEAKER)
                } else {
                    pick(
                        devices,
                        AudioDeviceInfo.TYPE_BLE_HEADSET,
                        AudioDeviceInfo.TYPE_BLUETOOTH_SCO,
                        AudioDeviceInfo.TYPE_WIRED_HEADSET,
                        AudioDeviceInfo.TYPE_USB_HEADSET,
                        AudioDeviceInfo.TYPE_BUILTIN_EARPIECE,
                    )
                }
                if (target != null && manager.communicationDevice?.type != target.type) {
                    manager.setCommunicationDevice(target)
                }
            }
            @Suppress("DEPRECATION")
            manager.isSpeakerphoneOn = speakerOn
            @Suppress("DEPRECATION")
            manager.isMicrophoneMute = muted
            appliedInSession = true
            result(
                muted = muted,
                speakerOn = speakerOn,
                applied = true,
                audioMode = modeName,
                reason = null,
                extra = linkedMapOf(
                    "note" to "已向 AudioManager 应用期望路由；实际通话音质与设备切换由系统通话音频栈决定。",
                ),
            )
        } catch (error: Throwable) {
            result(
                muted = muted,
                speakerOn = speakerOn,
                applied = false,
                audioMode = modeName,
                reason = "audio_route_error: ${error.javaClass.simpleName}: ${error.message ?: ""}",
            )
        }
    }

    /** 角色切换/撤销会话时清空期望状态；仅在 VoIP 通信模式下撤销本应用的路由选择。 */
    fun reset(context: Context) {
        synchronized(lock) {
            desiredMuted = false
            desiredSpeakerOn = false
        }
        if (!appliedInSession) return
        appliedInSession = false
        try {
            val manager = context.getSystemService(AudioManager::class.java) ?: return
            if (manager.mode == AudioManager.MODE_IN_COMMUNICATION) {
                manager.clearCommunicationDevice()
                @Suppress("DEPRECATION")
                manager.isSpeakerphoneOn = false
                @Suppress("DEPRECATION")
                manager.isMicrophoneMute = false
            }
        } catch (_: Throwable) {
            // 清理失败不影响角色切换；不触碰非本应用建立的通话模式。
        }
    }

    private fun pick(devices: List<AudioDeviceInfo>, vararg types: Int): AudioDeviceInfo? {
        for (type in types) {
            val found = devices.firstOrNull { it.type == type }
            if (found != null) return found
        }
        return null
    }

    private fun result(
        muted: Boolean,
        speakerOn: Boolean,
        applied: Boolean,
        audioMode: String,
        reason: String?,
        extra: Map<String, Any?> = emptyMap(),
    ): Map<String, Any?> = linkedMapOf<String, Any?>(
        "ok" to true,
        "muted" to muted,
        "speakerOn" to speakerOn,
        "applied" to applied,
        "audioMode" to audioMode,
        "reason" to reason,
    ).apply { putAll(extra) }
}
