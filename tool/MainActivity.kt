package PACKAGE_NAME

import android.Manifest
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Intent
import android.app.Notification
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothManager
import android.bluetooth.BluetoothSocket
import android.content.Context
import android.content.pm.PackageManager
import android.media.AudioManager
import android.media.ToneGenerator
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.io.BufferedReader
import java.io.InputStreamReader
import java.util.UUID

/**
 * FlutterFragmentActivity нужна для входа по отпечатку (local_auth).
 * Здесь же — чтение NMEA от Bluetooth GPS/RTK-приёмника (SPP) и звуковой сигнал.
 */
class MainActivity : FlutterFragmentActivity() {
    private val sppUuid: UUID = UUID.fromString("00001101-0000-1000-8000-00805F9B34FB")
    private var socket: BluetoothSocket? = null
    private var sink: EventChannel.EventSink? = null
    private val main = Handler(Looper.getMainLooper())
    private var tone: ToneGenerator? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "fm/native").setMethodCallHandler { call, result ->
            when (call.method) {
                "btPermission" -> result.success(ensureBt())
                "btPaired" -> result.success(paired())
                "btConnect" -> connect(call.argument<String>("address") ?: "", result)
                "btDisconnect" -> {
                    disconnect()
                    result.success(true)
                }
                "notifyPermission" -> result.success(ensureNotify())
                "notify" -> {
                    notifyUser(call.argument<String>("title") ?: "", call.argument<String>("text") ?: "", call.argument<Int>("id") ?: 0)
                    result.success(true)
                }
                "abis" -> result.success(Build.SUPPORTED_ABIS.toList())
                "netInfo" -> result.success(netInfo())
                "charging" -> result.success(isCharging())
                "installApk" -> result.success(installApk(call.argument<String>("path") ?: ""))
                "beep" -> {
                    beep(call.argument<Int>("ms") ?: 180)
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, "fm/nmea").setStreamHandler(
            object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    sink = events
                }

                override fun onCancel(arguments: Any?) {
                    sink = null
                }
            })
    }

    /** Сеть: есть ли интернет, Wi-Fi/кабель, безлимитная (не мобильная) ли сеть. */
    @Suppress("DEPRECATION")
    private fun netInfo(): Map<String, Boolean> {
        return try {
            val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as android.net.ConnectivityManager
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) {
                val ni = cm.activeNetworkInfo
                val wifi = ni?.type == android.net.ConnectivityManager.TYPE_WIFI
                return mapOf("online" to (ni?.isConnected == true), "wifi" to wifi, "unmetered" to wifi)
            }
            val caps = cm.getNetworkCapabilities(cm.activeNetwork)
            val online = caps?.hasCapability(android.net.NetworkCapabilities.NET_CAPABILITY_INTERNET) == true
            val wifi = caps?.hasTransport(android.net.NetworkCapabilities.TRANSPORT_WIFI) == true ||
                caps?.hasTransport(android.net.NetworkCapabilities.TRANSPORT_ETHERNET) == true
            val unmetered = caps?.hasCapability(android.net.NetworkCapabilities.NET_CAPABILITY_NOT_METERED) == true
            mapOf("online" to online, "wifi" to wifi, "unmetered" to unmetered)
        } catch (e: Exception) {
            mapOf("online" to true, "wifi" to false, "unmetered" to false)
        }
    }

    /** Телефон на зарядке. */
    private fun isCharging(): Boolean {
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                (getSystemService(Context.BATTERY_SERVICE) as android.os.BatteryManager).isCharging
            } else {
                val i = registerReceiver(null, android.content.IntentFilter(Intent.ACTION_BATTERY_CHANGED))
                val st = i?.getIntExtra(android.os.BatteryManager.EXTRA_STATUS, -1) ?: -1
                st == android.os.BatteryManager.BATTERY_STATUS_CHARGING || st == android.os.BatteryManager.BATTERY_STATUS_FULL
            }
        } catch (e: Exception) {
            false
        }
    }

    /** Установка загруженного обновления поверх текущей версии. */
    private fun installApk(path: String): String {
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && !packageManager.canRequestPackageInstalls()) {
                startActivity(
                    Intent(android.provider.Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, android.net.Uri.parse("package:$packageName"))
                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                )
                return "perm"
            }
            val archive = java.io.File(path)
            val packageInfo = packageManager.getPackageArchiveInfo(archive.path, 0)
            if (packageInfo == null || packageInfo.packageName != packageName) return "wrong package"
            val uri = androidx.core.content.FileProvider.getUriForFile(this, "$packageName.fm_update", archive)
            val i = Intent(Intent.ACTION_VIEW)
                .setDataAndType(uri, "application/vnd.android.package-archive")
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
            startActivity(i)
            "ok"
        } catch (e: Exception) {
            "error: ${e.message}"
        }
    }

    private fun ensureNotify(): Boolean {
        if (Build.VERSION.SDK_INT < 33) return true
        if (checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED) return true
        requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 4712)
        return false
    }

    private fun notifyUser(title: String, text: String, id: Int) {
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= 26 && nm.getNotificationChannel("fleet") == null) {
            nm.createNotificationChannel(NotificationChannel("fleet", "Техника (Fort Monitor)", NotificationManager.IMPORTANCE_HIGH))
        }
        if (Build.VERSION.SDK_INT >= 33 &&
            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) return
        val intent = Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP)
        val pi = PendingIntent.getActivity(this, 0, intent, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        @Suppress("DEPRECATION")
        val b = if (Build.VERSION.SDK_INT >= 26) Notification.Builder(this, "fleet") else Notification.Builder(this)
        val n = b.setSmallIcon(applicationInfo.icon)
            .setContentTitle(title)
            .setContentText(text)
            .setStyle(Notification.BigTextStyle().bigText(text))
            .setAutoCancel(true)
            .setContentIntent(pi)
            .build()
        nm.notify(if (id == 0) (System.currentTimeMillis() % 100000).toInt() else id, n)
    }

    private fun adapter(): BluetoothAdapter? =
        (getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager)?.adapter

    private fun hasBt(): Boolean =
        if (Build.VERSION.SDK_INT >= 31)
            checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT) == PackageManager.PERMISSION_GRANTED
        else true

    private fun ensureBt(): Boolean {
        if (hasBt()) return true
        if (Build.VERSION.SDK_INT >= 31) {
            requestPermissions(arrayOf(Manifest.permission.BLUETOOTH_CONNECT, Manifest.permission.BLUETOOTH_SCAN), 4711)
        }
        return false
    }

    private fun paired(): List<Map<String, String>> {
        if (!hasBt()) return emptyList()
        return try {
            adapter()?.bondedDevices?.map {
                mapOf("name" to (it.name ?: it.address), "address" to it.address)
            } ?: emptyList()
        } catch (e: SecurityException) {
            emptyList()
        }
    }

    private fun connect(address: String, result: MethodChannel.Result) {
        disconnect()
        Thread {
            var replied = false
            try {
                if (!hasBt()) throw Exception("Нет разрешения Bluetooth")
                val dev = adapter()?.getRemoteDevice(address) ?: throw Exception("Bluetooth недоступен")
                val s = dev.createRfcommSocketToServiceRecord(sppUuid)
                try {
                    adapter()?.cancelDiscovery()
                } catch (e: SecurityException) {
                }
                s.connect()
                socket = s
                replied = true
                main.post { result.success(true) }
                val br = BufferedReader(InputStreamReader(s.inputStream))
                while (true) {
                    val line = br.readLine() ?: break
                    main.post { sink?.success(line) }
                }
            } catch (e: Exception) {
                val msg = e.message ?: e.toString()
                main.post {
                    if (!replied) result.error("bt", msg, null) else sink?.error("bt", msg, null)
                }
            }
        }.start()
    }

    private fun disconnect() {
        try {
            socket?.close()
        } catch (e: Exception) {
        }
        socket = null
    }

    private fun beep(ms: Int) {
        try {
            if (tone == null) tone = ToneGenerator(AudioManager.STREAM_NOTIFICATION, 90)
            tone?.startTone(ToneGenerator.TONE_PROP_BEEP, ms)
        } catch (e: Exception) {
        }
    }

    override fun onDestroy() {
        disconnect()
        tone?.release()
        super.onDestroy()
    }
}

/** Свой FileProvider для файла обновления (не конфликтует с провайдерами плагинов). */
class UpdateFileProvider : androidx.core.content.FileProvider()
