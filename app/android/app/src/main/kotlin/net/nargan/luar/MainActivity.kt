package net.nargan.luar

import android.app.ActivityManager
import android.content.Intent
import android.net.Uri
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "net.nargan.luar/install")
            .setMethodCallHandler { call, result ->
                if (call.method == "freeBytes") {
                    val stat = android.os.StatFs(applicationContext.filesDir.absolutePath)
                    result.success(stat.availableBytes)
                    return@setMethodCallHandler
                }
                if (call.method == "otherWindow") {
                    val manager = getSystemService(ACTIVITY_SERVICE) as ActivityManager
                    result.success(manager.appTasks.size > 1)
                    return@setMethodCallHandler
                }
                if (call.method == "close") {
                    result.success(null)
                    finishAndRemoveTask()
                    return@setMethodCallHandler
                }
                if (call.method != "install") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val path = call.argument<String>("path")
                if (path.isNullOrEmpty()) {
                    result.error("path", "The update file is missing.", null)
                    return@setMethodCallHandler
                }
                try {
                    val file = File(path)
                    val uri: Uri = FileProvider.getUriForFile(this, "$packageName.fileprovider", file)
                    val intent = Intent(Intent.ACTION_VIEW).apply {
                        setDataAndType(uri, "application/vnd.android.package-archive")
                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    }
                    startActivity(intent)
                    result.success(null)
                    finishAndRemoveTask()
                } catch (error: Exception) {
                    result.error("install", "Android did not open the package installer.", error.message)
                }
            }
    }
}
