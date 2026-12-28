package local.topolinoconnect.gateway

import org.junit.Assert.*
import org.junit.Test

class Audit0421Test {
    private val charging = VehicleSnapshot(canLive = true, charging = true,
        chargeMinutesRemaining = 74, chargeTimeRawDbc = 4440, chargePowerKw = 1.3, source = "BM BLE")

    @Test fun stopClearsMinutesAndPower() {
        val stopped = charging.merge(charging.copy(charging = false, chargeMinutesRemaining = null,
            chargePowerKw = null, chargeTimeRawDbc = null))
        assertNull(stopped.chargeMinutesRemaining)
        assertNull(stopped.chargePowerKw)
    }

    @Test fun invalidTimeClearsEarlierDuration() {
        val unavailable = TopolinoCanDecoder.decodeFrame(0x582,
            byteArrayOf(-1, -1, 0, 0, 0, 0, 0, 0), charging)!!
        assertNull(charging.merge(unavailable).chargeMinutesRemaining)
    }

    @Test fun idleCountdownMustNotLeakIntoNextCharge() {
        val idle = VehicleSnapshot(canLive = true, charging = false, source = "BM BLE")
        val timer = TopolinoCanDecoder.decodeFrame(0x582,
            ByteArray(8), idle)!!
        val pack = TopolinoCanDecoder.decodeFrame(0x580,
            byteArrayOf(100, 0, -120, 19, 0, 0, 0x36, 0), idle)!!
        assertEquals(true, pack.charging)
        assertNull(idle.merge(timer).merge(pack).chargeMinutesRemaining)
    }

    @Test fun incompleteTwoByteFramesStayUndecoded() {
        for (id in listOf(0x580L, 0x581L, 0x582L, 0x593L, 0x594L, 0x713L)) {
            assertNull(TopolinoCanDecoder.decodeFrame(id, ByteArray(2), charging))
        }
    }

    @Test fun gatewayMustNotTreatCachedSocAsFreshOnAnotherFrame() {
        val before = charging.copy(batteryPercent = 15.0)
        val decoded = TopolinoCanDecoder.decodeFrame(0x593, ByteArray(8), before, mergePrevious = false)!!
        // GatewayService currently derives trustedBatteryPercent from this field.
        assertNull(decoded.batteryPercent)
    }

    @Test fun gatewayMustNotTreatUnavailableSpeedAsFresh() {
        val before = charging.copy(speedKmh = 30.0)
        val bytes = ByteArray(8).also { it[7] = -1 }
        val decoded = TopolinoCanDecoder.decodeFrame(0x581, bytes, before, mergePrevious = false)!!
        // GatewayService currently derives speedSampleFresh from this field.
        assertNull(decoded.speedKmh)
    }

    @Test fun routeSnapshotRoundTripsTombstonesAndPark() {
        val stamp = "2026-11-17T08:00:00Z"
        val park = RoutePoint(stamp, 41.0, 29.0, 5.0, 0.0)
        val snapshot = RouteHistorySnapshot(emptyList(), park, stamp, listOf("deleted"))
        assertEquals(snapshot, RouteHistorySnapshot.fromJson(snapshot.toJson()))
    }
}
