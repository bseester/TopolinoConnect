package local.topolinoconnect.gateway

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class TopolinoVinTest {
    @Test fun assembleOutOfOrderAndRejectOldOrInvalidFragments() {
        val decoder = TopolinoVin()
        assertNull(decoder.accept("0x710", "31 32 33 34 35 36", 0))
        assertNull(decoder.accept("0x712", "56 59 46", 0))
        assertNull(decoder.accept("0x711", "31 32 33 34 35 36 37 38", 6_000))
        assertNull(decoder.accept("0x712", "56 59 49", 6_001))
        assertNull(decoder.accept("0x710", "31 32 33 34 35 36", 6_002))
        assertEquals("VYF12345612345678", decoder.accept("0x712", "56 59 46", 6_003))
    }

    @Test fun runtimeClearsVinOnSourceReset() {
        GatewayRuntime.resetCanInput()
        fun frame(id: String, data: String) = JSONObject()
            .put("id", id).put("data", data).put("timestamp", "2026-01-01T12:00:00Z") to false
        GatewayRuntime.addCanFrames(listOf(
            frame("0x712", "56 59 46"),
            frame("0x710", "31 32 33 34 35 36"),
            frame("0x711", "31 32 33 34 35 36 37 38")))
        assertEquals("VYF12345612345678", GatewayRuntime.vehicleVin)
        GatewayRuntime.resetCanInput()
        assertNull(GatewayRuntime.vehicleVin)
    }
}
