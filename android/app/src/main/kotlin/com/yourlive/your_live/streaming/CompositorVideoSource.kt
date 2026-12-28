package com.yourlive.your_live.streaming

import android.graphics.SurfaceTexture
import com.pedro.encoder.input.sources.OrientationConfig
import com.pedro.encoder.input.sources.OrientationForced
import com.pedro.encoder.input.sources.video.VideoSource

/**
 * Implementação customizada de `VideoSource` para o `RootEncoder 2.8.2`.
 * Conecta a `SurfaceTexture` interna do único encoder H.264 do `GenericStream`
 * diretamente à saída secundária EGL do `DualCameraGlCompositor`.
 */
class CompositorVideoSource(
    private val compositorProvider: () -> DualCameraGlCompositor?,
) : VideoSource() {

    @Volatile
    private var running = false
    private var targetWidth = 1280
    private var targetHeight = 720

    override fun create(width: Int, height: Int, fps: Int, rotation: Int): Boolean {
        targetWidth = width
        targetHeight = height
        return true
    }

    override fun start(surfaceTexture: SurfaceTexture) {
        this.surfaceTexture = surfaceTexture
        running = true
        compositorProvider()?.attachEncoderSurface(surfaceTexture, targetWidth, targetHeight)
    }

    override fun stop() {
        running = false
        compositorProvider()?.detachEncoderSurface()
        this.surfaceTexture = null
    }

    override fun release() {
        if (running) {
            stop()
        }
    }

    override fun isRunning(): Boolean = running

    /**
     * O `DualCameraGlCompositor` já entrega os frames orientados em `targetWidth x targetHeight`
     * (tanto em retrato quanto em paisagem, em Dual, Traseira e Frontal).
     * Sem este override, `StreamBase.prepareVideo(..., rotation = 0)` aplica `cameraOrientation = 270`
     * e `isPortrait = false`, deixando o vídeo rotacionado em 90° e esticado na live.
     */
    override fun getOrientationConfig(): OrientationConfig {
        val isPortrait = (rotation == 90 || rotation == 270) != (targetHeight > targetWidth)
        return OrientationConfig(
            cameraOrientation = 0,
            isPortrait = isPortrait,
            forced = OrientationForced.NONE,
        )
    }
}
