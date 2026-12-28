package local.topolinoconnect.gateway

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class TopolinoCanDecoderTest {
    @Test fun packFrameUsesMacLayoutAndVerifiedSocMarker() {
        val frame = bytes(0xD8, 0xFE, 0x58, 0x1B, 0, 78, 0x13, 0)
        val decoded = TopolinoCanDecoder.decodeFrame(0x580, frame, null)!!
        assertEquals(-29.6, decoded.currentA!!, 0.001)
        assertEquals(70.0, decoded.voltageV!!, 0.001)
        assertEquals(78.0, decoded.batteryPercent!!, 0.001)
        assertEquals("Android raw CAN · 0x580", decoded.source)

        val chargingLayout = bytes(0xD8, 0xFE, 0x58, 0x1B, 0, 0, 0x36, 0)
        assertNull(TopolinoCanDecoder.decodeFrame(0x580, chargingLayout, null)!!.batteryPercent)
        val unavailable = TopolinoCanDecoder.decodeFrame(0x580, bytes(0xFF, 0xFF, 0xFF, 0xFF, 0, 55, 0x13, 0), null)!!
        assertNull(unavailable.currentA)
        assertNull(unavailable.voltageV)
        assertFalse(unavailable.powerSampleFresh)
    }

    @Test fun odometerAndSpeedUnavailableSentinelsStayNull() {
        val decoded = TopolinoCanDecoder.decodeFrame(0x581, bytes(0, 0, 0, 0, 0xFF, 0xFF, 0xFF, 0xFF), null)!!
        assertNull(decoded.odometerKm)
        assertNull(decoded.speedKmh)
    }

    @Test fun chargeTimeKeepsRawValueButRejectsOutOfRangeMinuteCandidate() {
        val valid = TopolinoCanDecoder.decodeFrame(0x582, bytes(0x08, 0x07, 0, 0, 0, 0, 0, 0), null)!!
        assertEquals(1800, valid.chargeTimeRawDbc)
        assertEquals(30, valid.chargeMinutesRemaining)
        val unavailable = TopolinoCanDecoder.decodeFrame(0x582, bytes(0xFF, 0xFF, 0, 0, 0, 0, 0, 0), null)!!
        assertEquals(65535, unavailable.chargeTimeRawDbc)
        assertNull(unavailable.chargeMinutesRemaining)
    }

    @Test fun temperaturesUseSignedBytesAndExposeDbcRawWords() {
        val decoded = TopolinoCanDecoder.decodeFrame(0x594, bytes(0xFE, 0, 0, 0x80, 0, 0, 0, 0), null)!!
        assertEquals(-2.0, decoded.temperature1C!!, 0.001)
        assertEquals(-128.0, decoded.temperature2C!!, 0.001)
        assertEquals(0x00FE, decoded.temperature1DbcRaw)
        assertEquals(0x0080, decoded.temperature2DbcRaw)
    }

    @Test fun gearRequiresReadyBitAndRangeUsesMacSevenBitField() {
        val ready = TopolinoCanDecoder.decodeFrame(0x713, bytes(58, 1, 5, 0x20, 0, 0, 0), null)!!
        assertEquals("D", ready.gear)
        assertEquals(58.0, ready.rangeKm!!, 0.001)
        assertEquals(true, ready.ready)
        assertEquals(true, ready.handbrake)

        val unknown = TopolinoCanDecoder.decodeFrame(0x713, bytes(0xFF, 0, 2, 0, 0, 0, 0), null)!!
        assertEquals("—", unknown.gear)
        assertNull(unknown.rangeKm)
        assertNull(unknown.ready)
        assertTrue(unknown.readyStateText!!.startsWith("Belirsiz"))
    }

    @Test fun unknownIdentifiersAndWrongDlcAreNotDecoded() {
        assertNull(TopolinoCanDecoder.decodeFrame(0x123, bytes(1, 2, 3, 4, 5, 6, 7, 8), null))
        assertNull(TopolinoCanDecoder.decodeFrame(0x580, bytes(1, 2, 3, 4, 5, 6, 0x13, 8), null, extended = true))
        assertNull(TopolinoCanDecoder.decodeFrame(0x580, bytes(1, 2, 3), null))
        val parking = TopolinoCanDecoder.decodeFrame(0x714, bytes(1, 0), null)!!
        assertTrue(parking.handbrake!!)
        val unset = TopolinoCanDecoder.decodeFrame(0x714, bytes(2, 0), null)!!
        assertFalse(unset.handbrake!!)
    }

    private fun bytes(vararg values: Int) = ByteArray(values.size) { values[it].toByte() }
}
