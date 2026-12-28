package local.topolinoconnect.gateway

internal object BmElmProtocol {
    val setup = listOf("AT", "ATI", "ATE0", "ATL0", "ATM0", "ATS0", "ATH1", "ATD0",
        "ATCAF0", "ATCFC0", "ATCSM1", "ATCRA", "ATTP6", "ATDPN")

    fun accepted(command: String, lines: List<String>): Boolean {
        val reply = lines.filter { it.replace(" ", "") != command }
        return when (command) {
            "AT" -> true // Synchronize to the adapter prompt.
            "ATI" -> reply.any { "ELM327" in it || "ELM329" in it || "VLINKER" in it }
            "ATDPN" -> reply == listOf("6")
            else -> reply == listOf("OK")
        }
    }

    fun busQuiet(status: String?): Boolean = status == null || status == "NO DATA"

    data class Frame(val identifier: Long, val data: ByteArray)

    fun frame(line: String): Frame? {
        val parts = line.split(' ', '\t').filter(String::isNotEmpty)
        if (parts.size > 1 && (parts.first().length != 3 || parts.drop(1).any { it.length != 2 })) return null
        val compact = parts.joinToString("")
        if (compact.length !in 3..19 || compact.length % 2 == 0) return null
        if (compact.any { it !in '0'..'9' && it !in 'A'..'F' && it !in 'a'..'f' }) return null
        val id = compact.substring(0, 3).toLong(16)
        if (id > 0x7FF) return null
        return Frame(id, ByteArray((compact.length - 3) / 2) { i ->
            compact.substring(3 + i * 2, 5 + i * 2).toInt(16).toByte()
        })
    }

    class Stream {
        private val line = StringBuilder(32)
        private var truncated = false

        fun accept(bytes: ByteArray, onLine: (String) -> Unit, onPrompt: () -> Unit) {
            for (byte in bytes) when (val c = byte.toInt() and 255) {
                0 -> Unit
                10, 13, 62 -> {
                    val value = if (truncated) "" else line.toString().trim().uppercase()
                    line.setLength(0)
                    truncated = false
                    if (value.isNotEmpty()) onLine(value)
                    if (c == 62) onPrompt()
                }
                else -> if (line.length < 200) line.append(c.toChar()) else truncated = true
            }
        }
    }
}
