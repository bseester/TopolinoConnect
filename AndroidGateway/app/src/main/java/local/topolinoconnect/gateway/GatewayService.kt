package local.topolinoconnect.gateway

import android.annotation.SuppressLint
import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.bluetooth.BluetoothManager
import android.bluetooth.le.ScanCallback
import android.bluetooth.le.ScanResult
import android.bluetooth.le.ScanFilter
import android.bluetooth.le.ScanSettings
import android.content.BroadcastReceiver
import android.content.IntentFilter
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import org.json.JSONObject
import java.time.Instant

/** Passive vLinker BM+ CAN receiver. */
class GatewayService : Service() {
    private val handler = Handler(Looper.getMainLooper())
    private var scanCallback: ScanCallback? = null
    @Volatile private var activeInput = GatewayConfig.InputMode.NONE
    private var bm: BmCanConnection? = null
    private var bmCapture: java.io.File? = null
    private data class BmSample(val frame: BmElmProtocol.Frame, val received: Instant, val elapsed: Long)
    private val pendingBm = mutableListOf<BmSample>()
    private val flushBm = Runnable { flushBmFrames() }
    private var reconnectAttempt = 0
    private var lastBleResultAt = 0L
    private var lastNotificationAt = 0L
    private var wakeLock: PowerManager.WakeLock? = null
    private var renewWakeLockAt = 0L
    private var locationManager: LocationManager? = null
    private var locationListener: LocationListener? = null
    private val bmDiscovery by lazy { getSharedPreferences("bm_discovery", Context.MODE_PRIVATE) }
    private val retryScan = Runnable { startScan() }
    private val checkScanHealth = object : Runnable {
        override fun run() {
            if (scanCallback != null && bm == null &&
                System.currentTimeMillis() - lastBleResultAt >= SCAN_SILENCE_RESTART_MS) {
                stopScan()
                GatewayRuntime.status = "BM sessiz · yeniden aranıyor"
                updateNotification(GatewayRuntime.status, true)
                scheduleScanRetry()
            }
            handler.postDelayed(this, SCAN_HEALTH_CHECK_MS)
        }
    }

    private val screenStateReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            if (activeInput != GatewayConfig.InputMode.VLINKER_BM || bm != null) return
            handler.removeCallbacks(retryScan)
            stopScan()
            startScan()
        }
    }

    override fun onCreate() {
        super.onCreate()
        ClassicRangeEstimateStore.initialize(this)
        RouteHistoryStore.initialize(this)
        createNotificationChannel()
        val filter = IntentFilter(Intent.ACTION_SCREEN_ON).apply { addAction(Intent.ACTION_SCREEN_OFF) }
        if (Build.VERSION.SDK_INT >= 33) {
            registerReceiver(screenStateReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            registerReceiver(screenStateReceiver, filter)
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            GatewayConfig.setAutoStart(this, false)
            stopReceiver()
            stopSelf()
            return START_NOT_STICKY
        }
        if (!enterForeground("Topolino CAN bağlantısı hazırlanıyor")) {
            GatewayRuntime.status = "BM+ için Bluetooth izni veya rota için konum izni gerekli"
            stopSelf()
            return START_NOT_STICKY
        }
        if (intent?.action == ACTION_ROUTE_STOP) {
            stopRouteLocation()
            RouteHistoryStore.finishActive(this, "Rota kaydı kullanıcı tarafından kapatıldı")
            enterForeground(GatewayRuntime.status)
            return START_STICKY
        }
        if (intent?.action == ACTION_ROUTE_START) {
            enterForeground("Topolino rota kaydı etkin")
            startRouteLocationIfAllowed()
            if (GatewayConfig.inputMode(this) != GatewayConfig.InputMode.VLINKER_BM) return START_STICKY
        }
        val mode = GatewayConfig.inputMode(this)
        if (mode != GatewayConfig.InputMode.VLINKER_BM) {
            GatewayRuntime.status = "BLE kaynağı seçili değil"
            stopSelf()
            return START_NOT_STICKY
        }
        selectInput(mode)
        if (hasBluetoothPermission()) acquireWakeLock()
        startScan()
        startRouteLocationIfAllowed()
        handler.removeCallbacks(checkScanHealth)
        handler.postDelayed(checkScanHealth, SCAN_HEALTH_CHECK_MS)
        return START_STICKY
    }

    private fun enterForeground(text: String): Boolean {
        val notice = notification(text)
        if (Build.VERSION.SDK_INT < 29) {
            startForeground(NOTIFICATION_ID, notice)
            return true
        }
        val connected = if (hasBluetoothPermission()) ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE else 0
        val location = if (GatewayConfig.isRouteTrackingEnabled(this) && hasLocationPermission()) {
            ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION
        } else 0
        for (types in listOf(connected or location, connected).distinct()) {
            if (types != 0 && runCatching { startForeground(NOTIFICATION_ID, notice, types) }.isSuccess) return true
        }
        return false
    }

    @SuppressLint("MissingPermission") // Checked below; permission changes are handled by runCatching.
    private fun startRouteLocationIfAllowed() {
        if (!GatewayConfig.isRouteTrackingEnabled(this)) {
            RouteHistoryStore.setTrackingStatus("Rota kaydı kapalı")
            return
        }
        if (!hasLocationPermission()) {
            RouteHistoryStore.setTrackingStatus("Konum izni yok · uygulama ayarlarından izin ver")
            return
        }
        if (locationListener != null) return
        runCatching {
            val manager = getSystemService(Context.LOCATION_SERVICE) as LocationManager
            val listener = object : LocationListener {
                override fun onLocationChanged(location: Location) = RouteHistoryStore.acceptLocation(this@GatewayService, location)
            }
            val providers = listOf(LocationManager.GPS_PROVIDER, LocationManager.NETWORK_PROVIDER)
                .filter { runCatching { manager.isProviderEnabled(it) }.getOrDefault(false) }
            if (providers.isEmpty()) {
                RouteHistoryStore.setTrackingStatus("Konum hizmetini aç")
                return
            }
            locationManager = manager
            locationListener = listener
            providers.forEach { provider -> manager.requestLocationUpdates(provider, 3_000L, 0f, listener, Looper.getMainLooper()) }
            val last = providers.mapNotNull { provider -> runCatching { manager.getLastKnownLocation(provider) }.getOrNull() }
                .maxByOrNull { it.time }
            if (last != null) RouteHistoryStore.acceptLocation(this, last)
            AndroidRelayClient.queueRouteSync(this)
            enterForeground("Rota kaydı etkin · ${GatewayConfig.inputMode(this).name}")
        }.onFailure {
            stopRouteLocation()
            RouteHistoryStore.setTrackingStatus("Konum açılamadı · izin veya konum hizmetini kontrol et")
        }
    }

    private fun stopRouteLocation() {
        val manager = locationManager
        val listener = locationListener
        if (manager != null && listener != null) runCatching { manager.removeUpdates(listener) }
        locationManager = null
        locationListener = null
    }

    private fun hasLocationPermission(): Boolean = checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED ||
        checkSelfPermission(Manifest.permission.ACCESS_COARSE_LOCATION) == PackageManager.PERMISSION_GRANTED

    private fun selectInput(mode: GatewayConfig.InputMode) {
        if (activeInput == mode) return
        activeInput = GatewayConfig.InputMode.NONE
        handler.removeCallbacks(retryScan)
        handler.removeCallbacks(checkScanHealth)
        stopScan()
        stopBM()
        GatewayRuntime.resetCanInput()
        activeInput = mode
    }

    @SuppressLint("MissingPermission") // hasBluetoothPermission checks the runtime permission.
    private fun startScan() {
        val mode = activeInput
        if (mode != GatewayConfig.InputMode.VLINKER_BM) return
        if (scanCallback != null || bm != null) return
        if (!hasBluetoothPermission()) {
            GatewayRuntime.status = "Bluetooth izni gerekli"
            updateNotification(GatewayRuntime.status, true)
            return
        }
        val manager = getSystemService(Context.BLUETOOTH_SERVICE) as BluetoothManager
        val scanner = manager.adapter?.bluetoothLeScanner
        if (scanner == null) {
            GatewayRuntime.status = "Bluetooth LE kapalı"
            updateNotification(GatewayRuntime.status, true)
            scheduleScanRetry()
            return
        }
        val callback = object : ScanCallback() {
            override fun onScanResult(callbackType: Int, result: ScanResult) {
                if (scanCallback !== this || activeInput != mode) return
                handleBMAdvertisement(result)
            }

            override fun onBatchScanResults(results: MutableList<ScanResult>) {
                results.forEach { onScanResult(ScanSettings.CALLBACK_TYPE_ALL_MATCHES, it) }
            }

            override fun onScanFailed(errorCode: Int) {
                if (scanCallback !== this || activeInput != mode) return
                scanCallback = null
                GatewayRuntime.status = "BLE tarama hatası · $errorCode"
                updateNotification(GatewayRuntime.status, true)
                scheduleScanRetry()
            }
        }
        scanCallback = callback
        lastBleResultAt = System.currentTimeMillis()
        try {
            val screenOn = getSystemService(PowerManager::class.java).isInteractive
            val filters: List<ScanFilter>? = if (screenOn) null else buildList {
                for (name in listOf("vLinker BM-IOS", "vLinker BM-iOS", "vLinker BM+", "vLinker BM", "vLinker BM+ iOS")) {
                    add(ScanFilter.Builder().setDeviceName(name).build())
                }
                bmDiscovery.getString("address", null)?.let {
                    add(ScanFilter.Builder().setDeviceAddress(it).build())
                }
            }
            scanner.startScan(filters, ScanSettings.Builder()
                .setScanMode(ScanSettings.SCAN_MODE_LOW_LATENCY)
                .setCallbackType(ScanSettings.CALLBACK_TYPE_ALL_MATCHES)
                .setReportDelay(0)
                .build(), callback)
            GatewayRuntime.status = "vLinker BM+ aranıyor"
            GatewayRuntime.gattFrameStatus = "Ham CAN çerçeveleri Android’de çözümlenecek"
            updateNotification(GatewayRuntime.status, true)
        } catch (error: Exception) {
            scanCallback = null
            GatewayRuntime.status = "BLE taraması başlatılamadı · ${error.localizedMessage ?: "tekrar denenecek"}"
            updateNotification(GatewayRuntime.status, true)
            scheduleScanRetry()
        }
    }

    @SuppressLint("MissingPermission")
    private fun handleBMAdvertisement(result: ScanResult) {
        if (bm != null || !result.isConnectable) return
        val advertisedName = result.scanRecord?.deviceName
        val deviceName = runCatching { result.device.name }.getOrNull()
        val address = result.device.address
        val knownAddress = address == bmDiscovery.getString("address", null)
        if (!knownAddress && !BmCanConnection.matchesName(advertisedName) && !BmCanConnection.matchesName(deviceName)) return
        bmDiscovery.edit().putString("address", address).apply()
        lastBleResultAt = System.currentTimeMillis()
        stopScan()
        GatewayRuntime.espCanRssi = result.rssi
        val connection = BmCanConnection(this, handler,
            onStatus = { message ->
                GatewayRuntime.status = message
                GatewayRuntime.gattFrameStatus = message
                updateNotification(message, true)
            },
            onPause = {
                flushBmFrames()
                GatewayRuntime.pauseBmTiming()
                GatewayRuntime.lastTelemetryAt = null
                GatewayRuntime.vehicleSnapshot = null
            },
            onFrame = { frame, received, elapsed ->
                if (pendingBm.isEmpty()) handler.postDelayed(flushBm, 100)
                pendingBm.add(BmSample(frame, received, elapsed))
            },
            onEnd = { message, retry ->
                flushBmFrames()
                bm = null
                GatewayRuntime.pauseBmTiming()
                GatewayRuntime.clearVehicleVin()
                GatewayRuntime.lastTelemetryAt = null
                GatewayRuntime.vehicleSnapshot = null
                GatewayRuntime.status = if (retry) "$message · 20 sn sonra yeniden aranacak" else message
                GatewayRuntime.gattFrameStatus = GatewayRuntime.status
                updateNotification(GatewayRuntime.status, true)
                if (retry && activeInput == GatewayConfig.InputMode.VLINKER_BM) {
                    handler.removeCallbacks(retryScan)
                    handler.postDelayed(retryScan, 20_000)
                }
            })
        bm = connection
        connection.connect(result.device)
    }

    private fun flushBmFrames() {
        handler.removeCallbacks(flushBm)
        if (pendingBm.isEmpty()) return
        if (activeInput == GatewayConfig.InputMode.VLINKER_BM) acquireWakeLock()
        val batch = pendingBm.toList()
        pendingBm.clear()
        val entries = batch.map { (frame, received, elapsed) ->
            val id = frame.identifier
            val idText = "0x" + id.toString(16).uppercase().padStart(3, '0')
            val entry = JSONObject().put("id", idText).put("extended", false)
                .put("dlc", frame.data.size).put("data", frame.data.joinToString(" ") { hexByte(it) })
                .put("timestamp", received.toString()).put("source", "bm_ble").put("simulation", false)
            BmCanAnalysis.describe(frame)?.let { entry.put("analysis", it) }
            val decoded = TopolinoCanDecoder.decodeFrame(id, frame.data, GatewayRuntime.vehicleSnapshot, mergePrevious = false)
            if (decoded != null) {
                GatewayRuntime.gaugeSignals.accept(id, decoded, elapsed)
                acceptSample(decoded.copy(source = "BM BLE · $idText", timestamp = received.toString()),
                    received = received, elapsed = elapsed)
            }
            entry to (decoded != null)
        }
        GatewayRuntime.addCanFrames(entries)
        val file = bmCapture ?: CanFrameRecorder.newBmCapture(this).also { bmCapture = it }
        CanFrameRecorder.recordBmBatch(file, entries.map { it.first })
        GatewayRuntime.canFrameLogPath = file.absolutePath
        GatewayRuntime.gattFrameStatus = "BM CAN canlı · toplam ${GatewayRuntime.canFrameCount} · ana eşleme dışı ${GatewayRuntime.unresolvedFrameCount}"
        if (entries.none { it.second }) GatewayRuntime.status = "BM ham CAN canlı"
        AndroidRelayClient.publishBmIfEnabled(this, batch.last().received)
    }

    private fun stopBM() {
        bm?.close()
        bm = null
        flushBmFrames()
        bmCapture = null
    }

    @SuppressLint("MissingPermission")
    private fun acceptSample(sample: VehicleSnapshot,
                             received: Instant, elapsed: Long) {
        val merged = GatewayRuntime.vehicleSnapshot?.merge(sample) ?: sample
        ClassicRangeEstimateStore.capture(this, merged, sample.batteryPercent != null)
        GatewayRuntime.vehicleSnapshot = merged
        val now = received.toString()
        val json = merged.toJson().put("timestamp", now)
        GatewayRuntime.espCan = json
        GatewayRuntime.espCanAt = now
        GatewayRuntime.lastTelemetryAt = now
        GatewayRuntime.acceptCanSample(json, received.toEpochMilli(), elapsed, sample.speedKmh != null)
        GatewayRuntime.status = "BM CAN canlı"
        updateNotification(GatewayRuntime.status)
    }

    private fun scheduleScanRetry() {
        handler.removeCallbacks(retryScan)
        val delay = (1_000L shl reconnectAttempt.coerceAtMost(5)).coerceAtMost(MAX_RETRY_MS)
        reconnectAttempt = (reconnectAttempt + 1).coerceAtMost(5)
        handler.postDelayed(retryScan, delay)
    }

    @Suppress("MissingPermission")
    private fun stopScan() {
        val callback = scanCallback ?: return
        if (hasBluetoothPermission()) {
            val manager = getSystemService(Context.BLUETOOTH_SERVICE) as BluetoothManager
            runCatching { manager.adapter?.bluetoothLeScanner?.stopScan(callback) }
        }
        scanCallback = null
    }

    private fun acquireWakeLock() {
        val now = android.os.SystemClock.elapsedRealtime()
        if (wakeLock?.isHeld == true && now < renewWakeLockAt) return
        val lock = wakeLock ?: (getSystemService(Context.POWER_SERVICE) as PowerManager)
            .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "TopolinoMonitor:BleCAN")
            .apply { setReferenceCounted(false) }
            .also { wakeLock = it }
        lock.acquire(30 * 60_000L)
        renewWakeLockAt = now + 15 * 60_000L
    }

    private fun stopReceiver() {
        activeInput = GatewayConfig.InputMode.NONE
        stopBM()
        stopRouteLocation()
        RouteHistoryStore.finishActive(this, "Araç bağlantısı durduruldu")
        handler.removeCallbacks(retryScan)
        handler.removeCallbacks(checkScanHealth)
        stopScan()
        wakeLock?.let { if (it.isHeld) it.release() }
        wakeLock = null
        GatewayRuntime.status = "BM pasif dinlemesi durduruldu"
        GatewayRuntime.gattFrameStatus = GatewayRuntime.status
    }

    private fun hasBluetoothPermission(): Boolean = if (Build.VERSION.SDK_INT >= 31) {
        checkSelfPermission(Manifest.permission.BLUETOOTH_SCAN) == PackageManager.PERMISSION_GRANTED &&
            checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT) == PackageManager.PERMISSION_GRANTED
    } else checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED

    private fun createNotificationChannel() {
        val channel = NotificationChannel(CHANNEL_ID, "Topolino CAN bağlantısı", NotificationManager.IMPORTANCE_LOW)
        getSystemService(NotificationManager::class.java).createNotificationChannel(channel)
    }

    private fun notification(text: String): Notification {
        val openApp = PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val builder = Notification.Builder(this, CHANNEL_ID)
        return builder.setContentTitle("Topolino CAN Monitor")
            .setContentText(text)
            .setSmallIcon(android.R.drawable.stat_sys_data_bluetooth)
            .setContentIntent(openApp)
            .setOngoing(true)
            .build()
    }

    private fun updateNotification(text: String, force: Boolean = false) {
        val now = System.currentTimeMillis()
        if (!force && now - lastNotificationAt < NOTIFICATION_INTERVAL_MS) return
        lastNotificationAt = now
        if (Build.VERSION.SDK_INT >= 33 && checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) return
        getSystemService(NotificationManager::class.java).notify(NOTIFICATION_ID, notification(text))
    }

    override fun onDestroy() {
        stopReceiver()
        unregisterReceiver(screenStateReceiver)
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    companion object {
        const val ACTION_START = "local.topolinoconnect.gateway.START"
        const val ACTION_STOP = "local.topolinoconnect.gateway.STOP"
        const val ACTION_ROUTE_START = "local.topolinoconnect.gateway.ROUTE_START"
        const val ACTION_ROUTE_STOP = "local.topolinoconnect.gateway.ROUTE_STOP"
        private const val SCAN_HEALTH_CHECK_MS = 10_000L
        private const val SCAN_SILENCE_RESTART_MS = 30_000L
        private const val MAX_RETRY_MS = 30_000L
        private const val NOTIFICATION_INTERVAL_MS = 1_000L
        private const val CHANNEL_ID = "topolino_can_monitor"
        private const val NOTIFICATION_ID = 2705
    }
}
