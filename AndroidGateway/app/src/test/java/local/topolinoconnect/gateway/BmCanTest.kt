package local.topolinoconnect.gateway

import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class BmCanTest {
    @Test fun fragmentAndDecode() {
        val lines = mutableListOf<String>()
        val stream = BmElmProtocol.Stream()
        var prompts = 0
        for (chunk in listOf("580CC016F", "1410291300\r59570146D14680000DE\r", ">")) {
            stream.accept(chunk.toByteArray(), lines::add) { prompts++ }
        }
        assertEquals(1, prompts)
        val pack = BmElmProtocol.frame(lines[0])!!
        assertEquals(41.0, TopolinoCanDecoder.decodeFrame(pack.identifier, pack.data, null)!!.batteryPercent!!, 0.001)
        assertTrue(BmCanAnalysis.describe(BmElmProtocol.frame(lines[1])!!)!!.contains("52.32 V"))
        assertNull(BmElmProtocol.frame("024 00 00 00 056 59 46"))
        assertNull(BmElmProtocol.frame("80000"))
        assertFalse(BmElmProtocol.accepted("ATCSM1", listOf("?")))
        assertFalse(BmElmProtocol.accepted("ATDPN", listOf("A6")))
        assertTrue(BmElmProtocol.busQuiet(null))
        assertTrue(BmElmProtocol.busQuiet("NO DATA"))
        assertFalse(BmElmProtocol.busQuiet("CAN ERROR"))
        assertFalse(BmElmProtocol.busQuiet("?"))
    }

    @Test fun bmRegenUsesRawPowerAndFreshMotionWithoutFillingGaps() {
        GatewayRuntime.resetCanInput()
        fun speed(ms: Long) = GatewayRuntime.acceptCanSample(
            JSONObject().put("source", "BM BLE · 0x581").put("speedKmh", 20), ms, ms)
        fun power(kw: Double, ms: Long) = GatewayRuntime.acceptCanSample(
            JSONObject().put("source", "BM BLE · 0x580").put("speedKmh", 20)
                .put("batteryPowerKw", kw).put("powerSampleFresh", true), ms, ms)
        speed(1_000)
        power(2.0, 1_000)
        power(-1.0, 2_000)
        assertEquals(1.0 / 3600, GatewayRuntime.sessionRegenCandidateKwh, 0.0000001)
        power(-1.0, 7_000)
        power(-1.0, 8_000)
        assertEquals(1.0 / 3600, GatewayRuntime.sessionRegenCandidateKwh, 0.0000001)
        assertEquals(2.0 / 3600, GatewayRuntime.sessionEnergyInKwh, 0.0000001)
        GatewayRuntime.pauseBmTiming()
        power(-1.0, 8_500)
        assertEquals(2.0 / 3600, GatewayRuntime.sessionEnergyInKwh, 0.0000001)
        GatewayRuntime.resetCanInput()
    }
    @Test fun averageIgnoresStopsAndMissingSpeed() {
        GatewayRuntime.resetCanInput()
        fun speed(value: Int, ms: Long, fresh: Boolean = true) = GatewayRuntime.acceptCanSample(
            JSONObject().put("source", "BM BLE · 0x581").put("speedKmh", value), ms, ms, fresh)
        speed(20, 1_000)
        speed(40, 2_000)
        assertEquals(30.0, GatewayRuntime.sessionAverageSpeedKmh!!, 0.001)
        speed(0, 3_000)
        speed(0, 18_000)
        speed(80, 19_000, false)
        speed(60, 20_000)
        assertEquals(30.0, GatewayRuntime.sessionAverageSpeedKmh!!, 0.001)
        speed(60, 21_000)
        assertEquals(45.0, GatewayRuntime.sessionAverageSpeedKmh!!, 0.001)
        GatewayRuntime.resetCanInput()
    }
}
