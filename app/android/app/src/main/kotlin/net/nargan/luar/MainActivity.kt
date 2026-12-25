package net.nargan.luar

import android.app.ActivityManager
import android.bluetooth.BluetoothManager
import android.app.AlarmManager
import android.app.PendingIntent
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.graphics.Bitmap
import android.media.MediaMetadataRetriever
import android.media.MediaMuxer
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import androidx.core.content.FileProvider
import androidx.core.view.WindowCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.nio.ByteBuffer
import kotlin.math.abs
import kotlin.math.max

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
        closeOlderCopies()
    }

    override fun onResume() {
        super.onResume()
        closeOlderCopies()
    }

    override fun onDestroy() {
        if (live === this) live = null
        audioWait?.success(null)
        audioWait = null
        super.onDestroy()
    }

    @Deprecated("FlutterActivity still delivers the document picker through this callback.")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != AUDIO_PICK) return
        val wait = audioWait
        audioWait = null
        if (wait == null) return
        if (resultCode != RESULT_OK || data == null) {
            wait.success(null)
            return
        }
        val uri = data.data ?: data.clipData?.takeIf { it.itemCount > 0 }?.getItemAt(0)?.uri
        if (uri == null) {
            wait.success(null)
            return
        }
        Thread {
            try {
                val saved = copyPickedAudio(uri)
                runOnUiThread { wait.success(saved) }
            } catch (error: Exception) {
                runOnUiThread { wait.error("pickAudio", "That audio file could not be opened.", error.message) }
            }
        }.start()
    }

    // A second process does not share [live]. Keep the newest task that still
    // has an activity, and let the older one close itself.
    private fun closeOlderCopies() {
        val manager = getSystemService(ACTIVITY_SERVICE) as ActivityManager
        val tasks = manager.appTasks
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
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "net.nargan.luar/media")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "peaks" -> {
                        val path = call.argument<String>("path").orEmpty()
                        val buckets = call.argument<Int>("buckets") ?: 48
                        Thread {
                            try {
                                val peaks = audioPeaks(path, buckets.coerceIn(8, 96))
                                runOnUiThread { result.success(peaks) }
                            } catch (error: Exception) {
                                runOnUiThread { result.error("peaks", "The sound could not be read.", error.message) }
                            }
                        }.start()
                    }
                    "duration" -> {
                        val path = call.argument<String>("path").orEmpty()
                        Thread {
                            try {
                                val ms = audioDuration(path)
                                runOnUiThread { result.success(ms) }
                            } catch (error: Exception) {
                                runOnUiThread { result.error("duration", "The sound length could not be read.", error.message) }
                            }
                        }.start()
                    }
                    "pickAudio" -> pickAudio(result)
                    "lastFrame" -> {
                        val path = call.argument<String>("path").orEmpty()
                        Thread {
                            try {
                                val frame = lastFrame(path)
                                runOnUiThread { result.success(frame) }
                            } catch (error: Exception) {
                                runOnUiThread { result.error("lastFrame", "The last frame could not be read.", error.message) }
                            }
                        }.start()
                    }
                    "fitAudio" -> {
                        val path = call.argument<String>("path").orEmpty()
                        val dest = call.argument<String>("dest").orEmpty()
                        val maxBytes = call.argument<Int>("maxBytes") ?: 0
                        Thread {
                            try {
                                val fitted = fitAudio(path, dest, maxBytes)
                                runOnUiThread { result.success(fitted) }
                            } catch (error: Exception) {
                                runOnUiThread { result.error("fitAudio", "That audio file could not be fitted.", error.message) }
                            }
                        }.start()
                    }
                    "save" -> {
                        val path = call.argument<String>("path").orEmpty()
                        val name = call.argument<String>("name").orEmpty()
                        val mime = call.argument<String>("mime") ?: "application/octet-stream"
                        Thread {
                            try {
                                val saved = saveDownload(path, name, mime)
                                runOnUiThread { result.success(saved) }
                            } catch (error: Exception) {
                                runOnUiThread { result.error("save", "The file could not be saved.", error.message) }
                            }
                        }.start()
                    }
                    "join" -> {
                        val first = call.argument<String>("first").orEmpty()
                        val second = call.argument<String>("second").orEmpty()
                        val dest = call.argument<String>("dest").orEmpty()
                        Thread {
                            try {
                                val ok = joinClips(first, second, dest)
                                runOnUiThread { result.success(ok) }
                            } catch (_: Exception) {
                                runOnUiThread { result.success(false) }
                            }
                        }.start()
                    }
                    else -> result.notImplemented()
                }
            }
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
            finishAndRemoveTask()
            android.os.Process.killProcess(android.os.Process.myPid())
            kotlin.system.exitProcess(0)
        }
    }

    private fun audioDuration(path: String): Int {
        val retriever = MediaMetadataRetriever()
        return try {
            retriever.setDataSource(path)
            retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toIntOrNull() ?: 0
        } finally {
            retriever.release()
        }
    }

    private fun audioPeaks(path: String, buckets: Int): List<Int> {
        val extractor = MediaExtractor()
        extractor.setDataSource(path)
        var track = -1
        var format: MediaFormat? = null
        for (index in 0 until extractor.trackCount) {
            val candidate = extractor.getTrackFormat(index)
            val mime = candidate.getString(MediaFormat.KEY_MIME) ?: continue
            if (mime.startsWith("audio/")) {
                track = index
                format = candidate
                break
            }
        }
        if (track < 0 || format == null) {
            extractor.release()
            return List(buckets) { 12 }
        }
        extractor.selectTrack(track)
        val mime = format.getString(MediaFormat.KEY_MIME) ?: "audio/mp4a-latm"
        val codec = MediaCodec.createDecoderByType(mime)
        codec.configure(format, null, null, 0)
        codec.start()
        val peaks = IntArray(buckets)
        val counts = IntArray(buckets)
        val duration = if (format.containsKey(MediaFormat.KEY_DURATION)) format.getLong(MediaFormat.KEY_DURATION) else audioDuration(path) * 1000L
        val span = max(duration, 1L)
        val info = MediaCodec.BufferInfo()
        var inputDone = false
        var outputDone = false
        try {
            while (!outputDone) {
                if (!inputDone) {
                    val input = codec.dequeueInputBuffer(10_000)
                    if (input >= 0) {
                        val buffer = codec.getInputBuffer(input)!!
                        val size = extractor.readSampleData(buffer, 0)
                        if (size < 0) {
                            codec.queueInputBuffer(input, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                            inputDone = true
                        } else {
                            codec.queueInputBuffer(input, 0, size, extractor.sampleTime, 0)
                            extractor.advance()
                        }
                    }
                }
                val output = codec.dequeueOutputBuffer(info, 10_000)
                if (output >= 0) {
                    val buffer = codec.getOutputBuffer(output)
                    if (buffer != null && info.size > 0) {
                        val bucket = ((info.presentationTimeUs.coerceAtLeast(0) * buckets) / span).toInt().coerceIn(0, buckets - 1)
                        peaks[bucket] = max(peaks[bucket], peakOf(buffer, info))
                        counts[bucket] += 1
                    }
                    codec.releaseOutputBuffer(output, false)
                    if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) outputDone = true
                }
            }
        } finally {
            codec.stop()
            codec.release()
            extractor.release()
        }
        val top = peaks.maxOrNull()?.coerceAtLeast(1) ?: 1
        return peaks.mapIndexed { index, value ->
            if (counts[index] == 0) 8 else (8 + (value * 92) / top).coerceIn(8, 100)
        }
    }

    private fun peakOf(buffer: ByteBuffer, info: MediaCodec.BufferInfo): Int {
        val start = info.offset
        val end = (info.offset + info.size).coerceAtMost(buffer.limit())
        var peak = 0
        var at = start
        while (at + 1 < end) {
            val sample = (buffer.get(at).toInt() and 0xff) or (buffer.get(at + 1).toInt() shl 8)
            val signed = if (sample >= 32768) sample - 65536 else sample
            peak = max(peak, abs(signed))
            at += 4
        }
        return peak
    }

    private var audioWait: MethodChannel.Result? = null

    private fun pickAudio(result: MethodChannel.Result) {
        if (audioWait != null) {
            result.error("pickAudio", "The audio picker is already open.", null)
            return
        }
        audioWait = result
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "*/*"
            putExtra(Intent.EXTRA_MIME_TYPES, AUDIO_MIMES)
            putExtra(Intent.EXTRA_ALLOW_MULTIPLE, false)
        }
        try {
            startActivityForResult(intent, AUDIO_PICK)
        } catch (error: Exception) {
            audioWait = null
            result.error("pickAudio", "That audio file could not be opened.", error.message)
        }
    }

    private fun copyPickedAudio(uri: Uri): Map<String, String> {
        val resolver = contentResolver
        var name = "audio"
        resolver.query(uri, null, null, null, null)?.use { cursor ->
            val index = cursor.getColumnIndex(android.provider.OpenableColumns.DISPLAY_NAME)
            if (index >= 0 && cursor.moveToFirst()) {
                val shown = cursor.getString(index)
                if (!shown.isNullOrBlank()) name = shown
            }
        }
        val mime = resolver.getType(uri) ?: "audio/*"
        val safe = name.replace(Regex("[\\\\/]"), "_")
        val dest = File(cacheDir, "picked-${System.currentTimeMillis()}-$safe")
        resolver.openInputStream(uri)?.use { input ->
            FileOutputStream(dest).use { output -> input.copyTo(output) }
        } ?: throw IllegalStateException("stream")
        if (!dest.isFile || dest.length() <= 0L) throw IllegalStateException("empty")
        return mapOf("path" to dest.absolutePath, "name" to safe, "mime" to mime)
    }

    private fun lastFrame(path: String): ByteArray? {
        val reader = MediaMetadataRetriever()
        return try {
            reader.setDataSource(path)
            val duration = reader.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull() ?: 0L
            val at = if (duration > 0) (duration - 1) * 1000 else 0L
            val bitmap = reader.getFrameAtTime(at, MediaMetadataRetriever.OPTION_CLOSEST) ?: return null
            val out = ByteArrayOutputStream()
            bitmap.compress(Bitmap.CompressFormat.JPEG, 80, out)
            bitmap.recycle()
            out.toByteArray()
        } finally {
            reader.release()
        }
    }

    private fun fitAudio(path: String, dest: String, maxBytes: Int): String? {
        val source = File(path)
        if (!source.isFile || maxBytes <= 0) return null
        if (source.length() <= maxBytes) {
            source.copyTo(File(dest), overwrite = true)
            return dest
        }
        val durationMs = audioDuration(path).coerceAtLeast(1)
        var bitRate = (((maxBytes - 4096).coerceAtLeast(8_000) * 8L) / (durationMs / 1000.0)).toInt()
        bitRate = bitRate.coerceIn(24_000, 128_000)
        repeat(4) {
            val out = File(dest)
            if (out.exists()) out.delete()
            if (transcodeAac(path, dest, bitRate) && out.isFile && out.length() in 1..maxBytes.toLong()) {
                return dest
            }
            bitRate = (bitRate * 3 / 4).coerceAtLeast(24_000)
        }
        return null
    }

    private fun transcodeAac(path: String, dest: String, bitRate: Int): Boolean {
        val extractor = MediaExtractor()
        var decoder: MediaCodec? = null
        var encoder: MediaCodec? = null
        var muxer: MediaMuxer? = null
        try {
            extractor.setDataSource(path)
            var track = -1
            var inputFormat: MediaFormat? = null
            for (index in 0 until extractor.trackCount) {
                val format = extractor.getTrackFormat(index)
                val mime = format.getString(MediaFormat.KEY_MIME) ?: continue
                if (mime.startsWith("audio/")) {
                    track = index
                    inputFormat = format
                    break
                }
            }
            val sourceFormat = inputFormat ?: return false
            if (track < 0) return false
            extractor.selectTrack(track)
            val mime = sourceFormat.getString(MediaFormat.KEY_MIME) ?: return false
            var sampleRate = if (sourceFormat.containsKey(MediaFormat.KEY_SAMPLE_RATE)) sourceFormat.getInteger(MediaFormat.KEY_SAMPLE_RATE) else 44100
            var channels = if (sourceFormat.containsKey(MediaFormat.KEY_CHANNEL_COUNT)) sourceFormat.getInteger(MediaFormat.KEY_CHANNEL_COUNT).coerceIn(1, 2) else 1
            decoder = MediaCodec.createDecoderByType(mime)
            val encoderFormat = MediaFormat.createAudioFormat(MediaFormat.MIMETYPE_AUDIO_AAC, sampleRate, channels)
            encoderFormat.setInteger(MediaFormat.KEY_AAC_PROFILE, android.media.MediaCodecInfo.CodecProfileLevel.AACObjectLC)
            encoderFormat.setInteger(MediaFormat.KEY_BIT_RATE, bitRate)
            encoderFormat.setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, 64 * 1024)
            encoder = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_AUDIO_AAC)
            muxer = MediaMuxer(dest, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
            var muxTrack = -1
            var muxStarted = false
            decoder.configure(sourceFormat, null, null, 0)
            encoder.configure(encoderFormat, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
            decoder.start()
            encoder.start()
            val info = MediaCodec.BufferInfo()
            var inputDone = false
            var decoderDone = false
            var encoderDone = false
            var encoderPts = 0L
            val deadline = System.currentTimeMillis() + 120_000

            fun drainEncoder(timeoutUs: Long): Boolean {
                while (true) {
                    if (System.currentTimeMillis() > deadline) return false
                    val encOut = encoder!!.dequeueOutputBuffer(info, timeoutUs)
                    when {
                        encOut == MediaCodec.INFO_TRY_AGAIN_LATER -> return true
                        encOut == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                            if (muxStarted) return false
                            muxTrack = muxer!!.addTrack(encoder!!.outputFormat)
                            muxer!!.start()
                            muxStarted = true
                        }
                        encOut < 0 -> return true
                        encOut >= 0 -> {
                            val encoded = encoder!!.getOutputBuffer(encOut)
                            if (encoded != null && info.size > 0 && muxStarted && info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG == 0) {
                                encoded.position(info.offset)
                                encoded.limit(info.offset + info.size)
                                muxer!!.writeSampleData(muxTrack, encoded, info)
                            }
                            encoder!!.releaseOutputBuffer(encOut, false)
                            if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) {
                                encoderDone = true
                                return true
                            }
                        }
                    }
                    if (timeoutUs == 0L && encOut == MediaCodec.INFO_TRY_AGAIN_LATER) return true
                }
            }

            fun queueEncoder(pcm: ByteBuffer?, offset: Int, size: Int, eos: Boolean): Boolean {
                var sent = 0
                while (sent < size || (eos && sent == 0 && size == 0)) {
                    if (System.currentTimeMillis() > deadline) return false
                    val encIn = encoder!!.dequeueInputBuffer(0)
                    if (encIn < 0) {
                        if (!drainEncoder(10_000)) return false
                        continue
                    }
                    val encBuf = encoder!!.getInputBuffer(encIn) ?: return false
                    encBuf.clear()
                    val chunk = if (pcm == null || size == 0) 0 else minOf(size - sent, encBuf.capacity())
                    if (chunk > 0 && pcm != null) {
                        pcm.position(offset + sent)
                        pcm.limit(offset + sent + chunk)
                        encBuf.put(pcm)
                    }
                    val flags = if (eos && sent + chunk >= size) MediaCodec.BUFFER_FLAG_END_OF_STREAM else 0
                    encoder!!.queueInputBuffer(encIn, 0, chunk, encoderPts, flags)
                    if (chunk > 0) {
                        encoderPts += 1_000_000L * (chunk / (2 * channels)) / sampleRate
                    }
                    sent += chunk
                    if (eos && size == 0) break
                }
                return true
            }

            while (!encoderDone) {
                if (System.currentTimeMillis() > deadline) return false
                if (!inputDone) {
                    val inIndex = decoder!!.dequeueInputBuffer(0)
                    if (inIndex >= 0) {
                        val buffer = decoder!!.getInputBuffer(inIndex) ?: return false
                        val size = extractor.readSampleData(buffer, 0)
                        if (size < 0) {
                            decoder!!.queueInputBuffer(inIndex, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                            inputDone = true
                        } else {
                            decoder!!.queueInputBuffer(inIndex, 0, size, extractor.sampleTime, 0)
                            extractor.advance()
                        }
                    }
                }
                if (!decoderDone) {
                    val outIndex = decoder!!.dequeueOutputBuffer(info, 10_000)
                    if (outIndex == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                        val decoded = decoder!!.outputFormat
                        if (decoded.containsKey(MediaFormat.KEY_SAMPLE_RATE)) sampleRate = decoded.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                        if (decoded.containsKey(MediaFormat.KEY_CHANNEL_COUNT)) channels = decoded.getInteger(MediaFormat.KEY_CHANNEL_COUNT).coerceIn(1, 2)
                    } else if (outIndex >= 0) {
                        val pcm = decoder!!.getOutputBuffer(outIndex)
                        val end = info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0
                        if (info.size > 0) {
                            if (!queueEncoder(pcm, info.offset, info.size, end)) return false
                        } else if (end) {
                            if (!queueEncoder(null, 0, 0, true)) return false
                        }
                        decoder!!.releaseOutputBuffer(outIndex, false)
                        if (end) decoderDone = true
                    }
                }
                if (!drainEncoder(if (decoderDone) 10_000 else 0)) return false
            }
            if (muxStarted) muxer!!.stop()
            return File(dest).length() > 0
        } catch (_: Exception) {
            return false
        } finally {
            try { decoder?.stop() } catch (_: Exception) {}
            try { decoder?.release() } catch (_: Exception) {}
            try { encoder?.stop() } catch (_: Exception) {}
            try { encoder?.release() } catch (_: Exception) {}
            try { muxer?.release() } catch (_: Exception) {}
            extractor.release()
        }
    }

    private fun saveDownload(path: String, name: String, mime: String): String {
        val source = File(path)
        if (!source.isFile) throw IllegalArgumentException("missing")
        val safe = name.ifEmpty { source.name }.replace(Regex("[\\\\/]"), "_")
        if (Build.VERSION.SDK_INT >= 29) {
            val values = ContentValues().apply {
                put(MediaStore.Downloads.DISPLAY_NAME, safe)
                put(MediaStore.Downloads.MIME_TYPE, mime)
                put(MediaStore.Downloads.IS_PENDING, 1)
            }
            val uri = contentResolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
                ?: throw IllegalStateException("downloads")
            contentResolver.openOutputStream(uri)?.use { output ->
                FileInputStream(source).use { input -> input.copyTo(output) }
            }
            values.clear()
            values.put(MediaStore.Downloads.IS_PENDING, 0)
            contentResolver.update(uri, values, null, null)
            return safe
        }
        val folder = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)
        folder.mkdirs()
        val dest = File(folder, safe)
        source.copyTo(dest, overwrite = true)
        return dest.absolutePath
    }

    private fun joinClips(first: String, second: String, dest: String): Boolean {
        if (!File(first).isFile || !File(second).isFile) return false
        val muxer = MediaMuxer(dest, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
        val tracks = HashMap<Int, Int>()
        var offset = 0L
        try {
            offset = copyClip(first, muxer, tracks, 0L, true)
            if (offset <= 0L) return false
            copyClip(second, muxer, tracks, offset, false)
            muxer.stop()
            return File(dest).length() > 0
        } finally {
            try { muxer.release() } catch (_: Exception) {}
        }
    }

    private fun copyClip(path: String, muxer: MediaMuxer, tracks: HashMap<Int, Int>, offset: Long, start: Boolean): Long {
        val extractor = MediaExtractor()
        extractor.setDataSource(path)
        var end = offset
        try {
            if (start) {
                for (index in 0 until extractor.trackCount) {
                    tracks[index] = muxer.addTrack(extractor.getTrackFormat(index))
                }
                muxer.start()
            }
            val buffer = ByteBuffer.allocate(1024 * 1024)
            val info = MediaCodec.BufferInfo()
            for (index in 0 until extractor.trackCount) {
                extractor.selectTrack(index)
                val mapped = tracks[index] ?: continue
                while (true) {
                    val size = extractor.readSampleData(buffer, 0)
                    if (size < 0) break
                    info.offset = 0
                    info.size = size
                    info.presentationTimeUs = extractor.sampleTime + offset
                    info.flags = extractor.sampleFlags
                    muxer.writeSampleData(mapped, buffer, info)
                    end = max(end, info.presentationTimeUs)
                    extractor.advance()
                }
                extractor.unselectTrack(index)
            }
        } finally {
            extractor.release()
        }
        return end
    }

    companion object {
        private var live: MainActivity? = null
        private const val AUDIO_PICK = 7142
        private val AUDIO_MIMES = arrayOf(
            "audio/*",
            "application/ogg",
            "application/x-ogg",
            "application/mp4",
            "audio/mp4",
            "audio/x-m4a",
            "audio/m4a",
            "audio/aac",
            "audio/mpeg",
            "audio/ogg",
            "audio/opus",
            "audio/wav",
            "audio/x-wav",
            "audio/flac",
            "audio/x-flac",
            "audio/amr",
            "audio/3gpp",
            "audio/webm",
            "audio/x-ms-wma",
            "audio/aiff",
            "audio/x-aiff",
            "audio/x-caf",
        )
    }
}
