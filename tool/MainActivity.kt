package PACKAGE_NAME

import android.Manifest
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
