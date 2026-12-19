package com.kharch.kharch_mobile

import org.json.JSONObject
import java.security.MessageDigest

/**
 * Shared on-device transaction parser used by both the NotificationListenerService
 * and the SMS broadcast receiver. Runs fully offline (0 network / 0 cloud parsing).
 */
object TransactionParser {

    private val AMOUNT_PATTERN = Regex(
        """(?:rs\.?|inr|₹)\s*([0-9][0-9,]*(?:\.[0-9]{1,2})?)|([0-9][0-9,]*(?:\.[0-9]{1,2})?)\s*(?:rs\.?|inr|₹)""",
        RegexOption.IGNORE_CASE
    )

    private val TXN_VERB_PATTERN = Regex(
        """\b(?:debited|credited|paid|sent|received|spent|withdrawn|withdraw|deposited|deposit|refunded|refund|purchase[d]?|deducted|charged|transferred|transfer|payment\s+of)\b""",
        RegexOption.IGNORE_CASE
    )

    private val STRONG_COMPLETED_VERB = Regex(
        """\b(?:debited|credited|paid|sent|received|spent|withdrawn|deposited|refunded|deducted|charged|paid\s+to|sent\s+to)\b""",
        RegexOption.IGNORE_CASE
    )

    // Only OTPs, requests, failures, mandates and statements are hard-rejected.
    // Balance text ("Avl Bal Rs ...") is deliberately NOT rejected because almost
    // every real Indian bank transaction SMS/notification includes it.
    private val HARD_IGNORE_PATTERN = Regex(
        """\b(?:otp|one[\s-]?time\s+password|verification\s+code|passcode|login\s+code|has\s+requested|payment\s+request|money\s+request|collect\s+request|requesting\s+(?:money|rs|inr|₹)|declined|failed|unsuccessful|insufficient|cancelled|canceled|reversed|e[\s-]?statement|due\s+on|reminder|autopay\s+mandate|mandate\s+created|will\s+be\s+debited|scheduled\s+payment)\b""",
        RegexOption.IGNORE_CASE
    )

    private val PROMO_PATTERN = Regex(
        """\b(?:cashback|offer|reward|lucky\s+draw|coupon|winner|referral\s+bonus)\b""",
        RegexOption.IGNORE_CASE
    )

    private val BANK_KEYWORD_PATTERN = Regex(
        """(?:a/c|acct|account|bank|upi|vpa|imps|neft|rtgs|card|txn|transaction|ref(?:erence)?|utr|wallet|avl\.?\s*bal|avail(?:able)?\s*bal|debited|credited|spent|withdrawn|deposited|refunded)""",
        RegexOption.IGNORE_CASE
    )

    private val DEBIT_PATTERN = Regex(
        """\b(?:debited|paid|sent|spent|withdrawn|withdraw|deducted|charged|purchased|dr)\b|\btransfer(?:red)?\s+to\b""",
        RegexOption.IGNORE_CASE
    )

    private val CREDIT_PATTERN = Regex(
        """\b(?:credited|received|refunded|refund|deposited|cr)\b|\btransfer(?:red)?\s+from\b""",
        RegexOption.IGNORE_CASE
    )

    // Broad fallback rail check for notifications from payment/bank apps that are
    // not in the hardcoded allowlist. Combined with the strict transaction verb,
    // ignore and promo checks this lets Kharch capture every payment app safely.
    private val FINANCIAL_RAIL_PATTERN = Regex(
        """(?:\bupi\b|\bvpa\b|\btxn\b|\btransaction\b|\butr\b|\bimps\b|\bneft\b|\brtgs\b|a/c|\bacct\b|\baccount\b|\bbank\b|\bcard\b|\bwallet\b|\bdebited\b|\bcredited\b|payment\s+successful|payment\s+received|\bpaid\s+(?:to|via)\b|\bsent\s+to\b|\breceived\s+from\b|\btransferred\b)""",
        RegexOption.IGNORE_CASE
    )

    private val BALANCE_CONTEXT_PATTERN = Regex(
        """\b(?:bal(?:ance)?|avl\.?\s*bal|avail(?:able)?|limit|due|outstanding)\b""",
        RegexOption.IGNORE_CASE
    )

    private val DEBITED_FROM_OWN_ACCOUNT = Regex(
        """debited\s+from\s+(?:your\s+)?(?:a/c|acct|account)""",
        RegexOption.IGNORE_CASE
    )

    private val CREDITED_TO_OWN_ACCOUNT = Regex(
        """credited\s+(?:to|in|into)\s+(?:your\s+)?(?:a/c|acct|account)""",
        RegexOption.IGNORE_CASE
    )

    private val INVESTMENT_PATTERN = Regex(
        """(?:iccl|indian clearing corp|bse star|nse clearing|zerodha|coin by zerodha|groww|kuvera|indmoney|paytm money|upstox|angel one|mfcentral|cams|kfintech|\bsip\b|mutual fund|\bnps\b|\bppf\b)""",
        RegexOption.IGNORE_CASE
    )

    private val SELF_TRANSFER_PATTERN = Regex(
        """(?:self transfer|own account)""",
        RegexOption.IGNORE_CASE
    )

    private val VPA_PATTERN = Regex(
        """\b([A-Za-z0-9._-]{2,}@[A-Za-z]{2,})\b"""
    )

    private val COUNTERPARTY_PATTERNS = listOf(
        Regex(
            """(?:paid|sent|transferred|debited|spent)\s+(?:rs\.?|inr|₹)?\s*[0-9][0-9,]*(?:\.[0-9]{1,2})?\s*(?:to|for|towards)\s+([^,.]+?)(?=\s+(?:via|on|using|through|from|ref|utr|txn|balance|bal|worth)\b|[.,;]|$)""",
            RegexOption.IGNORE_CASE
        ),
        Regex(
            """\b(?:to|towards)\s+([A-Za-z0-9][A-Za-z0-9 .&_@/+-]{1,45}?)(?=\s+(?:via|on|using|through|from|ref|utr|txn|balance|bal|for|worth)\b|[.,;]|$)""",
            RegexOption.IGNORE_CASE
        ),
        Regex(
            """\bfrom\s+([A-Za-z0-9][A-Za-z0-9 .&_@/+-]{1,45}?)(?=\s+(?:via|on|using|through|to|ref|utr|txn|balance|bal|for|by)\b|[.,;]|$)""",
            RegexOption.IGNORE_CASE
        ),
        Regex(
            """\bat\s+([A-Za-z0-9][A-Za-z0-9 .&_@/+-]{1,45}?)(?=\s+(?:via|on|using|through|from|ref|utr|txn|balance|bal|for)\b|[.,;]|$)""",
            RegexOption.IGNORE_CASE
        )
    )

    private val GENERIC_COUNTERPARTY_PATTERN = Regex(
        """^(?:a/c|acct|account|your\s+account|bank|upi|vpa|mobile|wallet|card|net\s+banking|the|a|an|rs|inr)\b""",
        RegexOption.IGNORE_CASE
    )

    private val UTR_PATTERN = Regex("""\b(\d{12})\b""")
    private val REF_PATTERN = Regex(
        """(?:ref(?:erence)?|utr|txn)\s*(?:no\.?|id|#)?\s*[:.]?\s*([A-Za-z0-9]{6,})""",
        RegexOption.IGNORE_CASE
    )

    /**
     * Parses title + body and builds a queue-ready JSONObject.
     * Returns null for non-transaction notifications/SMS.
     */
    fun buildEvent(
        sourceApp: String,
        title: String,
        body: String,
        timestamp: Long,
        requireBankKeyword: Boolean = false
    ): JSONObject? {
        val combined = listOf(title.trim(), body.trim())
            .filter { it.isNotEmpty() }
            .distinct()
            .joinToString(" ")
            .replace(Regex("""\s+"""), " ")
            .trim()

        if (combined.isEmpty()) return null

        if (HARD_IGNORE_PATTERN.containsMatchIn(combined)) return null

        // Promo/cashback offers are ignored unless a completed transaction verb exists.
        if (PROMO_PATTERN.containsMatchIn(combined) &&
            !STRONG_COMPLETED_VERB.containsMatchIn(combined)
        ) {
            return null
        }

        if (requireBankKeyword && !BANK_KEYWORD_PATTERN.containsMatchIn(combined)) return null

        // Must contain a real transaction verb. This rejects pure balance alerts,
        // OTPs, promos and generic bank reminders without needing a balance blocklist.
        if (!TXN_VERB_PATTERN.containsMatchIn(combined)) return null

        val amount = extractAmount(combined) ?: return null
        val type = detectType(combined)
        val txnKind = classifyTxnKind(combined, type)
        val counterparty = extractCounterparty(combined, title)
        val referenceId = extractReferenceId(combined)

        val roundedMinute = timestamp / 60000
        val rawKey = "${roundedMinute}_${amount}_${sourceApp}_$combined"
        val idempotencyKey = hashSha256(rawKey)

        return JSONObject().apply {
            put("amount", amount)
            put("type", type)
            put("txnKind", txnKind)
            put("counterparty", counterparty)
            if (referenceId != null) put("referenceId", referenceId)
            put("timestamp", timestamp)
            put("timestampRoundedToMinute", roundedMinute * 60000)
            put("sourceApp", sourceApp)
            put("rawText", combined)
            put("idempotencyKey", idempotencyKey)
            put("parseStatus", "parsed")
        }
    }

    fun matchesFinancialRail(text: String): Boolean {
        return FINANCIAL_RAIL_PATTERN.containsMatchIn(text)
    }

    private fun extractAmount(text: String): Double? {
        var bestValue: Double? = null
        var bestScore = Int.MIN_VALUE
        var bestIndex = Int.MAX_VALUE

        for (match in AMOUNT_PATTERN.findAll(text)) {
            val raw = (match.groups[1]?.value ?: match.groups[2]?.value)
                ?.replace(",", "")
                ?: continue
            val value = raw.toDoubleOrNull() ?: continue
            if (value <= 0.0) continue

            val start = match.range.first
            val ctxStart = maxOf(0, start - 45)
            val ctxEnd = minOf(text.length, match.range.last + 46)
            val ctx = text.substring(ctxStart, ctxEnd)

            var score = 0
            if (TXN_VERB_PATTERN.containsMatchIn(ctx)) score += 3
            if (BALANCE_CONTEXT_PATTERN.containsMatchIn(ctx)) score -= 4

            if (score > bestScore || (score == bestScore && start < bestIndex)) {
                bestScore = score
                bestIndex = start
                bestValue = value
            }
        }
        return bestValue
    }

    private fun detectType(text: String): String {
        val debit = DEBIT_PATTERN.find(text)
        val credit = CREDIT_PATTERN.find(text)

        return when {
            debit == null && credit == null -> "DEBIT"
            credit == null -> "DEBIT"
            debit == null -> "CREDIT"
            else -> {
                when {
                    DEBITED_FROM_OWN_ACCOUNT.containsMatchIn(text) -> "DEBIT"
                    CREDITED_TO_OWN_ACCOUNT.containsMatchIn(text) -> "CREDIT"
                    credit.range.first < debit.range.first -> "CREDIT"
                    else -> "DEBIT"
                }
            }
        }
    }

    private fun classifyTxnKind(text: String, type: String): String {
        return when {
            INVESTMENT_PATTERN.containsMatchIn(text) -> "INVESTMENT"
            SELF_TRANSFER_PATTERN.containsMatchIn(text) -> "SELF_TRANSFER"
            type == "CREDIT" -> "INCOME"
            else -> "EXPENSE"
        }
    }

    private fun extractCounterparty(text: String, title: String): String {
        VPA_PATTERN.find(text)?.groups?.get(1)?.value?.trim()?.let { vpa ->
            if (vpa.length >= 4 && !GENERIC_COUNTERPARTY_PATTERN.containsMatchIn(vpa)) {
                return vpa.take(40)
            }
        }

        for (pattern in COUNTERPARTY_PATTERNS) {
            for (match in pattern.findAll(text)) {
                val candidate = cleanCounterparty(match.groups[1]?.value ?: continue)
                if (candidate != null) return candidate
            }
        }

        val safeTitle = cleanCounterparty(title)
        if (safeTitle != null &&
            !Regex("""^(?:payment|paid|money|transaction|alert|notification|successful|success|received|sent)\b""", RegexOption.IGNORE_CASE)
                .containsMatchIn(safeTitle)
        ) {
            return safeTitle.take(40)
        }
        return "Unknown Counterparty"
    }

    private fun cleanCounterparty(raw: String): String? {
        var s = raw.trim().trim('.', ',', ';', '-', ':')
        s = s.replace(Regex("""\s+"""), " ")
        val cut = Regex(
            """\s+(?:via|on|using|through|from|ref|utr|txn|balance|bal|for|worth|at)\b.*$""",
            RegexOption.IGNORE_CASE
        ).find(s)
        if (cut != null) s = s.substring(0, cut.range.first).trim()
        s = s.trim('.', ',', ';', '-', ':', '/', '\\')
        if (s.length < 2) return null
        if (GENERIC_COUNTERPARTY_PATTERN.containsMatchIn(s)) return null
        if (Regex("""^(?:xx+|\*+|\d+)$""", RegexOption.IGNORE_CASE).containsMatchIn(s)) return null
        return s.take(40)
    }

    private fun extractReferenceId(text: String): String? {
        UTR_PATTERN.find(text)?.groups?.get(1)?.value?.let { return it }
        return REF_PATTERN.find(text)?.groups?.get(1)?.value
    }

    private fun hashSha256(input: String): String {
        val bytes = MessageDigest.getInstance("SHA-256").digest(input.toByteArray(Charsets.UTF_8))
        return bytes.joinToString("") { "%02x".format(it) }
    }
}
