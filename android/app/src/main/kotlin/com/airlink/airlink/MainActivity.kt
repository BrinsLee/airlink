package com.airlink.airlink

import android.content.ContentValues
import android.content.Context
import android.net.Uri
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import android.provider.Settings
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.android.FlutterActivity
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.util.Locale

class MainActivity : FlutterActivity() {
    private var multicastLock: WifiManager.MulticastLock? = null
    private val downloadRelativeDirectory = "${Environment.DIRECTORY_DOWNLOADS}/AirLink"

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
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "airlink/device"
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "getDeviceName" -> result.success(resolveDeviceName())
                else -> result.notImplemented()
            }
        }
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "airlink/downloads"
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "publishFile" -> {
                    val sourcePath = call.argument<String>("sourcePath")
                    val fileName = call.argument<String>("fileName")
                    if (sourcePath.isNullOrBlank() || fileName.isNullOrBlank()) {
                        result.error("invalid_args", "sourcePath and fileName are required", null)
                        return@setMethodCallHandler
                    }
                    try {
                        result.success(publishFileToDownloads(File(sourcePath), sanitizeFileName(fileName)))
                    } catch (error: Exception) {
                        result.error("publish_failed", error.message, null)
                    }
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

    private fun resolveDeviceName(): String {
        val settingsName = Settings.Global.getString(contentResolver, "device_name")
            ?.trim()
            ?.takeIf { it.isUsefulDeviceName() }
        if (settingsName != null) return settingsName

        val manufacturer = Build.MANUFACTURER?.trim().orEmpty()
        val model = Build.MODEL?.trim().orEmpty()
        if (model.isBlank()) return "Android 设备"
        if (manufacturer.isBlank()) return model

        return if (model.lowercase(Locale.ROOT).startsWith(manufacturer.lowercase(Locale.ROOT))) {
            model
        } else {
            "$manufacturer $model"
        }
    }

    private fun String.isUsefulDeviceName(): Boolean {
        val normalized = lowercase(Locale.ROOT)
        return isNotBlank() &&
            normalized != "localhost" &&
            normalized != "android" &&
            normalized != "unknown"
    }

    private fun publishFileToDownloads(source: File, fileName: String): Map<String, String> {
        if (!source.exists()) {
            throw IllegalArgumentException("Source file does not exist: ${source.path}")
        }
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            publishFileWithMediaStore(source, fileName)
        } else {
            publishFileToPublicDownloads(source, fileName)
        }
    }

    private fun publishFileWithMediaStore(source: File, fileName: String): Map<String, String> {
        val resolver = applicationContext.contentResolver
        val displayName = nonConflictingMediaStoreName(fileName)
        val relativePath = "$downloadRelativeDirectory/"
        val values = ContentValues().apply {
            put(MediaStore.Downloads.DISPLAY_NAME, displayName)
            put(MediaStore.Downloads.MIME_TYPE, "application/octet-stream")
            put(MediaStore.Downloads.RELATIVE_PATH, relativePath)
            put(MediaStore.Downloads.IS_PENDING, 1)
        }
        val uri = resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
            ?: throw IllegalStateException("Unable to create Downloads entry")
        try {
            resolver.openOutputStream(uri)?.use { output ->
                FileInputStream(source).use { input -> input.copyTo(output) }
            } ?: throw IllegalStateException("Unable to open Downloads entry")

            val completedValues = ContentValues().apply {
                put(MediaStore.Downloads.IS_PENDING, 0)
            }
            resolver.update(uri, completedValues, null, null)
            return mapOf(
                "fileName" to displayName,
                "path" to "$downloadRelativeDirectory/$displayName",
                "uri" to uri.toString()
            )
        } catch (error: Exception) {
            resolver.delete(uri, null, null)
            throw error
        }
    }

    private fun publishFileToPublicDownloads(source: File, fileName: String): Map<String, String> {
        val directory = File(
            Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS),
            "AirLink"
        )
        if (!directory.exists() && !directory.mkdirs()) {
            throw IllegalStateException("Unable to create ${directory.path}")
        }

        val target = nonConflictingFile(directory, fileName)
        FileInputStream(source).use { input ->
            FileOutputStream(target).use { output -> input.copyTo(output) }
        }
        return mapOf(
            "fileName" to target.name,
            "path" to target.path,
            "uri" to Uri.fromFile(target).toString()
        )
    }

    private fun nonConflictingMediaStoreName(fileName: String): String {
        var candidate = fileName
        var index = 1
        while (mediaStoreDownloadExists(candidate)) {
            candidate = indexedFileName(fileName, index)
            index += 1
        }
        return candidate
    }

    private fun mediaStoreDownloadExists(fileName: String): Boolean {
        val projection = arrayOf(MediaStore.Downloads._ID)
        val selection = "${MediaStore.Downloads.DISPLAY_NAME}=? AND ${MediaStore.Downloads.RELATIVE_PATH}=?"
        val selectionArgs = arrayOf(fileName, "$downloadRelativeDirectory/")
        applicationContext.contentResolver.query(
            MediaStore.Downloads.EXTERNAL_CONTENT_URI,
            projection,
            selection,
            selectionArgs,
            null
        )?.use { cursor ->
            return cursor.moveToFirst()
        }
        return false
    }

    private fun nonConflictingFile(directory: File, fileName: String): File {
        var candidate = File(directory, fileName)
        var index = 1
        while (candidate.exists()) {
            candidate = File(directory, indexedFileName(fileName, index))
            index += 1
        }
        return candidate
    }

    private fun indexedFileName(fileName: String, index: Int): String {
        val dot = fileName.lastIndexOf('.')
        if (dot <= 0) return "$fileName ($index)"
        return "${fileName.substring(0, dot)} ($index)${fileName.substring(dot)}"
    }

    private fun sanitizeFileName(value: String): String {
        val sanitized = value.replace(Regex("[\\\\/:*?\"<>|]"), "_").trim()
        return sanitized.ifBlank { "airlink-file" }
    }
}
