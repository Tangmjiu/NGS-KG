// Copyright (c) 2025-2026 mjiutang
// SPDX-License-Identifier: MIT

package com.mjiutang.ngskg

import android.Manifest
import android.app.Activity
import android.app.AlertDialog
import android.content.ContentUris
import android.content.Intent
import android.content.SharedPreferences
import android.content.pm.PackageManager
import android.database.Cursor
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.os.Build
import android.provider.MediaStore
import android.provider.Settings
import android.util.Log
import androidx.core.content.ContextCompat
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.PluginRegistry
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.InputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.Locale

/**
 * MediaStore scanner and metadata reader. Reads only audio media permission and uses
 * content URIs for playback so scoped storage never depends on DATA being exposed.
 */
class LocalAudioMetadata : FlutterPlugin, ActivityAware,
    PluginRegistry.RequestPermissionsResultListener {
    private lateinit var channel: MethodChannel
    private var activity: Activity? = null
    private var permissionBinding: ActivityPluginBinding? = null
    private var pendingPermissionResult: MethodChannel.Result? = null
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel = MethodChannel(binding.binaryMessenger, CHANNEL)
        channel.setMethodCallHandler(::onMethodCall)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel.setMethodCallHandler(null)
        pendingPermissionResult?.error("DETACHED", "Metadata plugin detached", null)
        pendingPermissionResult = null
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activity = binding.activity
        permissionBinding = binding
        binding.addRequestPermissionsResultListener(this)
    }

    override fun onDetachedFromActivityForConfigChanges() = detachActivity()
    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) =
        onAttachedToActivity(binding)
    override fun onDetachedFromActivity() = detachActivity()

    private fun detachActivity() {
        permissionBinding?.removeRequestPermissionsResultListener(this)
        permissionBinding = null
        activity = null
        pendingPermissionResult?.error("NO_ACTIVITY", "Activity detached", null)
        pendingPermissionResult = null
    }

    private fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val host = activity
        if (host == null) {
            result.error("NO_ACTIVITY", "An attached Activity is required", null)
            return
        }
        when (call.method) {
            "scanMediaStore" -> {
                if (hasAudioPermission(host)) {
                    scanInBackground(host, result)
                } else {
                    requestAudioPermission(host, result)
                }
            }
            "readMetadata" -> {
                val source = call.argument<String>("uri")
                    ?: call.argument<String>("path")
                if (source.isNullOrBlank()) {
                    result.error("INVALID_ARG", "uri or path required", null)
                    return
                }
                scope.launch {
                    try {
                        val metadata = readMetadata(host, source)
                        host.runOnUiThread { result.success(metadata) }
                    } catch (error: Exception) {
                        Log.w(TAG, "Could not read metadata for $source", error)
                        host.runOnUiThread { result.error("READ_FAILED", error.message, null) }
                    }
                }
            }
            "readCompanionLyrics" -> {
                val args = call.arguments as? Map<*, *>
                val sourcePath = args?.get("sourcePath") as? String
                val displayName = args?.get("displayName") as? String
                val relativePath = args?.get("relativePath") as? String
                if (displayName.isNullOrBlank()) {
                    result.error("INVALID_ARG", "displayName required", null)
                    return
                }
                scope.launch {
                    val lyrics = runCatching {
                        readCompanionLyrics(host, sourcePath, displayName, relativePath)
                    }.onFailure { Log.w(TAG, "Could not read companion LRC", it) }.getOrNull()
                    host.runOnUiThread { result.success(lyrics) }
                }
            }
            else -> result.notImplemented()
        }
    }

    private fun hasAudioPermission(host: Activity): Boolean = ContextCompat.checkSelfPermission(
        host, audioPermission()
    ) == PackageManager.PERMISSION_GRANTED

    private fun requestAudioPermission(host: Activity, result: MethodChannel.Result) {
        if (pendingPermissionResult != null) {
            result.error("PERMISSION_BUSY", "An audio permission request is already active", null)
            return
        }
        pendingPermissionResult = result
        val permission = audioPermission()
        val preferences = host.getSharedPreferences(PREFERENCES, Activity.MODE_PRIVATE)
        val previouslyRequested = preferences.getBoolean(permission, false)

        if (previouslyRequested && !host.shouldShowRequestPermissionRationale(permission)) {
            showSettingsRationale(host)
            return
        }
        if (host.shouldShowRequestPermissionRationale(permission)) {
            AlertDialog.Builder(host)
                .setTitle("允许读取本地音乐")
                .setMessage("需要音频读取权限，才能扫描并播放此设备中的音乐文件。")
                .setPositiveButton("继续") { _, _ -> launchPermissionRequest(host, preferences) }
                .setNegativeButton("取消") { _, _ -> finishPermissionDenied() }
                .setOnCancelListener { finishPermissionDenied() }
                .show()
            return
        }
        launchPermissionRequest(host, preferences)
    }

    private fun launchPermissionRequest(
        host: Activity,
        preferences: SharedPreferences
    ) {
        val permission = audioPermission()
        preferences.edit().putBoolean(permission, true).apply()
        host.requestPermissions(arrayOf(permission), REQUEST_AUDIO_PERMISSION)
    }

    private fun showSettingsRationale(host: Activity) {
        AlertDialog.Builder(host)
            .setTitle("无法读取本地音乐")
            .setMessage("音频读取权限已关闭。请在系统应用设置中允许访问音乐和音频。")
            .setPositiveButton("打开设置") { _, _ ->
                finishPermissionDenied()
                val intent = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                    data = Uri.fromParts("package", host.packageName, null)
                }
                host.startActivity(intent)
            }
            .setNegativeButton("取消") { _, _ -> finishPermissionDenied() }
            .setOnCancelListener { finishPermissionDenied() }
            .show()
    }

    private fun finishPermissionDenied() {
        val result = pendingPermissionResult
        pendingPermissionResult = null
        result?.error("PERMISSION_DENIED", "Audio permission is not granted", null)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ): Boolean {
        if (requestCode != REQUEST_AUDIO_PERMISSION) return false
        val result = pendingPermissionResult ?: return true
        val host = activity
        if (host != null && grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED) {
            pendingPermissionResult = null
            scanInBackground(host, result)
        } else {
            finishPermissionDenied()
        }
        return true
    }

    private fun scanInBackground(host: Activity, result: MethodChannel.Result) {
        scope.launch {
            try {
                val records = queryMediaStore(host)
                host.runOnUiThread { result.success(records) }
            } catch (error: SecurityException) {
                Log.w(TAG, "Audio access was revoked while scanning", error)
                host.runOnUiThread { result.error("PERMISSION_DENIED", error.message, null) }
            } catch (error: Exception) {
                Log.e(TAG, "MediaStore scan failed", error)
                host.runOnUiThread { result.error("SCAN_FAILED", error.message, null) }
            }
        }
    }

    private fun queryMediaStore(host: Activity): List<Map<String, Any?>> {
        val resolver = host.contentResolver
        val collection = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            MediaStore.Audio.Media.getContentUri(MediaStore.VOLUME_EXTERNAL)
        } else {
            MediaStore.Audio.Media.EXTERNAL_CONTENT_URI
        }
        val projection = buildList {
            add(MediaStore.Audio.Media._ID)
            add(MediaStore.Audio.Media.DISPLAY_NAME)
            add(MediaStore.Audio.Media.TITLE)
            add(MediaStore.Audio.Media.ARTIST)
            add(MediaStore.Audio.Media.ALBUM)
            add(MediaStore.Audio.Media.DURATION)
            add(MediaStore.Audio.Media.SIZE)
            add(MediaStore.Audio.Media.MIME_TYPE)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                add(MediaStore.Audio.Media.RELATIVE_PATH)
            }
            add(MediaStore.Audio.Media.DATA)
        }
        val cursor = try {
            resolver.query(collection, projection.toTypedArray(), null, null,
                "${MediaStore.Audio.Media.TITLE} ASC")
        } catch (error: IllegalArgumentException) {
            // Some OEM providers remove DATA/RELATIVE_PATH from their projection.
            Log.i(TAG, "Retrying MediaStore query without legacy path columns", error)
            resolver.query(collection, projection.filterNot {
                it == MediaStore.Audio.Media.DATA || it == MediaStore.Audio.Media.RELATIVE_PATH
            }.toTypedArray(), null, null, "${MediaStore.Audio.Media.TITLE} ASC")
        }
        cursor ?: return emptyList()
        cursor.use { rows ->
            val records = ArrayList<Map<String, Any?>>(rows.count)
            while (rows.moveToNext()) {
                val id = rows.long(MediaStore.Audio.Media._ID) ?: continue
                val displayName = rows.string(MediaStore.Audio.Media.DISPLAY_NAME) ?: continue
                val sourceUri = ContentUris.withAppendedId(collection, id)
                records.add(mapOf(
                    "id" to id,
                    "uri" to sourceUri.toString(),
                    "displayName" to displayName,
                    "title" to rows.string(MediaStore.Audio.Media.TITLE),
                    "artist" to rows.string(MediaStore.Audio.Media.ARTIST),
                    "album" to rows.string(MediaStore.Audio.Media.ALBUM),
                    "duration" to rows.long(MediaStore.Audio.Media.DURATION),
                    "size" to rows.long(MediaStore.Audio.Media.SIZE),
                    "mimeType" to rows.string(MediaStore.Audio.Media.MIME_TYPE),
                    "relativePath" to rows.string(MediaStore.Audio.Media.RELATIVE_PATH),
                    "sourcePath" to rows.string(MediaStore.Audio.Media.DATA)
                ))
            }
            return records
        }
    }

    private fun readMetadata(host: Activity, source: String): Map<String, Any?> {
        val retriever = MediaMetadataRetriever()
        try {
            if (source.startsWith("content://")) {
                retriever.setDataSource(host, Uri.parse(source))
            } else {
                retriever.setDataSource(source)
            }
            return mapOf(
                "title" to retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_TITLE)
                    ?.takeIf(String::isNotBlank),
                "artist" to retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_ARTIST)
                    ?.takeIf(String::isNotBlank),
                "album" to retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_ALBUM)
                    ?.takeIf(String::isNotBlank),
                "duration" to retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)
                    ?.toLongOrNull(),
                "bitrate" to retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_BITRATE)
                    ?.toIntOrNull()?.div(1000),
                "albumArt" to runCatching { retriever.embeddedPicture }
                    .getOrNull()?.takeIf { it.size <= MAX_ART_BYTES },
                // Tag decoding is best-effort: unreadable lyric bytes must not discard
                // title, duration or embedded artwork already returned by the retriever.
                "lyrics" to runCatching { readEmbeddedLyrics(host, source) }.getOrNull()
            )
        } finally {
            retriever.release()
        }
    }

    private fun readEmbeddedLyrics(host: Activity, source: String): String? {
        val input = if (source.startsWith("content://")) {
            host.contentResolver.openInputStream(Uri.parse(source))
        } else {
            File(source).inputStream()
        } ?: return null
        input.buffered().use { stream ->
            val signature = stream.readExact(4) ?: return null
            return when {
                String(signature, 0, 3, Charsets.US_ASCII) == "ID3" -> {
                    val header = signature + (stream.readExact(6) ?: return null)
                    val tagSize = syncSafe(header, 6)
                    if (tagSize > MAX_ID3_BYTES) return null
                    val tag = stream.readExact(tagSize) ?: return null
                    readId3Lyrics(header + tag)
                }
                String(signature, Charsets.US_ASCII) == "fLaC" -> readFlacLyrics(stream)
                else -> null
            }
        }
    }

    private fun readCompanionLyrics(
        host: Activity,
        sourcePath: String?,
        displayName: String,
        relativePath: String?
    ): String? {
        val stem = displayName.substringBeforeLast('.', displayName)
        if (stem.isBlank() || File(displayName).name != displayName) return null
        val lrcName = "$stem.lrc"
        if (!sourcePath.isNullOrBlank()) {
            File(sourcePath).parentFile?.let { directory ->
                for (name in listOf(lrcName, "$stem.LRC")) {
                    val text = runCatching {
                        File(directory, name).inputStream().use { it.readLrcText() }
                    }.getOrNull()
                    if (text != null) return text
                }
            }
        }

        // Non-media documents might not be visible under scoped storage.
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q || relativePath == null) return null
        val selection = "${MediaStore.Files.FileColumns.DISPLAY_NAME}=? AND " +
            "${MediaStore.Files.FileColumns.RELATIVE_PATH}=?"
        val uri = MediaStore.Files.getContentUri(MediaStore.VOLUME_EXTERNAL)
        val cursor = host.contentResolver.query(
            uri,
            arrayOf(MediaStore.Files.FileColumns._ID),
            selection,
            arrayOf(lrcName, relativePath.orEmpty()),
            null
        ) ?: return null
        cursor.use {
            if (!it.moveToFirst()) return null
            val id = it.getLong(0)
            val lrcUri = ContentUris.withAppendedId(uri, id)
            return host.contentResolver.openInputStream(lrcUri)?.use { it.readLrcText() }
        }
    }

    private fun readId3Lyrics(data: ByteArray): String? {
        if (data.size < 10 || data[0] != 'I'.code.toByte() ||
            data[1] != 'D'.code.toByte() || data[2] != '3'.code.toByte()) return null
        val version = data[3].toInt() and 0xff
        if (version !in 3..4) return null
        val tagSize = syncSafe(data, 6)
        val limit = (10 + tagSize).coerceAtMost(data.size)
        var offset = 10
        while (offset + 10 <= limit) {
            val frameId = String(data, offset, 4, Charsets.ISO_8859_1)
            if (frameId.all { it == '\u0000' }) break
            val frameSize = if (version == 4) syncSafe(data, offset + 4) else int32(data, offset + 4)
            offset += 10
            if (frameSize <= 0 || offset + frameSize > limit) break
            val frame = data.copyOfRange(offset, offset + frameSize)
            val lyrics = when (frameId) {
                "USLT" -> parseUslt(frame)
                "SYLT" -> parseSynchronizedLyrics(frame)
                "TXXX" -> parseUserText(frame)
                else -> null
            }
            if (!lyrics.isNullOrBlank()) return lyrics
            offset += frameSize
        }
        return null
    }

    private fun parseUslt(frame: ByteArray): String? {
        if (frame.size < 5) return null
        val encoding = frame[0].toInt() and 0xff
        val descriptionStart = 4
        val terminatorLength = if (encoding == 1 || encoding == 2) 2 else 1
        val textStart = findTerminator(frame, descriptionStart, terminatorLength) + terminatorLength
        if (textStart <= terminatorLength || textStart > frame.size) return null
        return decodeText(frame.copyOfRange(textStart, frame.size), encoding).trim('\u0000', '\n', '\r')
    }

    private fun parseSynchronizedLyrics(frame: ByteArray): String? {
        if (frame.size < 7) return null
        val encoding = frame[0].toInt() and 0xff
        val timestampFormat = frame[4].toInt() and 0xff
        // ID3 SYLT format 2 stores milliseconds; format 1 stores MPEG frames.
        if (timestampFormat != 2) return null
        val terminatorLength = if (encoding == 1 || encoding == 2) 2 else 1
        val descriptionStart = 6
        val entriesStart = findTerminator(frame, descriptionStart, terminatorLength) +
            terminatorLength
        if (entriesStart <= descriptionStart || entriesStart > frame.size) return null

        val lines = mutableListOf<String>()
        var offset = entriesStart
        while (offset < frame.size && lines.sumOf { it.length } < MAX_SYNCED_LYRIC_BYTES) {
            val terminator = findTerminator(frame, offset, terminatorLength)
            if (terminator < offset || terminator + terminatorLength + 4 > frame.size) break
            val text = decodeText(frame.copyOfRange(offset, terminator), encoding)
            offset = terminator + terminatorLength
            val timestamp = int32(frame, offset).toLong() and 0xffffffffL
            offset += 4
            if (text.isBlank()) continue
            val millis = timestamp % 1000
            val seconds = timestamp / 1000
            val minutes = seconds / 60
            val hundredths = millis / 10
            lines.add(
                String.format(
                    Locale.US,
                    "[%02d:%02d.%02d]%s",
                    minutes,
                    seconds % 60,
                    hundredths,
                    text,
                ),
            )
        }
        return lines.joinToString("\n").takeIf(String::isNotBlank)
    }

    private fun parseUserText(frame: ByteArray): String? {
        if (frame.size < 2) return null
        val encoding = frame[0].toInt() and 0xff
        val terminatorLength = if (encoding == 1 || encoding == 2) 2 else 1
        val valueStart = findTerminator(frame, 1, terminatorLength) + terminatorLength
        if (valueStart <= terminatorLength || valueStart > frame.size) return null
        val description = decodeText(frame.copyOfRange(1, valueStart - terminatorLength), encoding)
        if (!description.contains("lyric", ignoreCase = true)) return null
        return decodeText(frame.copyOfRange(valueStart, frame.size), encoding).trim('\u0000', '\n', '\r')
    }

    private fun findTerminator(data: ByteArray, start: Int, length: Int): Int {
        var i = start
        while (i + length <= data.size) {
            if ((0 until length).all { data[i + it] == 0.toByte() }) return i
            i += length
        }
        return data.size - length
    }

    private fun decodeText(data: ByteArray, encoding: Int): String = when (encoding) {
        0 -> String(data, Charsets.ISO_8859_1)
        1 -> String(data, Charsets.UTF_16)
        2 -> String(data, Charsets.UTF_16BE)
        else -> String(data, Charsets.UTF_8)
    }

    private fun readFlacLyrics(stream: InputStream): String? {
        var remaining = MAX_ID3_BYTES * 4
        while (remaining >= 4) {
            val header = stream.readExact(4) ?: return null
            val flags = header[0].toInt() and 0xff
            val length = ((header[1].toInt() and 0xff) shl 16) or
                ((header[2].toInt() and 0xff) shl 8) or (header[3].toInt() and 0xff)
            remaining -= 4 + length
            if (remaining < 0) return null
            if ((flags and 0x7f) == 4 && length <= MAX_ID3_BYTES) {
                val block = stream.readExact(length) ?: return null
                return readVorbisComments(block)
            }
            if ((flags and 0x80) != 0 || !stream.skipExact(length)) return null
        }
        return null
    }

    private fun readVorbisComments(data: ByteArray): String? {
        val block = ByteBuffer.wrap(data).order(ByteOrder.LITTLE_ENDIAN)
        if (block.remaining() < 8) return null
        val vendorLength = block.int
        if (vendorLength < 0 || vendorLength > block.remaining() - 4) return null
        block.position(block.position() + vendorLength)
        val count = block.int
        if (count !in 0..100_000) return null
        repeat(count) {
            if (block.remaining() < 4) return null
            val length = block.int
            if (length < 0 || length > block.remaining()) return null
            val start = block.position()
            block.position(start + length)
            if (length <= MAX_LYRIC_BYTES) {
                val comment = String(data, start, length, Charsets.UTF_8)
                val key = comment.substringBefore('=')
                if (key.equals("LYRICS", true) || key.equals("UNSYNCEDLYRICS", true)) {
                    val lyrics = comment.substringAfter('=', "")
                    if (lyrics.isNotBlank()) return lyrics
                }
            }
        }
        return null
    }

    private fun syncSafe(data: ByteArray, offset: Int): Int =
        ((data[offset].toInt() and 0x7f) shl 21) or
            ((data[offset + 1].toInt() and 0x7f) shl 14) or
            ((data[offset + 2].toInt() and 0x7f) shl 7) or
            (data[offset + 3].toInt() and 0x7f)

    private fun int32(data: ByteArray, offset: Int): Int =
        ((data[offset].toInt() and 0xff) shl 24) or
            ((data[offset + 1].toInt() and 0xff) shl 16) or
            ((data[offset + 2].toInt() and 0xff) shl 8) or
            (data[offset + 3].toInt() and 0xff)

    private fun InputStream.readExact(size: Int): ByteArray? {
        val bytes = ByteArray(size)
        var offset = 0
        while (offset < size) {
            val readCount = read(bytes, offset, size - offset)
            if (readCount <= 0) return null
            offset += readCount
        }
        return bytes
    }

    private fun InputStream.skipExact(size: Int): Boolean {
        var remaining = size.toLong()
        while (remaining > 0) {
            val skipped = skip(remaining)
            if (skipped > 0) remaining -= skipped
            else if (read() < 0) return false
            else remaining--
        }
        return true
    }

    private fun InputStream.readLrcText(): String? {
        val bytes = readBounded(MAX_LYRIC_BYTES + 1)
        if (bytes.isEmpty() || bytes.size > MAX_LYRIC_BYTES) return null
        val utf16Bom = bytes.size >= 2 && (
            (bytes[0] == 0xfe.toByte() && bytes[1] == 0xff.toByte()) ||
                (bytes[0] == 0xff.toByte() && bytes[1] == 0xfe.toByte())
            )
        val charset = if (utf16Bom) Charsets.UTF_16 else Charsets.UTF_8
        return String(bytes, charset).removePrefix("\uFEFF").takeIf(String::isNotBlank)
    }

    private fun InputStream.readBounded(limit: Int): ByteArray {
        val output = ByteArrayOutputStream(minOf(limit, 64 * 1024))
        val buffer = ByteArray(16 * 1024)
        while (output.size() < limit) {
            val count = read(buffer, 0, minOf(buffer.size, limit - output.size()))
            if (count <= 0) break
            output.write(buffer, 0, count)
        }
        return output.toByteArray()
    }

    private fun Cursor.string(column: String): String? {
        val index = getColumnIndex(column)
        return if (index >= 0 && !isNull(index)) getString(index)?.takeIf(String::isNotBlank) else null
    }

    private fun Cursor.long(column: String): Long? {
        val index = getColumnIndex(column)
        return if (index >= 0 && !isNull(index)) getLong(index) else null
    }

    companion object {
        private const val TAG = "LocalAudioMetadata"
        private const val CHANNEL = "com.mjiutang.ngskg/metadata"
        private const val REQUEST_AUDIO_PERMISSION = 42_506
        private const val PREFERENCES = "local_audio_metadata"
        private const val MAX_ID3_BYTES = 2 * 1024 * 1024
        private const val MAX_LYRIC_BYTES = 256 * 1024
        private const val MAX_ART_BYTES = 4 * 1024 * 1024
        private const val MAX_SYNCED_LYRIC_BYTES = 256 * 1024

        private fun audioPermission(): String = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            Manifest.permission.READ_MEDIA_AUDIO
        } else {
            Manifest.permission.READ_EXTERNAL_STORAGE
        }
    }
}
