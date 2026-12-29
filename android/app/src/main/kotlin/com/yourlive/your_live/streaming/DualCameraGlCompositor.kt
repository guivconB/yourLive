package com.yourlive.your_live.streaming

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.SurfaceTexture
import android.hardware.camera2.CameraCaptureSession
import android.hardware.camera2.CameraDevice
import android.hardware.camera2.CameraManager
import android.hardware.camera2.CaptureRequest
import android.hardware.camera2.params.OutputConfiguration
import android.hardware.camera2.params.SessionConfiguration
import android.hardware.display.DisplayManager
import android.opengl.EGL14
import android.opengl.EGLConfig
import android.opengl.EGLContext
import android.opengl.EGLDisplay
import android.opengl.EGLExt
import android.opengl.EGLSurface
import android.opengl.GLES11Ext
import android.opengl.GLES20
import android.opengl.Matrix
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.util.Log
import android.util.Range
import android.util.Size
import android.view.Display
import android.view.Surface
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.FloatBuffer
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executor
import java.util.concurrent.TimeUnit

data class PipRenderState(
    val isFrontInPip: Boolean = true,
    val normX: Float = 0.68f,
    val normY: Float = 0.64f,
    val scale: Float = 0.28f,
    val mirrorFront: Boolean = true,
)

/**
 * Compositor OpenGL ES 2.0 + EGL14 em tempo real para Dual Camera (PiP) e Single Camera (Hot-Swap).
 *
 * Renderiza simultaneamente (com um único passe de textura OES por câmera):
 * 1. `previewSurface` -> `TextureRegistry.SurfaceProducer` do Flutter (compatível com Impeller/Vulkan).
 * 2. `encoderSurface` -> `VideoSource` do `RootEncoder` (único encoder H.264 `MediaCodec`, ativo 24/7 no ForegroundService).
 *
 * Benefícios críticos:
 * - Inverter Fundo <-> PiP leva 0ms (troca de ponteiro de textura no shader, sem reabrir câmeras).
 * - Hot-swap Dual <-> Traseira <-> Frontal preserva sessões compatíveis e não interrompe o clock H.264 / RTMP.
 * - Bordas arredondadas anti-aliased via SDF diretamente no fragment shader da janela PiP.
 */
class DualCameraGlCompositor(
    private val appContext: Context,
    private val profile: CameraHardwareProfile,
    private val onCameraWarning: (resolvedMode: String, warning: String?) -> Unit,
) {
    companion object {
        private const val TAG = "DualCamGlCompositor"
        private const val EGL_RECORDABLE_ANDROID = 0x3142

        private val FULL_QUAD_COORDS = floatArrayOf(
            -1f, -1f, 0f, 0f,
             1f, -1f, 1f, 0f,
            -1f,  1f, 0f, 1f,
             1f,  1f, 1f, 1f,
        )

        private const val VERTEX_SHADER = """
            attribute vec2 aPosition;
            attribute vec2 aTexCoord;
            uniform mat4 uSTMatrix;
            uniform vec2 uCropScale;
            uniform int uDisplayRotation;
            uniform int uExtraMirrorX;
            varying vec2 vOesCoord;
            varying vec2 vLocalUv;

            void main() {
                gl_Position = vec4(aPosition, 0.0, 1.0);
                vLocalUv = aTexCoord;

                // 1. Center-crop preservando aspect ratio sem distorção
                vec2 uv = vec2(
                    0.5 + (aTexCoord.x - 0.5) * uCropScale.x,
                    0.5 + (aTexCoord.y - 0.5) * uCropScale.y
                );

                // 2. Ajuste opcional de espelhamento horizontal
                if (uExtraMirrorX == 1) {
                    uv.x = 1.0 - uv.x;
                }

                // 3. Compensação exata da rotação atual da tela em relação a ROTATION_0
                vec2 rotUv = uv;
                if (uDisplayRotation == 90) {
                    rotUv = vec2(uv.y, 1.0 - uv.x);
                } else if (uDisplayRotation == 180) {
                    rotUv = vec2(1.0 - uv.x, 1.0 - uv.y);
                } else if (uDisplayRotation == 270) {
                    rotUv = vec2(1.0 - uv.y, uv.x);
                }

                // 4. Matriz nativa do Camera3OutputStream / SurfaceTexture
                vOesCoord = (uSTMatrix * vec4(rotUv, 0.0, 1.0)).xy;
            }
        """

        private const val FRAGMENT_SHADER = """
            #extension GL_OES_EGL_image_external : require
            precision mediump float;
            varying vec2 vOesCoord;
            varying vec2 vLocalUv;
            uniform samplerExternalOES sTexture;
            uniform int uIsPip;
            uniform vec2 uQuadSizePx;

            float roundedBoxSDF(vec2 centerPos, vec2 halfSize, float radius) {
                vec2 q = abs(centerPos) - halfSize + radius;
                return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - radius;
            }

            void main() {
                vec4 texColor = texture2D(sTexture, vOesCoord);
                if (uIsPip == 0) {
                    gl_FragColor = vec4(texColor.rgb, 1.0);
                    return;
                }

                vec2 px = vLocalUv * uQuadSizePx;
                vec2 halfSize = uQuadSizePx * 0.5;
                float radius = min(uQuadSizePx.x, uQuadSizePx.y) * 0.08;
                float dist = roundedBoxSDF(px - halfSize, halfSize - vec2(1.5), radius);

                // Máscara suave nas bordas arredondadas
                float outerAlpha = 1.0 - smoothstep(-0.8, 1.0, dist);
                if (outerAlpha <= 0.01) {
                    discard;
                }

                // Borda sutil de estúdio (2px) ao redor da janelinha PiP
                float borderFactor = smoothstep(-3.0, -1.2, dist) * (1.0 - smoothstep(-0.5, 1.0, dist));
                vec3 borderColor = vec3(0.15, 0.82, 0.81);
                vec3 finalRgb = mix(texColor.rgb, borderColor, borderFactor * 0.85);
                gl_FragColor = vec4(finalRgb, outerAlpha);
            }
        """
    }

    private val cameraManager =
        appContext.getSystemService(Context.CAMERA_SERVICE) as CameraManager
    private val displayManager =
        appContext.getSystemService(Context.DISPLAY_SERVICE) as DisplayManager

    private var glThread: HandlerThread? = null
    private var glHandler: Handler? = null
    private var handlerExecutor: Executor? = null

    // EGL / GL state (acessado exclusivamente na glThread)
    private var eglDisplay: EGLDisplay = EGL14.EGL_NO_DISPLAY
    private var eglContext: EGLContext = EGL14.EGL_NO_CONTEXT
    private var eglConfig: EGLConfig? = null

    // Nota: previewSurface pertence ao Flutter TextureRegistry.SurfaceProducer (não chamar .release() aqui)
    private var previewSurface: Surface? = null
    private var previewEglSurface: EGLSurface = EGL14.EGL_NO_SURFACE

    // encoderSurface é instanciada localmente a partir da SurfaceTexture do RootEncoder
    private var encoderSurface: Surface? = null
    private var encoderEglSurface: EGLSurface = EGL14.EGL_NO_SURFACE

    private var shaderProgram = 0
    private val quadBuffer: FloatBuffer = ByteBuffer
        .allocateDirect(FULL_QUAD_COORDS.size * 4)
        .order(ByteOrder.nativeOrder())
        .asFloatBuffer()
        .apply {
            put(FULL_QUAD_COORDS)
            position(0)
        }

    // Locations do shader
    private var aPositionLoc = -1
    private var aTexCoordLoc = -1
    private var uSTMatrixLoc = -1
    private var uCropScaleLoc = -1
    private var uDisplayRotationLoc = -1
    private var uExtraMirrorXLoc = -1
    private var uIsPipLoc = -1
    private var uQuadSizePxLoc = -1
    private var sTextureLoc = -1

    // Canais de textura OES para câmera traseira e frontal
    private var backTexId = 0
    private var frontTexId = 0
    private var backSurfaceTexture: SurfaceTexture? = null
    private var frontSurfaceTexture: SurfaceTexture? = null
    private var backCameraSurface: Surface? = null
    private var frontCameraSurface: Surface? = null
    private val backStMatrix = FloatArray(16).also { Matrix.setIdentityM(it, 0) }
    private val frontStMatrix = FloatArray(16).also { Matrix.setIdentityM(it, 0) }
    private var backHasFirstFrame = false
    private var frontHasFirstFrame = false

    @Volatile
    private var backFramePending = false

    @Volatile
    private var frontFramePending = false

    @Volatile
    private var pipDirty = true

    @Volatile
    private var previewNeedsRedraw = true

    private var lastRenderedDisplayRotDeg = -1

    // Sessões Camera2 + especificação ativa (evita reabrir câmera quando parâmetros já coincidem)
    private var backDevice: CameraDevice? = null
    private var backSession: CameraCaptureSession? = null
    private var backBufferSize = Size(1280, 720)
    private var backSensorOrientation = 90
    private var backOpening = false
    private var backOpenedSpec: CameraSessionSpec? = null

    private var frontDevice: CameraDevice? = null
    private var frontSession: CameraCaptureSession? = null
    private var frontBufferSize = Size(1280, 720)
    private var frontSensorOrientation = 270
    private var frontOpening = false
    private var frontOpenedSpec: CameraSessionSpec? = null

    private var disconnectedBySystem = false

    // Parâmetros de saída e composição
    @Volatile
    private var outputWidth = 1280

    @Volatile
    private var outputHeight = 720

    @Volatile
    private var encoderWidth = 1280

    @Volatile
    private var encoderHeight = 720

    @Volatile
    private var targetFps = 30

    @Volatile
    private var activeDisplayId = Display.DEFAULT_DISPLAY

    @Volatile
    private var activeMode: String = if (profile.supportsConcurrentCameras) "dual" else "back"

    @Volatile
    private var pipState = PipRenderState()

    @Volatile
    private var appInBackground = false

    @Volatile
    private var running = false

    private var nextFrameDeadlineNs = 0L

    private val renderTick = object : Runnable {
        override fun run() {
            if (!running) return

            val currentRotDeg = currentDisplayRotationDegrees()
            val rotChanged = currentRotDeg != lastRenderedDisplayRotDeg
            val hasVisualUpdate =
                backFramePending || frontFramePending || pipDirty || previewNeedsRedraw || rotChanged
            val canPreview = !appInBackground && previewEglSurface != EGL14.EGL_NO_SURFACE
            val hasEncoder = encoderEglSurface != EGL14.EGL_NO_SURFACE

            val shouldRenderPreview = canPreview && hasVisualUpdate
            // Durante live ativa, mantém cadência estável no encoder H.264 mesmo em quadros estáticos/hot-swap
            val shouldRenderEncoder = hasEncoder

            if (shouldRenderPreview || shouldRenderEncoder) {
                renderFrameOnGlThread(
                    renderPreview = shouldRenderPreview,
                    renderEncoder = shouldRenderEncoder,
                    displayRotDeg = currentRotDeg,
                )
            }

            val intervalNs = 1_000_000_000L / targetFps.coerceIn(15, 60)
            val schedule = StreamingPureMath.computeNextFrameSchedule(
                nowNs = System.nanoTime(),
                previousDeadlineNs = nextFrameDeadlineNs,
                frameIntervalNs = intervalNs,
            )
            nextFrameDeadlineNs = schedule.nextDeadlineNs
            glHandler?.postDelayed(this, schedule.delayMs)
        }
    }

    fun startOrReconfigure(
        flutterPreviewSurface: Surface,
        width: Int,
        height: Int,
        fps: Int,
        preferredMode: String,
        pip: PipRenderState,
    ): Pair<String, String?> {
        ensureThreadAndEgl()

        val resolvedMode = when (preferredMode) {
            "dual" -> if (profile.supportsConcurrentCameras) "dual" else if (profile.hasBackCamera) "back" else "front"
            "front" -> if (profile.hasFrontCamera) "front" else "back"
            else -> if (profile.hasBackCamera) "back" else "front"
        }

        val captureNote = computeDualCaptureNote(resolvedMode, width, height, fps)

        runOnGlThreadSync(timeoutSeconds = 3) {
            val fpsChanged = fps != targetFps
            outputWidth = width
            outputHeight = height
            targetFps = fps
            pipState = pip
            activeMode = resolvedMode
            pipDirty = true
            previewNeedsRedraw = true

            attachPreviewSurfaceOnGlThread(flutterPreviewSurface)
            reconcileCamerasOnGlThread()

            if (fpsChanged) {
                nextFrameDeadlineNs = 0L
            }
            if (!running) {
                running = true
                nextFrameDeadlineNs = 0L
                glHandler?.post(renderTick)
            }
        }
        return resolvedMode to captureNote
    }

    /**
     * Reanexa superfície de preview recriada pelo `TextureRegistry.SurfaceProducer`
     * (ex.: retorno do background com Impeller / Vulkan).
     */
    fun attachPreviewSurface(newSurface: Surface) {
        glHandler?.post {
            attachPreviewSurfaceOnGlThread(newSurface)
            if (!appInBackground && (disconnectedBySystem || hasMissingWantedCameraOnGlThread())) {
                reconcileCamerasOnGlThread()
            }
        }
    }

    /**
     * Libera a `EGLSurface` de preview sincronamente antes que o Flutter recicle o buffer
     * subjacente em `SurfaceProducer.Callback.onSurfaceCleanup()`.
     */
    fun detachPreviewSurface() {
        runOnGlThreadSync(timeoutSeconds = 2) {
            detachPreviewSurfaceOnGlThread()
        }
    }

    fun attachEncoderSurface(surfaceTexture: SurfaceTexture, width: Int, height: Int) {
        runOnGlThreadSync(timeoutSeconds = 2) {
            encoderWidth = width
            encoderHeight = height
            surfaceTexture.setDefaultBufferSize(width, height)
            makeNothingCurrent()
            releaseEglSurface(encoderEglSurface)
            encoderSurface?.release()
            val s = Surface(surfaceTexture)
            encoderSurface = s
            encoderEglSurface = createWindowEglSurface(s)
        }
    }

    fun updateDisplayInfo(displayId: Int) {
        if (activeDisplayId != displayId) {
            activeDisplayId = displayId
            previewNeedsRedraw = true
        }
    }

    fun detachEncoderSurface() {
        runOnGlThreadSync(timeoutSeconds = 2) {
            makeNothingCurrent()
            releaseEglSurface(encoderEglSurface)
            encoderEglSurface = EGL14.EGL_NO_SURFACE
            encoderSurface?.release()
            encoderSurface = null
        }
    }

    fun setCameraMode(requestedMode: String): String {
        val resolved = when (requestedMode) {
            "dual" -> if (profile.supportsConcurrentCameras) "dual" else activeMode
            "front" -> if (profile.hasFrontCamera) "front" else activeMode
            "back" -> if (profile.hasBackCamera) "back" else activeMode
            else -> activeMode
        }
        glHandler?.post {
            if (activeMode != resolved || hasMissingWantedCameraOnGlThread()) {
                activeMode = resolved
                pipDirty = true
                previewNeedsRedraw = true
                // reconcileCamerasOnGlThread preserva automaticamente câmeras cuja
                // especificação (cameraId, resolução, FPS) já coincide (ex.: dual <-> back em 720p@30).
                reconcileCamerasOnGlThread()
            }
        }
        return resolved
    }

    fun updatePipState(newState: PipRenderState) {
        if (pipState != newState) {
            pipState = newState
            pipDirty = true
        }
    }

    fun setAppInBackground(inBackground: Boolean) {
        val wasInBackground = appInBackground
        appInBackground = inBackground
        if (!inBackground) {
            previewNeedsRedraw = true
            if (wasInBackground || disconnectedBySystem) {
                reconcileOnResume()
            }
        }
    }

    /**
     * Reabre automaticamente qualquer câmera desconectada pelo sistema (ex.: chamada telefônica,
     * assistente de voz ou política de privacidade em segundo plano) ao retomar o app.
     */
    fun reconcileOnResume() {
        glHandler?.post {
            previewNeedsRedraw = true
            if (disconnectedBySystem || hasMissingWantedCameraOnGlThread()) {
                reconcileCamerasOnGlThread()
            }
        }
    }

    fun releaseAll() {
        val thread = glThread ?: return
        runOnGlThreadSync(timeoutSeconds = 2) {
            running = false
            glHandler?.removeCallbacksAndMessages(null)
            closeBackCameraOnGlThread()
            closeFrontCameraOnGlThread()
            releaseGlResourcesOnGlThread()
        }
        thread.quitSafely()
        glThread = null
        glHandler = null
        handlerExecutor = null
    }

    private fun runOnGlThreadSync(timeoutSeconds: Long, block: () -> Unit) {
        val handler = glHandler ?: return
        if (Looper.myLooper() == handler.looper) {
            block()
            return
        }
        val latch = CountDownLatch(1)
        if (handler.post {
                try {
                    block()
                } finally {
                    latch.countDown()
                }
            }
        ) {
            latch.await(timeoutSeconds, TimeUnit.SECONDS)
        }
    }

    private fun computeDualCaptureNote(
        mode: String,
        width: Int,
        height: Int,
        fps: Int,
    ): String? {
        return if (mode == "dual" && (width > 1280 || height > 1280 || fps > profile.maxConcurrentFps)) {
            "Modo Dual Camera ativo: sensores operando em ${profile.maxConcurrentWidth}x${profile.maxConcurrentHeight}@${profile.maxConcurrentFps}fps (limite térmico simultâneo Camera2) com upscale OpenGL."
        } else {
            null
        }
    }

    // -------------------------------------------------------------------------
    // Gerenciamento Camera2 (Dual Concorrente + Single Hot-Swap sem reabertura inútil)
    // -------------------------------------------------------------------------

    private fun desiredBackSpecOnGlThread(): CameraSessionSpec? {
        val wantBack = activeMode == "dual" || activeMode == "back"
        if (!wantBack) return null
        val camId = if (activeMode == "dual") {
            profile.concurrentBackId ?: profile.primaryBackId
        } else {
            profile.primaryBackId
        } ?: return null

        val longSide = maxOf(outputWidth, outputHeight)
        val shortSide = minOf(outputWidth, outputHeight)
        return CameraSessionSpec(
            cameraId = camId,
            targetLong = if (activeMode == "dual") profile.maxConcurrentWidth else longSide,
            targetShort = if (activeMode == "dual") profile.maxConcurrentHeight else shortSide,
            targetFps = if (activeMode == "dual") profile.maxConcurrentFps else targetFps,
        )
    }

    private fun desiredFrontSpecOnGlThread(): CameraSessionSpec? {
        val wantFront = activeMode == "dual" || activeMode == "front"
        if (!wantFront) return null
        val camId = if (activeMode == "dual") {
            profile.concurrentFrontId ?: profile.primaryFrontId
        } else {
            profile.primaryFrontId
        } ?: return null

        val longSide = maxOf(outputWidth, outputHeight)
        val shortSide = minOf(outputWidth, outputHeight)
        return CameraSessionSpec(
            cameraId = camId,
            targetLong = if (activeMode == "dual") profile.maxConcurrentWidth else longSide,
            targetShort = if (activeMode == "dual") profile.maxConcurrentHeight else shortSide,
            targetFps = if (activeMode == "dual") profile.maxConcurrentFps else targetFps,
        )
    }

    private fun hasMissingWantedCameraOnGlThread(): Boolean {
        val backSpec = desiredBackSpecOnGlThread()
        val frontSpec = desiredFrontSpecOnGlThread()
        val backMissing = backSpec != null && backDevice == null && !backOpening
        val frontMissing = frontSpec != null && frontDevice == null && !frontOpening
        return backMissing || frontMissing
    }

    private fun reconcileCamerasOnGlThread() {
        val desiredBack = desiredBackSpecOnGlThread()
        val desiredFront = desiredFrontSpecOnGlThread()
        val isEncodingLive = encoderEglSurface != EGL14.EGL_NO_SURFACE

        // 1. Fecha câmeras não desejadas ou cuja especificação mudou
        if (desiredBack == null) {
            closeBackCameraOnGlThread()
        } else if ((backDevice != null || backOpening) &&
            !StreamingPureMath.shouldKeepCameraOpen(backOpenedSpec, desiredBack)
        ) {
            // Durante a live, resolução/FPS base são fixos, mas hot-swap 1080p60 back -> dual 720p30
            // precisa ajustar o stream da câmera traseira ao limite concorrente do ISP.
            if (!isEncodingLive || activeMode == "dual" || backOpenedSpec?.cameraId != desiredBack.cameraId) {
                closeBackCameraOnGlThread()
            }
        }

        if (desiredFront == null) {
            closeFrontCameraOnGlThread()
        } else if ((frontDevice != null || frontOpening) &&
            !StreamingPureMath.shouldKeepCameraOpen(frontOpenedSpec, desiredFront)
        ) {
            if (!isEncodingLive || activeMode == "dual" || frontOpenedSpec?.cameraId != desiredFront.cameraId) {
                closeFrontCameraOnGlThread()
            }
        }

        // 2. Abre câmeras faltantes
        if (desiredBack != null && backDevice == null && !backOpening) {
            openSingleCameraOnGlThread(spec = desiredBack, isFront = false)
        }

        if (desiredFront != null && frontDevice == null && !frontOpening) {
            openSingleCameraOnGlThread(spec = desiredFront, isFront = true)
        }
    }

    @SuppressLint("MissingPermission")
    private fun openSingleCameraOnGlThread(
        spec: CameraSessionSpec,
        isFront: Boolean,
    ) {
        // Valida targetSurface ANTES de marcar frontOpening/backOpening = true
        // para jamais travar a flag em true caso a superfície seja nula ou inválida.
        val targetSurface = (if (isFront) frontCameraSurface else backCameraSurface)
            ?.takeIf { it.isValid }
            ?: return

        val chosenSize = CameraConcurrencyInspector.pickBestSurfaceSize(
            cameraManager,
            spec.cameraId,
            spec.targetLong,
            spec.targetShort,
        )
        val fpsRange = CameraConcurrencyInspector.pickBestFpsRange(
            cameraManager,
            spec.cameraId,
            spec.targetFps,
        )
        val sensorOrientation =
            CameraConcurrencyInspector.getSensorOrientation(cameraManager, spec.cameraId)

        if (isFront) {
            frontOpening = true
            frontOpenedSpec = spec
            frontBufferSize = chosenSize
            frontSensorOrientation = sensorOrientation
            frontHasFirstFrame = false
            frontSurfaceTexture?.setDefaultBufferSize(chosenSize.width, chosenSize.height)
        } else {
            backOpening = true
            backOpenedSpec = spec
            backBufferSize = chosenSize
            backSensorOrientation = sensorOrientation
            backHasFirstFrame = false
            backSurfaceTexture?.setDefaultBufferSize(chosenSize.width, chosenSize.height)
        }

        try {
            cameraManager.openCamera(
                spec.cameraId,
                object : CameraDevice.StateCallback() {
                    override fun onOpened(camera: CameraDevice) {
                        if (isFront) {
                            frontOpening = false
                            frontDevice = camera
                        } else {
                            backOpening = false
                            backDevice = camera
                        }
                        if (disconnectedBySystem && !hasMissingWantedCameraOnGlThread()) {
                            disconnectedBySystem = false
                            onCameraWarning(
                                activeMode,
                                computeDualCaptureNote(activeMode, outputWidth, outputHeight, targetFps),
                            )
                        }
                        createRepeatingSession(camera, targetSurface, fpsRange, isFront)
                    }

                    override fun onDisconnected(camera: CameraDevice) {
                        Log.w(TAG, "CameraDevice disconnected on cameraId=${spec.cameraId} (front=$isFront)")
                        if (isFront) {
                            frontOpening = false
                            closeFrontCameraOnGlThread()
                        } else {
                            backOpening = false
                            closeBackCameraOnGlThread()
                        }
                        disconnectedBySystem = true
                        val lensLabel = if (isFront) "frontal" else "traseira"
                        onCameraWarning(
                            activeMode,
                            "Câmera $lensLabel desconectada temporariamente pelo sistema. Será reaberta automaticamente ao retomar o estúdio.",
                        )
                    }

                    override fun onError(camera: CameraDevice, error: Int) {
                        Log.w(TAG, "CameraDevice error ($error) on cameraId=${spec.cameraId} (front=$isFront)")
                        if (isFront) {
                            frontOpening = false
                            closeFrontCameraOnGlThread()
                        } else {
                            backOpening = false
                            closeBackCameraOnGlThread()
                        }
                        // Fallback automático gracioso se o hardware recusar a 2ª câmera em modo Dual
                        if (activeMode == "dual") {
                            val fallbackMode = if (isFront && profile.hasBackCamera) {
                                "back"
                            } else if (!isFront && profile.hasFrontCamera) {
                                "front"
                            } else {
                                "back"
                            }
                            activeMode = fallbackMode
                            pipDirty = true
                            previewNeedsRedraw = true
                            reconcileCamerasOnGlThread()
                            onCameraWarning(
                                fallbackMode,
                                "O hardware limitou a abertura simultânea das câmeras neste momento. Alternado automaticamente para câmera única.",
                            )
                        }
                    }
                },
                glHandler,
            )
        } catch (e: Exception) {
            Log.e(TAG, "Failed to open camera ${spec.cameraId}", e)
            if (isFront) {
                frontOpening = false
                frontOpenedSpec = null
            } else {
                backOpening = false
                backOpenedSpec = null
            }
            if (activeMode == "dual") {
                val fallbackMode = if (isFront && profile.hasBackCamera) {
                    "back"
                } else if (!isFront && profile.hasFrontCamera) {
                    "front"
                } else {
                    "back"
                }
                activeMode = fallbackMode
                pipDirty = true
                previewNeedsRedraw = true
                reconcileCamerasOnGlThread()
                onCameraWarning(
                    fallbackMode,
                    "Não foi possível abrir Dual Camera simultânea: ${e.message}",
                )
            }
        }
    }

    private fun createRepeatingSession(
        camera: CameraDevice,
        surface: Surface,
        fpsRange: Range<Int>,
        isFront: Boolean,
    ) {
        try {
            val requestBuilder = camera.createCaptureRequest(CameraDevice.TEMPLATE_RECORD).apply {
                addTarget(surface)
                set(CaptureRequest.CONTROL_AF_MODE, CaptureRequest.CONTROL_AF_MODE_CONTINUOUS_VIDEO)
                set(CaptureRequest.CONTROL_AE_TARGET_FPS_RANGE, fpsRange)
            }

            val sessionCallback = object : CameraCaptureSession.StateCallback() {
                override fun onConfigured(session: CameraCaptureSession) {
                    if (isFront && frontDevice !== camera) return
                    if (!isFront && backDevice !== camera) return

                    if (isFront) frontSession = session else backSession = session
                    runCatching {
                        session.setRepeatingRequest(requestBuilder.build(), null, glHandler)
                    }.onFailure { err ->
                        Log.e(TAG, "setRepeatingRequest failed (front=$isFront)", err)
                    }
                }

                override fun onConfigureFailed(session: CameraCaptureSession) {
                    Log.w(TAG, "CameraCaptureSession configureFailed (front=$isFront)")
                    if (activeMode == "dual") {
                        val fallbackMode = if (isFront) {
                            closeFrontCameraOnGlThread()
                            "back"
                        } else {
                            closeBackCameraOnGlThread()
                            "front"
                        }
                        activeMode = fallbackMode
                        pipDirty = true
                        previewNeedsRedraw = true
                        reconcileCamerasOnGlThread()
                        onCameraWarning(
                            fallbackMode,
                            "Combinação de stream concorrente não aceita pelo ISP deste aparelho. Modo câmera única ativado.",
                        )
                    }
                }
            }

            val exec = handlerExecutor
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P && exec != null) {
                val config = SessionConfiguration(
                    SessionConfiguration.SESSION_REGULAR,
                    listOf(OutputConfiguration(surface)),
                    exec,
                    sessionCallback,
                )
                camera.createCaptureSession(config)
            } else {
                @Suppress("DEPRECATION")
                camera.createCaptureSession(listOf(surface), sessionCallback, glHandler)
            }
        } catch (e: Exception) {
            Log.e(TAG, "Error creating capture session (front=$isFront)", e)
        }
    }

    private fun closeBackCameraOnGlThread() {
        runCatching { backSession?.close() }
        backSession = null
        runCatching { backDevice?.close() }
        backDevice = null
        backOpening = false
        backOpenedSpec = null
        backHasFirstFrame = false
    }

    private fun closeFrontCameraOnGlThread() {
        runCatching { frontSession?.close() }
        frontSession = null
        runCatching { frontDevice?.close() }
        frontDevice = null
        frontOpening = false
        frontOpenedSpec = null
        frontHasFirstFrame = false
    }

    // -------------------------------------------------------------------------
    // Renderização OpenGL ES 2.0 + Composição Picture-in-Picture (Máx. 2 eglMakeCurrent)
    // -------------------------------------------------------------------------

    private fun renderFrameOnGlThread(
        renderPreview: Boolean,
        renderEncoder: Boolean,
        displayRotDeg: Int,
    ) {
        if (eglDisplay == EGL14.EGL_NO_DISPLAY) return

        var texturesUpdated = false

        // 1. Torna previewEglSurface atual primeiro quando visível -> atualiza OES -> desenha e faz swap
        if (renderPreview && !appInBackground && previewEglSurface != EGL14.EGL_NO_SURFACE) {
            if (EGL14.eglMakeCurrent(eglDisplay, previewEglSurface, previewEglSurface, eglContext)) {
                updatePendingOesTexturesOnCurrentContext()
                texturesUpdated = true
                pipDirty = false
                previewNeedsRedraw = false
                lastRenderedDisplayRotDeg = displayRotDeg

                drawScene(outputWidth, outputHeight, displayRotDeg)
                if (!EGL14.eglSwapBuffers(eglDisplay, previewEglSurface)) {
                    val err = EGL14.eglGetError()
                    if (err == EGL14.EGL_BAD_SURFACE || err == EGL14.EGL_BAD_NATIVE_WINDOW) {
                        Log.w(TAG, "Preview EGLSurface invalidada (0x${Integer.toHexString(err)}); desanexando até nova superfície.")
                        detachPreviewSurfaceOnGlThread()
                    }
                }
            }
        }

        // 2. Alterna uma única vez para encoderEglSurface -> desenha, carimba timestamp e faz swap
        if (renderEncoder && encoderEglSurface != EGL14.EGL_NO_SURFACE) {
            if (EGL14.eglMakeCurrent(eglDisplay, encoderEglSurface, encoderEglSurface, eglContext)) {
                if (!texturesUpdated) {
                    updatePendingOesTexturesOnCurrentContext()
                    pipDirty = false
                    lastRenderedDisplayRotDeg = displayRotDeg
                }
                drawScene(encoderWidth, encoderHeight, displayRotDeg)
                EGLExt.eglPresentationTimeANDROID(eglDisplay, encoderEglSurface, System.nanoTime())
                EGL14.eglSwapBuffers(eglDisplay, encoderEglSurface)
            }
        }
    }

    private fun updatePendingOesTexturesOnCurrentContext() {
        if (backFramePending) {
            backFramePending = false
            runCatching {
                backSurfaceTexture?.updateTexImage()
                backSurfaceTexture?.getTransformMatrix(backStMatrix)
                backHasFirstFrame = true
            }
        }
        if (frontFramePending) {
            frontFramePending = false
            runCatching {
                frontSurfaceTexture?.updateTexImage()
                frontSurfaceTexture?.getTransformMatrix(frontStMatrix)
                frontHasFirstFrame = true
            }
        }
    }

    private fun drawScene(canvasW: Int, canvasH: Int, displayRotDeg: Int) {
        GLES20.glViewport(0, 0, canvasW, canvasH)
        GLES20.glClearColor(0.04f, 0.05f, 0.07f, 1.0f)
        GLES20.glClear(GLES20.GL_COLOR_BUFFER_BIT)

        val mode = activeMode
        val pip = pipState

        when (mode) {
            "back" -> {
                if (backHasFirstFrame) {
                    drawTexturePass(
                        texId = backTexId,
                        stMatrix = backStMatrix,
                        bufferSize = backBufferSize,
                        sensorOrientation = backSensorOrientation,
                        displayRotDeg = displayRotDeg,
                        extraMirrorX = false,
                        vpX = 0,
                        vpY = 0,
                        vpW = canvasW,
                        vpH = canvasH,
                        isPip = false,
                    )
                }
            }

            "front" -> {
                if (frontHasFirstFrame) {
                    drawTexturePass(
                        texId = frontTexId,
                        stMatrix = frontStMatrix,
                        bufferSize = frontBufferSize,
                        sensorOrientation = frontSensorOrientation,
                        displayRotDeg = displayRotDeg,
                        extraMirrorX = !pip.mirrorFront,
                        vpX = 0,
                        vpY = 0,
                        vpW = canvasW,
                        vpH = canvasH,
                        isPip = false,
                    )
                }
            }

            else -> {
                // Modo DUAL (Picture-in-Picture):
                // Camada 1: Fundo em tela cheia
                val bgIsFront = !pip.isFrontInPip
                val bgReady = if (bgIsFront) frontHasFirstFrame else backHasFirstFrame
                if (bgReady) {
                    drawTexturePass(
                        texId = if (bgIsFront) frontTexId else backTexId,
                        stMatrix = if (bgIsFront) frontStMatrix else backStMatrix,
                        bufferSize = if (bgIsFront) frontBufferSize else backBufferSize,
                        sensorOrientation = if (bgIsFront) frontSensorOrientation else backSensorOrientation,
                        displayRotDeg = displayRotDeg,
                        extraMirrorX = if (bgIsFront) !pip.mirrorFront else false,
                        vpX = 0,
                        vpY = 0,
                        vpW = canvasW,
                        vpH = canvasH,
                        isPip = false,
                    )
                }

                // Camada 2: Janela Picture-in-Picture com cantos arredondados via SDF
                val fgIsFront = pip.isFrontInPip
                val fgReady = if (fgIsFront) frontHasFirstFrame else backHasFirstFrame
                if (fgReady) {
                    val pipW = (canvasW * pip.scale).toInt().coerceAtLeast(96)
                    val pipH = (canvasH * pip.scale).toInt().coerceAtLeast(96)
                    val pipX = (pip.normX * canvasW).toInt().coerceIn(0, (canvasW - pipW).coerceAtLeast(0))
                    // Coordenadas de UI têm Y=0 no topo; glViewport tem Y=0 na base!
                    val topDownY = (pip.normY * canvasH).toInt().coerceIn(0, (canvasH - pipH).coerceAtLeast(0))
                    val glVpY = (canvasH - topDownY - pipH).coerceAtLeast(0)

                    GLES20.glEnable(GLES20.GL_BLEND)
                    GLES20.glBlendFunc(GLES20.GL_SRC_ALPHA, GLES20.GL_ONE_MINUS_SRC_ALPHA)
                    drawTexturePass(
                        texId = if (fgIsFront) frontTexId else backTexId,
                        stMatrix = if (fgIsFront) frontStMatrix else backStMatrix,
                        bufferSize = if (fgIsFront) frontBufferSize else backBufferSize,
                        sensorOrientation = if (fgIsFront) frontSensorOrientation else backSensorOrientation,
                        displayRotDeg = displayRotDeg,
                        extraMirrorX = if (fgIsFront) !pip.mirrorFront else false,
                        vpX = pipX,
                        vpY = glVpY,
                        vpW = pipW,
                        vpH = pipH,
                        isPip = true,
                    )
                    GLES20.glDisable(GLES20.GL_BLEND)
                }
            }
        }
    }

    private fun drawTexturePass(
        texId: Int,
        stMatrix: FloatArray,
        bufferSize: Size,
        sensorOrientation: Int,
        displayRotDeg: Int,
        extraMirrorX: Boolean,
        vpX: Int,
        vpY: Int,
        vpW: Int,
        vpH: Int,
        isPip: Boolean,
    ) {
        if (vpW <= 0 || vpH <= 0 || shaderProgram == 0) return
        GLES20.glViewport(vpX, vpY, vpW, vpH)
        GLES20.glUseProgram(shaderProgram)

        val crop = StreamingPureMath.computeCenterCropScale(
            bufferWidth = bufferSize.width,
            bufferHeight = bufferSize.height,
            sensorOrientation = sensorOrientation,
            displayRotDeg = displayRotDeg,
            viewportWidth = vpW,
            viewportHeight = vpH,
        )

        quadBuffer.position(0)
        GLES20.glVertexAttribPointer(aPositionLoc, 2, GLES20.GL_FLOAT, false, 16, quadBuffer)
        GLES20.glEnableVertexAttribArray(aPositionLoc)

        quadBuffer.position(2)
        GLES20.glVertexAttribPointer(aTexCoordLoc, 2, GLES20.GL_FLOAT, false, 16, quadBuffer)
        GLES20.glEnableVertexAttribArray(aTexCoordLoc)

        GLES20.glUniformMatrix4fv(uSTMatrixLoc, 1, false, stMatrix, 0)
        GLES20.glUniform2f(uCropScaleLoc, crop.cropX, crop.cropY)
        GLES20.glUniform1i(uDisplayRotationLoc, displayRotDeg)
        GLES20.glUniform1i(uExtraMirrorXLoc, if (extraMirrorX) 1 else 0)
        GLES20.glUniform1i(uIsPipLoc, if (isPip) 1 else 0)
        GLES20.glUniform2f(uQuadSizePxLoc, vpW.toFloat(), vpH.toFloat())

        GLES20.glActiveTexture(GLES20.GL_TEXTURE0)
        GLES20.glBindTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, texId)
        GLES20.glUniform1i(sTextureLoc, 0)

        GLES20.glDrawArrays(GLES20.GL_TRIANGLE_STRIP, 0, 4)

        GLES20.glDisableVertexAttribArray(aPositionLoc)
        GLES20.glDisableVertexAttribArray(aTexCoordLoc)
    }

    private fun currentDisplayRotationDegrees(): Int {
        val display = displayManager.getDisplay(activeDisplayId)
            ?: displayManager.getDisplay(Display.DEFAULT_DISPLAY)
        val rot = display?.rotation ?: Surface.ROTATION_0
        return when (rot) {
            Surface.ROTATION_90 -> 90
            Surface.ROTATION_180 -> 180
            Surface.ROTATION_270 -> 270
            else -> 0
        }
    }

    // -------------------------------------------------------------------------
    // Setup & Teardown EGL14 / Shaders / OES Textures com verificação estrita
    // -------------------------------------------------------------------------

    private fun ensureThreadAndEgl() {
        if (glThread != null && eglDisplay != EGL14.EGL_NO_DISPLAY) return
        val thread = HandlerThread("DualCamGlThread").apply { start() }
        val handler = Handler(thread.looper)
        glThread = thread
        glHandler = handler
        handlerExecutor = Executor { cmd -> handler.post(cmd) }

        var initFailure: Throwable? = null
        val latch = CountDownLatch(1)
        handler.post {
            try {
                initEglAndShadersOnGlThread()
            } catch (t: Throwable) {
                Log.e(TAG, "Falha crítica ao inicializar contexto EGL/GLSL", t)
                initFailure = t
                runCatching { releaseGlResourcesOnGlThread() }
            } finally {
                latch.countDown()
            }
        }
        latch.await(3, TimeUnit.SECONDS)

        initFailure?.let { err ->
            thread.quitSafely()
            glThread = null
            glHandler = null
            handlerExecutor = null
            throw IllegalStateException("Falha ao inicializar pipeline OpenGL ES 2.0: ${err.message}", err)
        }
    }

    private fun initEglAndShadersOnGlThread() {
        eglDisplay = EGL14.eglGetDisplay(EGL14.EGL_DEFAULT_DISPLAY)
        if (eglDisplay == EGL14.EGL_NO_DISPLAY) {
            throw IllegalStateException("eglGetDisplay falhou (0x${Integer.toHexString(EGL14.eglGetError())})")
        }

        val version = IntArray(2)
        if (!EGL14.eglInitialize(eglDisplay, version, 0, version, 1)) {
            throw IllegalStateException("eglInitialize falhou (0x${Integer.toHexString(EGL14.eglGetError())})")
        }

        val recordableAttribs = intArrayOf(
            EGL14.EGL_RED_SIZE, 8,
            EGL14.EGL_GREEN_SIZE, 8,
            EGL14.EGL_BLUE_SIZE, 8,
            EGL14.EGL_ALPHA_SIZE, 8,
            EGL14.EGL_RENDERABLE_TYPE, EGL14.EGL_OPENGL_ES2_BIT,
            EGL_RECORDABLE_ANDROID, 1,
            EGL14.EGL_NONE,
        )
        val configs = arrayOfNulls<EGLConfig>(1)
        val numConfigs = IntArray(1)
        val choseRecordable = EGL14.eglChooseConfig(
            eglDisplay,
            recordableAttribs,
            0,
            configs,
            0,
            1,
            numConfigs,
            0,
        ) && numConfigs[0] > 0 && configs[0] != null

        if (!choseRecordable) {
            Log.w(TAG, "EGL_RECORDABLE_ANDROID não suportado diretamente; aplicando fallback eglChooseConfig padrão.")
            val fallbackAttribs = intArrayOf(
                EGL14.EGL_RED_SIZE, 8,
                EGL14.EGL_GREEN_SIZE, 8,
                EGL14.EGL_BLUE_SIZE, 8,
                EGL14.EGL_ALPHA_SIZE, 8,
                EGL14.EGL_RENDERABLE_TYPE, EGL14.EGL_OPENGL_ES2_BIT,
                EGL14.EGL_NONE,
            )
            val choseFallback = EGL14.eglChooseConfig(
                eglDisplay,
                fallbackAttribs,
                0,
                configs,
                0,
                1,
                numConfigs,
                0,
            ) && numConfigs[0] > 0 && configs[0] != null

            if (!choseFallback) {
                throw IllegalStateException("eglChooseConfig falhou (0x${Integer.toHexString(EGL14.eglGetError())})")
            }
        }
        eglConfig = configs[0]

        val ctxAttribs = intArrayOf(EGL14.EGL_CONTEXT_CLIENT_VERSION, 2, EGL14.EGL_NONE)
        eglContext = EGL14.eglCreateContext(
            eglDisplay,
            eglConfig,
            EGL14.EGL_NO_CONTEXT,
            ctxAttribs,
            0,
        ) ?: EGL14.EGL_NO_CONTEXT
        if (eglContext == EGL14.EGL_NO_CONTEXT) {
            throw IllegalStateException("eglCreateContext falhou (0x${Integer.toHexString(EGL14.eglGetError())})")
        }

        // Pbuffer temporário 1x1 para compilar shaders e criar texturas OES antes de anexar Surfaces
        val pbufAttribs = intArrayOf(EGL14.EGL_WIDTH, 1, EGL14.EGL_HEIGHT, 1, EGL14.EGL_NONE)
        val tempPbuffer = EGL14.eglCreatePbufferSurface(eglDisplay, eglConfig, pbufAttribs, 0)
        if (tempPbuffer == null || tempPbuffer == EGL14.EGL_NO_SURFACE) {
            throw IllegalStateException("eglCreatePbufferSurface falhou (0x${Integer.toHexString(EGL14.eglGetError())})")
        }
        if (!EGL14.eglMakeCurrent(eglDisplay, tempPbuffer, tempPbuffer, eglContext)) {
            EGL14.eglDestroySurface(eglDisplay, tempPbuffer)
            throw IllegalStateException("eglMakeCurrent em pbuffer falhou (0x${Integer.toHexString(EGL14.eglGetError())})")
        }

        try {
            shaderProgram = buildProgram(VERTEX_SHADER, FRAGMENT_SHADER)
            aPositionLoc = GLES20.glGetAttribLocation(shaderProgram, "aPosition")
            aTexCoordLoc = GLES20.glGetAttribLocation(shaderProgram, "aTexCoord")
            uSTMatrixLoc = GLES20.glGetUniformLocation(shaderProgram, "uSTMatrix")
            uCropScaleLoc = GLES20.glGetUniformLocation(shaderProgram, "uCropScale")
            uDisplayRotationLoc = GLES20.glGetUniformLocation(shaderProgram, "uDisplayRotation")
            uExtraMirrorXLoc = GLES20.glGetUniformLocation(shaderProgram, "uExtraMirrorX")
            uIsPipLoc = GLES20.glGetUniformLocation(shaderProgram, "uIsPip")
            uQuadSizePxLoc = GLES20.glGetUniformLocation(shaderProgram, "uQuadSizePx")
            sTextureLoc = GLES20.glGetUniformLocation(shaderProgram, "sTexture")

            val texIds = IntArray(2)
            GLES20.glGenTextures(2, texIds, 0)
            backTexId = texIds[0]
            frontTexId = texIds[1]
            configureOesTexture(backTexId)
            configureOesTexture(frontTexId)

            backSurfaceTexture = SurfaceTexture(backTexId).apply {
                setOnFrameAvailableListener({ backFramePending = true }, glHandler)
            }
            frontSurfaceTexture = SurfaceTexture(frontTexId).apply {
                setOnFrameAvailableListener({ frontFramePending = true }, glHandler)
            }
            backCameraSurface = Surface(backSurfaceTexture)
            frontCameraSurface = Surface(frontSurfaceTexture)
        } finally {
            makeNothingCurrent()
            EGL14.eglDestroySurface(eglDisplay, tempPbuffer)
        }
    }

    private fun attachPreviewSurfaceOnGlThread(newSurface: Surface) {
        if (!newSurface.isValid) return
        if (previewSurface === newSurface && previewEglSurface != EGL14.EGL_NO_SURFACE) {
            previewNeedsRedraw = true
            return
        }
        detachPreviewSurfaceOnGlThread()
        val createdEgl = createWindowEglSurface(newSurface)
        if (createdEgl != EGL14.EGL_NO_SURFACE) {
            previewSurface = newSurface
            previewEglSurface = createdEgl
            previewNeedsRedraw = true
        }
    }

    private fun detachPreviewSurfaceOnGlThread() {
        if (previewEglSurface != EGL14.EGL_NO_SURFACE) {
            makeNothingCurrent()
            releaseEglSurface(previewEglSurface)
            previewEglSurface = EGL14.EGL_NO_SURFACE
        }
        // Não chama previewSurface?.release() pois a Surface pertence ao SurfaceProducer do Flutter.
        previewSurface = null
    }

    private fun createWindowEglSurface(surface: Surface): EGLSurface {
        val cfg = eglConfig ?: return EGL14.EGL_NO_SURFACE
        if (!surface.isValid) return EGL14.EGL_NO_SURFACE
        val attribs = intArrayOf(EGL14.EGL_NONE)
        val eglSurf = EGL14.eglCreateWindowSurface(eglDisplay, cfg, surface, attribs, 0)
        if (eglSurf == null || eglSurf == EGL14.EGL_NO_SURFACE) {
            Log.e(TAG, "eglCreateWindowSurface falhou (0x${Integer.toHexString(EGL14.eglGetError())})")
            return EGL14.EGL_NO_SURFACE
        }
        return eglSurf
    }

    private fun releaseEglSurface(eglSurf: EGLSurface) {
        if (eglDisplay != EGL14.EGL_NO_DISPLAY && eglSurf != EGL14.EGL_NO_SURFACE) {
            EGL14.eglDestroySurface(eglDisplay, eglSurf)
        }
    }

    private fun makeNothingCurrent() {
        if (eglDisplay != EGL14.EGL_NO_DISPLAY) {
            EGL14.eglMakeCurrent(
                eglDisplay,
                EGL14.EGL_NO_SURFACE,
                EGL14.EGL_NO_SURFACE,
                EGL14.EGL_NO_CONTEXT,
            )
        }
    }

    private fun configureOesTexture(texId: Int) {
        GLES20.glBindTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, texId)
        GLES20.glTexParameteri(
            GLES11Ext.GL_TEXTURE_EXTERNAL_OES,
            GLES20.GL_TEXTURE_MIN_FILTER,
            GLES20.GL_LINEAR,
        )
        GLES20.glTexParameteri(
            GLES11Ext.GL_TEXTURE_EXTERNAL_OES,
            GLES20.GL_TEXTURE_MAG_FILTER,
            GLES20.GL_LINEAR,
        )
        GLES20.glTexParameteri(
            GLES11Ext.GL_TEXTURE_EXTERNAL_OES,
            GLES20.GL_TEXTURE_WRAP_S,
            GLES20.GL_CLAMP_TO_EDGE,
        )
        GLES20.glTexParameteri(
            GLES11Ext.GL_TEXTURE_EXTERNAL_OES,
            GLES20.GL_TEXTURE_WRAP_T,
            GLES20.GL_CLAMP_TO_EDGE,
        )
    }

    private fun buildProgram(vertexSrc: String, fragmentSrc: String): Int {
        val vs = compileShader(GLES20.GL_VERTEX_SHADER, vertexSrc)
        val fs = try {
            compileShader(GLES20.GL_FRAGMENT_SHADER, fragmentSrc)
        } catch (t: Throwable) {
            GLES20.glDeleteShader(vs)
            throw t
        }

        val prog = GLES20.glCreateProgram()
        if (prog == 0) {
            GLES20.glDeleteShader(vs)
            GLES20.glDeleteShader(fs)
            throw IllegalStateException("glCreateProgram retornou 0")
        }

        GLES20.glAttachShader(prog, vs)
        GLES20.glAttachShader(prog, fs)
        GLES20.glLinkProgram(prog)

        // Libera objetos de shader individuais imediatamente após o link
        GLES20.glDetachShader(prog, vs)
        GLES20.glDetachShader(prog, fs)
        GLES20.glDeleteShader(vs)
        GLES20.glDeleteShader(fs)

        val linkStatus = IntArray(1)
        GLES20.glGetProgramiv(prog, GLES20.GL_LINK_STATUS, linkStatus, 0)
        if (linkStatus[0] == 0) {
            val infoLog = GLES20.glGetProgramInfoLog(prog)
            Log.e(TAG, "Erro ao linkar programa GLSL: $infoLog")
            GLES20.glDeleteProgram(prog)
            throw IllegalStateException("GLSL link falhou: $infoLog")
        }
        return prog
    }

    private fun compileShader(type: Int, src: String): Int {
        val shader = GLES20.glCreateShader(type)
        if (shader == 0) {
            throw IllegalStateException("glCreateShader($type) retornou 0")
        }
        GLES20.glShaderSource(shader, src)
        GLES20.glCompileShader(shader)

        val compileStatus = IntArray(1)
        GLES20.glGetShaderiv(shader, GLES20.GL_COMPILE_STATUS, compileStatus, 0)
        if (compileStatus[0] == 0) {
            val infoLog = GLES20.glGetShaderInfoLog(shader)
            Log.e(TAG, "Erro ao compilar shader (type=$type): $infoLog")
            GLES20.glDeleteShader(shader)
            throw IllegalStateException("GLSL compile falhou: $infoLog")
        }
        return shader
    }

    private fun releaseGlResourcesOnGlThread() {
        // Garante contexto EGL ativo antes de liberar shaderProgram e texturas OES na GPU
        var tempCleanupPbuffer: EGLSurface = EGL14.EGL_NO_SURFACE
        if (eglDisplay != EGL14.EGL_NO_DISPLAY && eglContext != EGL14.EGL_NO_CONTEXT) {
            val activeSurface = when {
                previewEglSurface != EGL14.EGL_NO_SURFACE -> previewEglSurface
                encoderEglSurface != EGL14.EGL_NO_SURFACE -> encoderEglSurface
                eglConfig != null -> {
                    val pbufAttribs = intArrayOf(EGL14.EGL_WIDTH, 1, EGL14.EGL_HEIGHT, 1, EGL14.EGL_NONE)
                    EGL14.eglCreatePbufferSurface(eglDisplay, eglConfig, pbufAttribs, 0).also {
                        tempCleanupPbuffer = it
                    }
                }
                else -> EGL14.EGL_NO_SURFACE
            }

            if (activeSurface != EGL14.EGL_NO_SURFACE &&
                EGL14.eglMakeCurrent(eglDisplay, activeSurface, activeSurface, eglContext)
            ) {
                if (shaderProgram != 0) {
                    GLES20.glDeleteProgram(shaderProgram)
                    shaderProgram = 0
                }
                val texturesToDelete = intArrayOf(backTexId, frontTexId)
                    .filter { it != 0 }
                    .toIntArray()
                if (texturesToDelete.isNotEmpty()) {
                    GLES20.glDeleteTextures(texturesToDelete.size, texturesToDelete, 0)
                }
                backTexId = 0
                frontTexId = 0
            }
        }

        makeNothingCurrent()
        if (tempCleanupPbuffer != EGL14.EGL_NO_SURFACE) {
            releaseEglSurface(tempCleanupPbuffer)
        }

        releaseEglSurface(previewEglSurface)
        previewEglSurface = EGL14.EGL_NO_SURFACE
        previewSurface = null

        releaseEglSurface(encoderEglSurface)
        encoderEglSurface = EGL14.EGL_NO_SURFACE
        encoderSurface?.release()
        encoderSurface = null

        backCameraSurface?.release()
        backCameraSurface = null
        frontCameraSurface?.release()
        frontCameraSurface = null

        backSurfaceTexture?.setOnFrameAvailableListener(null)
        backSurfaceTexture?.release()
        backSurfaceTexture = null
        frontSurfaceTexture?.setOnFrameAvailableListener(null)
        frontSurfaceTexture?.release()
        frontSurfaceTexture = null

        if (eglDisplay != EGL14.EGL_NO_DISPLAY) {
            if (eglContext != EGL14.EGL_NO_CONTEXT) {
                EGL14.eglDestroyContext(eglDisplay, eglContext)
                eglContext = EGL14.EGL_NO_CONTEXT
            }
            EGL14.eglTerminate(eglDisplay)
            eglDisplay = EGL14.EGL_NO_DISPLAY
        }
        eglConfig = null
    }
}
