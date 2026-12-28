package local.topolinoconnect.gateway

internal class GaugeSignals {
    data class Reading(val power: Double?, val brake: Boolean?, val ready: Boolean?)

    private data class Sample<T>(val value: T, val at: Long) {
        fun fresh(now: Long, maxAge: Long): T? = value.takeIf { now - at in 0..maxAge }
    }

    private var power: Sample<Double>? = null
    private var dedicatedBrake: Sample<Boolean>? = null
    private var driveBrake: Sample<Boolean>? = null
    private var ready: Sample<Boolean?>? = null

    @Synchronized
    fun accept(id: Long, patch: VehicleSnapshot, elapsed: Long) {
        when (id) {
            0x580L -> if (patch.powerSampleFresh == true) {
                patch.batteryPowerKw?.takeIf { it.isFinite() }?.let { power = Sample(it, elapsed) }
            }
            0x713L -> {
                ready = Sample(patch.ready, elapsed)
                patch.handbrake?.let { driveBrake = Sample(it, elapsed) }
            }
            0x714L -> patch.handbrake?.let { dedicatedBrake = Sample(it, elapsed) }
        }
    }

    @Synchronized
    fun read(now: Long): Reading = Reading(
        power?.fresh(now, 5_000),
        dedicatedBrake?.fresh(now, 5_000) ?: driveBrake?.fresh(now, 5_000),
        ready?.fresh(now, 3_000)
    )

    @Synchronized
    fun clear() {
        power = null
        dedicatedBrake = null
        driveBrake = null
        ready = null
    }
}
