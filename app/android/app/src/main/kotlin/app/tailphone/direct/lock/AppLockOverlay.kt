package app.tailphone.direct.lock

import android.content.Context
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.Button
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ProgressBar
import android.widget.TextView
import app.tailphone.direct.R

/**
 * 原生、完全不透明的应用锁遮盖层。
 *
 * 它直接盖在 FlutterView 之上；同时 AppLockManager 会把 FlutterView 设为 INVISIBLE
 * 并关闭其无障碍子树，避免首帧、TalkBack 或截图/最近任务缩略图泄露应用内容。
 * 此 View 不读取任何业务数据，也不在文案里展示号码、短信或会话信息。
 */
class AppLockOverlay(
    context: Context,
    private val onVerify: () -> Unit,
    private val onCancelToBackground: () -> Unit,
) : FrameLayout(context) {
    private val titleView: TextView
    private val subtitleView: TextView
    private val verifyButton: Button
    private val cancelButton: Button
    private val progress: ProgressBar

    init {
        setBackgroundColor(Color.rgb(6, 26, 24))
        isClickable = true
        isFocusable = true
        isFocusableInTouchMode = true
        importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_YES
        // 吞掉落在空白处的触摸，避免穿透到下面（理论上 FlutterView 已隐藏，这里是双保险）。
        setOnClickListener { }

        val column = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
            setPadding(dp(30), dp(24), dp(30), dp(24))
        }

        val mark = ImageView(context).apply {
            setImageResource(R.mipmap.ic_tailphone)
            scaleType = ImageView.ScaleType.CENTER_INSIDE
            contentDescription = null
        }
        column.addView(mark, LinearLayout.LayoutParams(dp(76), dp(76)))

        column.addView(space(22))
        column.addView(TextView(context).apply {
            text = "TAILPHONE"
            textSize = 12f
            letterSpacing = 0.28f
            setTextColor(Color.rgb(111, 232, 211))
            typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
            gravity = Gravity.CENTER
        })

        titleView = TextView(context).apply {
            text = "TailPhone 已锁定"
            textSize = 25f
            setTextColor(Color.WHITE)
            typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
            gravity = Gravity.CENTER
            setPadding(0, dp(12), 0, 0)
        }
        column.addView(titleView)

        subtitleView = TextView(context).apply {
            text = "验证身份后查看短信与通话"
            textSize = 14.5f
            setTextColor(Color.rgb(196, 218, 214))
            gravity = Gravity.CENTER
            setLineSpacing(dp(3).toFloat(), 1f)
            setPadding(0, dp(10), 0, 0)
        }
        column.addView(subtitleView)

        progress = ProgressBar(context).apply {
            isIndeterminate = true
            visibility = View.GONE
        }
        column.addView(progress, LinearLayout.LayoutParams(dp(40), dp(40)).apply {
            topMargin = dp(26)
        })

        verifyButton = primaryButton("验证身份").apply {
            setOnClickListener { onVerify() }
        }
        column.addView(verifyButton, LinearLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT,
            dp(52),
        ).apply { topMargin = dp(30) })

        cancelButton = Button(context).apply {
            text = "取消退后台"
            isAllCaps = false
            textSize = 15f
            setTextColor(Color.rgb(214, 232, 228))
            background = GradientDrawable().apply {
                setColor(Color.TRANSPARENT)
                setStroke(dp(1), Color.rgb(70, 105, 101))
                cornerRadius = dp(16).toFloat()
            }
            setOnClickListener { onCancelToBackground() }
        }
        column.addView(cancelButton, LinearLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT,
            dp(50),
        ).apply { topMargin = dp(12) })

        column.addView(space(24))
        column.addView(TextView(context).apply {
            text = "验证由系统生物识别完成，可使用锁屏密码兜底"
            textSize = 12f
            setTextColor(Color.rgb(148, 178, 172))
            gravity = Gravity.CENTER
        })

        addView(column, LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
            gravity = Gravity.CENTER
        })
        visibility = View.GONE
    }

    /** 由 AppLockManager 在每次状态变化时调用。 */
    fun render(state: LockUiState) {
        when (state) {
            LockUiState.NONE -> {
                visibility = View.GONE
            }
            LockUiState.LOCKED -> {
                visibility = View.VISIBLE
                titleView.text = "TailPhone 已锁定"
                subtitleView.text = "验证身份后查看短信与通话"
                progress.visibility = View.GONE
                verifyButton.visibility = View.VISIBLE
                cancelButton.visibility = View.VISIBLE
                bringToFront()
                requestFocus()
            }
            LockUiState.ANSWERING -> {
                visibility = View.VISIBLE
                titleView.text = "正在接听…"
                subtitleView.text = "请稍候，正在建立加密通话"
                verifyButton.visibility = View.GONE
                cancelButton.visibility = View.GONE
                progress.visibility = View.VISIBLE
                bringToFront()
                requestFocus()
            }
        }
    }

    private fun primaryButton(label: String): Button = Button(context).apply {
        text = label
        isAllCaps = false
        textSize = 16f
        setTextColor(Color.rgb(4, 32, 28))
        typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
        background = GradientDrawable().apply {
            setColor(Color.rgb(111, 232, 211))
            cornerRadius = dp(16).toFloat()
        }
    }

    private fun space(heightDp: Int): View = View(context).apply {
        layoutParams = LinearLayout.LayoutParams(1, dp(heightDp))
    }

    private fun dp(value: Int): Int =
        (resources.displayMetrics.density * value + 0.5f).toInt()
}
