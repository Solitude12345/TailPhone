package app.tailphone.direct.tailnet

import android.content.Context
import android.content.SharedPreferences
import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import java.io.File
import java.security.KeyStore
import java.security.SecureRandom
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * 设备身份 seed 的持久化与保护（普通进程，仅在 [TailbridgeDriver] 启动节点时读取一次）。
 *
 * 背景：tsnet 设备身份（Ed25519）过去由 Go 侧以明文文件 `<stateDir>/preview-identity.seed`
 * 落在应用私有目录。文件权限虽为 0600，但 root/备份/取证镜像可直接读出私钥，
 * 等同于设备身份泄露。这里改为：
 *
 *  1. seed 只在内存中短暂存在（32 字节），交给 `Gomobile.startNodeWithSeed`，
 *     Go 侧**不再**写任何 seed 文件；
 *  2. 落盘的是 Android Keystore 里 AES-256-GCM 密钥加密后的密文
 *     （`base64(iv || ciphertext)` 存 SharedPreferences `tp.identity.seed.v1`），
 *     Keystore 私钥材料不可导出，拷走 SharedPreferences 也解不出 seed；
 *  3. 首次运行会**迁移并删除**旧明文文件（迁移成功才删除，失败保留原文件以免丢身份）。
 *
 * 失败处理（**严格 fail-closed**）：
 *  - 只有「所有身份来源都不存在」才算首次运行、才允许生成新 seed；
 *  - 任何**已存在**的身份来源读取失败/长度非法（software 文件损坏、密文损坏、Keystore
 *    密钥失效、旧明文长度不对）都直接抛异常，**绝不静默生成新身份**——那会让 Tailnet 里
 *    凭空多出一台新设备、旧配对全部失效，且现象「看起来正常」，比启动失败难排查得多；
 *  - Keystore 不可用时**不静默退回明文**：显式降级为应用私有目录里的 0600 文件，
 *    并把 [protection] 标记为 [PROTECTION_SOFTWARE_FILE] 由 `getTailnetStatus` 如实上报；
 *  - 旧明文文件删除失败时不静默吞掉：记入 [migrationIncomplete] 并随状态上报，
 *    提醒上层「磁盘上仍残留一份明文身份」。
 *
 * 本类不写任何日志（seed/密文都不进 logcat）。
 */
class DeviceIdentityStore(
    context: Context,
    private val stateDir: File,
) {
    private val appContext: Context = context.applicationContext ?: context
    private val prefs: SharedPreferences = appContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)

    /** 进程内缓存：seed 只在第一次真正需要启动节点时解析一次。 */
    private val cachedSeed = AtomicReference<ByteArray?>(null)

    /** 解析后的保护等级；null 表示尚未解析（此时 [protection] 走只读探测）。 */
    private val cachedProtection = AtomicReference<String?>(null)

    /** 旧明文身份文件未能删除时置 true，随状态上报（不静默留下两份明文）。 */
    private val migrationIncomplete = AtomicBoolean(false)

    /**
     * 身份 seed（32 字节）。首次调用会按「迁移 → 解密 → 新建」的顺序解析并缓存；
     * 后续调用直接返回同一数组（调用方不得修改返回值）。
     *
     * 只有本方法（以及它触发的迁移/生成）会有副作用；[protection] / [peekProtection]
     * 在未解析时只做只读探测，不会创建身份。
     */
    @Synchronized
    fun seed(): ByteArray {
        cachedSeed.get()?.let { return it }
        val resolved = resolve()
        cachedSeed.set(resolved.first)
        cachedProtection.set(resolved.second)
        return resolved.first
    }

    /**
     * 保护等级（已解析则直接用缓存，否则只读探测）：
     * [PROTECTION_KEYSTORE] / [PROTECTION_SOFTWARE_FILE] / [PROTECTION_UNAVAILABLE]。
     *
     * **本方法不创建身份**：状态查询（`getTailnetStatus`）不应该有「顺手生成一个新设备身份」
     * 的副作用，否则一次诊断请求就会改变设备在 Tailnet 里的身份。
     */
    fun protection(): String {
        cachedProtection.get()?.let { return it }
        if (cachedSeed.get() != null) {
            // 已经解析过 seed 但等级缓存缺失（理论上不会发生）：按有身份处理，不重新生成。
            return PROTECTION_UNAVAILABLE
        }
        return peekProtection()
    }

    /**
     * 只读探测当前磁盘上身份来源的保护等级，**绝不创建新身份**。
     *
     * 抛异常表示「身份存在但不可用」（损坏/Keystore 失效），由调用方如实上报；
     * 返回 [PROTECTION_UNAVAILABLE] 表示「身份还没解析/还没创建」——注意**不能**把
     * 「旧明文文件还没迁移」猜成 keystore：迁移是否成功取决于 Keystore 当前是否可用，
     * 只读探测无法在不生成密钥的前提下确定，猜错就会让界面显示「Keystore 保护」而实际是明文。
     */
    fun peekProtection(): String {
        cachedProtection.get()?.let { return it }
        val legacy = File(stateDir, LEGACY_SEED_FILE)
        if (legacy.isFile) {
            // 旧明文身份仍在：首次启动节点时才会迁移，此刻真实等级未知，如实报 unavailable。
            return PROTECTION_UNAVAILABLE
        }
        val hasKeystoreSeed = !prefs.getString(KEY_SEED, null).isNullOrEmpty()
        val software = File(stateDir, SOFTWARE_SEED_FILE)
        if (hasKeystoreSeed) {
            // 有密文但没解析过：不在这里解密（避免把 seed 带进内存），但必须先确认 software 文件
            // 没有同时存在且损坏——那属于「身份来源互相矛盾」的状态，需要暴露而不是忽略。
            if (software.isFile) {
                val conflicting = readSeedFile(software)
                    ?: throw IllegalStateException(
                        "设备身份来源冲突：$SOFTWARE_SEED_FILE 存在但内容非法（长度不为 $SEED_BYTES 字节）",
                    )
                conflicting.fill(0)
            }
            return PROTECTION_KEYSTORE
        }
        if (software.isFile) {
            // 文件存在但长度非法时 readSeedFile 返回 null。**不能**因此报成健康的
            // software-file：那会让诊断页显示「已降级但可用」，而真实情况是身份损坏、
            // 节点根本起不来。这里必须抛错，让 peekError() 把 unavailable + 原因暴露出来。
            val seed = readSeedFile(software)
                ?: throw IllegalStateException(
                    "设备身份文件 $SOFTWARE_SEED_FILE 内容非法（长度不为 $SEED_BYTES 字节），身份不可用",
                )
            seed.fill(0)
            return PROTECTION_SOFTWARE_FILE
        }
        return PROTECTION_UNAVAILABLE
    }

    /**
     * 只读探测阶段的失败/未决原因（**无副作用**），供 `getTailnetStatus` 的 `identityError` 使用。
     * 已解析身份时返回 null（此时 [protection] 就是权威值）。
     */
    fun peekError(): String? {
        if (cachedProtection.get() != null) return null
        val legacy = File(stateDir, LEGACY_SEED_FILE)
        if (legacy.isFile) {
            return "旧明文设备身份尚未迁移（首次启动节点时迁移，届时才确定保护等级）"
        }
        return try {
            peekProtection()
            null
        } catch (error: Throwable) {
            error.message ?: error.javaClass.simpleName
        }
    }

    /** 旧明文身份文件是否因删除失败而残留（迁移不完整）。 */
    fun migrationIncomplete(): Boolean {
        protection()
        return migrationIncomplete.get()
    }

    /** seed 的 base64 形式（无换行），供 gomobile `startNodeWithSeed` 使用。 */
    fun seedBase64(): String = Base64.encodeToString(seed(), Base64.NO_WRAP)

    // ------------------------------------------------------------------ 解析顺序

    private fun resolve(): Pair<ByteArray, String> {
        val legacy = File(stateDir, LEGACY_SEED_FILE)
        if (legacy.isFile) {
            // 旧明文身份优先：它才是设备在 Tailnet 里已经注册过的那个身份。
            val bytes = readSeedFile(legacy)
                ?: throw IllegalStateException("旧设备身份文件长度非法，拒绝迁移（预期 32 字节）")
            // 迁移成功才删除；写失败时保留原文件，避免用户丢掉已注册的设备身份。
            val stored = persistSeed(bytes)
                ?: throw IllegalStateException(
                    "无法迁移设备身份：${appContext.packageName} 的 Keystore 与私有目录均不可写",
                )
            if (!legacy.delete()) {
                // 删不掉（只读挂载/被占用）：身份已安全落盘，但磁盘上仍残留明文身份，必须如实上报。
                migrationIncomplete.set(true)
            }
            return bytes to stored
        }

        val fromKeystore = decryptFromKeystore()
        if (fromKeystore != null) return fromKeystore to PROTECTION_KEYSTORE

        val software = File(stateDir, SOFTWARE_SEED_FILE)
        if (software.isFile) {
            // 文件**存在**：读不出来就是损坏，必须 fail-closed，绝不当作「首次运行」重新生成。
            val bytes = readSeedFile(software)
                ?: throw IllegalStateException(
                    "设备身份文件 $SOFTWARE_SEED_FILE 损坏或长度非法，拒绝生成新身份（请重新配对）",
                )
            return bytes to PROTECTION_SOFTWARE_FILE
        }

        // 到这里才是真正的首次运行：所有身份来源都不存在，允许生成新身份。
        val fresh = ByteArray(SEED_BYTES).also { SecureRandom().nextBytes(it) }
        val stored = persistSeed(fresh)
            ?: throw IllegalStateException(
                "无法持久化设备身份：${appContext.packageName} 的 Keystore 与私有目录均不可写",
            )
        return fresh to stored
    }

    /**
     * 按保护强度依次尝试落盘，返回实际生效的保护等级；两者都失败时返回 null。
     * 绝不静默退回明文：Keystore 不可用时的降级路径是显式的 0600 文件 + `software-file` 标记。
     */
    private fun persistSeed(seed: ByteArray): String? {
        if (persistWithKeystore(seed)) return PROTECTION_KEYSTORE
        if (persistSoftwareFile(seed)) return PROTECTION_SOFTWARE_FILE
        return null
    }

    /**
     * 读取 32 字节身份文件。
     *
     * 返回 null 只表示「文件长度不对」，IO 失败直接抛异常——调用方必须区分
     * 「文件不存在」（首次运行）与「文件存在但读不出来/损坏」（fail-closed）。
     */
    private fun readSeedFile(file: File): ByteArray? {
        val bytes = try {
            file.readBytes()
        } catch (error: Throwable) {
            // 身份文件存在却读不出来：不能当成「没有身份」，否则会静默生成新身份。
            throw IllegalStateException("设备身份文件 ${file.name} 无法读取，拒绝生成新身份（请重新配对）", error)
        }
        return if (bytes.size == SEED_BYTES) bytes else null
    }

    /**
     * Keystore 不可用时的降级落盘：`<stateDir>/identity.seed.software`。
     *
     * 这是**明文** seed，只是位于应用私有目录（目录本身 0700，同 UID 才能进入）。
     * 之所以保留这条路径而不是直接拒绝启动：Keystore 在个别 ROM 上会临时不可用，
     * 直接失败会让用户彻底无法使用 Tailnet；但保护等级会如实标记为 `software-file`，
     * 绝不把它当作 keystore 上报。
     */
    private fun persistSoftwareFile(seed: ByteArray): Boolean = runCatching {
        if (!stateDir.exists() && !stateDir.mkdirs()) return@runCatching false
        val file = File(stateDir, SOFTWARE_SEED_FILE)
        file.writeBytes(seed)
        // 尽力收紧到「仅属主可读写」（等价 0600）。应用私有目录本身已是 0700 且同 UID 才能进入，
        // 这里只是再加一层；失败不影响可用性，真正的边界是目录权限。
        runCatching {
            file.setReadable(false, false)
            file.setWritable(false, false)
            file.setExecutable(false, false)
            file.setReadable(true, true)
            file.setWritable(true, true)
        }
        true
    }.getOrDefault(false)

    // ------------------------------------------------------------------ Keystore

    private fun persistWithKeystore(seed: ByteArray): Boolean = runCatching {
        val key = obtainKey() ?: return@runCatching false
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.ENCRYPT_MODE, key)
        val iv = cipher.iv
        val ciphertext = cipher.doFinal(seed)
        // 落盘格式：base64(iv || ciphertext)。iv 是 GCM 必需的非机密参数，与密文同存。
        val blob = ByteArray(iv.size + ciphertext.size)
        System.arraycopy(iv, 0, blob, 0, iv.size)
        System.arraycopy(ciphertext, 0, blob, iv.size, ciphertext.size)
        val encoded = Base64.encodeToString(blob, Base64.NO_WRAP)
        prefs.edit().putString(KEY_SEED, encoded).commit()
    }.getOrDefault(false)

    /** 返回 null 表示「没有密文」；密文存在但解不开时抛异常（绝不退回重新生成）。 */
    private fun decryptFromKeystore(): ByteArray? {
        val encoded = prefs.getString(KEY_SEED, null)
        if (encoded.isNullOrEmpty()) return null
        val blob = runCatching { Base64.decode(encoded, Base64.NO_WRAP) }.getOrNull()
            ?: throw IllegalStateException("设备身份密文损坏，拒绝生成新身份（请重新配对）")
        if (blob.size <= GCM_IV_BYTES) {
            throw IllegalStateException("设备身份密文长度非法，拒绝生成新身份（请重新配对）")
        }
        val key = runCatching { obtainKey() }.getOrNull()
            ?: throw IllegalStateException("Android Keystore 当前不可用，无法解密设备身份")
        val iv = blob.copyOfRange(0, GCM_IV_BYTES)
        val ciphertext = blob.copyOfRange(GCM_IV_BYTES, blob.size)
        val plain = try {
            val cipher = Cipher.getInstance(TRANSFORMATION)
            cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(GCM_TAG_BITS, iv))
            cipher.doFinal(ciphertext)
        } catch (error: Throwable) {
            // 密钥被系统清除/失效：这里绝不能退回「重新生成 seed」。
            throw IllegalStateException("设备身份无法解密（Keystore 密钥可能已失效），请重新配对", error)
        }
        if (plain.size != SEED_BYTES) {
            throw IllegalStateException("设备身份明文长度非法，拒绝使用")
        }
        return plain
    }

    /** 取得（必要时生成）Keystore 里的 AES-256-GCM 密钥；Keystore 不可用时返回 null。 */
    private fun obtainKey(): SecretKey? = runCatching {
        val keyStore = KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }
        (keyStore.getEntry(KEY_ALIAS, null) as? KeyStore.SecretKeyEntry)?.secretKey?.let { return@runCatching it }
        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, ANDROID_KEYSTORE)
        generator.init(
            KeyGenParameterSpec.Builder(
                KEY_ALIAS,
                KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
            )
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                // 明确不要求用户认证：节点可能在锁屏状态下由前台服务启动，
                // 若这里绑定生物识别，设备重启后未解锁就永远起不来。
                .setUserAuthenticationRequired(false)
                .apply {
                    // 部分 ROM 在 API 30+ 才会对 Keystore 密钥做随机化加密；低版本忽略。
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                        runCatching { setRandomizedEncryptionRequired(true) }
                    }
                }
                .build(),
        )
        generator.generateKey()
    }.getOrNull()

    companion object {
        const val PROTECTION_KEYSTORE = "keystore"
        const val PROTECTION_SOFTWARE_FILE = "software-file"

        /** 身份尚未创建（或无法判定）时的状态；调用方必须把它与两个真实等级区分对待。 */
        const val PROTECTION_UNAVAILABLE = "unavailable"

        private const val ANDROID_KEYSTORE = "AndroidKeyStore"
        private const val KEY_ALIAS = "tailphone.identity.v1"
        private const val TRANSFORMATION = "AES/GCM/NoPadding"
        private const val GCM_IV_BYTES = 12
        private const val GCM_TAG_BITS = 128
        private const val SEED_BYTES = 32

        private const val PREFS_NAME = "tailphone_identity"
        private const val KEY_SEED = "tp.identity.seed.v1"

        /** 旧 Go 侧明文身份文件名（迁移后删除）。 */
        const val LEGACY_SEED_FILE = "preview-identity.seed"

        /** Keystore 不可用时的降级文件；应用私有目录，但**不是**加密保护。 */
        const val SOFTWARE_SEED_FILE = "identity.seed.software"
    }
}
