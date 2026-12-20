package net.nargan.luar

import android.app.ActivityManager
import android.bluetooth.BluetoothManager
import android.app.AlarmManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import androidx.core.content.FileProvider
import androidx.core.view.WindowCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity() {
    override fun onCreate(savedInstanceState: android.os.Bundle?) {
        val previous = live
        live = this
        super.onCreate(savedInstanceState)
        WindowCompat.setDecorFitsSystemWindows(window, false)
        // The installer "Open" button and a restored task can both appear.
        // Keep the one the person just opened and remove the other.
        if (previous != null && previous !== this && !previous.isFinishing && !previous.isChangingConfigurations) {
            previous.finishAndRemoveTask()
        }
    }

    override fun onResume() {
        super.onResume()
        closeOlderCopies()
    }

    override fun onDestroy() {
        if (live === this) live = null
        super.onDestroy()
    }

    // A second process does not share [live]. Keep the newest task that still
    // has an activity, and let the older one close itself.
    private fun closeOlderCopies() {
        if (Build.VERSION.SDK_INT < 29) return
        val manager = getSystemService(ACTIVITY_SERVICE) as ActivityManager
        val tasks = manager.appTasks.filter { it.taskInfo.numActivities > 0 }
        if (tasks.size <= 1) return
        var newest = taskId
        for (task in tasks) {
            val id = task.taskInfo.taskId
            if (id > newest) newest = id
        }
        if (taskId != newest) {
            finishAndRemoveTask()
            return
        }
        for (task in tasks) {
            if (task.taskInfo.taskId != taskId) task.finishAndRemoveTask()
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "net.nargan.luar/install")
            .setMethodCallHandler { call, result ->
                if (call.method == "sdk") {
                    result.success(Build.VERSION.SDK_INT)
                    return@setMethodCallHandler
                }
                if (call.method == "freeBytes") {
                    val stat = android.os.StatFs(applicationContext.filesDir.absolutePath)
                    result.success(stat.availableBytes)
                    return@setMethodCallHandler
                }
                if (call.method == "otherWindow") {
                    val manager = getSystemService(ACTIVITY_SERVICE) as ActivityManager
                    val count = if (Build.VERSION.SDK_INT >= 29) {
                        manager.appTasks.count { it.taskInfo.numActivities > 0 }
                    } else {
                        manager.appTasks.size
                    }
                    result.success(count > 1)
                    return@setMethodCallHandler
                }
                if (call.method == "close") {
                    result.success(null)
                    finishAndRemoveTask()
                    return@setMethodCallHandler
                }
                if (call.method == "bluetoothName") {
                    val manager = getSystemService(BLUETOOTH_SERVICE) as BluetoothManager
                    val adapter = manager.adapter
                    val next = call.argument<String>("name")
                    val current = try {
                        adapter?.name
                    } catch (_: SecurityException) {
                        null
                    }
                    if (adapter != null && !next.isNullOrEmpty()) {
                        try {
                            adapter.name = next
                        } catch (_: SecurityException) {
                        }
                    }
                    result.success(current)
                    return@setMethodCallHandler
                }
                if (call.method == "restart") {
                    result.success(null)
                    restartAfterStuckLock()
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

    // The lock file dies with this process. A new process opens the same chats.
    private fun restartAfterStuckLock() {
        try {
            stopService(Intent().setClassName(this, "com.pravera.flutter_foreground_task.service.ForegroundService"))
        } catch (_: Throwable) {
        }
        val launch = packageManager.getLaunchIntentForPackage(packageName) ?: return
        launch.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK)
        val pending = PendingIntent.getActivity(
            applicationContext,
            7101,
            launch,
            PendingIntent.FLAG_CANCEL_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val alarm = applicationContext.getSystemService(Context.ALARM_SERVICE) as AlarmManager
        val at = System.currentTimeMillis() + 400
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S && !alarm.canScheduleExactAlarms()) {
            alarm.set(AlarmManager.RTC_WAKEUP, at, pending)
        } else {
            alarm.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, pending)
        }
        Handler(Looper.getMainLooper()).post {
            android.os.Process.killProcess(android.os.Process.myPid())
            kotlin.system.exitProcess(0)
        }
    }

    companion object {
        private var live: MainActivity? = null
    }
}
