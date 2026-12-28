package local.topolinoconnect.gateway

import android.Manifest
import android.annotation.SuppressLint
import android.app.Activity
import android.app.AlertDialog
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.ViewGroup
import android.widget.Button
import android.widget.ImageView
import android.widget.ViewFlipper
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.Switch
import android.widget.TextView
import android.widget.Toast
import org.json.JSONObject

/** Android's local BLE CAN monitor, based on the Mac CAN monitor's live view. */
// The app ships Turkish-only; these compact connection-state labels are intentionally Turkish.
@SuppressLint("SetTextI18n")
class MainActivity : Activity() {
    private lateinit var root: LinearLayout
    private lateinit var status: TextView
    private lateinit var homeMetrics: TextView
    private lateinit var homeRange: TextView
    private lateinit var homePark: TextView
    private lateinit var vehicleStatus: TextView
    private lateinit var chargePercent: TextView
    private lateinit var chargeRange: TextView
    private lateinit var chargeStateView: TextView
    private lateinit var chargeProgress: android.widget.ProgressBar
    private lateinit var chargeMetrics: TextView
    private lateinit var parkStatus: TextView
    private lateinit var gauge: TopolinoDashboardView
    private lateinit var pages: ViewFlipper
    private var selectedPage = 0
    private lateinit var transferStatus: TextView
    private lateinit var routeStatus: TextView
    private lateinit var modeStatus: TextView
    private val handler = Handler(Looper.getMainLooper())
    private val refresh = object : Runnable {
        override fun run() {
            render()
            handler.postDelayed(this, 1_000)
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        ClassicRangeEstimateStore.initialize(this)
        buildMonitor()
        render()
    }

    override fun onResume() {
        super.onResume()
        handler.post(refresh)
        if (GatewayConfig.isRouteTrackingEnabled(this) && hasLocationPermission()) {
            val intent = Intent(this, GatewayService::class.java).setAction(GatewayService.ACTION_ROUTE_START)
            startForegroundService(intent)
        }
    }

    override fun onPause() {
        handler.removeCallbacks(refresh)
        super.onPause()
    }

    private fun buildMonitor() {
        val shell = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(0xFF090F20.toInt())
        }
        val header = LinearLayout(this).apply {
            gravity = android.view.Gravity.CENTER_VERTICAL
            setPadding(dp(18), dp(4), dp(18), dp(4))
        }
        header.addView(ImageView(this).apply {
            setImageResource(R.drawable.fiat_wordmark)
            scaleType = ImageView.ScaleType.FIT_CENTER
            contentDescription = "FIAT"
        }, LinearLayout.LayoutParams(dp(82), dp(42)))
        status = label("", 13, true).apply { gravity = android.view.Gravity.END }
        header.addView(status, LinearLayout.LayoutParams(0, -2, 1f))
        shell.addView(header)
        pages = ViewFlipper(this)
        shell.addView(pages, LinearLayout.LayoutParams(-1, 0, 1f))
        val navigation = LinearLayout(this).apply {
            setPadding(dp(10), dp(3), dp(10), dp(3))
            setBackgroundColor(0xFF121D34.toInt())
        }
        listOf("Araç", "Şarj", "Gösterge", "Diğer").forEachIndexed { index, title ->
            Button(this).apply {
                val icon = listOf("◆", "ϟ", "◴", "•••")[index]
                text = "$icon\n$title"
                textSize = 11f
                isAllCaps = false
                setPadding(0, 0, 0, 0)
                minWidth = 0
                minimumWidth = 0
                navigation.addView(this, LinearLayout.LayoutParams(0, dp(58), 1f))
                setOnClickListener { selectPage(index, navigation) }
            }
        }
        shell.addView(navigation)
        setContentView(shell)

        root = page("Topolino", "Elektrikli şehir otomobili")
        root.addView(ImageView(this).apply {
            setImageResource(R.drawable.topolino_green)
            scaleType = ImageView.ScaleType.FIT_CENTER
            contentDescription = "Fiat Topolino"
            background = rounded(0xFF0E1729.toInt(), 24)
        }, LinearLayout.LayoutParams(-1, dp(205)))
        val parking = LinearLayout(this)
        parking.addView(card().apply {
            addView(label("Araç konumu", 13, true))
            homePark = label("", 12)
            addView(homePark)
            setOnClickListener {
                RouteHistoryStore.snapshot(this@MainActivity).lastParkedLocation?.let { point ->
                    val position = "${point.latitude},${point.longitude}"
                    val map = Intent(Intent.ACTION_VIEW, android.net.Uri.parse("geo:$position?q=$position"))
                    runCatching { startActivity(map) }.onFailure {
                        Toast.makeText(this@MainActivity, "Harita uygulaması bulunamadı", Toast.LENGTH_SHORT).show()
                    }
                }
            }
        }, LinearLayout.LayoutParams(0, -1, 1f).apply { marginEnd = dp(8) })
        parking.addView(card().apply {
            addView(label("Park zamanı", 13, true))
            parkStatus = label("", 12)
            addView(parkStatus)
        }, LinearLayout.LayoutParams(0, -1, 1f))
        root.addView(parking, margin())
        root.addView(LinearLayout(this).apply {
            setPadding(dp(16), dp(12), dp(16), dp(12))
            background = rounded(0xFF053F45.toInt(), 22)
            homeMetrics = addMetric("Batarya")
            homeRange = addMetric("Kalan menzil")
        }, margin())
        root.addView(action("Şarj ayrıntıları", false) { selectPage(1, navigation) }, margin())

        root = page("Şarj", "Batarya durumu ve dolum tahmini")
        root.addView(card().apply {
            background = android.graphics.drawable.GradientDrawable(
                android.graphics.drawable.GradientDrawable.Orientation.TL_BR,
                intArrayOf(0xFF073D3A.toInt(), 0xFF101A31.toInt())
            ).apply { cornerRadius = dp(24).toFloat() }
            addView(LinearLayout(this@MainActivity).apply {
                chargePercent = addMetric("Batarya")
                chargeRange = addMetric("Tahmini kalan menzil")
            })
            chargeProgress = android.widget.ProgressBar(this@MainActivity, null, android.R.attr.progressBarStyleHorizontal)
            addView(chargeProgress, LinearLayout.LayoutParams(-1, dp(12)))
            chargeMetrics = label("", 20, true)
            chargeStateView = label("", 14)
            addView(label("Doluma kalan süre", 13))
            addView(chargeMetrics)
            addView(chargeStateView)
        }, margin())

        root = page("Gösterge")
        gauge = TopolinoDashboardView(this)
        root.addView(gauge, LinearLayout.LayoutParams(-1, dp(235)))
        root.addView(action("Tam ekran gösterge", false) {
            startActivity(Intent(this, TopolinoGaugeActivity::class.java))
        }, margin())

        root = page("Diğer")
        root.addView(card().apply {
            addView(label("Araç ve batarya", 15, true))
            vehicleStatus = label("", 16)
            addView(vehicleStatus)
        }, margin())

        
        root.addView(card().apply {
            addView(label("BM+ BAĞLANTISI", 13, true))
            addView(label("vLinker BM+ üzerinden pasif CAN dinleme", 12)
                .apply { setTextColor(0xFF9BAAC0.toInt()) })
            modeStatus = label("Mod seçilmedi", 14, true)
            addView(modeStatus)
            addView(action("CAN bağlantısını durdur", false) {
            GatewayConfig.setAutoStart(this@MainActivity, false)
            GatewayConfig.setInputMode(this@MainActivity, GatewayConfig.InputMode.NONE)
            startService(Intent(this@MainActivity, GatewayService::class.java).setAction(GatewayService.ACTION_STOP))
                modeStatus.text = "Bağlantı durduruldu"
            })
            addView(action("BM+ pasif izlemeyi başlat", true) { confirmBM() })
        }, margin())
        root.addView(action("Tüm CAN çerçeveleri ve ölçümler", false) {
            startActivity(Intent(this, BmCanActivity::class.java))
        }, margin())
        root.addView(action("Tanılama ve hata ayıklama", false) {
            startActivity(Intent(this, GatewayDebugActivity::class.java))
        }, margin())

        root.addView(card().apply {
            addView(label("ROTA KAYDI", 13, true))
            addView(label("Kayıt yalnızca sen açınca başlar. BM+ araç verisiyle konum birleştirilir; rota telefonda saklanır ve internet varsa iOS ile eşitlenir.", 12)
                .apply { setTextColor(0xFF9BAAC0.toInt()) })
            routeStatus = label("", 13)
            addView(routeStatus)
            addView(Switch(this@MainActivity).apply {
                text = "Sürüş rotalarını kaydet"
                setTextColor(0xFFF1F5F8.toInt())
                isChecked = GatewayConfig.isRouteTrackingEnabled(this@MainActivity)
                setOnCheckedChangeListener { _, enabled ->
                    if (enabled) requestRoutePermission() else disableRouteTracking()
                }
            })
            addView(action("Kayıtlı rotalar", false) {
                startActivity(Intent(this@MainActivity, RouteHistoryActivity::class.java))
            })
        }, margin())
        root.addView(card().apply {
            addView(label("iOS’A CANLI AKTARIM", 13, true))
            transferStatus = label(AndroidRelayClient.statusText(this@MainActivity), 13)
            addView(transferStatus)
            addView(Switch(this@MainActivity).apply {
                text = "BM verilerini iOS’a gönder"
                setTextColor(0xFFF1F5F8.toInt())
                isChecked = AndroidRelayClient.isEnabled(this@MainActivity)
                setOnCheckedChangeListener { _, enabled ->
                    AndroidRelayClient.setEnabled(this@MainActivity, enabled)
                    transferStatus.text = AndroidRelayClient.statusText(this@MainActivity)
                }
            })
            addView(action("iOS erişim anahtarını kopyala", false) {
                val clipboard = getSystemService(CLIPBOARD_SERVICE) as ClipboardManager
                clipboard.setPrimaryClip(ClipData.newPlainText("X-Topolino-Key", AndroidRelayClient.accessKey(this@MainActivity)))
                Toast.makeText(this@MainActivity, "Anahtar kopyalandı · iOS Android araç telefonu ayarına yapıştır", Toast.LENGTH_LONG).show()
            })
            addView(label("iOS’ta Diğer → Android araç telefonu bölümüne anahtarı yapıştırıp Kaydet ve bağlan’a bas. Aktarım internet üzerinden yapılır.", 12)
                .apply { setTextColor(0xFF8797AD.toInt()) })
        }, margin())
        selectPage(selectedPage, navigation)
    }

    private fun selectPage(index: Int, navigation: LinearLayout) {
        selectedPage = index
        pages.displayedChild = index
        for (i in 0 until navigation.childCount) {
            (navigation.getChildAt(i) as Button).apply {
                isSelected = i == index
                setTextColor(if (isSelected) 0xFF49D7C5.toInt() else 0xFFD3DCE8.toInt())
                backgroundTintList = android.content.res.ColorStateList.valueOf(0xFF121D34.toInt())
            }
        }
        render()
    }

    private fun page(title: String, subtitle: String? = null): LinearLayout {
        val content = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(18), dp(16), dp(18), dp(24))
            addView(label(title, 28, true))
            subtitle?.let { addView(label(it, 14)) }
        }
        pages.addView(ScrollView(this).apply { addView(content) })
        return content

    }

    private fun confirmBM() {
        AlertDialog.Builder(this)
            .setTitle("vLinker BM+ · Tüm CAN")
            .setMessage("Araç park halindeyken BM üzerinden sessiz dinlemeyi başlat. Kontak kapanınca BM bekler. CAN trafiği döndüğünde kayıt devam eder.")
            .setPositiveButton("Park halinde · Başlat") { _, _ -> requestBlePermissions() }
            .setNegativeButton("Vazgeç", null)
            .show()
    }

    private fun requestBlePermissions() {
        val needed = mutableListOf<String>()
        if (Build.VERSION.SDK_INT >= 31) {
            if (checkSelfPermission(Manifest.permission.BLUETOOTH_SCAN) != PackageManager.PERMISSION_GRANTED) needed += Manifest.permission.BLUETOOTH_SCAN
            if (checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT) != PackageManager.PERMISSION_GRANTED) needed += Manifest.permission.BLUETOOTH_CONNECT
        } else {
            if (checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) != PackageManager.PERMISSION_GRANTED) needed += Manifest.permission.ACCESS_FINE_LOCATION
            if (checkSelfPermission(Manifest.permission.ACCESS_COARSE_LOCATION) != PackageManager.PERMISSION_GRANTED) needed += Manifest.permission.ACCESS_COARSE_LOCATION
        }
        if (Build.VERSION.SDK_INT >= 33 && checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
            needed += Manifest.permission.POST_NOTIFICATIONS
        }
        if (needed.isEmpty()) startMonitor() else requestPermissions(needed.toTypedArray(), REQUEST_BLE_PERMISSIONS)
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == REQUEST_ROUTE_PERMISSION) {
            val granted = grantResults.isNotEmpty() && grantResults.any { it == PackageManager.PERMISSION_GRANTED } && hasLocationPermission()
            if (granted) enableRouteTracking() else {
                GatewayConfig.setRouteTrackingEnabled(this, false)
                Toast.makeText(this, "Rota kaydı için konum izni gerekiyor", Toast.LENGTH_LONG).show()
                recreate()
            }
            return
        }
        if (requestCode != REQUEST_BLE_PERMISSIONS) return
        if (hasBluetoothPermission()) startMonitor() else {
            status.text = "Bluetooth izni verilmedi"
        }
    }

    private fun requestRoutePermission() {
        val needed = mutableListOf<String>()
        if (checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) != PackageManager.PERMISSION_GRANTED) needed += Manifest.permission.ACCESS_FINE_LOCATION
        if (checkSelfPermission(Manifest.permission.ACCESS_COARSE_LOCATION) != PackageManager.PERMISSION_GRANTED) needed += Manifest.permission.ACCESS_COARSE_LOCATION
        if (Build.VERSION.SDK_INT >= 33 && checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) needed += Manifest.permission.POST_NOTIFICATIONS
        if (needed.isEmpty()) enableRouteTracking() else requestPermissions(needed.toTypedArray(), REQUEST_ROUTE_PERMISSION)
    }

    private fun hasLocationPermission(): Boolean = checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED ||
        checkSelfPermission(Manifest.permission.ACCESS_COARSE_LOCATION) == PackageManager.PERMISSION_GRANTED

    private fun enableRouteTracking() {
        GatewayConfig.setRouteTrackingEnabled(this, true)
        val intent = Intent(this, GatewayService::class.java).setAction(GatewayService.ACTION_ROUTE_START)
        startForegroundService(intent)
        Toast.makeText(this, "Rota kaydı açıldı · araç hareket edince kayıt başlar", Toast.LENGTH_LONG).show()
        recreate()
    }

    private fun disableRouteTracking() {
        GatewayConfig.setRouteTrackingEnabled(this, false)
        startService(Intent(this, GatewayService::class.java).setAction(GatewayService.ACTION_ROUTE_STOP))
        RouteHistoryStore.finishActive(this, "Rota kaydı kullanıcı tarafından kapatıldı")
        recreate()
    }

    private fun hasBluetoothPermission(): Boolean = if (Build.VERSION.SDK_INT >= 31) {
        checkSelfPermission(Manifest.permission.BLUETOOTH_SCAN) == PackageManager.PERMISSION_GRANTED &&
            checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT) == PackageManager.PERMISSION_GRANTED
    } else checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED &&
        checkSelfPermission(Manifest.permission.ACCESS_COARSE_LOCATION) == PackageManager.PERMISSION_GRANTED

    private fun startMonitor() {
        GatewayConfig.setAutoStart(this, false)
        GatewayConfig.setInputMode(this, GatewayConfig.InputMode.VLINKER_BM)
        val intent = Intent(this, GatewayService::class.java).setAction(GatewayService.ACTION_START)
        startForegroundService(intent)
        status.text = "BM+ aranıyor…"
    }

    private fun render() {
        if (!::homeMetrics.isInitialized) return
        val live = GatewayRuntime.hasFreshTelemetry()
        status.text = if (live) "●  BM+ bağlı" else "○  BM+ bekleniyor"
        status.setTextColor(if (live) 0xFF48D7C5.toInt() else 0xFFB8B8BE.toInt())
        if (selectedPage == 2) gauge.refreshFromRuntime()
        if (selectedPage == 3) {
            modeStatus.text = GatewayRuntime.status
            transferStatus.text = AndroidRelayClient.statusText(this)
            routeStatus.text = "${RouteHistoryStore.trackingStatus} · ${GatewayRuntime.routeSyncStatus}"
        }
        if (selectedPage == 0) {
            val snapshot = RouteHistoryStore.snapshot(this)
            homePark.text = if (snapshot.lastParkedLocation != null) "Haritada aç" else "Henüz park kaydı yok"
            val park = snapshot.lastParkedAt
            parkStatus.text = park?.let { stamp ->
                runCatching {
                    java.time.format.DateTimeFormatter.ofPattern("d MMM · HH:mm")
                        .withLocale(java.util.Locale.getDefault()).withZone(java.time.ZoneId.systemDefault())
                        .format(java.time.Instant.parse(stamp))
                }.getOrNull()
            } ?: "Henüz park konumu kaydedilmedi"
        }
        val can = GatewayRuntime.espCan
        val rawRange = can?.optDouble("rangeKm", Double.NaN)?.takeIf { it.isFinite() && it > 0.0 }
        val liveRangeEstimated = can?.optBoolean("rangeEstimated") == true
        val liveRange = rawRange?.takeUnless { liveRangeEstimated }
        val useLiveRange = GatewayRuntime.hasFreshTelemetry() && can?.optBoolean("canLive", true) == true &&
            can.optBoolean("charging") != true && liveRange != null
        val classicRange = ClassicRangeEstimateStore.estimate(this)
        val projectedBattery = classicRange?.takeIf { can?.optBoolean("charging") == true && it.isChargingProjection }
        val batteryText = projectedBattery?.let { "≈ ${it.batteryPercent.toInt()}%" }
            ?: metric(can ?: JSONObject(), "batteryPercent", "%")
        val rangeText = if (useLiveRange) "${liveRange!!.toInt()} km" else
            classicRange?.let { "≈ ${it.rangeKm.toInt()} km" }
                ?: rawRange?.let { "${if (liveRangeEstimated) "≈ " else ""}${it.toInt()} km" }
                ?: "— km"
        homeMetrics.text = batteryText
        homeRange.text = rangeText
        chargePercent.text = batteryText
        chargeRange.text = rangeText
        val battery = projectedBattery?.batteryPercent ?: can?.optDouble("batteryPercent")?.takeIf(Double::isFinite)
        chargeProgress.progress = (battery ?: 0.0).toInt().coerceIn(0, 100)
        vehicleStatus.text = "Vites  ${can?.optString("gear")?.takeUnless { it in listOf("", "null") } ?: "—"}\n" +
            "Kilometre  ${metric(can ?: JSONObject(), "odometerKm", "km")}\n" +
            "12 V akü  ${metric(can ?: JSONObject(), "battery12V", "V")}\n" +
            "Şasi numarası (VIN)  ${GatewayRuntime.vehicleVin ?: "—"}"

        val charging = if (live) can?.takeUnless { it.isNull("charging") }?.optBoolean("charging") else null
        val minutes = if (charging == true) {
            projectedBattery?.minutesRemaining ?: can?.optInt("chargeMinutesRemaining", -1)?.takeIf { it >= 0 }
        } else null
        val chargeState = when (charging) {
            true -> "Şarj oluyor"
            false -> "Şarjda değil"
            null -> "Şarj bilgisi bekleniyor"
        }
        val duration = minutes?.let { "${it / 60} sa ${it % 60} dk" } ?: "—"
        chargeMetrics.text = duration
        chargeStateView.text = chargeState
    }

    private fun metric(json: JSONObject, key: String, unit: String): String =
        if (json.has(key) && !json.isNull(key)) "${json.opt(key)} $unit" else "— $unit"

    private fun label(text: String, size: Int, bold: Boolean = false) = TextView(this).apply {
        this.text = text
        textSize = size.toFloat()
        setTextColor(if (bold) 0xFFF1F5F8.toInt() else 0xFFD3DCE8.toInt())
        if (bold) setTypeface(typeface, android.graphics.Typeface.BOLD)
        setPadding(0, dp(5), 0, dp(5))
    }

    private fun LinearLayout.addMetric(title: String): TextView {
        val value = label("—", 25, true).apply { setTextColor(0xFF48D7C5.toInt()) }
        addView(LinearLayout(this@MainActivity).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(5), 0, dp(5), 0)
            addView(value)
            addView(label(title, 12))
        }, LinearLayout.LayoutParams(0, -2, 1f))
        return value
    }

    private fun rounded(color: Int, radius: Int) = android.graphics.drawable.GradientDrawable().apply {
        setColor(color)
        cornerRadius = dp(radius).toFloat()
    }

    private fun card() = LinearLayout(this).apply {
        orientation = LinearLayout.VERTICAL
        setPadding(dp(14), dp(11), dp(14), dp(11))
        background = rounded(0xFF121C30.toInt(), 18)
    }

    private fun action(text: String, primary: Boolean, run: () -> Unit) = Button(this).apply {
        this.text = text
        isAllCaps = false
        setOnClickListener { run() }
        if (primary) {
            setTextColor(0xFF052B2B.toInt())
            backgroundTintList = android.content.res.ColorStateList.valueOf(0xFF49D7C5.toInt())
        }
    }

    private fun margin() = LinearLayout.LayoutParams(
        ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT
    ).apply { topMargin = dp(8); bottomMargin = dp(5) }

    private fun dp(value: Int) = (value * resources.displayMetrics.density).toInt()

    companion object {
        private const val REQUEST_BLE_PERMISSIONS = 706
        private const val REQUEST_ROUTE_PERMISSION = 707
    }
}
