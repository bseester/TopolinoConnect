package local.topolinoconnect.gateway

import android.app.Activity
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Path
import android.os.Bundle
import android.view.View
import android.view.ViewGroup
import android.widget.Button
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import java.time.Duration
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import kotlin.math.roundToInt

/** Local route history. The screen does not request or display location until tracking is enabled. */
class RouteHistoryActivity : Activity() {
    private lateinit var list: LinearLayout
    private val dateFormat = DateTimeFormatter.ofPattern("d MMM yyyy · HH:mm").withZone(ZoneId.systemDefault())

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(16), dp(18), dp(16), dp(28))
            setBackgroundColor(0xFF090F20.toInt())
        }
        setContentView(ScrollView(this).apply { addView(root) })
        root.addView(text("SÜRÜŞLER VE ROTALAR", 22, true))
        root.addView(text("Kayıt: ${RouteHistoryStore.trackingStatus}", 14, true))
        root.addView(text("iOS eşitleme: ${GatewayRuntime.routeSyncStatus}", 13, false))
        root.addView(text("Rota kaydı açıkken hareket GPS’ten izlenir. CAN verisi varsa batarya ve menzil bilgisi de eklenir.", 13, false))
        root.addView(Button(this).apply {
            setText(R.string.route_sync_now)
            isAllCaps = false
            setOnClickListener {
                AndroidRelayClient.queueRouteSync(this@RouteHistoryActivity)
                render()
            }
        })
        list = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        root.addView(list)
        render()
    }

    private fun render() {
        if (!::list.isInitialized) return
        list.removeAllViews()
        val snapshot = RouteHistoryStore.snapshot(this)
        if (snapshot.trips.isEmpty()) {
            list.addView(text("Henüz rota yok. Ana ekrandan “Sürüş rotalarını kaydet” seçeneğini aç ve konum iznini ver. GPS hareket algılayınca kayıt başlar.", 15, false))
            return
        }
        snapshot.trips.forEach { trip ->
            val card = LinearLayout(this).apply {
                orientation = LinearLayout.VERTICAL
                setPadding(dp(14), dp(12), dp(14), dp(12))
                background = android.graphics.drawable.GradientDrawable().apply {
                    setColor(0xFF121D34.toInt())
                    cornerRadius = dp(16).toFloat()
                    setStroke(dp(1), 0xFF202E49.toInt())
                }
            }
            val startTime = parseTime(trip.startedAt)
            val endTime = parseTime(trip.endedAt ?: trip.points.lastOrNull()?.timestamp ?: trip.startedAt)
            card.addView(text(dateFormat.format(startTime), 16, true))
            card.addView(RoutePathView(trip.points))
            val distance = routeDistanceKm(trip.points)
            val duration = Duration.between(startTime, endTime).toMinutes().coerceAtLeast(0)
            card.addView(text("${distance.formatOne()} km  ·  ${duration} dk${if (trip.endedAt == null) "  ·  DEVAM EDİYOR" else ""}", 14, true))
            card.addView(text("Batarya ${trip.startBatteryPercent?.roundToInt()?.let { "$it%" } ?: "—"} → ${trip.endBatteryPercent?.roundToInt()?.let { "$it%" } ?: "—"}     Menzil ${trip.startEstimatedRangeKm?.roundToInt()?.let { "$it km" } ?: "—"} → ${trip.endEstimatedRangeKm?.roundToInt()?.let { "$it km" } ?: "—"}", 12, false))
            val actions = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
            actions.addView(Button(this@RouteHistoryActivity).apply {
                setText(R.string.route_open_map)
                isAllCaps = false
                isEnabled = trip.points.size >= 2
                setOnClickListener { openMap(trip.points) }
            }, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
            actions.addView(Button(this@RouteHistoryActivity).apply {
                setText(R.string.route_delete)
                isAllCaps = false
                setOnClickListener { RouteHistoryStore.delete(this@RouteHistoryActivity, trip.id); render() }
            }, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
            card.addView(actions)
            val params = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT)
            params.topMargin = dp(10)
            list.addView(card, params)
        }
    }

    private fun openMap(points: List<RoutePoint>) {
        val first = points.first()
        val last = points.last()
        val waypoints = if (points.size > 2) (1..8).mapNotNull { index ->
            val pointIndex = index * (points.lastIndex) / 9
            points.getOrNull(pointIndex)?.let { "${it.latitude},${it.longitude}" }
        }.joinToString("|") else ""
        val uri = android.net.Uri.parse("https://www.google.com/maps/dir/").buildUpon()
            .appendQueryParameter("api", "1")
            .appendQueryParameter("origin", "${first.latitude},${first.longitude}")
            .appendQueryParameter("destination", "${last.latitude},${last.longitude}")
            .appendQueryParameter("waypoints", waypoints)
            .appendQueryParameter("travelmode", "driving")
            .build()
        runCatching { startActivity(android.content.Intent(android.content.Intent.ACTION_VIEW, uri)) }
    }

    private fun parseTime(value: String) = runCatching { Instant.parse(value) }.getOrElse { Instant.now() }
    private fun routeDistanceKm(points: List<RoutePoint>): Double = points.zipWithNext().sumOf { (a, b) ->
        val out = FloatArray(1)
        android.location.Location.distanceBetween(a.latitude, a.longitude, b.latitude, b.longitude, out)
        out[0].toDouble()
    } / 1000.0
    private fun Double.formatOne() = String.format(java.util.Locale.getDefault(), "%.1f", this)
    private fun text(value: String, size: Int, bold: Boolean) = TextView(this).apply {
        text = value
        textSize = size.toFloat()
        setTextColor(if (bold) 0xFFF1F5F8.toInt() else 0xFFB3C0D2.toInt())
        if (bold) setTypeface(typeface, android.graphics.Typeface.BOLD)
        setPadding(0, dp(5), 0, dp(5))
    }
    private fun dp(value: Int) = (value * resources.displayMetrics.density).toInt()

    private inner class RoutePathView(private val points: List<RoutePoint>) : View(this@RouteHistoryActivity) {
        private val line = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = 0xFF49D7C5.toInt()
            style = Paint.Style.STROKE
            strokeWidth = dp(3).toFloat()
            strokeCap = Paint.Cap.ROUND
            strokeJoin = Paint.Join.ROUND
        }
        private val backgroundPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = 0xFF0B1427.toInt() }
        private val path = Path()

        override fun onDraw(canvas: Canvas) {
            super.onDraw(canvas)
            canvas.drawRoundRect(0f, 0f, width.toFloat(), height.toFloat(), dp(12).toFloat(), dp(12).toFloat(), backgroundPaint)
            if (points.size < 2) return
            val minLat = points.minOf { it.latitude }; val maxLat = points.maxOf { it.latitude }
            val minLon = points.minOf { it.longitude }; val maxLon = points.maxOf { it.longitude }
            val latSpan = (maxLat - minLat).coerceAtLeast(0.00001)
            val lonSpan = (maxLon - minLon).coerceAtLeast(0.00001)
            val pad = dp(15).toFloat()
            path.rewind()
            points.forEachIndexed { index, point ->
                val x = pad + ((point.longitude - minLon) / lonSpan).toFloat() * (width - pad * 2)
                val y = height - pad - ((point.latitude - minLat) / latSpan).toFloat() * (height - pad * 2)
                if (index == 0) path.moveTo(x, y) else path.lineTo(x, y)
            }
            canvas.drawPath(path, line)
        }
        override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
            setMeasuredDimension(MeasureSpec.getSize(widthMeasureSpec), dp(116))
        }
    }
}
