package local.topolinoconnect.gateway

import android.annotation.SuppressLint
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothGatt
import android.bluetooth.BluetoothGattCallback
import android.bluetooth.BluetoothGattCharacteristic
import android.bluetooth.BluetoothGattDescriptor
import android.bluetooth.BluetoothProfile
import android.bluetooth.BluetoothStatusCodes
import android.content.Context
import android.os.Build
import android.os.Handler
import android.os.SystemClock
import java.time.Instant
import java.util.UUID

@SuppressLint("MissingPermission")
internal class BmCanConnection(
    private val context: Context,
    private val handler: Handler,
    private val onStatus: (String) -> Unit,
    private val onPause: () -> Unit,
    private val onFrame: (BmElmProtocol.Frame, Instant, Long) -> Unit,
    private val onEnd: (String, Boolean) -> Unit
) {
    private var gatt: BluetoothGatt? = null
    private var tx: BluetoothGattCharacteristic? = null
    private val stream = BmElmProtocol.Stream()
    private val replies = mutableListOf<String>()
    private var index = 0
    private var monitoring = false
    private var waitingForBus = false
    private val retryMonitor = Runnable { if (open && waitingForBus) startMonitor() }
    private var waitingForWrite = false
    private var promptReady = false
    private var open = true
    private var monitorStatus: String? = null
    private var restarts = 0
    private var lastFrameAt = 0L
    private var timeout: Runnable? = null
    private val checkQuiet = object : Runnable {
        override fun run() {
            if (!open || !monitoring) return
            val silenceMs = SystemClock.elapsedRealtime() - lastFrameAt
            if (silenceMs >= 30_000) {
                finish("BM CAN akışı zaman aşımına uğradı", true)
                return
            }
            if (silenceMs >= 4_000) {
                onStatus("BM bağlı · araç CAN verisi bekleniyor")
            }
            handler.postDelayed(this, 4_000)
        }
    }

    fun connect(device: BluetoothDevice) {
        arm(25_000, "BM bağlantısı zaman aşımına uğradı")
        gatt = runCatching { device.connectGatt(context, false, callback, BluetoothDevice.TRANSPORT_LE) }.getOrNull()
        if (gatt == null) finish("BM bağlantısı başlatılamadı", true)
    }

    fun close() {
        open = false
        timeout?.let(handler::removeCallbacks)
        handler.removeCallbacks(checkQuiet)
        handler.removeCallbacks(retryMonitor)
        val current = gatt
        gatt = null
        if (current != null) {
            runCatching { current.disconnect() }
            runCatching { current.close() }
        }
    }

    private fun finish(message: String, retry: Boolean) {
        if (!open) return
        close()
        onEnd(message, retry)
    }

    private fun arm(ms: Long, message: String) {
        timeout?.let(handler::removeCallbacks)
        timeout = Runnable { finish(message, true) }.also { handler.postDelayed(it, ms) }
    }

    private fun deliver(client: BluetoothGatt, action: () -> Unit) {
        handler.post { if (open && gatt === client) action() }
    }

    private val callback = object : BluetoothGattCallback() {
        override fun onConnectionStateChange(client: BluetoothGatt, status: Int, newState: Int) = deliver(client) {
            if (status == BluetoothGatt.GATT_SUCCESS && newState == BluetoothProfile.STATE_CONNECTED) {
                onStatus("BM bağlı · 18F0 kanalı doğrulanıyor")
                arm(10_000, "BM servis keşfi zaman aşımına uğradı")
                runCatching { client.requestConnectionPriority(BluetoothGatt.CONNECTION_PRIORITY_HIGH) }
                if (!runCatching { client.discoverServices() }.getOrDefault(false)) finish("BM servis keşfi başlatılamadı", true)
            } else if (status != BluetoothGatt.GATT_SUCCESS || newState == BluetoothProfile.STATE_DISCONNECTED) {
                finish("BM Bluetooth bağlantısı kesildi · $status", true)
            }
        }

        override fun onServicesDiscovered(client: BluetoothGatt, status: Int) = deliver(client) {
            val service = client.getService(SERVICE)
            val rx = service?.getCharacteristic(RX)
            val write = service?.getCharacteristic(TX)
            val descriptor = rx?.getDescriptor(CCCD)
            if (status != BluetoothGatt.GATT_SUCCESS || rx == null || write == null || descriptor == null ||
                write.properties and (BluetoothGattCharacteristic.PROPERTY_WRITE or BluetoothGattCharacteristic.PROPERTY_WRITE_NO_RESPONSE) == 0) {
                finish("BM 18F0/2AF0/2AF1 kanalı doğrulanamadı", false)
                return@deliver
            }
            tx = write
            val enable = when {
                rx.properties and BluetoothGattCharacteristic.PROPERTY_NOTIFY != 0 -> BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE
                rx.properties and BluetoothGattCharacteristic.PROPERTY_INDICATE != 0 -> BluetoothGattDescriptor.ENABLE_INDICATION_VALUE
                else -> null
            }
            if (enable == null || !runCatching {
                    client.setCharacteristicNotification(rx, true) && writeDescriptor(client, descriptor, enable)
                }.getOrDefault(false)) finish("BM veri bildirimi açılamadı", true)
        }

        override fun onDescriptorWrite(client: BluetoothGatt, descriptor: BluetoothGattDescriptor, status: Int) = deliver(client) {
            if (descriptor.uuid != CCCD) return@deliver
            if (status == BluetoothGatt.GATT_SUCCESS) next() else finish("BM bildirim izni başarısız · $status", true)
        }

        override fun onCharacteristicWrite(client: BluetoothGatt, characteristic: BluetoothGattCharacteristic, status: Int) = deliver(client) {
            if (characteristic.uuid != TX) return@deliver
            if (status != BluetoothGatt.GATT_SUCCESS) {
                finish("BM komutu iletilemedi · $status", true)
                return@deliver
            }
            if (waitingForWrite) {
                waitingForWrite = false
                if (promptReady) handlePrompt()
            }
        }

        @Deprecated("Compatibility for Android 8–12")
        override fun onCharacteristicChanged(client: BluetoothGatt, characteristic: BluetoothGattCharacteristic) {
            @Suppress("DEPRECATION")
            if (characteristic.uuid == RX) characteristic.value?.copyOf()?.let { receive(client, it) }
        }

        override fun onCharacteristicChanged(client: BluetoothGatt, characteristic: BluetoothGattCharacteristic, value: ByteArray) {
            if (characteristic.uuid == RX) receive(client, value.copyOf())
        }
    }

    private fun receive(client: BluetoothGatt, bytes: ByteArray) {
        val time = Instant.now()
        val elapsed = SystemClock.elapsedRealtime()
        deliver(client) {
            stream.accept(bytes, onLine = { line ->
                if (open && monitoring && !waitingForBus) {
                    val frame = BmElmProtocol.frame(line)
                    if (frame != null) {
                        lastFrameAt = elapsed
                        onFrame(frame, time, elapsed)
                    } else if (line in listOf("BUFFER FULL", "CAN ERROR", "BUS ERROR", "NO DATA", "UNABLE TO CONNECT", "?")) {
                        monitorStatus = line
                    }
                } else if (open && replies.size < 16) replies += line
            }, onPrompt = {
                if (open) {
                    if (waitingForWrite) promptReady = true else handlePrompt()
                }
            })
        }
    }

    private fun handlePrompt() {
        if (monitoring) {
            if (waitingForBus) return
            if (BmElmProtocol.busQuiet(monitorStatus)) {
                waitingForBus = true
                handler.removeCallbacks(checkQuiet)
                onPause()
                onStatus("BM bağlı · kontak kapalı veya CAN sessiz · bekleniyor")
                handler.postDelayed(retryMonitor, 1_500)
            } else if (monitorStatus == "BUFFER FULL" && restarts++ < 3) {
                startMonitor()
            } else {
                finish("BM dinlemesi sona erdi" + (monitorStatus?.let { " · $it" } ?: ""), monitorStatus != "?")
            }
        } else {
            val command = BmElmProtocol.setup[index]
            if (!BmElmProtocol.accepted(command, replies)) {
                finish("BM · $command doğrulanmadı · sessiz kayıt başlatılmadı", false)
                return
            }
            index++
            next()
        }
    }

    private fun next() {
        replies.clear()
        if (index == BmElmProtocol.setup.size) {
            timeout?.let(handler::removeCallbacks)
            monitoring = true
            startMonitor()
            return
        }
        val command = BmElmProtocol.setup[index]
        arm(5_000, "BM · $command yanıtı zaman aşımına uğradı")
        send(command)
    }

    private fun startMonitor() {
        val resumed = waitingForBus
        waitingForBus = false
        monitorStatus = null
        lastFrameAt = SystemClock.elapsedRealtime()
        if (!resumed) onStatus("BM sessiz CAN dinliyor · 11 bit, 500 kbit/s")
        handler.removeCallbacks(checkQuiet)
        handler.postDelayed(checkQuiet, 4_000)
        send("ATMA")
    }

    @Suppress("DEPRECATION")
    private fun send(command: String) {
        val client = gatt ?: return
        val characteristic = tx ?: return
        val bytes = (command + "\r").toByteArray(Charsets.US_ASCII)
        val type = if (characteristic.properties and BluetoothGattCharacteristic.PROPERTY_WRITE != 0)
            BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT else BluetoothGattCharacteristic.WRITE_TYPE_NO_RESPONSE
        waitingForWrite = type == BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT
        promptReady = false
        val started = runCatching {
            if (Build.VERSION.SDK_INT >= 33) {
                client.writeCharacteristic(characteristic, bytes, type) == BluetoothStatusCodes.SUCCESS
            } else {
                characteristic.writeType = type
                characteristic.value = bytes
                client.writeCharacteristic(characteristic)
            }
        }.getOrDefault(false)
        if (!started) finish("BM komut sırası açılamadı", true)
    }

    @Suppress("DEPRECATION")
    private fun writeDescriptor(client: BluetoothGatt, descriptor: BluetoothGattDescriptor, bytes: ByteArray): Boolean =
        if (Build.VERSION.SDK_INT >= 33) client.writeDescriptor(descriptor, bytes) == BluetoothStatusCodes.SUCCESS
        else {
            descriptor.value = bytes
            client.writeDescriptor(descriptor)
        }

    companion object {
        private val names = setOf("vlinkerbmios", "vlinkerbm+", "vlinkerbm", "vlinkerbm+ios")

        fun matchesName(name: String?): Boolean =
            name?.lowercase(java.util.Locale.ROOT)
                ?.filterNot { it.isWhitespace() || it == '-' || it == '_' } in names
        private fun uuid(hex: String) = UUID.fromString("0000$hex-0000-1000-8000-00805f9b34fb")
        private val SERVICE = uuid("18f0")
        private val RX = uuid("2af0")
        private val TX = uuid("2af1")
        private val CCCD = uuid("2902")
    }
}
