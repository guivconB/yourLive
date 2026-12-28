package com.yourlive.your_live.streaming

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.Display
import com.pedro.common.ConnectChecker
import com.pedro.encoder.input.sources.audio.MicrophoneSource
import com.pedro.library.generic.GenericStream
import io.flutter.view.TextureRegistry

/**
 * Coordenador singleton de sessão de vídeo/áudio e transmissão RTMP/RTMPS.
 * Vive no escopo do processo/ForegroundService para sobreviver a rotações,
 * redimensionamento Multi-Window / DeX e bloqueio de tela no Android 17 (API 37).
 */
object StreamSessionCoordinator : ConnectChecker {
    private const val TAG = "StreamCoordinator"
    private const val MAX_RECONNECT_ATTEMPTS = 5
    private const val SOCKET_TIMEOUT_MS = 15_000L

    private val mainHandler = Handler(Looper.getMainLooper())

    private var appContext: Context? = null
    private var hardwareProfile: CameraHardwareProfile? = null
    private var compositor: DualCameraGlCompositor? = null
    private var flutterTextureEntry: TextureRegistry.SurfaceTextureEntry? = null

    private var genericStream: GenericStream? = null
    private var microphoneSource: MicrophoneSource? = null
    private var videoSource: CompositorVideoSource? = null

    private var eventSinkCallback: ((Map<String, Any?>) -> Unit)? = null
    private var broadcastStateListener: ((isLive: Boolean, isLandscape: Boolean) -> Unit)? = null

    private var activeDisplayId = Display.DEFAULT_DISPLAY
    private var currentWidth = 1280
    private var currentHeight = 720
    private var currentFps = 30
    private var currentPlatformLabel = "RTMP"
    private var activeEndpointUrl: String? = null
    private var isMuted = false
    private var userStopping = false
    private var reconnectAttempt = 0
    private var isBroadcastActive = false
    private var activeBroadcastLandscape = true

    fun setEventListener(listener: ((Map<String, Any?>) -> Unit)?) {
        eventSinkCallback = listener
    }

    fun setBroadcastStateListener(listener: ((isLive: Boolean, isLandscape: Boolean) -> Unit)?) {
        broadcastStateListener = listener
        listener?.invoke(isBroadcastActive, activeBroadcastLandscape)
    }

    fun updateDisplayInfo(displayId: Int) {
        activeDisplayId = displayId
        compositor?.updateDisplayInfo(displayId)
    }

    fun initializeOrUpdatePreview(
        context: Context,
        textureRegistry: TextureRegistry,
        width: Int,
        height: Int,
        fps: Int,
        preferredMode: String,
        pipState: PipRenderState,
    ): Map<String, Any?> {
        val appCtx = context.applicationContext
        appContext = appCtx

        val profile = hardwareProfile ?: CameraConcurrencyInspector.inspect(appCtx).also {
            hardwareProfile = it
        }

        val entry = flutterTextureEntry ?: textureRegistry.createSurfaceTexture().also {
            flutterTextureEntry = it
        }

        val comp = compositor ?: DualCameraGlCompositor(
            appContext = appCtx,
            profile = profile,
            onCameraWarning = { warning ->
                emitEvent(
                    mapOf(
                        "type" to "hardware_warning",
                        "effectiveCaptureNote" to (warning ?: ""),
                        "activeCameraMode" to "back",
                    ),
                )
            },
        ).also {
            it.updateDisplayInfo(activeDisplayId)
            compositor = it
        }

        currentWidth = width
        currentHeight = height
        currentFps = fps

        val (resolvedMode, captureNote) = comp.startOrReconfigure(
            flutterPreviewTexture = entry.surfaceTexture(),
            width = width,
            height = height,
            fps = fps,
            preferredMode = preferredMode,
            pip = pipState,
        )

        return mapOf(
            "textureId" to entry.id(),
            "capabilities" to profile.toMap(),
            "activeMode" to resolvedMode,
            "previewWidth" to width,
            "previewHeight" to height,
            "effectiveCaptureNote" to captureNote,
        )
    }

    fun startBroadcast(
        context: Context,
        url: String,
        platformLabel: String,
        width: Int,
        height: Int,
        fps: Int,
        videoBitrateBps: Int,
        audioBitrateBps: Int,
        audioSampleRate: Int,
        stereo: Boolean,
    ) {
        val appCtx = context.applicationContext
        appContext = appCtx
        currentPlatformLabel = platformLabel
        activeEndpointUrl = url
        userStopping = false
        reconnectAttempt = 0

        // 1. Inicia Foreground Service (camera|microphone) enquanto o app está visível (regra WIU API 37)
        StreamingForegroundService.startOrUpdate(
            appCtx,
            platformLabel,
            "Conectando ao servidor...",
        )

        // 2. Recria instância limpa do GenericStream acoplada ao CompositorVideoSource e MicrophoneSource
        stopGenericStreamOnly()

        val mic = MicrophoneSource()
        val vid = CompositorVideoSource { compositor }
        val stream = GenericStream(appCtx, this, vid, mic)
        stream.getStreamClient().setReTries(MAX_RECONNECT_ATTEMPTS)
        stream.getStreamClient().setSocketTimeout(SOCKET_TIMEOUT_MS)

        val audioOk = stream.prepareAudio(audioSampleRate, stereo, audioBitrateBps)
        // rotation = 0; CompositorVideoSource.getOrientationConfig() informa cameraOrientation = 0
        // e isPortrait = (height > width) para evitar rotação extra de 270° e estiramento no RootEncoder.
        val videoOk = stream.prepareVideo(width, height, videoBitrateBps, fps, 2, 0)

        if (!audioOk || !videoOk) {
            StreamingForegroundService.stop(appCtx)
            throw IllegalStateException("Hardware MediaCodec recusou os parâmetros H.264/AAC solicitados.")
        }

        if (isMuted) {
            mic.mute()
        } else {
            mic.unMute()
        }

        microphoneSource = mic
        videoSource = vid
        genericStream = stream
        notifyBroadcastState(isLive = true, isLandscape = width >= height)

        emitEvent(
            mapOf(
                "type" to "status",
                "phase" to "connecting",
                "isMuted" to isMuted,
            ),
        )

        // Dispara conexão TCP/TLS (RTMP ou RTMPS na porta 443 como Kick/YouTube/Twitch) em background
        Thread {
            runCatching {
                stream.startStream(url)
            }.onFailure { err ->
                Log.e(TAG, "startStream failed", err)
                onConnectionFailed(err.message ?: "Erro ao iniciar socket RTMP/RTMPS")
            }
        }.start()
    }

    fun stopBroadcast() {
        userStopping = true
        reconnectAttempt = 0
        activeEndpointUrl = null
        mainHandler.removeCallbacksAndMessages(null)

        stopGenericStreamOnly()
        notifyBroadcastState(isLive = false, isLandscape = currentWidth >= currentHeight)
        appContext?.let { StreamingForegroundService.stop(it) }

        emitEvent(
            mapOf(
                "type" to "status",
                "phase" to "previewReady",
                "bitrateBps" to 0,
            ),
        )
    }

    fun stopBroadcastFromNotification() {
        stopBroadcast()
    }

    private fun stopGenericStreamOnly() {
        val stream = genericStream
        genericStream = null
        microphoneSource = null
        videoSource = null
        if (stream != null) {
            runCatching {
                if (stream.isStreaming) {
                    stream.stopStream()
                }
                stream.release()
            }
        }
        compositor?.detachEncoderSurface()
    }

    fun setCameraMode(mode: String): String {
        val applied = compositor?.setCameraMode(mode) ?: mode
        val profile = hardwareProfile
        val note = if (applied == "dual" && profile != null &&
            (currentWidth > 1280 || currentHeight > 1280 || currentFps > profile.maxConcurrentFps)
        ) {
            "Modo Dual Camera ativo: sensores operando em ${profile.maxConcurrentWidth}x${profile.maxConcurrentHeight}@${profile.maxConcurrentFps}fps com upscale OpenGL."
        } else {
            ""
        }
        emitEvent(
            mapOf(
                "type" to "camera_mode",
                "activeCameraMode" to applied,
                "effectiveCaptureNote" to note,
            ),
        )
        return applied
    }

    fun updatePipLayout(state: PipRenderState) {
        compositor?.updatePipState(state)
    }

    fun setMicrophoneMuted(muted: Boolean) {
        isMuted = muted
        val mic = microphoneSource
        if (mic != null) {
            if (muted) mic.mute() else mic.unMute()
        }
        emitEvent(
            mapOf(
                "type" to "audio",
                "isMuted" to isMuted,
            ),
        )
    }

    fun updateVideoBitrate(videoBitrateBps: Int) {
        runCatching {
            genericStream?.setVideoBitrateOnFly(videoBitrateBps)
        }
    }

    fun setAppInBackground(inBackground: Boolean) {
        compositor?.setAppInBackground(inBackground)
    }

    fun disposeAll() {
        stopBroadcast()
        compositor?.releaseAll()
        compositor = null
        runCatching { flutterTextureEntry?.release() }
        flutterTextureEntry = null
    }

    // -------------------------------------------------------------------------
    // Callbacks ConnectChecker do RootEncoder (RTMP / RTMPS)
    // -------------------------------------------------------------------------

    override fun onConnectionStarted(url: String) {
        emitEvent(
            mapOf(
                "type" to "status",
                "phase" to "connecting",
            ),
        )
    }

    override fun onConnectionSuccess() {
        reconnectAttempt = 0
        appContext?.let {
            StreamingForegroundService.startOrUpdate(
                it,
                currentPlatformLabel,
                "Ao Vivo • Câmera e microfone protegidos",
            )
        }
        emitEvent(
            mapOf(
                "type" to "status",
                "phase" to "live",
                "reconnectAttempt" to 0,
            ),
        )
    }

    override fun onNewBitrate(bitrate: Long) {
        emitEvent(
            mapOf(
                "type" to "bitrate",
                "bitrateBps" to bitrate,
            ),
        )
    }

    override fun onConnectionFailed(reason: String) {
        if (userStopping) return

        val safeReason = sanitizeErrorReason(reason)
        Log.w(TAG, "RTMP/RTMPS connection failed (attempt=$reconnectAttempt): $safeReason")

        val stream = genericStream
        if (stream != null && reconnectAttempt < MAX_RECONNECT_ATTEMPTS) {
            reconnectAttempt += 1
            val delayMs = (2000L * reconnectAttempt).coerceAtMost(12_000L)
            appContext?.let {
                StreamingForegroundService.startOrUpdate(
                    it,
                    currentPlatformLabel,
                    "Reconectando (tentativa $reconnectAttempt/$MAX_RECONNECT_ATTEMPTS)...",
                )
            }
            emitEvent(
                mapOf(
                    "type" to "status",
                    "phase" to "reconnecting",
                    "reconnectAttempt" to reconnectAttempt,
                    "message" to "Reconectando ($reconnectAttempt/$MAX_RECONNECT_ATTEMPTS): $safeReason",
                ),
            )

            val retryUrl = activeEndpointUrl
            Thread {
                val retrying = runCatching {
                    stream.getStreamClient().reTry(delayMs, reason, retryUrl)
                }.getOrDefault(false)

                if (!retrying && !userStopping) {
                    handleTerminalFailure(reason)
                }
            }.start()
            return
        }

        handleTerminalFailure(reason)
    }

    override fun onDisconnect() {
        if (userStopping) {
            emitEvent(
                mapOf(
                    "type" to "status",
                    "phase" to "previewReady",
                    "bitrateBps" to 0,
                ),
            )
        }
    }

    override fun onAuthError() {
        userStopping = true
        stopGenericStreamOnly()
        notifyBroadcastState(isLive = false, isLandscape = currentWidth >= currentHeight)
        appContext?.let { StreamingForegroundService.stop(it) }
        emitEvent(
            mapOf(
                "type" to "status",
                "phase" to "error",
                "message" to "Erro de autenticação RTMP/RTMPS: verifique sua Stream Key.",
            ),
        )
    }

    override fun onAuthSuccess() {
        // Autenticação RTMP aceita
    }

    private fun handleTerminalFailure(rawReason: String) {
        val safeReason = sanitizeErrorReason(rawReason)
        userStopping = true
        stopGenericStreamOnly()
        notifyBroadcastState(isLive = false, isLandscape = currentWidth >= currentHeight)
        appContext?.let { StreamingForegroundService.stop(it) }
        emitEvent(
            mapOf(
                "type" to "status",
                "phase" to "error",
                "message" to "Falha na conexão RTMP/RTMPS: $safeReason",
            ),
        )
    }

    private fun notifyBroadcastState(isLive: Boolean, isLandscape: Boolean) {
        isBroadcastActive = isLive
        activeBroadcastLandscape = isLandscape
        mainHandler.post {
            broadcastStateListener?.invoke(isLive, isLandscape)
        }
    }

    /**
     * Remove qualquer possível trecho da URL/Stream Key de mensagens de exceção de rede.
     */
    private fun sanitizeErrorReason(raw: String): String {
        var cleaned = raw
        val endpoint = activeEndpointUrl
        if (!endpoint.isNullOrBlank()) {
            cleaned = cleaned.replace(endpoint, "[endpoint-protegido]")
            val lastSlash = endpoint.lastIndexOf('/')
            if (lastSlash > 8 && lastSlash + 1 < endpoint.length) {
                val secretPart = endpoint.substring(lastSlash + 1)
                if (secretPart.length >= 4) {
                    cleaned = cleaned.replace(secretPart, "***")
                }
            }
        }
        return cleaned.take(160)
    }

    private fun emitEvent(payload: Map<String, Any?>) {
        mainHandler.post {
            eventSinkCallback?.invoke(payload)
        }
    }
}
