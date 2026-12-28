package com.yourlive.your_live.streaming

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.SurfaceTexture
import android.hardware.camera2.CameraCaptureSession
import android.hardware.camera2.CameraCharacteristics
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
 * 1. `previewSurface` -> GPU Texture do Flutter (desativada automaticamente em background/tela bloqueada).
 * 2. `encoderSurface` -> `VideoSource` do `RootEncoder` (único encoder H.264 `MediaCodec`, ativo 24/7 no ForegroundService).
 *
 * Benefícios críticos:
 * - Inverter Fundo <-> PiP leva 0ms (troca de ponteiro de textura no shader, sem reabrir câmeras).
 * - Hot-swap Dual <-> Traseira <-> Frontal não interrompe o clock de frames entregues ao H.264 / RTMP.
 * - Bordas arredondadas anti-aliased via SDF diretamente no fragment shader da janela PiP.
 */
class DualCameraGlCompositor(
    private val appContext: Context,
    private val profile: CameraHardwareProfile,
    private val onCameraWarning: (String?) -> Unit,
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

    private var previewSurface: Surface? = null
    private var previewEglSurface: EGLSurface = EGL14.EGL_NO_SURFACE

    private var encoderSurface: Surface? = null
    private var encoderEglSurface: EGLSurface = EGL14.EGL_NO_SURFACE

    private var shaderProgram = 0
    private var quadBuffer: FloatBuffer = ByteBuffer
        .allocateDirect(FULL_QUAD_COORDS.size * 4)
        .order(ByteOrder.nativeOrder())
        .asFloatBuffer()
        .apply {
            put(FULL_QUAD_COORDS)
            position(0)
        }

    // Locations do shader
    private var aPositionLoc = 0
    private var aTexCoordLoc = 0
    private var uSTMatrixLoc = 0
    private var uCropScaleLoc = 0
    private var uDisplayRotationLoc = 0
    private var uExtraMirrorXLoc = 0
    private var uIsPipLoc = 0
    private var uQuadSizePxLoc = 0
    private var sTextureLoc = 0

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
    private var backFramePending = false
    private var frontFramePending = false

    // Sessões Camera2
    private var backDevice: CameraDevice? = null
    private var backSession: CameraCaptureSession? = null
    private var backBufferSize = Size(1280, 720)
    private var backSensorOrientation = 90
    private var backOpening = false

    private var frontDevice: CameraDevice? = null
    private var frontSession: CameraCaptureSession? = null
    private var frontBufferSize = Size(1280, 720)
    private var frontSensorOrientation = 270
    private var frontOpening = false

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

    private var lastConfiguredLongSide = 0
    private var lastConfiguredShortSide = 0
    private var lastConfiguredFps = 0

    @Volatile
    private var activeMode: String = if (profile.supportsConcurrentCameras) "dual" else "back"

    @Volatile
    private var pipState = PipRenderState()

    @Volatile
    private var appInBackground = false

    @Volatile
    private var running = false

    private val renderTick = object : Runnable {
        override fun run() {
            if (!running) return
            val startNs = System.nanoTime()
            renderFrameOnGlThread()
            val intervalMs = (1000L / targetFps.coerceIn(15, 60)).coerceAtLeast(16L)
            val elapsedMs = (System.nanoTime() - startNs) / 1_000_000L
            val delayMs = (intervalMs - elapsedMs).coerceAtLeast(4L)
            glHandler?.postDelayed(this, delayMs)
        }
    }

    fun startOrReconfigure(
        flutterPreviewTexture: SurfaceTexture,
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

        val captureNote = if (resolvedMode == "dual" && (width > 1280 || height > 1280 || fps > profile.maxConcurrentFps)) {
            "Modo Dual Camera ativo: sensores operando em ${profile.maxConcurrentWidth}x${profile.maxConcurrentHeight}@${profile.maxConcurrentFps}fps (limite térmico simultâneo Camera2) com upscale OpenGL."
        } else {
            null
        }

        val latch = CountDownLatch(1)
        glHandler?.post {
            val newLongSide = maxOf(width, height)
            val newShortSide = minOf(width, height)
            val captureFormatChanged =
                lastConfiguredLongSide != 0 &&
                    (newLongSide != lastConfiguredLongSide ||
                        newShortSide != lastConfiguredShortSide ||
                        fps != lastConfiguredFps)

            outputWidth = width
            outputHeight = height
            targetFps = fps
            pipState = pip
            activeMode = resolvedMode

            flutterPreviewTexture.setDefaultBufferSize(width, height)
            attachPreviewSurfaceOnGlThread(Surface(flutterPreviewTexture))

            // Só reabre as câmeras se resolução base (720p <-> 1080p) ou FPS mudar;
            // girar retrato <-> paisagem mantém o mesmo longSide/shortSide sem travar o preview.
            if (captureFormatChanged && encoderEglSurface == EGL14.EGL_NO_SURFACE) {
                closeBackCameraOnGlThread()
                closeFrontCameraOnGlThread()
            }
            lastConfiguredLongSide = newLongSide
            lastConfiguredShortSide = newShortSide
            lastConfiguredFps = fps

            reconcileCamerasOnGlThread()

            if (!running) {
                running = true
                glHandler?.post(renderTick)
            }
            latch.countDown()
        }
        latch.await(3, TimeUnit.SECONDS)
        return resolvedMode to captureNote
    }

    fun attachEncoderSurface(surfaceTexture: SurfaceTexture, width: Int, height: Int) {
        val latch = CountDownLatch(1)
        glHandler?.post {
            encoderWidth = width
            encoderHeight = height
            surfaceTexture.setDefaultBufferSize(width, height)
            releaseEglSurface(encoderEglSurface)
            encoderSurface?.release()
            val s = Surface(surfaceTexture)
            encoderSurface = s
            encoderEglSurface = createWindowEglSurface(s)
            latch.countDown()
        }
        latch.await(2, TimeUnit.SECONDS)
    }

    fun updateDisplayInfo(displayId: Int) {
        activeDisplayId = displayId
    }

    fun detachEncoderSurface() {
        val latch = CountDownLatch(1)
        glHandler?.post {
            makeNothingCurrent()
            releaseEglSurface(encoderEglSurface)
            encoderEglSurface = EGL14.EGL_NO_SURFACE
            encoderSurface?.release()
            encoderSurface = null
            latch.countDown()
        }
        latch.await(2, TimeUnit.SECONDS)
    }

    fun setCameraMode(requestedMode: String): String {
        val resolved = when (requestedMode) {
            "dual" -> if (profile.supportsConcurrentCameras) "dual" else activeMode
            "front" -> if (profile.hasFrontCamera) "front" else activeMode
            "back" -> if (profile.hasBackCamera) "back" else activeMode
            else -> activeMode
        }
        glHandler?.post {
            if (activeMode != resolved) {
                val previousMode = activeMode
                activeMode = resolved
                // Se estava ou vai entrar em modo concorrente com IDs ou limites diferentes,
                // reconcilia as sessões de forma limpa sem parar o renderTick do encoder.
                if (previousMode == "dual" || resolved == "dual") {
                    closeBackCameraOnGlThread()
                    closeFrontCameraOnGlThread()
                }
                reconcileCamerasOnGlThread()
            }
        }
        return resolved
    }

    fun updatePipState(newState: PipRenderState) {
        pipState = newState
    }

    fun setAppInBackground(inBackground: Boolean) {
        appInBackground = inBackground
    }

    fun releaseAll() {
        val thread = glThread ?: return
        val latch = CountDownLatch(1)
        glHandler?.post {
            running = false
            glHandler?.removeCallbacksAndMessages(null)
            closeBackCameraOnGlThread()
            closeFrontCameraOnGlThread()
            releaseGlResourcesOnGlThread()
            latch.countDown()
        }
        latch.await(2, TimeUnit.SECONDS)
        thread.quitSafely()
        glThread = null
        glHandler = null
        handlerExecutor = null
    }

    // -------------------------------------------------------------------------
    // Gerenciamento Camera2 (Dual Concorrente + Single Hot-Swap)
    // -------------------------------------------------------------------------

    private fun reconcileCamerasOnGlThread() {
        val wantBack = activeMode == "dual" || activeMode == "back"
        val wantFront = activeMode == "dual" || activeMode == "front"

        if (!wantBack) closeBackCameraOnGlThread()
        if (!wantFront) closeFrontCameraOnGlThread()

        val longSide = maxOf(outputWidth, outputHeight)
        val shortSide = minOf(outputWidth, outputHeight)

        if (wantBack && backDevice == null && !backOpening) {
            val camId = if (activeMode == "dual") {
                profile.concurrentBackId ?: profile.primaryBackId
            } else {
                profile.primaryBackId
            }
            if (camId != null) {
                val targetL = if (activeMode == "dual") profile.maxConcurrentWidth else longSide
                val targetS = if (activeMode == "dual") profile.maxConcurrentHeight else shortSide
                val targetFpsCap = if (activeMode == "dual") profile.maxConcurrentFps else targetFps
                openSingleCameraOnGlThread(
                    cameraId = camId,
                    isFront = false,
                    desiredLong = targetL,
                    desiredShort = targetS,
                    desiredFps = targetFpsCap,
                )
            }
        }

        if (wantFront && frontDevice == null && !frontOpening) {
            val camId = if (activeMode == "dual") {
                profile.concurrentFrontId ?: profile.primaryFrontId
            } else {
                profile.primaryFrontId
            }
            if (camId != null) {
                val targetL = if (activeMode == "dual") profile.maxConcurrentWidth else longSide
                val targetS = if (activeMode == "dual") profile.maxConcurrentHeight else shortSide
                val targetFpsCap = if (activeMode == "dual") profile.maxConcurrentFps else targetFps
                openSingleCameraOnGlThread(
                    cameraId = camId,
                    isFront = true,
                    desiredLong = targetL,
                    desiredShort = targetS,
                    desiredFps = targetFpsCap,
                )
            }
        }
    }

    @SuppressLint("MissingPermission")
    private fun openSingleCameraOnGlThread(
        cameraId: String,
        isFront: Boolean,
        desiredLong: Int,
        desiredShort: Int,
        desiredFps: Int,
    ) {
        val chosenSize = CameraConcurrencyInspector.pickBestSurfaceSize(
            cameraManager,
            cameraId,
            desiredLong,
            desiredShort,
        )
        val fpsRange = CameraConcurrencyInspector.pickBestFpsRange(
            cameraManager,
            cameraId,
            desiredFps,
        )
        val sensorOrientation = CameraConcurrencyInspector.getSensorOrientation(cameraManager, cameraId)

        if (isFront) {
            frontOpening = true
            frontBufferSize = chosenSize
            frontSensorOrientation = sensorOrientation
            frontHasFirstFrame = false
            frontSurfaceTexture?.setDefaultBufferSize(chosenSize.width, chosenSize.height)
        } else {
            backOpening = true
            backBufferSize = chosenSize
            backSensorOrientation = sensorOrientation
            backHasFirstFrame = false
            backSurfaceTexture?.setDefaultBufferSize(chosenSize.width, chosenSize.height)
        }

        val targetSurface = (if (isFront) frontCameraSurface else backCameraSurface) ?: return

        try {
            cameraManager.openCamera(
                cameraId,
                object : CameraDevice.StateCallback() {
                    override fun onOpened(camera: CameraDevice) {
                        if (isFront) {
                            frontOpening = false
                            frontDevice = camera
                        } else {
                            backOpening = false
                            backDevice = camera
                        }
                        createRepeatingSession(camera, targetSurface, fpsRange, isFront)
                    }

                    override fun onDisconnected(camera: CameraDevice) {
                        if (isFront) {
                            frontOpening = false
                            closeFrontCameraOnGlThread()
                        } else {
                            backOpening = false
                            closeBackCameraOnGlThread()
                        }
                    }

                    override fun onError(camera: CameraDevice, error: Int) {
                        Log.w(TAG, "CameraDevice error ($error) on cameraId=$cameraId (front=$isFront)")
                        if (isFront) {
                            frontOpening = false
                            closeFrontCameraOnGlThread()
                        } else {
                            backOpening = false
                            closeBackCameraOnGlThread()
                        }
                        // Fallback automático gracioso se o hardware recusar a 2ª câmera em modo Dual
                        if (activeMode == "dual") {
                            activeMode = if (isFront) "back" else "front"
                            onCameraWarning(
                                "O hardware limitou a abertura simultânea das câmeras neste momento. Alternado automaticamente para câmera única.",
                            )
                        }
                    }
                },
                glHandler,
            )
        } catch (e: Exception) {
            Log.e(TAG, "Failed to open camera $cameraId", e)
            if (isFront) frontOpening = false else backOpening = false
            if (activeMode == "dual") {
                activeMode = "back"
                onCameraWarning("Não foi possível abrir Dual Camera simultânea: ${e.message}")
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
                    if (activeMode == "dual" && isFront) {
                        closeFrontCameraOnGlThread()
                        activeMode = "back"
                        onCameraWarning(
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
        backHasFirstFrame = false
    }

    private fun closeFrontCameraOnGlThread() {
        runCatching { frontSession?.close() }
        frontSession = null
        runCatching { frontDevice?.close() }
        frontDevice = null
        frontOpening = false
        frontHasFirstFrame = false
    }

    // -------------------------------------------------------------------------
    // Renderização OpenGL ES 2.0 + Composição Picture-in-Picture
    // -------------------------------------------------------------------------

    private fun renderFrameOnGlThread() {
        if (eglDisplay == EGL14.EGL_NO_DISPLAY) return

        // Precisa de um contexto ativo para atualizar texturas OES
        val activeReadDraw = when {
            encoderEglSurface != EGL14.EGL_NO_SURFACE -> encoderEglSurface
            previewEglSurface != EGL14.EGL_NO_SURFACE -> previewEglSurface
            else -> return
        }
        if (!EGL14.eglMakeCurrent(eglDisplay, activeReadDraw, activeReadDraw, eglContext)) {
            return
        }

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

        val displayRotDeg = currentDisplayRotationDegrees()

        // 1. Desenha no Preview do Flutter (quando visível em primeiro plano)
        if (!appInBackground && previewEglSurface != EGL14.EGL_NO_SURFACE) {
            if (EGL14.eglMakeCurrent(eglDisplay, previewEglSurface, previewEglSurface, eglContext)) {
                drawScene(outputWidth, outputHeight, displayRotDeg)
                EGL14.eglSwapBuffers(eglDisplay, previewEglSurface)
            }
        }

        // 2. Desenha na Surface do Encoder H.264 do RootEncoder (sempre ativo durante a live, inclusive tela bloqueada)
        if (encoderEglSurface != EGL14.EGL_NO_SURFACE) {
            if (EGL14.eglMakeCurrent(eglDisplay, encoderEglSurface, encoderEglSurface, eglContext)) {
                drawScene(encoderWidth, encoderHeight, displayRotDeg)
                EGLExt.eglPresentationTimeANDROID(eglDisplay, encoderEglSurface, System.nanoTime())
                EGL14.eglSwapBuffers(eglDisplay, encoderEglSurface)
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
        if (vpW <= 0 || vpH <= 0) return
        GLES20.glViewport(vpX, vpY, vpW, vpH)
        GLES20.glUseProgram(shaderProgram)

        val swapped = ((sensorOrientation + displayRotDeg) % 180) != 0
        val uprightCamW = if (swapped) bufferSize.height.toFloat() else bufferSize.width.toFloat()
        val uprightCamH = if (swapped) bufferSize.width.toFloat() else bufferSize.height.toFloat()

        val sourceAspect = if (uprightCamH > 0f) uprightCamW / uprightCamH else 1f
        val targetAspect = vpW.toFloat() / vpH.toFloat()

        val cropX: Float
        val cropY: Float
        if (sourceAspect > targetAspect) {
            cropX = targetAspect / sourceAspect
            cropY = 1.0f
        } else {
            cropX = 1.0f
            cropY = sourceAspect / targetAspect
        }

        quadBuffer.position(0)
        GLES20.glVertexAttribPointer(aPositionLoc, 2, GLES20.GL_FLOAT, false, 16, quadBuffer)
        GLES20.glEnableVertexAttribArray(aPositionLoc)

        quadBuffer.position(2)
        GLES20.glVertexAttribPointer(aTexCoordLoc, 2, GLES20.GL_FLOAT, false, 16, quadBuffer)
        GLES20.glEnableVertexAttribArray(aTexCoordLoc)

        GLES20.glUniformMatrix4fv(uSTMatrixLoc, 1, false, stMatrix, 0)
        GLES20.glUniform2f(uCropScaleLoc, cropX, cropY)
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
    // Setup & Teardown EGL14 / Shaders / OES Textures
    // -------------------------------------------------------------------------

    private fun ensureThreadAndEgl() {
        if (glThread != null) return
        val thread = HandlerThread("DualCamGlThread").apply { start() }
        val handler = Handler(thread.looper)
        glThread = thread
        glHandler = handler
        handlerExecutor = Executor { cmd -> handler.post(cmd) }

        val latch = CountDownLatch(1)
        handler.post {
            initEglAndShadersOnGlThread()
            latch.countDown()
        }
        latch.await(3, TimeUnit.SECONDS)
    }

    private fun initEglAndShadersOnGlThread() {
        eglDisplay = EGL14.eglGetDisplay(EGL14.EGL_DEFAULT_DISPLAY)
        val version = IntArray(2)
        EGL14.eglInitialize(eglDisplay, version, 0, version, 1)

        val attribList = intArrayOf(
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
        EGL14.eglChooseConfig(eglDisplay, attribList, 0, configs, 0, 1, numConfigs, 0)
        eglConfig = configs[0]

        val ctxAttribs = intArrayOf(EGL14.EGL_CONTEXT_CLIENT_VERSION, 2, EGL14.EGL_NONE)
        eglContext = EGL14.eglCreateContext(
            eglDisplay,
            eglConfig,
            EGL14.EGL_NO_CONTEXT,
            ctxAttribs,
            0,
        )

        // Pbuffer temporário 1x1 para compilar shaders e criar texturas OES antes de anexar Surfaces
        val pbufAttribs = intArrayOf(EGL14.EGL_WIDTH, 1, EGL14.EGL_HEIGHT, 1, EGL14.EGL_NONE)
        val tempPbuffer = EGL14.eglCreatePbufferSurface(eglDisplay, eglConfig, pbufAttribs, 0)
        EGL14.eglMakeCurrent(eglDisplay, tempPbuffer, tempPbuffer, eglContext)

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

        makeNothingCurrent()
        EGL14.eglDestroySurface(eglDisplay, tempPbuffer)
    }

    private fun attachPreviewSurfaceOnGlThread(newSurface: Surface) {
        makeNothingCurrent()
        releaseEglSurface(previewEglSurface)
        previewSurface?.release()
        previewSurface = newSurface
        previewEglSurface = createWindowEglSurface(newSurface)
    }

    private fun createWindowEglSurface(surface: Surface): EGLSurface {
        val cfg = eglConfig ?: return EGL14.EGL_NO_SURFACE
        val attribs = intArrayOf(EGL14.EGL_NONE)
        return EGL14.eglCreateWindowSurface(eglDisplay, cfg, surface, attribs, 0)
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
        val fs = compileShader(GLES20.GL_FRAGMENT_SHADER, fragmentSrc)
        val prog = GLES20.glCreateProgram()
        GLES20.glAttachShader(prog, vs)
        GLES20.glAttachShader(prog, fs)
        GLES20.glLinkProgram(prog)
        return prog
    }

    private fun compileShader(type: Int, src: String): Int {
        val shader = GLES20.glCreateShader(type)
        GLES20.glShaderSource(shader, src)
        GLES20.glCompileShader(shader)
        return shader
    }

    private fun releaseGlResourcesOnGlThread() {
        makeNothingCurrent()
        releaseEglSurface(previewEglSurface)
        previewEglSurface = EGL14.EGL_NO_SURFACE
        previewSurface?.release()
        previewSurface = null

        releaseEglSurface(encoderEglSurface)
        encoderEglSurface = EGL14.EGL_NO_SURFACE
        encoderSurface?.release()
        encoderSurface = null

        backCameraSurface?.release()
        backCameraSurface = null
        frontCameraSurface?.release()
        frontCameraSurface = null

        backSurfaceTexture?.release()
        backSurfaceTexture = null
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
    }
}
