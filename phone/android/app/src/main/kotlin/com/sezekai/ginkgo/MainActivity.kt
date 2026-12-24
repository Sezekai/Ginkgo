package com.sezekai.ginkgo

import android.content.ContentValues
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.MediaStore
import android.provider.Settings
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileInputStream
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    private val io = Executors.newSingleThreadExecutor()

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // ---- the updates kit (app-standards/updates/flutter/MainActivity.kt): opens Android's installer for the downloaded APK ----
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "app_updater").setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "canInstall" -> result.success(
                        Build.VERSION.SDK_INT < Build.VERSION_CODES.O || packageManager.canRequestPackageInstalls()
                    )
                    "openInstallSettings" -> {
                        val i = Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:$packageName"))
                        i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        startActivity(i)
                        result.success(true)
                    }
                    "install" -> {
                        val file = File(call.argument<String>("path")!!)
                        val uri = FileProvider.getUriForFile(this, "$packageName.updates", file)
                        val i = Intent(Intent.ACTION_VIEW)
                        i.setDataAndType(uri, "application/vnd.android.package-archive")
                        i.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
                        startActivity(i)
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                result.error("update", e.message, null)
            }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "ginkgo/native").setMethodCallHandler { call, result ->
            when (call.method) {
                // the name shown on the PC for this phone (the one set in the phone's settings, else its model)
                "deviceName" -> {
                    val name = try { Settings.Global.getString(contentResolver, Settings.Global.DEVICE_NAME) } catch (e: Exception) { null }
                    result.success(if (name.isNullOrBlank()) "${Build.MANUFACTURER} ${Build.MODEL}".trim() else name)
                }
                // a web page in the phone's browser (the download page for a new build)
                "openUrl" -> {
                    try {
                        startActivity(android.content.Intent(android.content.Intent.ACTION_VIEW, android.net.Uri.parse(call.argument<String>("url"))))
                        result.success(true)
                    } catch (e: Exception) { result.error("open", e.message ?: "No browser to open it", null) }
                }
                // a finished download, copied into Download/Ginkgo (no permission needed on Android 10 and later)
                "saveToDownloads" -> {
                    val path = call.argument<String>("path")!!
                    val name = call.argument<String>("name")!!
                    val mime = call.argument<String>("mime") ?: "application/octet-stream"
                    io.execute {
                        try {
                            val values = ContentValues().apply {
                                put(MediaStore.Downloads.DISPLAY_NAME, name)
                                put(MediaStore.Downloads.MIME_TYPE, mime)
                                put(MediaStore.Downloads.RELATIVE_PATH, "Download/Ginkgo")
                                put(MediaStore.Downloads.IS_PENDING, 1)
                            }
                            val uri = contentResolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
                                ?: throw Exception("Android didn't make the file in Downloads")
                            contentResolver.openOutputStream(uri).use { out ->
                                FileInputStream(File(path)).use { inp -> inp.copyTo(out!!, 1 shl 16) }
                            }
                            values.clear()
                            values.put(MediaStore.Downloads.IS_PENDING, 0)
                            contentResolver.update(uri, values, null, null)
                            runOnUiThread { result.success("Download/Ginkgo") }
                        } catch (e: Exception) {
                            runOnUiThread { result.error("save", e.message ?: "Couldn't save to Downloads", null) }
                        }
                    }
                }
                else -> result.notImplemented()
            }
        }
    }
}
