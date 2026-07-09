package com.airlink.airlink

import android.content.Context
import android.net.wifi.WifiManager
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.android.FlutterActivity
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var multicastLock: WifiManager.MulticastLock? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "airlink/network"
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "acquireWifiMulticastLock" -> {
                    acquireWifiMulticastLock()
                    result.success(null)
                }
                "releaseWifiMulticastLock" -> {
                    releaseWifiMulticastLock()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun onDestroy() {
        releaseWifiMulticastLock()
        super.onDestroy()
    }

    private fun acquireWifiMulticastLock() {
        if (multicastLock?.isHeld == true) return

        val wifiManager =
            applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
        multicastLock = wifiManager?.createMulticastLock("airlink-discovery")?.apply {
            setReferenceCounted(false)
            acquire()
        }
    }

    private fun releaseWifiMulticastLock() {
        multicastLock?.let { lock ->
            if (lock.isHeld) {
                lock.release()
            }
        }
        multicastLock = null
    }
}
