package com.yourlive.your_live.streaming

import android.graphics.SurfaceTexture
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
}
