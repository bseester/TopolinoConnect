package local.topolinoconnect.gateway

import java.time.Instant

/** Decodes BM+ CAN using the established Topolino mappings. */
object TopolinoCanDecoder {
    fun decodeFrame(identifier: Long, data: ByteArray, previous: VehicleSnapshot?, extended: Boolean = false, mergePrevious: Boolean = true): VehicleSnapshot? {
        if (extended) return null
        if (data.size < 2) return null
        fun u8(i: Int) = data[i].toInt() and 0xff
        fun u16le(i: Int) = u8(i) or (u8(i + 1) shl 8)
        fun i16le(i: Int): Int = u16le(i).let { if (it >= 0x8000) it - 0x10000 else it }
        val patch = when (identifier) {
            0x580L -> {
                if (data.size != 8) return null
                val currentRaw = i16le(0)
                val current = currentRaw.takeUnless { it == -1 }?.div(10.0)
                val currentUnsigned = u16le(0)
                val dbcCurrentCandidate = currentUnsigned * 0.1 - 6553.5
                val rawVoltage = u16le(2)
                val voltage = rawVoltage.takeIf { it != 0xffff && it <= 8000 }?.div(100.0)
                VehicleSnapshot(
                    canLive = true,
                    currentA = current,
                    currentDbcCandidateA = dbcCurrentCandidate.takeIf { it.isFinite() && kotlin.math.abs(it) <= 700 },
                    voltageV = voltage,
                    powerSampleFresh = voltage != null && current != null,
                    charging = current?.let { it > 0 && (u8(6) == 0x36 || u8(6) == 0x6c) },
                    // B5 is a verified SOC candidate only for B6=0x13.
                    // Charging layouts (B6=0x36/0x6C) use different fields.
                    batteryPercent = if (u8(6) == 0x13) u8(5).takeIf { it <= 100 }?.toDouble() else null,
                    batteryPowerKw = if (voltage != null && current != null) -voltage * current / 1000.0 else null,
                    source = "Android raw CAN · 0x580"
                )
            }
            0x581L -> {
                if (data.size != 8) return null
                val odometerTenths = u8(4).toLong() or (u8(5).toLong() shl 8) or (u8(6).toLong() shl 16)
                VehicleSnapshot(canLive = true,
                    odometerKm = odometerTenths.takeUnless { it == 0x00ff_ffffL }?.div(10.0),
                    speedKmh = u8(7).takeUnless { it == 0xff }?.toDouble(), source = "Android raw CAN · 0x581")
            }
            0x582L -> {
                if (data.size != 8) return null
                val rawSeconds = u16le(0)
                val minutes = rawSeconds.takeIf { it <= 36_000 }?.div(60)
                val current = previous?.currentA
                val voltage = previous?.voltageV
                VehicleSnapshot(canLive = true,
                    chargeMinutesRemaining = minutes,
                    chargeTimeRawDbc = rawSeconds,
                    chargePowerKw = if (previous?.charging == true && current != null && voltage != null) current * voltage / 1000.0 else null,
                    source = "Android raw CAN · 0x582")
            }
            0x593L -> {
                if (data.size != 8) return null
                val rawVoltage = u16le(0)
                VehicleSnapshot(canLive = true,
                    battery12V = rawVoltage.takeIf { it != 0xffff && it <= 2000 }?.div(100.0),
                    battery12VDbcCandidate = rawVoltage.takeUnless { it == 0xffff }?.toDouble(),
                    source = "Android raw CAN · 0x593")
            }
            0x594L -> {
                if (data.size < 4) return null
                if (data.size != 8) return null
                VehicleSnapshot(canLive = true, temperature1C = data[0].toByte().toInt().toDouble(),
                    temperature2C = data[3].toInt().toByte().toInt().toDouble(),
                    temperature1DbcRaw = u16le(0), temperature2DbcRaw = u16le(3),
                    source = "Android raw CAN · 0x594")
            }
            0x713L -> {
                if (data.size != 7) return null
                val gearIndex = (((u8(1) and 1) shl 1) or ((u8(0) ushr 7) and 1))
                val readyBits = u8(2) and 7
                val ready = (u8(2) and 0x04) != 0
                val range = (u8(0) and 0x7f).takeIf { it in 1 until 0x7f }?.toDouble()
                val readyValue = when (readyBits) { 0b101 -> true; 0b011 -> false; else -> null }
                val readyText = when (readyValue) { true -> "Hazır"; false -> "Hazır değil"; null -> "Belirsiz ($readyBits)" }
                VehicleSnapshot(canLive = true, gear = if (ready) arrayOf("R", "N", "D", "—")[gearIndex] else "—",
                    rangeKm = range,
                    ready = readyValue,
                    readyStateText = readyText,
                    handbrake = ((u8(3) ushr 5) and 1) == 1,
                    source = "Android raw CAN · 0x713")
            }
            0x714L -> {
                if (data.size != 2) return null
                val value = u8(0)
                VehicleSnapshot(canLive = true, handbrake = value == 1, source = "Android raw CAN · 0x714")
            }
            else -> return null
        }.let { decoded ->
            val observedAt = Instant.now().toString()
            decoded.copy(
                timestamp = observedAt,
                batteryPercentSampleAt = decoded.batteryPercent?.let { observedAt }
            )
        }
        return if (mergePrevious) previous?.merge(patch) ?: patch else patch
    }
}

/** Assembles the VIN locally from the Topolino CAN broadcast fragments. */
internal class TopolinoVin {
    private val order = listOf("0x712", "0x710", "0x711")
    private val lengths = mapOf("0x712" to 3, "0x710" to 6, "0x711" to 8)
    private data class Piece(val text: String, val time: Long)
    private val pieces = mutableMapOf<String, Piece>()

    fun accept(id: String, hex: String, timeMs: Long): String? {
        val length = lengths[id] ?: return null
        val words = hex.split(' ')
        if (words.size != length || words.any { it.length != 2 }) return null
        val text = buildString {
            for (word in words) {
                val char = word.toIntOrNull(16)?.toChar() ?: return null
                if (char !in '0'..'9' && (char !in 'A'..'Z' || char in "IOQ")) return null
                append(char)
            }
        }
        pieces.entries.removeAll { (_, piece) -> kotlin.math.abs(timeMs - piece.time) > 5_000 }
        if (pieces[id]?.let { it.text != text } == true) pieces.clear()
        pieces[id] = Piece(text, timeMs)
        if (pieces.size != order.size) return null
        return order.joinToString("") { pieces.getValue(it).text }
    }

    fun reset() = pieces.clear()
}
