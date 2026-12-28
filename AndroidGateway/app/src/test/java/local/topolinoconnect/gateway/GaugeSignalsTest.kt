package local.topolinoconnect.gateway

import org.junit.Assert.*
import org.junit.Test

class GaugeSignalsTest {
    @Test fun busyBusAndInvalidMeasurementsKeepLastValidPowerUntilItExpires() {
        val signals = GaugeSignals()
        signals.accept(0x580, VehicleSnapshot(batteryPowerKw = -3.5, powerSampleFresh = true), 100)
        repeat(150) { signals.accept(0x581, VehicleSnapshot(speedKmh = 10.0), 200L + it) }
        signals.accept(0x580, VehicleSnapshot(powerSampleFresh = false), 400)
        assertEquals(-3.5, signals.read(401).power)
        assertNull(signals.read(5101).power)
        signals.accept(0x580, VehicleSnapshot(batteryPowerKw = 0.0, powerSampleFresh = true), 5200)
        assertEquals(0.0, signals.read(5200).power)
    }

    @Test fun brakePrefersDedicatedFrameAndClearsImmediatelyOnReleaseOrDisconnect() {
        val signals = GaugeSignals()
        fun brake(byte: Byte) = requireNotNull(TopolinoCanDecoder.decodeFrame(0x714, byteArrayOf(byte, 0), null))
        signals.accept(0x714, brake(1), 100)
        signals.accept(0x713, VehicleSnapshot(handbrake = false), 200)
        assertEquals(true, signals.read(301).brake)
        signals.accept(0x714, brake(0), 400)
        signals.accept(0x713, VehicleSnapshot(handbrake = true), 500)
        assertEquals(false, signals.read(501).brake)
        assertEquals(true, signals.read(5401).brake)
        signals.clear()
        assertNull(signals.read(5402).brake)
    }
}
