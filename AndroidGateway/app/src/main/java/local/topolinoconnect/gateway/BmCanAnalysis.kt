package local.topolinoconnect.gateway

import java.util.Locale

private const val HEX_DIGITS = "0123456789ABCDEF"

internal fun hexByte(value: Byte): String {
    val v = value.toInt() and 255
    return "${HEX_DIGITS[v ushr 4]}${HEX_DIGITS[v and 15]}"
}

internal object BmCanAnalysis {
    fun describe(frame: BmElmProtocol.Frame): String? {
        val data = frame.data
        if (frame.identifier == 0x711L && data.size == 8) return "VIN parçası adayı"
        if (data.size != 8) return null
        fun u8(i: Int) = data[i].toInt() and 255
        fun le(i: Int) = u8(i) or (u8(i + 1) shl 8)
        fun volts(value: Double, places: Int) = String.format(Locale.US, "%.${places}f V", value)
        return when (frame.identifier) {
            0x595L -> {
                val a = le(0)
                val b = le(2)
                val aText = if (a in 4201..6499) volts(a / 100.0, 2) else "aralık dışı"
                val bText = if (b in 4201..6499) volts(b / 100.0, 2) else "aralık dışı"
                "Paket gerilimi adayı · A $aText · B $bText"
            }
            0x024L -> u8(6).takeIf { it in 43..64 }?.let { "Paket gerilimi adayı · $it V" }
            0x060L -> {
                val raw = (u8(2) shl 8) or u8(3)
                val counter = u8(5) and 15
                if (raw in 421..649) "Gerilim adayı ${volts(raw / 10.0, 1)} · Sayaç adayı $counter"
                else "Sayaç adayı $counter"
            }
            0x4E8L -> "Sıcaklık adayı · B1 ${u8(1)}, B2 ${u8(2)} · ham"
            else -> null
        }
    }
}
