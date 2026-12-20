// Copyright (c) 2025-2026 mjiutang
// SPDX-License-Identifier: MIT

package com.mjiutang.ngskg

import android.content.ContentValues
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.IBinder
import android.provider.MediaStore
import android.view.KeyEvent
import android.view.MotionEvent
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.BasicMessageChannel
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StringCodec
import java.io.File
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch

class MainActivity : FlutterActivity() {
    // ─── Wear OS rotary input forwarding ───
    override fun onGenericMotionEvent(event: MotionEvent?): Boolean {
        if (event == null) return super.onGenericMotionEvent(event)
        // 1) 标准 Wear OS SOURCE_ROTARY_ENCODER
        if (com.samsung.wearable_rotary.WearableRotaryPlugin.onGenericMotionEvent(event)) return true
        // 2) 非 Wear OS 表冠可能以滚轮 MotionEvent 派发（AXIS_VSCROLL / AXIS_SCROLL）
        //    SOURCE_CLASS_SCROLLWHEEL = 0x00000004；部分厂商系统走此路径
        //    与 WearableRotaryPlugin 保持统一语义：AXIS_SCROLL < 0 为 clockwise（向下滚动 / 增大音量）。
        val src = event.source
        if (src and 0x00000004 != 0 || src and android.view.InputDevice.SOURCE_MOUSE != 0) {
            val vScroll = event.getAxisValue(MotionEvent.AXIS_VSCROLL)
            val hScroll = event.getAxisValue(MotionEvent.AXIS_SCROLL)
            val delta = if (kotlin.math.abs(vScroll) >= kotlin.math.abs(hScroll)) vScroll else hScroll
            if (delta != 0f) {
                forwardCrown(
                    if (delta < 0) "clockwise" else "counterClockwise",
                    kotlin.math.abs(delta) * 25.0,
                    -1
                )
                return true
            }
        }
        return super.onGenericMotionEvent(event)
    }

    // ─── 表冠 KeyEvent 兼容转发（ColorOS Watch 等非 Wear OS 系统）───
    // 这些系统的表冠可能以 KeyEvent（音量键/方向键/翻页键）而非
    // SOURCE_ROTARY_ENCODER MotionEvent 派发，wearable_rotary 收不到。
    // 此处按用户在设置页的映射选择转发到 rotary_fallback 通道，
    // 由 Dart 侧 rotary_input.dart 合并进统一表冠事件流。
    companion object {
        // 供 MediaButtonReceiver 访问
        var lastService: PlaybackService? = null
        private var rotarySink: EventChannel.EventSink? = null
    }

    private fun crownMapping(): String {
        // 与 Flutter shared_preferences 同库同键（插件以 flutter. 前缀存储）
        val prefs = getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
        return prefs.getString("flutter.gesture_crown_mapping", "auto") ?: "auto"
    }

    private fun forwardCrown(direction: String, magnitude: Double, keyCode: Int) {
        rotarySink?.success(
            mapOf("direction" to direction, "magnitude" to magnitude, "keyCode" to keyCode)
        )
    }

    /// 该按键是否属于表冠映射范围（无论映射模式）
    /// 覆盖常见表冠/数字表冠/翻页键键值，未识别键值可通过
    /// 设置页「最近键值」诊断确认后再补充。
    private fun isCrownKey(keyCode: Int): Boolean = when (keyCode) {
        KeyEvent.KEYCODE_VOLUME_UP,
        KeyEvent.KEYCODE_VOLUME_DOWN,
        KeyEvent.KEYCODE_DPAD_UP,
        KeyEvent.KEYCODE_DPAD_DOWN,
        KeyEvent.KEYCODE_DPAD_LEFT,
        KeyEvent.KEYCODE_DPAD_RIGHT,
        KeyEvent.KEYCODE_PAGE_UP,
        KeyEvent.KEYCODE_PAGE_DOWN,
        KeyEvent.KEYCODE_NAVIGATE_NEXT,
        KeyEvent.KEYCODE_NAVIGATE_PREVIOUS,
        KeyEvent.KEYCODE_NAVIGATE_IN,
        KeyEvent.KEYCODE_NAVIGATE_OUT,
        KeyEvent.KEYCODE_MOVE_HOME,
        KeyEvent.KEYCODE_MOVE_END,
        KeyEvent.KEYCODE_SCROLL_LOCK,
        KeyEvent.KEYCODE_STEM_1,
        KeyEvent.KEYCODE_STEM_2,
        KeyEvent.KEYCODE_STEM_3,
        KeyEvent.KEYCODE_STEM_PRIMARY -> true
        else -> false
    }

    /// 按映射模式过滤后的方向；不匹配返回 null。
    /// 统一内部方向语义（与 wearable_rotary 及 Flutter 页面一致）：
    /// - clockwise = 顺时针 = 列表向下滚动 = 播放页增大音量
    /// - counterClockwise = 逆时针 = 列表向上滚动 = 播放页减小音量
    private fun crownDirection(keyCode: Int, mode: String): String? {
        val clockwise = keyCode == KeyEvent.KEYCODE_VOLUME_UP ||
            keyCode == KeyEvent.KEYCODE_DPAD_DOWN ||
            keyCode == KeyEvent.KEYCODE_DPAD_RIGHT ||
            keyCode == KeyEvent.KEYCODE_PAGE_DOWN ||
            keyCode == KeyEvent.KEYCODE_NAVIGATE_NEXT ||
            keyCode == KeyEvent.KEYCODE_NAVIGATE_IN ||
            keyCode == KeyEvent.KEYCODE_MOVE_END ||
            keyCode == KeyEvent.KEYCODE_STEM_2 ||
            keyCode == KeyEvent.KEYCODE_STEM_3
        val counterClockwise = keyCode == KeyEvent.KEYCODE_VOLUME_DOWN ||
            keyCode == KeyEvent.KEYCODE_DPAD_UP ||
            keyCode == KeyEvent.KEYCODE_DPAD_LEFT ||
            keyCode == KeyEvent.KEYCODE_PAGE_UP ||
            keyCode == KeyEvent.KEYCODE_NAVIGATE_PREVIOUS ||
            keyCode == KeyEvent.KEYCODE_NAVIGATE_OUT ||
            keyCode == KeyEvent.KEYCODE_MOVE_HOME ||
            keyCode == KeyEvent.KEYCODE_STEM_1 ||
            keyCode == KeyEvent.KEYCODE_STEM_PRIMARY
        val dir = when {
            clockwise -> "clockwise"
            counterClockwise -> "counterClockwise"
            else -> return null
        }
        // volume 模式只收音量键，dpad 模式只收方向/翻页/导航键（排除音量）
        val accepted = when (mode) {
            "volume" -> keyCode == KeyEvent.KEYCODE_VOLUME_UP ||
                keyCode == KeyEvent.KEYCODE_VOLUME_DOWN
            "dpad" -> keyCode != KeyEvent.KEYCODE_VOLUME_UP &&
                keyCode != KeyEvent.KEYCODE_VOLUME_DOWN
            else -> true // auto
        }
        return if (accepted) dir else null
    }

    override fun dispatchKeyEvent(event: KeyEvent?): Boolean {
        if (event == null) return super.dispatchKeyEvent(event)
        val mode = crownMapping()
        if (mode != "off" && isCrownKey(event.keyCode)) {
            val dir = crownDirection(event.keyCode, mode)
            if (dir != null) {
                // ACTION_DOWN 转发事件到 Dart
                if (event.action == KeyEvent.ACTION_DOWN) {
                    forwardCrown(dir, 25.0, event.keyCode)
                }
                // 音量键必须拦截（否则弹系统音量条）；
                // 其余键值放行给 Flutter 键盘系统，HardwareKeyboard 也会收到，
                // 双路冗余确保任何一条通道失效时表冠仍然可用。
                val isVolume = event.keyCode == KeyEvent.KEYCODE_VOLUME_UP ||
                    event.keyCode == KeyEvent.KEYCODE_VOLUME_DOWN
                if (isVolume) return true
            }
        }
        // 未映射按键也上报键值（不消费），供设置页诊断显示
        if (event.action == KeyEvent.ACTION_DOWN) {
            forwardCrown("unmapped", 0.0, event.keyCode)
        }
        return super.dispatchKeyEvent(event)
    }

    private val CHANNEL_MEDIA = "com.mjiutang.ngskg/media_session"
    private val CHANNEL_DEVICE = "com.mjiutang.ngskg/device"
    private val CHANNEL_AUDIO_ROUTE = "com.mjiutang.ngskg/audio_route"
    private val CHANNEL_AUDIO_ROUTE_EVENTS = "com.mjiutang.ngskg/audio_route_events"
    private val CHANNEL_LOG_EXPORT = "com.mjiutang.ngskg/log_export"
    private val CHANNEL_THEME = "com.mjiutang.ngskg/theme"
    private val CHANNEL_UPDATE = "com.mjiutang.ngskg/update"

    private var playbackService: PlaybackService? = null
    private var callbackChannel: BasicMessageChannel<String>? = null
    private var audioRouteManager: AudioRouteManager? = null
    private val serviceConnection = object : ServiceConnection {
        override fun onServiceConnected(name: ComponentName?, service: IBinder?) {
            playbackService = (service as PlaybackService.LocalBinder).getService()
            lastService = playbackService
            // 重新连接后恢复回调
            playbackService?.onPrev = { callbackChannel?.send("onPrev") }
            playbackService?.onPlayPause = { callbackChannel?.send("onPlayPause") }
            playbackService?.onNext = { callbackChannel?.send("onNext") }
            playbackService?.onSeekTo = { posMs ->
                callbackChannel?.send("onSeekTo|$posMs")
            }
            playbackService?.onLike = { callbackChannel?.send("onLike") }
            playbackService?.onSwitchMode = { callbackChannel?.send("onSwitchMode") }
        }

        override fun onServiceDisconnected(name: ComponentName?) {
            playbackService = null
            lastService = null
        }
    }

    private fun isPackageInstalled(pkg: String): Boolean = try {
        packageManager.getPackageInfo(pkg, 0)
        true
    } catch (e: Exception) {
        false
    }

    /// 平台信息：Wear OS = 手表硬件 + (GMS 或 Wear 配套应用)。
    /// AOSP 定制手表（ColorOS Watch 等）通常无 GMS，据此区分。
    private fun platformInfo(): Map<String, Any> {
        val isWatchFeature = packageManager.hasSystemFeature("android.hardware.type.watch")
        val hasGms = isPackageInstalled("com.google.android.gms")
        val hasWearApp = isPackageInstalled("com.google.android.wearable.app")
        return mapOf(
            "isWatchFeature" to isWatchFeature,
            "hasGms" to hasGms,
            "hasWearApp" to hasWearApp,
            "isWearOs" to (isWatchFeature && (hasGms || hasWearApp)),
            "manufacturer" to Build.MANUFACTURER,
            "model" to Build.MODEL,
            "sdkInt" to Build.VERSION.SDK_INT
        )
    }

    /// 读取系统 Monet / Material You 动态强调色（Android 12+ / API 31+）。
    /// 不支持或定制 ROM 缺失资源时返回 supported=false，由 Flutter 回退到预设/自定义种子色。
    private fun readMonetAccentColor(): Map<String, Any?> {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) {
            return mapOf("supported" to false, "accentColor" to null)
        }
        return try {
            val color = getColor(android.R.color.system_accent1_500)
            val valid = color != 0 && (color ushr 24) != 0
            mapOf(
                "supported" to valid,
                "accentColor" to if (valid) color else null
            )
        } catch (_: Throwable) {
            mapOf("supported" to false, "accentColor" to null)
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        // 启动前台媒体服务
        val serviceIntent = Intent(this, PlaybackService::class.java)
        startForegroundService(serviceIntent)
        bindService(serviceIntent, serviceConnection, Context.BIND_AUTO_CREATE)

        flutterEngine.plugins.add(LocalAudioMetadata())
        WatchNetworkChannel.register(flutterEngine.dartExecutor.binaryMessenger, applicationContext)

        // 平台检测通道：区分 Wear OS 与 AOSP 定制手表（ColorOS Watch 等）。
        // Dart 侧 GestureConfig 据此选择表冠守卫与滚动实现。
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.mjiutang.ngskg/platform"
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "getPlatformInfo" -> result.success(platformInfo())
                else -> result.notImplemented()
            }
        }

        // 主题动态取色通道：Android 12+ 读取系统 Monet 强调色
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            CHANNEL_THEME
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "getMonetColor" -> result.success(readMonetAccentColor())
                else -> result.notImplemented()
            }
        }

        // 更新页面：打开 GitHub Release / APK 下载地址
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            CHANNEL_UPDATE
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "openUrl" -> {
                    val value = call.arguments as? String
                    val uri = value?.let { Uri.parse(it) }
                    if (uri == null || (uri.scheme != "https" && uri.scheme != "http")) {
                        result.error("INVALID_URL", "Invalid update URL", null)
                    } else {
                        try {
                            startActivity(Intent(Intent.ACTION_VIEW, uri))
                            result.success(null)
                        } catch (_: Exception) {
                            result.error("OPEN_FAILED", "Could not open update URL", null)
                        }
                    }
                }
                else -> result.notImplemented()
            }
        }

        // 表冠 KeyEvent 兼容通道：dispatchKeyEvent 转发的事件由此流向 Dart
        EventChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.mjiutang.ngskg/rotary_fallback"
        ).setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                rotarySink = events
            }
            override fun onCancel(arguments: Any?) {
                rotarySink = null
            }
        })

        // 媒体播放控制（来自 Flutter 的元数据和状态更新）
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            CHANNEL_MEDIA
        ).setMethodCallHandler { call, result ->
            val svc = playbackService
            if (svc == null) {
                result.error("SERVICE_NOT_READY", "PlaybackService not bound", null)
                return@setMethodCallHandler
            }
            when (call.method) {
                "updateMetadata" -> {
                    val title = call.argument<String>("title") ?: "未知歌曲"
                    val artist = call.argument<String>("artist") ?: "未知歌手"
                    val albumArtUrl = call.argument<String>("albumArtUrl")
                    val durationSec = (call.argument<Number>("duration")?.toLong() ?: 0L)
                    val lyricLine = call.argument<String>("lyricLine")
                    svc.updateMetadata(title, artist, albumArtUrl, durationSec, lyricLine)
                    result.success(null)
                }
                "updatePlaybackState" -> {
                    val isPlaying = call.argument<Boolean>("isPlaying") ?: false
                    val positionSec = (call.argument<Number>("position")?.toLong() ?: 0L)
                    val isBuffering = call.argument<Boolean>("isBuffering") ?: false
                    svc.updatePlaybackState(isPlaying, positionSec, isBuffering)
                    result.success(null)
                }
                "updateCustomButtons" -> {
                    val liked = call.argument<Boolean>("liked") ?: false
                    val mode = call.argument<String>("playMode") ?: "sequential"
                    svc.updateCustomButtons(liked, mode)
                    result.success(null)
                }
                "release" -> {
                    svc.exitService()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }

        // 设备信息通道（ABI 等）
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            CHANNEL_DEVICE
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "getAbi" -> {
                    val abi = Build.SUPPORTED_ABIS.firstOrNull() ?: "arm64-v8a"
                    result.success(abi)
                }
                else -> result.notImplemented()
            }
        }

        // 音频输出路由（设备枚举 / 切换 / 系统面板）
        val routeManager = AudioRouteManager(this).also { audioRouteManager = it }
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            CHANNEL_AUDIO_ROUTE
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "getAudioOutputs" -> result.success(routeManager.getAudioOutputs())
                "setAudioOutput" -> {
                    val deviceId = (call.argument<Number>("deviceId"))?.toInt() ?: -1
                    result.success(routeManager.setAudioOutput(deviceId))
                }
                "showSystemOutputSwitcher" -> {
                    routeManager.showSystemOutputSwitcher()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        EventChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            CHANNEL_AUDIO_ROUTE_EVENTS
        ).setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                routeManager.eventSink = events
                routeManager.start()
            }
            override fun onCancel(arguments: Any?) {
                routeManager.eventSink = null
                routeManager.stop()
            }
        })

        // 设置回调通道（Native → Flutter）
        callbackChannel = BasicMessageChannel<String>(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.mjiutang.ngskg/media_callbacks",
            StringCodec.INSTANCE
        ).also { channel ->
            // 回调由 PlaybackService 的 binder lambdas 触发
        }

        // 日志导出通道：dumpLogcat（尽力读取本进程 logcat）、getDeviceInfo
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            CHANNEL_LOG_EXPORT
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "dumpLogcat" -> {
                    CoroutineScope(Dispatchers.IO).launch {
                        result.success(dumpLogcat())
                    }
                }
                "getDeviceInfo" -> result.success(getDeviceInfoMap())
                "saveReport" -> {
                    val name = call.argument<String>("name")
                    val text = call.argument<String>("text")
                    if (name == null || !Regex("ngskg_watch_log_[0-9]+\\.txt").matches(name) || text == null) {
                        result.error("INVALID_REPORT", "Invalid report", null)
                        return@setMethodCallHandler
                    }
                    CoroutineScope(Dispatchers.IO).launch {
                        try {
                            result.success(saveLogReport(name, text))
                        } catch (_: Exception) {
                            result.error("SAVE_FAILED", "Could not save report", null)
                        }
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun onDestroy() {
        try {
            unbindService(serviceConnection)
        } catch (_: Exception) {}
        audioRouteManager?.stop()
        audioRouteManager = null
        lastService = null
        super.onDestroy()
    }

    /// 把诊断报告写到系统「下载」目录，正式版也能用 ADB 或文件管理器取回。
    ///
    /// Android 10 起不再依赖外部存储写权限：先以 pending 状态插入 Downloads，
    /// 写完再放开，失败时回滚已插入的条目。旧系统退回应用专属目录。
    @Suppress("DEPRECATION")
    private fun saveLogReport(name: String, text: String): String {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val relative = "${Environment.DIRECTORY_DOWNLOADS}/NGS-KG Watch/"
            val values = ContentValues().apply {
                put(MediaStore.MediaColumns.DISPLAY_NAME, name)
                put(MediaStore.MediaColumns.MIME_TYPE, "text/plain")
                put(MediaStore.MediaColumns.RELATIVE_PATH, relative)
                put(MediaStore.MediaColumns.IS_PENDING, 1)
            }
            val collection = MediaStore.Downloads.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
            val uri = contentResolver.insert(collection, values)
                ?: error("Downloads unavailable")
            try {
                val output = contentResolver.openOutputStream(uri)
                    ?: error("Report stream unavailable")
                output.bufferedWriter(Charsets.UTF_8).use { it.write(text) }
                val actualName = contentResolver.query(
                    uri, arrayOf(MediaStore.MediaColumns.DISPLAY_NAME), null, null, null
                )?.use { if (it.moveToFirst()) it.getString(0) else null } ?: name
                values.clear()
                values.put(MediaStore.MediaColumns.IS_PENDING, 0)
                check(contentResolver.update(uri, values, null, null) == 1)
                val downloads = Environment.getExternalStoragePublicDirectory(
                    Environment.DIRECTORY_DOWNLOADS
                )
                return File(downloads, "NGS-KG Watch/$actualName").path
            } catch (error: Exception) {
                contentResolver.delete(uri, null, null)
                throw error
            }
        }
        val folder = getExternalFilesDir("log_exports") ?: error("External storage unavailable")
        return File(folder, name).apply { writeText(text) }.path
    }

    /// 尽力读取本进程的 logcat 日志。
    /// Android 4.1+ 普通应用无 READ_LOGS 权限，`logcat` 命令通常只能读取自身进程日志
    /// 或被拒绝；失败时返回说明字符串，而非抛异常，便于导出文件中留下痕迹。
    private fun dumpLogcat(): String {
        return try {
            val pid = android.os.Process.myPid().toString()
            val process = Runtime.getRuntime().exec(
                arrayOf("logcat", "-d", "-v", "threadtime", "--pid=$pid")
            )
            val output = process.inputStream.bufferedReader().use { it.readText() }
            process.waitFor()
            if (output.isBlank()) {
                "(logcat 返回为空：可能受系统限制无法读取，已附 Flutter 日志与错误记录)"
            } else {
                output
            }
        } catch (e: Exception) {
            "(logcat 读取失败: ${e.message}；已附 Flutter 日志与错误记录)"
        }
    }

    /// 设备信息映射（用于日志导出头）
    private fun getDeviceInfoMap(): Map<String, Any?> {
        return mapOf(
            "manufacturer" to Build.MANUFACTURER,
            "model" to Build.MODEL,
            "device" to Build.DEVICE,
            "brand" to Build.BRAND,
            "product" to Build.PRODUCT,
            "androidVersion" to Build.VERSION.RELEASE,
            "sdkInt" to Build.VERSION.SDK_INT,
            "hardware" to Build.HARDWARE,
            "abi" to (Build.SUPPORTED_ABIS.firstOrNull() ?: "unknown"),
            "package" to packageName
        )
    }

}
