package app.tailphone.direct.screen

/**
 * 主控端 H.264 视频通路的**纯逻辑**（不 import 任何 Android 类，可直接 JVM 单测）。
 *
 * 覆盖 H.264 视频通路里所有与 Android 平台无关的规则：
 *  - Annex-B 起始码切分（3 字节 `00 00 01` 与 4 字节 `00 00 00 01` 都支持）；
 *  - CONFIG 包（flag=2）→ MediaCodec `csd-0` / `csd-1`；
 *  - 协议 flag → MediaCodec buffer flag 映射；
 *  - 编码尺寸 `round8 = (v + 4) & ~7` 与长边缩放到 maxWidth；
 *  - SPS 尺寸解析（`MediaFormat` 的 width/height 提示，失败一律返回 null）；
 *  - 触摸坐标归一化（clamp 到 [0,1]）。
 */
object H264NalParser {

    // ---------------------------------------------------------------- 协议 flag

    /** 普通帧。 */
    const val FLAG_FRAME: Int = 0

    /** 关键帧（IDR）。 */
    const val FLAG_KEY_FRAME: Int = 1

    /** 编解码器配置（Annex-B：`00 00 00 01 SPS 00 00 00 01 PPS`）。 */
    const val FLAG_CONFIG: Int = 2

    /** 码流结束。 */
    const val FLAG_END: Int = 4

    // ------------------------------------------- MediaCodec buffer flag（与 android.media.MediaCodec 一致）

    const val CODEC_FLAG_NONE: Int = 0
    const val CODEC_FLAG_KEY_FRAME: Int = 1
    const val CODEC_FLAG_CODEC_CONFIG: Int = 2
    const val CODEC_FLAG_END_OF_STREAM: Int = 4

    // ---------------------------------------------------------------- H.264 nal_unit_type

    const val NAL_TYPE_SPS: Int = 7
    const val NAL_TYPE_PPS: Int = 8

    /** 起始码里的固定字节，避免在比较处写魔法数。 */
    private const val ZERO: Byte = 0
    private const val THREE: Byte = 3

    /** 已知的高 profile（`profile_idc`），这些 profile 的 SPS 多一段 chroma/scaling 字段。 */
    private val HIGH_PROFILE_IDS = intArrayOf(100, 110, 122, 244, 44, 83, 86, 118, 128, 138, 139, 134, 135)

    /**
     * 一个 Annex-B NAL 单元。三个偏移都是 [splitAnnexB] 输入数组上的下标：
     * `[startCodeOffset, headerOffset)` 是起始码（3 或 4 字节），`[headerOffset, endOffset)` 是 NAL 本身。
     */
    class NalUnit(
        /** `nal_unit_type`（H.264 的 5 位字段）。 */
        val type: Int,
        /** 起始码第一个字节的位置。 */
        val startCodeOffset: Int,
        /** NAL 头字节的位置（起始码之后第一个字节）。 */
        val headerOffset: Int,
        /** NAL 结束（不含）位置，已去掉尾部补齐的 0x00。 */
        val endOffset: Int,
    ) {
        /** NAL 字节数（不含起始码）。 */
        val payloadSize: Int get() = endOffset - headerOffset
    }

    /** 解析出来的解码器配置：`csd-0` = SPS（含起始码），`csd-1` = PPS（含起始码，可能缺失）。 */
    class StreamSettings(val csd0: ByteArray, val csd1: ByteArray?)

    /**
     * 把 Annex-B 字节流切成 NAL 列表。
     *
     * 规则与参考实现一致：起始码既接受 3 字节 `00 00 01` 也接受 4 字节 `00 00 00 01`；
     * NAL 之间的尾部 0x00（下一个起始码的前导零）会被裁掉，避免把补齐字节喂进解码器。
     * 非法/截断输入只会得到较短的列表，不会抛异常。
     */
    fun splitAnnexB(data: ByteArray, length: Int = data.size): List<NalUnit> {
        val n = minOf(length, data.size)
        if (n < 4) return emptyList()
        val units = ArrayList<NalUnit>(4)
        var index = 0
        var startCode = -1
        var header = -1
        while (index + 2 < n) {
            val isStartCode =
                data[index] == ZERO && data[index + 1] == ZERO && data[index + 2] == 1.toByte()
            if (!isStartCode) {
                index++
                continue
            }
            if (header >= 0) {
                val end = trimTrailingZeros(data, header, index)
                if (end > header) {
                    units.add(NalUnit(data[header].toInt() and 0x1F, startCode, header, end))
                }
            }
            // 4 字节起始码会被识别在它的第 2 个字节上，所以把前导 0x00 归回起始码。
            startCode = if (index > 0 && data[index - 1] == ZERO) index - 1 else index
            header = index + 3
            index += 3
        }
        if (header in 0 until n) {
            val end = trimTrailingZeros(data, header, n)
            if (end > header) {
                units.add(NalUnit(data[header].toInt() and 0x1F, startCode, header, end))
            }
        }
        return units
    }

    /**
     * CONFIG 包 → `csd-0` / `csd-1`。
     *
     * 降级规则（能配就配，配不了不崩）：
     *  - 没有 SPS → 返回 null，调用方记一条 `invalid_config` 并等待下一个 CONFIG；
     *  - 有 SPS 没有 PPS → 返回 `csd1 = null`（部分解码器只靠 SPS 也能起来）；
     *  - HEVC 形态（VPS/SPS/PPS 的 nal 头是 2 字节）不会被误判成 H.264 SPS，返回 null。
     */
    fun parseConfig(data: ByteArray, length: Int = data.size): StreamSettings? {
        val n = minOf(length, data.size)
        val units = splitAnnexB(data, n)
        if (units.isEmpty()) return null
        val sps = units.firstOrNull { it.type == NAL_TYPE_SPS } ?: return null
        val pps = units.firstOrNull { it.type == NAL_TYPE_PPS && it.startCodeOffset > sps.headerOffset }
        return StreamSettings(
            csd0 = data.copyOfRange(sps.startCodeOffset, sps.endOffset),
            csd1 = pps?.let { data.copyOfRange(it.startCodeOffset, it.endOffset) },
        )
    }

    // ---------------------------------------------------------------- CONFIG 缓存（补投）

    /**
     * 按 viewId 缓存**最近一次可用的 CONFIG 包**（[FLAG_CONFIG]）。
     *
     * 为什么需要：CONFIG(SPS/PPS) 由被控端编码器在一个生命周期内通常只产生一次，
     * 而主控端的平台视图要等下一个 Flutter vsync 才建立（`AndroidView.onPlatformViewCreated`）。
     * 也就是说 CONFIG 几乎必然早于平台视图到达；`RemoteVideoChannel` 对未注册的 viewId 会静默丢包，
     * 解码器于是永远拿不到 csd → **永久黑屏且不回退**。工厂层在丢包前把 CONFIG 存进这里，
     * 视图注册（`attach`）时立即补投。
     *
     * 纯逻辑、不依赖任何 Android 类；与 `RemoteVideoChannel` 一样**只允许单线程访问**（主线程）。
     * 只缓存能解析出 SPS 的包（[parseConfig]），垃圾包不缓存、仍由视图按原逻辑上报 `invalid_config`。
     */
    internal class VideoConfigCache(private val maxEntries: Int = DEFAULT_MAX_ENTRIES) {

        private val entries = LinkedHashMap<Any, ByteArray>()

        /** 当前缓存的 viewId 数量（诊断/单测）。 */
        val size: Int get() = entries.size

        /**
         * 缓存 [id] 的 CONFIG。返回 true 表示已缓存（覆盖同一 id 的旧值）；
         * [id] 为 null、[bytes] 为空或解析不出 SPS 时返回 false，且**不覆盖**已有的有效缓存。
         */
        fun put(id: Any?, bytes: ByteArray): Boolean {
            if (id == null || bytes.isEmpty()) return false
            if (H264NalParser.parseConfig(bytes) == null) return false
            if (!entries.containsKey(id) && entries.size >= maxEntries) {
                val eldest = entries.keys.firstOrNull() ?: return false
                entries.remove(eldest)
            }
            entries[id] = bytes.copyOf()
            return true
        }

        /** [id] 是否已有缓存的 CONFIG。 */
        fun contains(id: Any?): Boolean = id != null && entries.containsKey(id)

        /** 取 [id] 的 CONFIG 副本（**不移除**：视图重建后还要再用一次）；没有返回 null。 */
        fun get(id: Any?): ByteArray? {
            if (id == null) return null
            return entries[id]?.copyOf()
        }

        /** 清掉某个 id 的缓存。 */
        fun remove(id: Any?) {
            if (id == null) return
            entries.remove(id)
        }

        fun clear() {
            entries.clear()
        }

        companion object {
            /**
             * 缓存上限：正常会话只有一个视图，留一点余量覆盖旋转/重建期间的旧 id。
             * 不做 dispose 清理是刻意的——同一 dartId 的平台视图可能被重建，
             * 条目由这里的上限兜底，单条 CONFIG 只有几十字节。
             */
            const val DEFAULT_MAX_ENTRIES: Int = 8
        }
    }

    /**
     * 协议 flag → MediaCodec buffer flag。
     *
     * 两个常量集合是**故意对齐**的（0/1/2/4），这里仍显式映射一次，
     * 这样线协议改动只影响这一处，而且未知 flag 会被安全地降级成 0。
     */
    fun mapFlag(flag: Int): Int = when (flag) {
        FLAG_KEY_FRAME -> CODEC_FLAG_KEY_FRAME
        FLAG_CONFIG -> CODEC_FLAG_CODEC_CONFIG
        FLAG_END -> CODEC_FLAG_END_OF_STREAM
        else -> CODEC_FLAG_NONE
    }

    /** 编码尺寸的 `round8 = (v + 4) & ~7`：向上/向下取最近的 8 的倍数（四舍五入）。 */
    fun round8(value: Int): Int = (value + 4) and 0x7.inv()

    /**
     * 编码尺寸：长边缩到 [maxWidth]，再 `round8`，并且不小于 16。
     * 返回 `[width, height]`；非法输入返回 `[0, 0]`。
     */
    fun computeVideoSize(width: Int, height: Int, maxWidth: Int): IntArray {
        if (width <= 0 || height <= 0) return intArrayOf(0, 0)
        val longest = maxOf(width, height)
        val cap = if (maxWidth <= 0) longest else maxWidth
        val scaledWidth: Int
        val scaledHeight: Int
        if (longest <= cap) {
            scaledWidth = width
            scaledHeight = height
        } else {
            scaledWidth = Math.round(width.toDouble() * cap / longest).toInt()
            scaledHeight = Math.round(height.toDouble() * cap / longest).toInt()
        }
        return intArrayOf(
            maxOf(round8(scaledWidth), 16),
            maxOf(round8(scaledHeight), 16),
        )
    }

    /**
     * 从 Annex-B 的 SPS 里解析编码尺寸，用于给 `MediaFormat` 一个 width/height 提示。
     *
     * 解析不完整或数值不合理（不在 16..16384）时返回 null —— 调用方退回显式 hint 或默认值。
     * 只实现 H.264 7.3.2.1.1 里到 `frame_cropping` 为止的字段。
     */
    fun parseSpsDimensions(data: ByteArray, length: Int = data.size): IntArray? {
        val n = minOf(length, data.size)
        val sps = splitAnnexB(data, n).firstOrNull { it.type == NAL_TYPE_SPS } ?: return null
        if (sps.payloadSize < 4) return null
        val rbsp = unescapeRbsp(data, sps.headerOffset + 1, sps.endOffset)
        if (rbsp.size < 4) return null
        return try {
            val reader = BitReader(rbsp)
            val profileIdc = reader.readBits(8)
            reader.readBits(8) // constraint_set flags + reserved_zero_2bits
            reader.readBits(8) // level_idc
            reader.readUe() // seq_parameter_set_id
            var chromaFormatIdc = 1
            if (HIGH_PROFILE_IDS.contains(profileIdc)) {
                chromaFormatIdc = reader.readUe()
                if (chromaFormatIdc == 3) reader.readBit() // separate_colour_plane_flag
                reader.readUe() // bit_depth_luma_minus8
                reader.readUe() // bit_depth_chroma_minus8
                reader.readBit() // qpprime_y_zero_transform_bypass_flag
                if (reader.readBit() == 1) { // seq_scaling_matrix_present_flag
                    val lists = if (chromaFormatIdc != 3) 8 else 12
                    for (i in 0 until lists) {
                        if (reader.readBit() == 1) reader.skipScalingList(if (i < 6) 16 else 64)
                    }
                }
            }
            reader.readUe() // log2_max_frame_num_minus4
            when (reader.readUe()) { // pic_order_cnt_type
                0 -> reader.readUe() // log2_max_pic_order_cnt_lsb_minus4
                1 -> {
                    reader.readBit() // delta_pic_order_always_zero_flag
                    reader.readSe() // offset_for_non_ref_pic
                    reader.readSe() // offset_for_top_to_bottom_field
                    val cycle = reader.readUe()
                    if (cycle < 0 || cycle > 255) throw IllegalStateException("bad poc cycle")
                    repeat(cycle) { reader.readSe() }
                }
            }
            reader.readUe() // max_num_ref_frames
            reader.readBit() // gaps_in_frame_num_value_allowed_flag
            val picWidthInMbsMinus1 = reader.readUe()
            val picHeightInMapUnitsMinus1 = reader.readUe()
            val frameMbsOnlyFlag = reader.readBit()
            if (frameMbsOnlyFlag == 0) reader.readBit() // mb_adaptive_frame_field_flag
            reader.readBit() // direct_8x8_inference_flag
            var cropLeft = 0
            var cropRight = 0
            var cropTop = 0
            var cropBottom = 0
            if (reader.readBit() == 1) { // frame_cropping_flag
                cropLeft = reader.readUe()
                cropRight = reader.readUe()
                cropTop = reader.readUe()
                cropBottom = reader.readUe()
            }
            val subWidthC = if (chromaFormatIdc == 1 || chromaFormatIdc == 2) 2 else 1
            val subHeightC = if (chromaFormatIdc == 1) 2 else 1
            val cropUnitY = subHeightC * (2 - frameMbsOnlyFlag)
            val width = (picWidthInMbsMinus1 + 1) * 16 - subWidthC * (cropLeft + cropRight)
            val height = (2 - frameMbsOnlyFlag) * (picHeightInMapUnitsMinus1 + 1) * 16 -
                cropUnitY * (cropTop + cropBottom)
            if (width in 16..16384 && height in 16..16384) intArrayOf(width, height) else null
        } catch (_: Throwable) {
            null
        }
    }

    /**
     * 触摸坐标归一化：除以视图宽高并 clamp 到 [0,1]。
     * 视图尺寸未知或坐标非有限值时返回 [0,0]，绝不把 NaN/Inf 透给 Dart。
     */
    fun normalizeTouch(x: Float, y: Float, width: Int, height: Int): FloatArray {
        if (width <= 0 || height <= 0) return floatArrayOf(0f, 0f)
        if (x.isNaN() || y.isNaN()) return floatArrayOf(0f, 0f)
        return floatArrayOf(
            (x / width).coerceIn(0f, 1f),
            (y / height).coerceIn(0f, 1f),
        )
    }

    // ---------------------------------------------------------------- 内部工具

    private fun trimTrailingZeros(data: ByteArray, from: Int, to: Int): Int {
        var end = to
        while (end > from && data[end - 1] == ZERO) end--
        return end
    }

    /** 去掉 RBSP 里的 emulation_prevention_three_byte（`00 00 03 xx` → `00 00 xx`）。 */
    private fun unescapeRbsp(data: ByteArray, from: Int, to: Int): ByteArray {
        val out = ByteArray(maxOf(to - from, 0))
        var written = 0
        var zeros = 0
        var i = from
        while (i < to) {
            val b = data[i]
            if (zeros >= 2 && b == THREE) {
                zeros = 0
                i++
                continue
            }
            out[written++] = b
            zeros = if (b == ZERO) zeros + 1 else 0
            i++
        }
        return out.copyOf(written)
    }

    /** 按位读取 RBSP，指数哥伦布实现只服务于 SPS 解析。 */
    private class BitReader(private val data: ByteArray) {
        private var bitPos = 0

        fun readBit(): Int {
            if (bitPos >= data.size * 8) throw IllegalStateException("rbsp exhausted")
            val byteIndex = bitPos shr 3
            val bitIndex = 7 - (bitPos and 7)
            bitPos++
            return (data[byteIndex].toInt() shr bitIndex) and 1
        }

        fun readBits(count: Int): Int {
            var value = 0
            repeat(count) { value = (value shl 1) or readBit() }
            return value
        }

        fun readUe(): Int {
            var leadingZeros = 0
            while (readBit() == 0) {
                leadingZeros++
                if (leadingZeros > 31) throw IllegalStateException("ue(v) too long")
            }
            if (leadingZeros == 0) return 0
            return (1 shl leadingZeros) - 1 + readBits(leadingZeros)
        }

        fun readSe(): Int {
            val value = readUe()
            return if (value and 1 == 1) (value + 1) / 2 else -(value / 2)
        }

        fun skipScalingList(size: Int) {
            var lastScale = 8
            var nextScale = 8
            for (index in 0 until size) {
                if (nextScale != 0) {
                    val delta = readSe()
                    nextScale = (lastScale + delta + 256) % 256
                }
                if (nextScale != 0) lastScale = nextScale
            }
        }
    }
}
