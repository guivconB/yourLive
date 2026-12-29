package com.yourlive.your_live

import android.Manifest
import android.content.pm.ActivityInfo
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.os.Build
import android.os.Bundle
import android.view.Display
import android.view.WindowManager
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import com.yourlive.your_live.streaming.PipRenderState
import com.yourlive.your_live.streaming.StreamSessionCoordinator
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {

    companion object {
        private const val METHOD_CHANNEL = "com.yourlive.app/stream_methods"
        private const val EVENT_CHANNEL = "com.yourlive.app/stream_events"
        private const val PERMISSION_REQUEST_CODE = 9401
        private const val PERMISSION_PREFS = "yourlive_permission_prefs"
        private const val KEY_NOTIF_PERMISSION_PROMPTED = "notif_permission_prompted"
    }

    private var pendingPermissionResult: MethodChannel.Result? = null
    private var liveActive = false
    private var liveIsLandscape = true

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        syncDisplayToCoordinator()
        applyOrientationPolicy()
    }

    override fun onResume() {
        super.onResume()
        syncDisplayToCoordinator()
        applyOrientationPolicy()
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        syncDisplayToCoordinator()
    }

    override fun onMultiWindowModeChanged(isInMultiWindowMode: Boolean, newConfig: Configuration) {
        super.onMultiWindowModeChanged(isInMultiWindowMode, newConfig)
        syncDisplayToCoordinator()
        applyOrientationPolicy()
    }

    override fun onDestroy() {
        StreamSessionCoordinator.setBroadcastStateListener(null)
        super.onDestroy()
    }

    private fun syncDisplayToCoordinator() {
        val displayId = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            display?.displayId ?: Display.DEFAULT_DISPLAY
        } else {
            Display.DEFAULT_DISPLAY
        }
        StreamSessionCoordinator.updateDisplayInfo(displayId)
    }

    /**
     * Fora da live: usa `FULL_SENSOR` em tela cheia para o aparelho detectar automaticamente
     * em pé vs. deitado mesmo quando a "Rotação automática" do sistema estiver desligada.
     * Durante a live: mantém o eixo escolhido (`SENSOR_LANDSCAPE` ou `SENSOR_PORTRAIT`)
     * para evitar mudança abrupta de proporção H.264, permitindo girar 180° no mesmo eixo.
     * Em Multi-Window / Split-Screen / DeX: deixa o sistema controlar (`UNSPECIFIED`).
     */
    private fun applyOrientationPolicy() {
        val target = when {
            isInMultiWindowMode -> ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED
            liveActive && liveIsLandscape -> ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE
            liveActive && !liveIsLandscape -> ActivityInfo.SCREEN_ORIENTATION_SENSOR_PORTRAIT
            else -> ActivityInfo.SCREEN_ORIENTATION_FULL_SENSOR
        }
        if (requestedOrientation != target) {
            requestedOrientation = target
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        syncDisplayToCoordinator()
        StreamSessionCoordinator.setBroadcastStateListener { isLive, isLandscape ->
            liveActive = isLive
            liveIsLandscape = isLandscape
            applyOrientationPolicy()
        }

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, EVENT_CHANNEL)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    StreamSessionCoordinator.setEventListener { payload ->
                        events?.success(payload)
                    }
                }

                override fun onCancel(arguments: Any?) {
                    StreamSessionCoordinator.setEventListener(null)
                }
            })

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, METHOD_CHANNEL)
            .setMethodCallHandler { call, result ->
                handleMethodCall(flutterEngine, call, result)
            }
    }

    private fun handleMethodCall(
        flutterEngine: FlutterEngine,
        call: MethodCall,
        result: MethodChannel.Result,
    ) {
        try {
            when (call.method) {
                "ensurePermissions" -> {
                    ensureRuntimePermissions(result)
                }

                "initializeOrUpdatePreview" -> {
                    syncDisplayToCoordinator()
                    val args = call.arguments as? Map<*, *> ?: emptyMap<String, Any>()
                    val width = (args["width"] as? Number)?.toInt() ?: 1280
                    val height = (args["height"] as? Number)?.toInt() ?: 720
                    val fps = (args["fps"] as? Number)?.toInt() ?: 30
                    val preferredMode = (args["preferredMode"] as? String) ?: "dual"
                    val pipMap = args["pipLayout"] as? Map<*, *>
                    val pipState = parsePipState(pipMap)

                    val response = StreamSessionCoordinator.initializeOrUpdatePreview(
                        context = applicationContext,
                        textureRegistry = flutterEngine.renderer,
                        width = width,
                        height = height,
                        fps = fps,
                        preferredMode = preferredMode,
                        pipState = pipState,
                    )
                    result.success(response)
                }

                "startBroadcast" -> {
                    syncDisplayToCoordinator()
                    val args = call.arguments as? Map<*, *> ?: emptyMap<String, Any>()
                    val url = args["url"] as? String
                        ?: throw IllegalArgumentException("URL RTMP/RTMPS ausente.")
                    val platformLabel = (args["platformLabel"] as? String) ?: "Live"
                    val width = (args["width"] as? Number)?.toInt() ?: 1280
                    val height = (args["height"] as? Number)?.toInt() ?: 720
                    val fps = (args["fps"] as? Number)?.toInt() ?: 30
                    val videoBitrateBps = (args["videoBitrateBps"] as? Number)?.toInt() ?: 4_000_000
                    val audioBitrateBps = (args["audioBitrateBps"] as? Number)?.toInt() ?: 128_000
                    val audioSampleRate = (args["audioSampleRate"] as? Number)?.toInt() ?: 44100
                    val stereo = (args["stereo"] as? Boolean) ?: true

                    StreamSessionCoordinator.startBroadcast(
                        context = applicationContext,
                        url = url,
                        platformLabel = platformLabel,
                        width = width,
                        height = height,
                        fps = fps,
                        videoBitrateBps = videoBitrateBps,
                        audioBitrateBps = audioBitrateBps,
                        audioSampleRate = audioSampleRate,
                        stereo = stereo,
                    )
                    result.success(null)
                }

                "stopBroadcast" -> {
                    StreamSessionCoordinator.stopBroadcast()
                    result.success(null)
                }

                "setCameraMode" -> {
                    val mode = call.argument<String>("mode") ?: "back"
                    val applied = StreamSessionCoordinator.setCameraMode(mode)
                    result.success(applied)
                }

                "updatePipLayout" -> {
                    val args = call.arguments as? Map<*, *>
                    StreamSessionCoordinator.updatePipLayout(parsePipState(args))
                    result.success(null)
                }

                "setMicrophoneMuted" -> {
                    val muted = call.argument<Boolean>("muted") ?: false
                    StreamSessionCoordinator.setMicrophoneMuted(muted)
                    result.success(null)
                }

                "updateVideoBitrate" -> {
                    val bps = call.argument<Number>("videoBitrateBps")?.toInt() ?: 4_000_000
                    StreamSessionCoordinator.updateVideoBitrate(bps)
                    result.success(null)
                }

                "setAppInBackground" -> {
                    val inBg = call.argument<Boolean>("inBackground") ?: false
                    StreamSessionCoordinator.setAppInBackground(inBg)
                    result.success(null)
                }

                "setKeepScreenOn" -> {
                    val enabled = call.argument<Boolean>("enabled") ?: true
                    runOnUiThread {
                        if (enabled) {
                            window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        } else {
                            window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        }
                    }
                    result.success(null)
                }

                "disposeEngine" -> {
                    StreamSessionCoordinator.disposeAll()
                    result.success(null)
                }

                else -> result.notImplemented()
            }
        } catch (e: Exception) {
            result.error("STREAM_ENGINE_ERROR", e.message, null)
        }
    }

    private fun parsePipState(map: Map<*, *>?): PipRenderState {
        if (map == null) return PipRenderState()
        return PipRenderState(
            isFrontInPip = (map["isFrontInPip"] as? Boolean) ?: true,
            normX = (map["normX"] as? Number)?.toFloat() ?: 0.68f,
            normY = (map["normY"] as? Number)?.toFloat() ?: 0.64f,
            scale = (map["scale"] as? Number)?.toFloat() ?: 0.28f,
            mirrorFront = (map["mirrorFront"] as? Boolean) ?: true,
        )
    }

    private fun ensureRuntimePermissions(result: MethodChannel.Result) {
        val required = listOf(
            Manifest.permission.CAMERA,
            Manifest.permission.RECORD_AUDIO,
        )
        val missingCore = required.filter {
            ContextCompat.checkSelfPermission(this, it) != PackageManager.PERMISSION_GRANTED
        }

        val prefs = getSharedPreferences(PERMISSION_PREFS, MODE_PRIVATE)
        val notifAlreadyPrompted = prefs.getBoolean(KEY_NOTIF_PERMISSION_PROMPTED, false)
        val shouldRequestNotifications =
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
                !notifAlreadyPrompted &&
                ContextCompat.checkSelfPermission(
                    this,
                    Manifest.permission.POST_NOTIFICATIONS,
                ) != PackageManager.PERMISSION_GRANTED

        // Se CAMERA + RECORD_AUDIO já estão concedidas e POST_NOTIFICATIONS já foi concedida
        // ou já foi perguntada anteriormente (e recusada), retorna imediatamente sem loop infinito.
        if (missingCore.isEmpty() && !shouldRequestNotifications) {
            result.success(true)
            return
        }

        if (pendingPermissionResult != null) {
            if (missingCore.isEmpty()) {
                result.success(true)
            } else {
                result.error(
                    "PERMISSION_IN_PROGRESS",
                    "Solicitação de permissões já em andamento.",
                    null,
                )
            }
            return
        }

        val toRequest = buildList {
            addAll(missingCore)
            if (shouldRequestNotifications) {
                add(Manifest.permission.POST_NOTIFICATIONS)
                prefs.edit().putBoolean(KEY_NOTIF_PERMISSION_PROMPTED, true).apply()
            }
        }

        pendingPermissionResult = result
        ActivityCompat.requestPermissions(
            this,
            toRequest.toTypedArray(),
            PERMISSION_REQUEST_CODE,
        )
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == PERMISSION_REQUEST_CODE) {
            val callback = pendingPermissionResult
            pendingPermissionResult = null
            val camOk = ContextCompat.checkSelfPermission(
                this,
                Manifest.permission.CAMERA,
            ) == PackageManager.PERMISSION_GRANTED
            val micOk = ContextCompat.checkSelfPermission(
                this,
                Manifest.permission.RECORD_AUDIO,
            ) == PackageManager.PERMISSION_GRANTED
            callback?.success(camOk && micOk)
        }
    }
}
