package ai.suilian.suilian_ai

import android.app.Activity
import android.graphics.Color
import android.graphics.Typeface
import android.os.Bundle
import android.widget.Button
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView

class PermissionsRationaleActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)

        val scroll = ScrollView(this).apply {
            setBackgroundColor(Color.parseColor("#F3F4F6"))
        }
        val container = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(56, 72, 56, 56)
        }
        val title = TextView(this).apply {
            text = "随练如何使用你的健康数据"
            textSize = 22f
            setTypeface(null, Typeface.BOLD)
            setTextColor(Color.parseColor("#111827"))
        }
        val body = TextView(this).apply {
            text = "\n随练仅在你主动授权后，读取 Android Health Connect 中的以下只读数据：\n\n" +
                "• 昨晚睡眠时长与阶段：判断恢复状态，避免在睡眠不足时安排过量训练。\n" +
                "• 近 7 天运动记录：了解你刚练过的运动，避免重复疲劳。\n" +
                "• 今日步数与活动消耗：估算日常活动水平。\n" +
                "• 静息心率：作为疲劳恢复的参考指标。\n\n" +
                "隐私承诺：\n" +
                "• 原始健康数据仅保存在你的本机，不会被出售或共享给第三方。\n" +
                "• 仅在生成当日训练计划时，将必要摘要用于校准训练强度与训练量。\n" +
                "• 你可以随时在系统「健康连接 / Health Connect」设置中撤回授权。"
            textSize = 15f
            setLineSpacing(6f, 1.15f)
            setTextColor(Color.parseColor("#374151"))
        }
        val close = Button(this).apply {
            text = "知道了"
            setBackgroundColor(Color.parseColor("#111827"))
            setTextColor(Color.WHITE)
            setOnClickListener { finish() }
        }
        val buttonParams = LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT,
            LinearLayout.LayoutParams.WRAP_CONTENT,
        ).apply {
            topMargin = 56
        }

        container.addView(title)
        container.addView(body)
        container.addView(close, buttonParams)
        scroll.addView(container)
        setContentView(scroll)
    }
}
