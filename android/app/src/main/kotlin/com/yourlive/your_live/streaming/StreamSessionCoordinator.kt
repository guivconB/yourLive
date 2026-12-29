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
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.Future
import java.util.concurrent.TimeUnit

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
    private val sessionLock = Any()

    // Executor single-thread gerenciado para serializar startStream, reTry e stopStream/release
    private val streamExecutor: ExecutorService = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "StreamSessionWorker").apply { isDaemon = true }
    }

    @Volatile
    private var appContext: Context? = null

    @Volatile
    private var hardwareProfile: CameraHardwareProfile? = null

    @Volatile
    private var compositor: DualCameraGlCompositor? = null

    @Volatile
    private var flutterSurfaceProducer: TextureRegistry.SurfaceProducer? = null

    @Volatile
    private var genericStream: GenericStream? = null

    @Volatile
    private var microphoneSource: MicrophoneSource? = null

    @Volatile
    private var videoSource: CompositorVideoSource? = null

    @Volatile
    private var eventSinkCallback: ((Map<String, Any?>) -> Unit)? = null

    @Volatile
    private var broadcastStateListener: ((isLive: Boolean, isLandscape: Boolean) -> Unit)? = null

    @Volatile
    private var activeDisplayId = Display.DEFAULT_DISPLAY

    @Volatile
    private var currentWidth = 1280

    @Volatile
    private var currentHeight = 720

    @Volatile
    private var currentFps = 30

    @Volatile
    private var currentPlatformLabel = "RTMP"

    @Volatile
    private var activeEndpointUrl: String? = null

    @Volatile
    private var isMuted = false

    @Volatile
    private var userStopping = false

    @Volatile
    private var reconnectAttempt = 0

    @Volatile
    private var isBroadcastActive = false

    @Volatile
    private var activeBroadcastLandscape = true

    @Volatile
    private var sessionGeneration = 0L

    fun isBroadcastSessionActive(): Boolean {
        synchronized(sessionLock) {
            return isBroadcastActive && !userStopping
        }
    }

    fun setEventListener(listener: ((Map<String, Any?>) -> Unit)?) {
        eventSinkCallback = listener
    }

    fun setBroadcastStateListener(listener: ((isLive: Boolean, isLandscape: Boolean) -> Unit)?) {
        broadcastStateListener = listener
        val (live, landscape) = synchronized(sessionLock) {
            isBroadcastActive to activeBroadcastLandscape
        }
        listener?.invoke(live, landscape)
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

        val profile: CameraHardwareProfile
        val producer: TextureRegistry.SurfaceProducer
        val comp: DualCameraGlCompositor

        synchronized(sessionLock) {
            profile = hardwareProfile ?: CameraConcurrencyInspector.inspect(appCtx).also {
                hardwareProfile = it
            }

            producer = flutterSurfaceProducer ?: textureRegistry.createSurfaceProducer().also { created ->
                created.setCallback(object : TextureRegistry.SurfaceProducer.Callback {
                    override fun onSurfaceAvailable() {
                        val surf = runCatching { created.surface }.getOrNull()
                        if (surf != null && surf.isValid) {
                            compositor?.attachPreviewSurface(surf)
                        }
                    }

                    override fun onSurfaceCleanup() {
                        compositor?.detachPreviewSurface()
                    }
                })
                flutterSurfaceProducer = created
            }

            comp = compositor ?: DualCameraGlCompositor(
                appContext = appCtx,
                profile = profile,
                onCameraWarning = { resolvedMode, warning ->
                    emitEvent(
                        mapOf(
                            "type" to "hardware_warning",
                            "effectiveCaptureNote" to (warning ?: ""),
                            "activeCameraMode" to resolvedMode,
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
        }

        producer.setSize(width, height)
        val previewSurface = producer.surface

        val (resolvedMode, captureNote) = comp.startOrReconfigure(
            flutterPreviewSurface = previewSurface,
            width = width,
            height = height,
            fps = fps,
            preferredMode = preferredMode,
            pip = pipState,
        )

        return mapOf(
            "textureId" to producer.id(),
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
        val previousStream: GenericStream?
        val stream: GenericStream
        val generation: Long
        val mutedSnapshot: Boolean

        val mic = MicrophoneSource()
        val vid = CompositorVideoSource { compositor }
        val candidateStream = GenericStream(appCtx, this, vid, mic)
        candidateStream.getStreamClient().setReTries(MAX_RECONNECT_ATTEMPTS)
        candidateStream.getStreamClient().setSocketTimeout(SOCKET_TIMEOUT_MS)

        val audioOk = candidateStream.prepareAudio(audioSampleRate, stereo, audioBitrateBps)
        // rotation = 0; CompositorVideoSource.getOrientationConfig() informa cameraOrientation = 0
        // e isPortrait = (height > width) para evitar rotação extra de 270° e estiramento no RootEncoder.
        val videoOk = candidateStream.prepareVideo(width, height, videoBitrateBps, fps, 2, 0)

        if (!audioOk || !videoOk) {
            runCatching { candidateStream.release() }
            throw IllegalStateException("Hardware MediaCodec recusou os parâmetros H.264/AAC solicitados.")
        }

        synchronized(sessionLock) {
            appContext = appCtx
            sessionGeneration += 1L
            generation = sessionGeneration
            previousStream = detachStreamRefsLocked()

            currentPlatformLabel = platformLabel
            activeEndpointUrl = url
            userStopping = false
            reconnectAttempt = 0
            isBroadcastActive = true
            activeBroadcastLandscape = width >= height
            mutedSnapshot = isMuted

            if (mutedSnapshot) {
                mic.mute()
            } else {
                mic.unMute()
            }

            microphoneSource = mic
            videoSource = vid
            genericStream = candidateStream
            stream = candidateStream
        }

        // 1. Inicia Foreground Service (camera|microphone) em contexto visível (regra WIU API 37)
        // após isBroadcastActive = true para evitar encerramento prematuro em onStartCommand.
        StreamingForegroundService.startOrUpdate(
            appCtx,
            platformLabel,
            "Conectando ao servidor...",
        )

        dispatchBroadcastStateCallback(isLive = true, isLandscape = width >= height)

        emitEvent(
            mapOf(
                "type" to "status",
                "phase" to "connecting",
                "isMuted" to mutedSnapshot,
            ),
        )

        // 2. Serializa parada de qualquer sessão anterior e início TCP/TLS da sessão atual no executor único
        streamExecutor.execute {
            releaseStreamInstance(previousStream, detachEncoder = previousStream != null)

            val shouldStart = synchronized(sessionLock) {
                !userStopping && sessionGeneration == generation && genericStream === stream
            }
            if (!shouldStart) {
                releaseStreamInstance(stream, detachEncoder = true)
                return@execute
            }

            runCatching {
                stream.startStream(url)
            }.onFailure { err ->
                Log.e(TAG, "startStream failed", err)
                onConnectionFailed(err.message ?: "Erro ao iniciar socket RTMP/RTMPS")
            }
        }
    }

    fun stopBroadcast() {
        stopBroadcastInternal(awaitTeardown = false)
    }

    fun stopBroadcastFromNotification() {
        stopBroadcastInternal(awaitTeardown = false)
    }

    private fun stopBroadcastInternal(awaitTeardown: Boolean) {
        val streamToStop: GenericStream?
        val landscapeSnapshot: Boolean
        val ctx: Context?

        synchronized(sessionLock) {
            sessionGeneration += 1L
            userStopping = true
            isBroadcastActive = false
            reconnectAttempt = 0
            activeEndpointUrl = null
            landscapeSnapshot = currentWidth >= currentHeight
            ctx = appContext
            streamToStop = detachStreamRefsLocked()
        }

        mainHandler.removeCallbacksAndMessages(null)
        dispatchBroadcastStateCallback(isLive = false, isLandscape = landscapeSnapshot)
        ctx?.let { StreamingForegroundService.stop(it) }

        val teardownFuture: Future<*> = streamExecutor.submit {
            releaseStreamInstance(streamToStop, detachEncoder = true)
        }
        if (awaitTeardown) {
            runCatching { teardownFuture.get(3, TimeUnit.SECONDS) }
        }

        emitEvent(
            mapOf(
                "type" to "status",
                "phase" to "previewReady",
                "bitrateBps" to 0,
            ),
        )
    }

    private fun detachStreamRefsLocked(): GenericStream? {
        val stream = genericStream
        genericStream = null
        microphoneSource = null
        videoSource = null
        return stream
    }

    private fun releaseStreamInstance(stream: GenericStream?, detachEncoder: Boolean) {
        if (stream != null) {
            runCatching {
                if (stream.isStreaming) {
                    stream.stopStream()
                }
            }
            runCatching {
                stream.release()
            }
        }
        if (detachEncoder) {
            compositor?.detachEncoderSurface()
        }
    }

    fun setCameraMode(mode: String): String {
        val comp = compositor
        val applied = comp?.setCameraMode(mode) ?: mode
        val profile = hardwareProfile
        val w = currentWidth
        val h = currentHeight
        val fps = currentFps
        val note = if (applied == "dual" && profile != null &&
            (w > 1280 || h > 1280 || fps > profile.maxConcurrentFps)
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
        val mic = synchronized(sessionLock) {
            isMuted = muted
            microphoneSource
        }
        if (mic != null) {
            if (muted) mic.mute() else mic.unMute()
        }
        emitEvent(
            mapOf(
                "type" to "audio",
                "isMuted" to muted,
            ),
        )
    }

    fun updateVideoBitrate(videoBitrateBps: Int) {
        val stream = genericStream ?: return
        runCatching {
            stream.setVideoBitrateOnFly(videoBitrateBps)
        }
    }

    fun setAppInBackground(inBackground: Boolean) {
        compositor?.setAppInBackground(inBackground)
    }

    fun disposeAll() {
        stopBroadcastInternal(awaitTeardown = true)

        val compToRelease: DualCameraGlCompositor?
        val producerToRelease: TextureRegistry.SurfaceProducer?
        synchronized(sessionLock) {
            compToRelease = compositor
            compositor = null
            producerToRelease = flutterSurfaceProducer
            flutterSurfaceProducer = null
        }

        compToRelease?.releaseAll()
        runCatching {
            producerToRelease?.setCallback(null)
            producerToRelease?.release()
        }
    }

    // -------------------------------------------------------------------------
    // Callbacks ConnectChecker do RootEncoder (RTMP / RTMPS)
    // -------------------------------------------------------------------------

    override fun onConnectionStarted(url: String) {
        if (!isBroadcastSessionActive()) return
        emitEvent(
            mapOf(
                "type" to "status",
                "phase" to "connecting",
            ),
        )
    }

    override fun onConnectionSuccess() {
        val (shouldEmit, ctx, platform) = synchronized(sessionLock) {
            if (userStopping || !isBroadcastActive) {
                Triple(false, null, "")
            } else {
                reconnectAttempt = 0
                Triple(true, appContext, currentPlatformLabel)
            }
        }
        if (!shouldEmit) return

        ctx?.let {
            StreamingForegroundService.startOrUpdate(
                it,
                platform,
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
        if (!isBroadcastSessionActive()) return
        emitEvent(
            mapOf(
                "type" to "bitrate",
                "bitrateBps" to bitrate,
            ),
        )
    }

    override fun onConnectionFailed(reason: String) {
        val safeReason: String
        val streamSnapshot: GenericStream?
        val generationSnapshot: Long
        val attemptNumber: Int
        val delayMs: Long
        val retryUrl: String?
        val ctx: Context?
        val platform: String

        synchronized(sessionLock) {
            if (userStopping || !isBroadcastActive) return
            safeReason = StreamingPureMath.sanitizeErrorReason(reason, activeEndpointUrl)
            streamSnapshot = genericStream
            generationSnapshot = sessionGeneration
            ctx = appContext
            platform = currentPlatformLabel
            retryUrl = activeEndpointUrl

            if (streamSnapshot != null && reconnectAttempt < MAX_RECONNECT_ATTEMPTS) {
                reconnectAttempt += 1
                attemptNumber = reconnectAttempt
                delayMs = (2000L * attemptNumber).coerceAtMost(12_000L)
            } else {
                attemptNumber = -1
                delayMs = 0L
            }
        }

        Log.w(TAG, "RTMP/RTMPS connection failed (attempt=$attemptNumber): $safeReason")

        if (streamSnapshot != null && attemptNumber > 0) {
            ctx?.let {
                StreamingForegroundService.startOrUpdate(
                    it,
                    platform,
                    "Reconectando (tentativa $attemptNumber/$MAX_RECONNECT_ATTEMPTS)...",
                )
            }
            emitEvent(
                mapOf(
                    "type" to "status",
                    "phase" to "reconnecting",
                    "reconnectAttempt" to attemptNumber,
                    "message" to "Reconectando ($attemptNumber/$MAX_RECONNECT_ATTEMPTS): $safeReason",
                ),
            )

            streamExecutor.execute {
                val stillValid = synchronized(sessionLock) {
                    !userStopping &&
                        isBroadcastActive &&
                        sessionGeneration == generationSnapshot &&
                        genericStream === streamSnapshot
                }
                if (!stillValid) return@execute

                val retrying = runCatching {
                    streamSnapshot.getStreamClient().reTry(delayMs, reason, retryUrl)
                }.getOrDefault(false)

                if (!retrying) {
                    handleTerminalFailure(reason, expectedGeneration = generationSnapshot)
                }
            }
            return
        }

        handleTerminalFailure(reason, expectedGeneration = generationSnapshot)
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
        val streamToStop: GenericStream?
        val landscapeSnapshot: Boolean
        val ctx: Context?

        synchronized(sessionLock) {
            if (userStopping && !isBroadcastActive) return
            sessionGeneration += 1L
            userStopping = true
            isBroadcastActive = false
            reconnectAttempt = 0
            activeEndpointUrl = null
            landscapeSnapshot = currentWidth >= currentHeight
            ctx = appContext
            streamToStop = detachStreamRefsLocked()
        }

        dispatchBroadcastStateCallback(isLive = false, isLandscape = landscapeSnapshot)
        ctx?.let { StreamingForegroundService.stop(it) }
        streamExecutor.execute {
            releaseStreamInstance(streamToStop, detachEncoder = true)
        }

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

    private fun handleTerminalFailure(rawReason: String, expectedGeneration: Long) {
        val safeReason: String
        val streamToStop: GenericStream?
        val landscapeSnapshot: Boolean
        val ctx: Context?

        synchronized(sessionLock) {
            if (userStopping || !isBroadcastActive || sessionGeneration != expectedGeneration) {
                return
            }
            safeReason = StreamingPureMath.sanitizeErrorReason(rawReason, activeEndpointUrl)
            sessionGeneration += 1L
            userStopping = true
            isBroadcastActive = false
            reconnectAttempt = 0
            activeEndpointUrl = null
            landscapeSnapshot = currentWidth >= currentHeight
            ctx = appContext
            streamToStop = detachStreamRefsLocked()
        }

        dispatchBroadcastStateCallback(isLive = false, isLandscape = landscapeSnapshot)
        ctx?.let { StreamingForegroundService.stop(it) }
        streamExecutor.execute {
            releaseStreamInstance(streamToStop, detachEncoder = true)
        }

        emitEvent(
            mapOf(
                "type" to "status",
                "phase" to "error",
                "message" to "Falha na conexão RTMP/RTMPS: $safeReason",
            ),
        )
    }

    private fun dispatchBroadcastStateCallback(isLive: Boolean, isLandscape: Boolean) {
        mainHandler.post {
            broadcastStateListener?.invoke(isLive, isLandscape)
        }
    }

    private fun emitEvent(payload: Map<String, Any?>) {
        mainHandler.post {
            eventSinkCallback?.invoke(payload)
        }
    }
}
