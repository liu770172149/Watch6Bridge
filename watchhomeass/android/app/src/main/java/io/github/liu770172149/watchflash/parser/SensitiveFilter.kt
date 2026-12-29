package io.github.liu770172149.watchflash.parser

/**
 * Hard-coded privacy firewall: filters known OTP, banking, payment, or login messages
 * before parsing, logging, or network transmission.
 */
object SensitiveFilter {
    private val blockedKeywords = listOf(
        "验证码", "动态码", "校验码", "检验码", "确认码", "激活码", "安全码",
        "登录密码", "支付密码", "动态密码", "交易密码", "一次性密码", "短信口令",
        "银行", "交易提醒", "支付成功", "付款码", "收款码", "密码", "登录码", "认证码", "请勿泄露", "请勿转发",
        "银行卡", "信用卡", "储蓄卡", "借记卡", "余额", "扣款", "入账", "转账",
        "消费支出", "还款", "账单", "登录验证", "身份验证", "找回密码", "重置密码",
        "verification code", "security code", "one-time password", "login code"
    )

    private val otpWordRegex = Regex("""\botp\b""", RegexOption.IGNORE_CASE)

    fun isBlocked(vararg texts: CharSequence?): Boolean {
        val merged = buildString {
            for (t in texts) {
                if (!t.isNullOrBlank()) {
                    append(t)
                    append(' ')
                }
            }
        }
        if (merged.isBlank()) return false
        val lower = merged.lowercase()
        for (kw in blockedKeywords) {
            if (lower.contains(kw)) return true
        }
        if (otpWordRegex.containsMatchIn(lower)) return true
        return false
    }
}
