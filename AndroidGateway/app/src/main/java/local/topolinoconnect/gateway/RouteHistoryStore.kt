package local.topolinoconnect.gateway

import android.content.Context
import android.location.Location
import android.util.AtomicFile
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.time.Instant
import java.util.UUID
import kotlin.math.max

data class RoutePoint(
    val timestamp: String,
    val latitude: Double,
    val longitude: Double,
    val horizontalAccuracyMeters: Double,
    val speedMetersPerSecond: Double
) {
    fun toJson() = JSONObject()
        .put("timestamp", timestamp)
        .put("latitude", latitude)
        .put("longitude", longitude)
        .put("horizontalAccuracyMeters", horizontalAccuracyMeters)
        .put("speedMetersPerSecond", speedMetersPerSecond)

    companion object {
        fun fromJson(json: JSONObject) = RoutePoint(
            timestamp = json.optString("timestamp"),
            latitude = json.optDouble("latitude", Double.NaN),
            longitude = json.optDouble("longitude", Double.NaN),
            horizontalAccuracyMeters = json.optDouble("horizontalAccuracyMeters", json.optDouble("accuracyMeters", 999.0)),
            speedMetersPerSecond = json.optDouble("speedMetersPerSecond", 0.0)
        )
    }
}

private fun JSONObject.putNullable(key: String, value: Double?): JSONObject = put(key, value ?: JSONObject.NULL)
private fun JSONObject.nullableDouble(key: String): Double? =
    if (!has(key) || isNull(key)) null else optDouble(key).takeIf(Double::isFinite)

data class SavedVehicleRoute(
    val id: String,
    val startedAt: String,
    val endedAt: String?,
    val endReason: String?,
    val points: List<RoutePoint>,
    val startOdometerKm: Double?,
    val endOdometerKm: Double?,
    val startBatteryPercent: Double?,
    val endBatteryPercent: Double?,
    val startEstimatedRangeKm: Double?,
    val endEstimatedRangeKm: Double?
) {
    fun toJson(): JSONObject = JSONObject()
        .put("id", id)
        .put("startedAt", startedAt)
        .put("endedAt", endedAt ?: JSONObject.NULL)
        .put("endReason", endReason ?: JSONObject.NULL)
        .put("points", JSONArray().also { array -> points.forEach { array.put(it.toJson()) } })
        .putNullable("startOdometerKm", startOdometerKm)
        .putNullable("endOdometerKm", endOdometerKm)
        .putNullable("startBatteryPercent", startBatteryPercent)
        .putNullable("endBatteryPercent", endBatteryPercent)
        .putNullable("startEstimatedRangeKm", startEstimatedRangeKm)
        .putNullable("endEstimatedRangeKm", endEstimatedRangeKm)

    companion object {
        fun fromJson(json: JSONObject): SavedVehicleRoute? {
            val id = json.optString("id").takeIf(String::isNotBlank) ?: return null
            val startedAt = json.optString("startedAt").takeIf(String::isNotBlank) ?: return null
            val points = json.optJSONArray("points")?.let { array ->
                (0 until array.length()).mapNotNull { array.optJSONObject(it)?.let(RoutePoint::fromJson) }
            }.orEmpty()
            return SavedVehicleRoute(
                id, startedAt,
                json.optString("endedAt").takeUnless { it.isBlank() || it == "null" },
                json.optString("endReason").takeUnless { it.isBlank() || it == "null" },
                points,
                json.nullableDouble("startOdometerKm"), json.nullableDouble("endOdometerKm"),
                json.nullableDouble("startBatteryPercent"), json.nullableDouble("endBatteryPercent"),
                json.nullableDouble("startEstimatedRangeKm"), json.nullableDouble("endEstimatedRangeKm")
            )
        }
    }
}

data class RouteHistorySnapshot(
    val trips: List<SavedVehicleRoute>,
    val lastParkedLocation: RoutePoint?,
    val lastParkedAt: String?,
    val deletedTripIds: List<String> = emptyList()
) {
    fun toJson(): JSONObject = JSONObject()
        .put("trips", JSONArray().also { array -> trips.forEach { array.put(it.toJson()) } })
        .put("lastParkedLocation", lastParkedLocation?.toJson() ?: JSONObject.NULL)
        .put("lastParkedAt", lastParkedAt ?: JSONObject.NULL)
        .put("deletedTripIDs", JSONArray().also { array -> deletedTripIds.forEach(array::put) })

    companion object {
        fun fromJson(json: JSONObject) = RouteHistorySnapshot(
            trips = json.optJSONArray("trips")?.let { array ->
                (0 until array.length()).mapNotNull { array.optJSONObject(it)?.let(SavedVehicleRoute::fromJson) }
            }.orEmpty(),
            lastParkedLocation = json.optJSONObject("lastParkedLocation")?.let(RoutePoint::fromJson),
            lastParkedAt = json.optString("lastParkedAt").takeUnless { it.isBlank() || it == "null" },
            deletedTripIds = json.optJSONArray("deletedTripIDs")?.let { array ->
                (0 until array.length()).mapNotNull { array.optString(it).takeIf(String::isNotBlank) }
            }.orEmpty()
        )
    }
}

/** Opt-in, app-private GPS history shared with iOS through the authenticated relay. */
object RouteHistoryStore {
    private val lock = Any()
    @Volatile var trackingStatus: String = "Rota kaydı kapalı"
        private set

    fun setTrackingStatus(value: String) { trackingStatus = value }
    private var initialized = false
    private var trips = mutableListOf<SavedVehicleRoute>()
    private val deletedTripIds = mutableSetOf<String>()
    private var lastParkedLocation: RoutePoint? = null
    private var lastParkedAt: String? = null
    private var activeRouteId: String? = null
    private var lastMovementAtMs = 0L
    private var lastPersistAtMs = 0L
    private var chargingParkRecorded = false
    private var awaitingParkConfirmation = false
    private var motionAnchorPoint: RoutePoint? = null
    private var motionAnchorAtMs = 0L

    fun initialize(context: Context) {
        synchronized(lock) {
            if (initialized) return
            initialized = true
            val atomic = AtomicFile(routeFile(context))
            runCatching {
                val json = JSONObject(atomic.openRead().bufferedReader().use { it.readText() })
                val saved = RouteHistorySnapshot.fromJson(json)
                trips = saved.trips.sortedByDescending { it.startedAt }.take(MAX_SAVED_TRIPS).toMutableList()
                deletedTripIds.addAll(saved.deletedTripIds)
                trips.removeAll { it.id in deletedTripIds }
                lastParkedLocation = saved.lastParkedLocation
                lastParkedAt = saved.lastParkedAt
            }
            // An active trip from a process killed by Android cannot be joined
            // safely to the next drive. Close it at its last confirmed point.
            trips.indexOfFirst { it.endedAt == null }.takeIf { it >= 0 }?.let { index ->
                val route = trips[index]
                trips[index] = route.copy(
                    endedAt = route.points.lastOrNull()?.timestamp ?: route.startedAt,
                    endReason = "Uygulama bağlantısı kesildi"
                )
                persistLocked(context)
            }
        }
    }

    fun snapshot(context: Context): RouteHistorySnapshot {
        initialize(context)
        return synchronized(lock) { RouteHistorySnapshot(trips.toList(), lastParkedLocation, lastParkedAt, deletedTripIds.toList()) }
    }

    fun acceptLocation(context: Context, location: Location) {
        initialize(context)
        if (!location.latitude.isFinite() || !location.longitude.isFinite() ||
            location.latitude !in -90.0..90.0 || location.longitude !in -180.0..180.0 ||
            !location.hasAccuracy()) return

        val now = System.currentTimeMillis()
        val locationAgeMs = now - location.time
        if (location.time <= 0L || locationAgeMs !in -5_000L..MAX_LOCATION_AGE_MS) return
        if (location.accuracy > MAX_ACCURACY_METERS) {
            trackingStatus = "Konum doğruluğu düşük · hassas konumu aç"
            return
        }
        val point = RoutePoint(
            timestamp = Instant.ofEpochMilli(location.time.takeIf { it > 0 } ?: now).toString(),
            latitude = location.latitude,
            longitude = location.longitude,
            horizontalAccuracyMeters = location.accuracy.toDouble(),
            speedMetersPerSecond = if (location.hasSpeed()) max(0.0, location.speed.toDouble()) else 0.0
        )
        val can = GatewayRuntime.vehicleSnapshot?.takeIf {
            it.source.startsWith("BM BLE") && GatewayRuntime.hasFreshTelemetry()
        }
        val canSpeedFresh = GatewayRuntime.speedFrameAtMs > 0 && now - GatewayRuntime.speedFrameAtMs in 0..SPEED_FRESH_MS
        val canSpeed = if (canSpeedFresh) can?.speedKmh ?: 0.0 else 0.0

        synchronized(lock) {
            val reportedMoving = point.speedMetersPerSecond >= MIN_GPS_SPEED_MPS || canSpeed >= MIN_CAN_SPEED_KMH
            val anchor = motionAnchorPoint
            val anchorElapsed = now - motionAnchorAtMs
            val displacementMoving = anchor != null && anchorElapsed in MIN_MOTION_SAMPLE_MS..MAX_MOTION_SAMPLE_MS &&
                distanceMeters(anchor.latitude, anchor.longitude, point.latitude, point.longitude) >=
                    max(MIN_MOTION_DISTANCE_METERS, anchor.horizontalAccuracyMeters + point.horizontalAccuracyMeters)
            if (reportedMoving || displacementMoving || anchor == null || anchorElapsed > MAX_MOTION_SAMPLE_MS) {
                motionAnchorPoint = point
                motionAnchorAtMs = now
            }
            val charging = can?.charging == true && canSpeed < MIN_CAN_SPEED_KMH
            if (!charging) chargingParkRecorded = false
            val moving = !charging && if (canSpeedFresh && can?.speedKmh != null) {
                canSpeed >= MIN_CAN_SPEED_KMH
            } else reportedMoving || displacementMoving
            val parked = !moving && (charging ||
                (canSpeedFresh && can?.speedKmh == 0.0 && can.ready == false && can.handbrake == true))
            if (moving) awaitingParkConfirmation = false
            val activeIndex = activeRouteId?.let { id -> trips.indexOfFirst { it.id == id }.takeIf { it >= 0 } }
            if (activeIndex == null) {
                if (parked && (awaitingParkConfirmation || (charging && !chargingParkRecorded))) {
                    awaitingParkConfirmation = false
                    chargingParkRecorded = charging
                    lastParkedLocation = point.copy(speedMetersPerSecond = 0.0)
                    lastParkedAt = point.timestamp
                    trackingStatus = "Son park konumu kaydedildi · BM+"
                    persistLocked(context)
                    return
                }
                if (moving) {
                    val route = SavedVehicleRoute(
                        id = UUID.randomUUID().toString(), startedAt = point.timestamp,
                        endedAt = null, endReason = null, points = listOf(point),
                        startOdometerKm = can?.odometerKm, endOdometerKm = can?.odometerKm,
                        startBatteryPercent = can?.batteryPercent, endBatteryPercent = can?.batteryPercent,
                        startEstimatedRangeKm = can?.rangeKm, endEstimatedRangeKm = can?.rangeKm
                    )
                    trips.add(0, route)
                    activeRouteId = route.id
                    lastMovementAtMs = now
                    trackingStatus = "Rota kaydediliyor · GPS açık"
                    persistLocked(context)
                } else {
                    trackingStatus = "Konum açık · araç hareketi bekleniyor"
                }
                return
            }

            val route = trips[activeIndex]
            val previous = route.points.lastOrNull()
            val movedMeters = previous?.let { distanceMeters(it.latitude, it.longitude, point.latitude, point.longitude) } ?: Double.MAX_VALUE
            val elapsedMs = previous?.let { timestampMillis(point.timestamp) - timestampMillis(it.timestamp) } ?: Long.MAX_VALUE
            val shouldAppend = previous == null || (elapsedMs >= MIN_POINT_INTERVAL_MS && movedMeters >= MIN_POINT_DISTANCE_METERS) || elapsedMs >= MAX_POINT_INTERVAL_MS
            val points = if (shouldAppend && route.points.size < MAX_POINTS_PER_TRIP) route.points + point else route.points
            if (moving) lastMovementAtMs = now
            val updated = route.copy(
                points = points,
                startOdometerKm = route.startOdometerKm ?: can?.odometerKm?.takeIf { moving },
                startBatteryPercent = route.startBatteryPercent ?: can?.batteryPercent?.takeIf { moving },
                endOdometerKm = can?.odometerKm ?: route.endOdometerKm,
                endBatteryPercent = can?.batteryPercent ?: route.endBatteryPercent,
                endEstimatedRangeKm = can?.rangeKm ?: route.endEstimatedRangeKm
            )
            trips[activeIndex] = updated

            if (charging || (!moving && now - lastMovementAtMs >= STOP_TRIP_AFTER_IDLE_MS)) {
                chargingParkRecorded = charging
                awaitingParkConfirmation = !parked
                finishActiveLocked(context, "Sürüş tamamlandı", point.timestamp,
                    point.copy(speedMetersPerSecond = 0.0).takeIf { parked })
                return
            }
            if (shouldAppend || now - lastPersistAtMs >= PERSIST_INTERVAL_MS) persistLocked(context)
        }
    }

    fun finishActive(context: Context, reason: String) {
        initialize(context)
        synchronized(lock) { finishActiveLocked(context, reason, Instant.now().toString()) }
    }

    fun delete(context: Context, id: String) {
        initialize(context)
        synchronized(lock) {
            deletedTripIds.add(id)
            trips.removeAll { it.id == id }
            if (activeRouteId == id) activeRouteId = null
            persistLocked(context)
        }
    }

    fun mergeRemote(context: Context, remote: RouteHistorySnapshot) {
        initialize(context)
        synchronized(lock) {
            deletedTripIds.addAll(remote.deletedTripIds)
            val merged = (remote.trips + trips).groupBy { it.id }.values.map { copies ->
                copies.maxWithOrNull(compareBy<SavedVehicleRoute> { it.points.size }.thenBy { it.endedAt != null })!!
            }.filterNot { it.id in deletedTripIds }.sortedByDescending { it.startedAt }.take(MAX_SAVED_TRIPS)
            trips = merged.toMutableList()
            if (remote.lastParkedAt != null && (lastParkedAt == null || remote.lastParkedAt > lastParkedAt!!)) {
                lastParkedAt = remote.lastParkedAt
                lastParkedLocation = remote.lastParkedLocation
            }
            persistLocked(context, scheduleSync = false)
        }
    }

    private fun finishActiveLocked(context: Context, reason: String, endedAt: String, parkPoint: RoutePoint? = null) {
        val id = activeRouteId ?: return
        val index = trips.indexOfFirst { it.id == id }
        if (index >= 0) {
            val route = trips[index]
            trips[index] = route.copy(endedAt = endedAt, endReason = reason)
            parkPoint?.let { lastParkedLocation = it; lastParkedAt = it.timestamp }
        }
        activeRouteId = null
        trackingStatus = "Rota kaydedildi"
        persistLocked(context)
    }

    private fun persistLocked(context: Context, scheduleSync: Boolean = true) {
        lastPersistAtMs = System.currentTimeMillis()
        val snapshot = RouteHistorySnapshot(trips.toList(), lastParkedLocation, lastParkedAt, deletedTripIds.toList()).toJson().toString()
        val atomic = AtomicFile(routeFile(context))
        var stream: java.io.FileOutputStream? = null
        try {
            val output = atomic.startWrite()
            stream = output
            output.write(snapshot.toByteArray(Charsets.UTF_8))
            atomic.finishWrite(output)
            stream = null
        } catch (_: Exception) {
            runCatching { atomic.failWrite(stream) }
        }
        if (scheduleSync) AndroidRelayClient.queueRouteSync(context)
    }

    private fun routeFile(context: Context) = File(context.filesDir, "vehicle_routes.json")

    private fun timestampMillis(value: String): Long = runCatching { Instant.parse(value).toEpochMilli() }.getOrDefault(0L)

    private fun distanceMeters(lat1: Double, lon1: Double, lat2: Double, lon2: Double): Double {
        val out = FloatArray(1)
        Location.distanceBetween(lat1, lon1, lat2, lon2, out)
        return out[0].toDouble()
    }

    private const val MAX_SAVED_TRIPS = 100
    private const val MAX_POINTS_PER_TRIP = 2_500
    private const val MAX_ACCURACY_METERS = 150f
    private const val MAX_LOCATION_AGE_MS = 120_000L
    private const val MIN_GPS_SPEED_MPS = 1.7
    private const val MIN_CAN_SPEED_KMH = 5.0
    private const val MIN_MOTION_DISTANCE_METERS = 20.0
    private const val MIN_MOTION_SAMPLE_MS = 1_500L
    private const val MAX_MOTION_SAMPLE_MS = 30_000L
    private const val SPEED_FRESH_MS = 5_000L
    private const val MIN_POINT_INTERVAL_MS = 4_000L
    private const val MAX_POINT_INTERVAL_MS = 20_000L
    private const val MIN_POINT_DISTANCE_METERS = 8.0
    private const val STOP_TRIP_AFTER_IDLE_MS = 5 * 60_000L
    private const val PERSIST_INTERVAL_MS = 30_000L
}
