package local.topolinoconnect.gateway

import android.Manifest
import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.net.Uri
import android.widget.Toast
import android.annotation.SuppressLint
import android.content.pm.ActivityInfo
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.Gravity
import android.view.View
import android.view.WindowManager
import android.widget.FrameLayout
import android.widget.TextView
import android.webkit.WebView
import android.webkit.WebViewClient
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import org.json.JSONObject
import org.json.JSONArray
import android.os.SystemClock

/** Immersive landscape view of the live electric instrument cluster. */
class TopolinoGaugeActivity : Activity() {
    private lateinit var dashboard: WebView
    private var pageReady = false
    private val panelUrl = "https://appassets.androidplatform.net/topolino_cluster.html"
    private val tilePath = Regex("/16/[0-9]+/[0-9]+[.]png")
    private val locationManager by lazy { getSystemService(LocationManager::class.java) }
    private var position: Location? = null
    private var pendingMap = false
    private var vehicleRunning = false
    private val locationListener = LocationListener { location ->
        if (location.isUsable() && location.time >= (position?.time ?: 0)) {
            position = location
            if (pendingMap) openMap()
        }
    }
    private val handler = Handler(Looper.getMainLooper())
    private val refresh = object : Runnable {
        override fun run() {
            if (pageReady) renderCluster()
            handler.postDelayed(this, 100)
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_LANDSCAPE
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        enterImmersiveMode()

        val root = FrameLayout(this).apply { setBackgroundColor(0xFF05080C.toInt()) }
        dashboard = WebView(this).apply {
            setBackgroundColor(0xFF050607.toInt())
            @SuppressLint("SetJavaScriptEnabled")
            settings.javaScriptEnabled = true
            settings.allowFileAccess = false
            settings.allowContentAccess = false
            settings.userAgentString = "TopolinoGateway-Android/0.4.31"
            webViewClient = object : WebViewClient() {
                override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean = true

                override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse? {
                    val url = request.url
                    if (request.isForMainFrame && url.toString() == panelUrl) {
                        return WebResourceResponse("text/html", "UTF-8", assets.open("topolino_cluster.html"))
                    }
                    val tile = !request.isForMainFrame && url.scheme == "https" &&
                        url.host == "tile.openstreetmap.org" && url.path?.matches(tilePath) == true
                    return if (tile) null else WebResourceResponse("text/plain", "UTF-8", null)
                }

                override fun onPageFinished(view: WebView, url: String) {
                    if (url != panelUrl) return
                    pageReady = true
                    renderCluster()
                }
            }
            loadUrl(panelUrl)
        }
        root.addView(dashboard, FrameLayout.LayoutParams(FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.MATCH_PARENT))

        val close = TextView(this).apply {
            text = "×"
            textSize = 30f
            setTextColor(Color.WHITE)
            gravity = Gravity.CENTER
            typeface = Typeface.DEFAULT
            background = GradientDrawable().apply {
                shape = GradientDrawable.OVAL
                setColor(0xAA18222B.toInt())
                setStroke(1, 0x667B8A92)
            }
            contentDescription = "Tam ekran göstergeden çık"
            setOnClickListener { finish() }
        }
        val closeParams = FrameLayout.LayoutParams(dp(46), dp(46), Gravity.TOP or Gravity.END).apply {
            topMargin = dp(14); marginEnd = dp(18)
        }
        root.addView(close, closeParams)
        val map = TextView(this).apply {
            text = "⌖"
            contentDescription = "Haritayı aç"
            textSize = 24f
            setTextColor(Color.WHITE)
            gravity = Gravity.CENTER
            background = GradientDrawable().apply {
                cornerRadius = dp(14).toFloat()
                setColor(0xDD18222B.toInt())
            }
            setOnClickListener { openMap() }
        }
        root.addView(map, FrameLayout.LayoutParams(dp(46), dp(46), Gravity.TOP or Gravity.START).apply {
            topMargin = dp(14)
            marginStart = dp(18)
        })
        setContentView(root)

    }

    private fun enterImmersiveMode() {
        @Suppress("DEPRECATION")
        window.decorView.systemUiVisibility = (View.SYSTEM_UI_FLAG_FULLSCREEN
            or View.SYSTEM_UI_FLAG_HIDE_NAVIGATION
            or View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY
            or View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN
            or View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION
            or View.SYSTEM_UI_FLAG_LAYOUT_STABLE)
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) enterImmersiveMode()
    }

    override fun onResume() {
        super.onResume()
        handler.post(refresh)
        startLocation()
    }

    override fun onPause() {
        handler.removeCallbacks(refresh)
        locationManager.removeUpdates(locationListener)
        pendingMap = false
        super.onPause()
    }

    override fun onDestroy() {
        pageReady = false
        dashboard.destroy()
        super.onDestroy()
    }

    private fun hasLocationPermission(): Boolean =
        checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED ||
            checkSelfPermission(Manifest.permission.ACCESS_COARSE_LOCATION) == PackageManager.PERMISSION_GRANTED

    @SuppressLint("MissingPermission")
    private fun startLocation() {
        if (!hasLocationPermission()) return
        val providers = listOf(LocationManager.GPS_PROVIDER, LocationManager.NETWORK_PROVIDER)
        for (provider in providers) {
            runCatching {
                if (locationManager.isProviderEnabled(provider)) {
                    locationManager.getLastKnownLocation(provider)?.let { last ->
                        if (last.isUsable() && last.time > (position?.time ?: 0)) position = last
                    }
                    locationManager.requestLocationUpdates(provider, 3_000, 0f, locationListener, mainLooper)
                }
            }
        }
    }

    private fun Location.isUsable(): Boolean =
        hasAccuracy() && accuracy in 0f..150f && System.currentTimeMillis() - time in 0..30_000

    private fun openMap() {
        if (!hasLocationPermission()) {
            requestPermissions(arrayOf(Manifest.permission.ACCESS_FINE_LOCATION,
                Manifest.permission.ACCESS_COARSE_LOCATION), 741)
            return
        }
        val current = position?.takeIf { it.isUsable() }
        if (current == null) {
            pendingMap = locationManager.isProviderEnabled(LocationManager.GPS_PROVIDER) ||
                locationManager.isProviderEnabled(LocationManager.NETWORK_PROVIDER)
            val message = if (pendingMap) "Güncel GPS konumu bekleniyor" else "Android konum hizmetini aç"
            Toast.makeText(this, message, Toast.LENGTH_SHORT).show()
            return
        }
        pendingMap = false
        val point = "${current.latitude},${current.longitude}"
        runCatching { startActivity(Intent(Intent.ACTION_VIEW, Uri.parse("geo:$point?q=$point"))) }
            .onFailure { Toast.makeText(this, "Harita uygulaması bulunamadı", Toast.LENGTH_SHORT).show() }
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, results: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, results)
        if (requestCode == 741 && hasLocationPermission()) {
            startLocation()
            openMap()
        }
    }

    private fun renderCluster() {
        val live = GatewayRuntime.hasFreshTelemetry()
        val can = GatewayRuntime.espCan?.takeIf { live }
        val now = System.currentTimeMillis()
        fun number(key: String): Double? = can?.optDouble(key)?.takeIf { it.isFinite() }
        val speed = number("speedKmh")?.takeIf {
            GatewayRuntime.speedFrameAtMs > 0 && now - GatewayRuntime.speedFrameAtMs in 0..3_000
        }
        val signals = GatewayRuntime.gaugeSignals.read(SystemClock.elapsedRealtime()).takeIf { live }
        val charging = can?.optBoolean("charging") == true
        vehicleRunning = when {
            !live || charging || signals?.ready == false -> false
            signals?.ready == true || (speed ?: 0.0) > 0 -> true
            else -> vehicleRunning
        }
        val gps = position?.takeIf { it.isUsable() }
        val history = RouteHistoryStore.snapshot(this)
        val route = history.trips.firstOrNull()
        val points = route?.points.orEmpty().takeUnless { vehicleRunning && route?.endedAt != null }.orEmpty()
        val saved = points.lastOrNull() ?: history.lastParkedLocation.takeUnless { vehicleRunning }
        val mapUsesCurrentFix = gps != null && (vehicleRunning || route?.endedAt == null || saved == null)
        val mapLatitude = if (mapUsesCurrentFix) gps?.latitude else saved?.latitude
        val mapLongitude = if (mapUsesCurrentFix) gps?.longitude else saved?.longitude
        val track = JSONArray()
        for (point in points.takeLast(120)) {
            if (point.latitude in -90.0..90.0 && point.longitude in -180.0..180.0) {
                track.put(JSONArray().put(point.latitude).put(point.longitude))
            }
        }
        val estimate = if (charging) ClassicRangeEstimateStore.estimate(this)?.takeIf { it.isChargingProjection } else null
        val payload = JSONObject()
            .put("speed", speed ?: JSONObject.NULL)
            .put("power", signals?.power ?: JSONObject.NULL)
            .put("soc", estimate?.batteryPercent ?: number("batteryPercent") ?: JSONObject.NULL)
            .put("range", estimate?.rangeKm ?: number("rangeKm") ?: JSONObject.NULL)
            .put("odometer", number("odometerKm") ?: JSONObject.NULL)
            .put("trip", if (live) GatewayRuntime.sessionTripDistanceKm else JSONObject.NULL)
            .put("consumption", GatewayRuntime.sessionEstimatedConsumptionKwhPer100Km?.takeIf { live } ?: JSONObject.NULL)
            .put("regen", if (live) GatewayRuntime.sessionRegenCandidateKwh * 1_000 else JSONObject.NULL)
            .put("gear", can?.optString("gear")?.takeUnless { it.isBlank() || it == "null" } ?: JSONObject.NULL)
            .put("brake", signals?.brake ?: JSONObject.NULL)
            .put("ready", signals?.ready ?: JSONObject.NULL)
            .put("gps", mapUsesCurrentFix)
            .put("driving", vehicleRunning)
            .put("latitude", mapLatitude ?: position?.latitude ?: JSONObject.NULL)
            .put("longitude", mapLongitude ?: position?.longitude ?: JSONObject.NULL)
            .put("track", track)
            .put("charging", charging)
            .put("chargeMinutes", if (charging) {
                can?.optInt("chargeMinutesRemaining", -1)?.takeIf { it > 0 }
                    ?: estimate?.minutesRemaining ?: JSONObject.NULL
            } else JSONObject.NULL)
            .put("live", live)
        dashboard.evaluateJavascript("updateCluster($payload)", null)
    }

    private fun dp(value: Int) = (value * resources.displayMetrics.density).toInt()
}
