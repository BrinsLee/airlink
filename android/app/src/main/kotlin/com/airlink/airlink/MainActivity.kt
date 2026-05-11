package com.airlink.airlink

import android.content.ContentValues
import android.content.Context
import android.net.Uri
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.android.FlutterActivity
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileInputStream

class MainActivity : FlutterActivity() {
    private var multicastLock: WifiManager.MulticastLock? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "airlink/downloads"
        ).setMethodCallHandler { call, result ->
            if (call.method != "saveToDownloads") {
                result.notImplemented()
                return@setMethodCallHandler
            }

            val sourcePath = call.argument<String>("sourcePath")
            val fileName = call.argument<String>("fileName")
            val mimeType = call.argument<String>("mimeType") ?: "application/octet-stream"

            if (sourcePath.isNullOrBlank() || fileName.isNullOrBlank()) {
                result.error("bad_args", "Missing sourcePath or fileName", null)
                return@setMethodCallHandler
            }

            try {
                val saved = saveToDownloads(sourcePath, sanitizeFileName(fileName), mimeType)
                result.success(saved)
            } catch (error: Exception) {
                result.error("save_failed", error.message, null)
            }
        }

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

    private fun saveToDownloads(
        sourcePath: String,
        fileName: String,
        mimeType: String
    ): Map<String, String> {
        val source = File(sourcePath)
        if (!source.exists()) {
            throw IllegalArgumentException("Source file does not exist")
        }

        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            saveWithMediaStore(source, fileName, mimeType)
        } else {
            saveWithPublicDirectory(source, fileName)
        }
    }

    private fun saveWithMediaStore(
        source: File,
        fileName: String,
        mimeType: String
    ): Map<String, String> {
        val displayName = uniqueMediaStoreName(fileName)
        val relativePath = "${Environment.DIRECTORY_DOWNLOADS}/AirLink"
        val values = ContentValues().apply {
            put(MediaStore.MediaColumns.DISPLAY_NAME, displayName)
            put(MediaStore.MediaColumns.MIME_TYPE, mimeType)
            put(MediaStore.MediaColumns.RELATIVE_PATH, relativePath)
            put(MediaStore.MediaColumns.IS_PENDING, 1)
        }

        val resolver = applicationContext.contentResolver
        val uri: Uri = resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
            ?: throw IllegalStateException("Unable to create download entry")

        try {
            resolver.openOutputStream(uri)?.use { output ->
                FileInputStream(source).use { input -> input.copyTo(output) }
            } ?: throw IllegalStateException("Unable to open download entry")

            values.clear()
            values.put(MediaStore.MediaColumns.IS_PENDING, 0)
            resolver.update(uri, values, null, null)
        } catch (error: Exception) {
            resolver.delete(uri, null, null)
            throw error
        }

        return mapOf(
            "fileName" to displayName,
            "path" to "Download/AirLink/$displayName",
            "uri" to uri.toString()
        )
    }

    private fun saveWithPublicDirectory(source: File, fileName: String): Map<String, String> {
        val directory = File(
            Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS),
            "AirLink"
        )
        if (!directory.exists()) {
            directory.mkdirs()
        }

        val target = nonConflictingFile(directory, fileName)
        source.copyTo(target, overwrite = false)
        return mapOf(
            "fileName" to target.name,
            "path" to target.absolutePath
        )
    }

    private fun uniqueMediaStoreName(fileName: String): String {
        var candidate = fileName
        var index = 1
        while (mediaStoreNameExists(candidate)) {
            val dot = fileName.lastIndexOf('.')
            val stem = if (dot <= 0) fileName else fileName.substring(0, dot)
            val extension = if (dot <= 0) "" else fileName.substring(dot)
            candidate = "$stem ($index)$extension"
            index++
        }
        return candidate
    }

    private fun mediaStoreNameExists(fileName: String): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return false
        val projection = arrayOf(MediaStore.MediaColumns._ID)
        val selection =
            "${MediaStore.MediaColumns.DISPLAY_NAME}=? AND ${MediaStore.MediaColumns.RELATIVE_PATH}=?"
        val args = arrayOf(fileName, "${Environment.DIRECTORY_DOWNLOADS}/AirLink/")

        applicationContext.contentResolver.query(
            MediaStore.Downloads.EXTERNAL_CONTENT_URI,
            projection,
            selection,
            args,
            null
        )?.use { cursor ->
            return cursor.moveToFirst()
        }
        return false
    }

    private fun nonConflictingFile(directory: File, fileName: String): File {
        var candidate = File(directory, fileName)
        if (!candidate.exists()) return candidate

        val dot = fileName.lastIndexOf('.')
        val stem = if (dot <= 0) fileName else fileName.substring(0, dot)
        val extension = if (dot <= 0) "" else fileName.substring(dot)
        var index = 1
        while (candidate.exists()) {
            candidate = File(directory, "$stem ($index)$extension")
            index++
        }
        return candidate
    }

    private fun sanitizeFileName(value: String): String {
        return value.replace(Regex("""[\\/:*?"<>|]"""), "_").trim().ifEmpty {
            "airlink-file"
        }
    }
}
