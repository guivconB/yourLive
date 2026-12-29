package com.yourlive.your_live.streaming

import kotlin.math.abs

data class FrameSchedule(
    val nextDeadlineNs: Long,
    val delayMs: Long,
)

data class CropScale(
    val cropX: Float,
    val cropY: Float,
)

data class CameraSessionSpec(
    val cameraId: String,
    val targetLong: Int,
    val targetShort: Int,
    val targetFps: Int,
)

/**
 * Funções puras de matemática, seleção de captura, frame pacing e sanitização
 * compartilhadas pelo pipeline nativo e testáveis diretamente na JVM sem mocks de Android.
 */
object StreamingPureMath {

    private val inlineRtmpUrlRegex = Regex(
        pattern = """(rtmps?://[^/\s]+/[^/\s]+/)([^\s"']+)""",
        option = RegexOption.IGNORE_CASE,
    )

    /**
     * Remove e mascara URLs completas e Stream Keys de mensagens de erro de rede/socket.
     */
    fun sanitizeErrorReason(
        raw: String,
        activeEndpointUrl: String?,
        maxLength: Int = 160,
    ): String {
        if (raw.isBlank()) return ""
        var cleaned = raw.trim()
        val endpoint = activeEndpointUrl?.trim()

        if (!endpoint.isNullOrEmpty()) {
            cleaned = cleaned.replace(endpoint, "[endpoint-protegido]", ignoreCase = true)
            val withoutTrailingSlash = endpoint.trimEnd('/')
            val lastSlash = withoutTrailingSlash.lastIndexOf('/')
            if (lastSlash > 8 && lastSlash + 1 < withoutTrailingSlash.length) {
                val secretPart = withoutTrailingSlash.substring(lastSlash + 1)
                if (secretPart.length >= 4) {
                    cleaned = cleaned.replace(secretPart, "***")
                }
            }
        }

        cleaned = inlineRtmpUrlRegex.replace(cleaned) { match ->
            "${match.groupValues[1]}***"
        }

        return cleaned.take(maxLength.coerceAtLeast(16))
    }

    /**
     * Escolhe a melhor dimensão `(width, height)` priorizando match exato e aspect ratio alvo
     * sem ultrapassar excessivamente a contagem de pixels pedida.
     */
    fun pickBestDimensions(
        candidates: List<Pair<Int, Int>>,
        targetLong: Int,
        targetShort: Int,
    ): Pair<Int, Int> {
        if (targetLong <= 0 || targetShort <= 0) return 1280 to 720
        val valid = candidates.filter { it.first > 0 && it.second > 0 }
        if (valid.isEmpty()) return targetLong to targetShort

        valid.firstOrNull { it.first == targetLong && it.second == targetShort }?.let { return it }

        val targetRatio = targetLong.toFloat() / targetShort.toFloat()
        val targetPixels = targetLong * targetShort

        return valid.minByOrNull { (w, h) ->
            val ratio = w.toFloat() / h.toFloat()
            val ratioPenalty = abs(ratio - targetRatio) * 1_000_000f
            val pixelDiff = abs((w * h) - targetPixels).toFloat()
            val oversizePenalty = if (w > targetLong * 1.25f) 500_000f else 0f
            ratioPenalty + pixelDiff + oversizePenalty
        } ?: (targetLong to targetShort)
    }

    /**
     * Escolhe a faixa `(lower, upper)` de FPS mais estável para transmissão contínua.
     */
    fun pickBestFpsBounds(
        ranges: List<Pair<Int, Int>>,
        desiredFps: Int,
    ): Pair<Int, Int> {
        if (ranges.isEmpty()) return desiredFps to desiredFps

        // 1. Range fixo exato [60, 60] ou [30, 30] para cadência constante
        ranges.firstOrNull { it.first == desiredFps && it.second == desiredFps }?.let { return it }

        // 2. Range com topo igual ao desiredFps e maior piso possível
        val matchingUpper = ranges.filter { it.second == desiredFps }.maxByOrNull { it.first }
        if (matchingUpper != null) return matchingUpper

        // 3. Fallback para o range mais próximo <= desiredFps ou o maior disponível
        return ranges
            .filter { it.second <= desiredFps }
            .maxByOrNull { it.second * 100 + it.first }
            ?: ranges.maxByOrNull { it.second }
            ?: (30 to 30)
    }

    /**
     * Calcula escala UV `(cropX, cropY)` de center-crop sem distorção levando em conta
     * a orientação física do sensor e a rotação atual do display.
     */
    fun computeCenterCropScale(
        bufferWidth: Int,
        bufferHeight: Int,
        sensorOrientation: Int,
        displayRotDeg: Int,
        viewportWidth: Int,
        viewportHeight: Int,
    ): CropScale {
        if (bufferWidth <= 0 || bufferHeight <= 0 || viewportWidth <= 0 || viewportHeight <= 0) {
            return CropScale(1.0f, 1.0f)
        }
        val normalizedRot = ((sensorOrientation + displayRotDeg) % 360 + 360) % 360
        val swapped = (normalizedRot % 180) != 0
        val uprightCamW = if (swapped) bufferHeight.toFloat() else bufferWidth.toFloat()
        val uprightCamH = if (swapped) bufferWidth.toFloat() else bufferHeight.toFloat()

        val sourceAspect = if (uprightCamH > 0f) uprightCamW / uprightCamH else 1.0f
        val targetAspect = viewportWidth.toFloat() / viewportHeight.toFloat()

        return if (sourceAspect > targetAspect) {
            CropScale(
                cropX = targetAspect / sourceAspect,
                cropY = 1.0f,
            )
        } else {
            CropScale(
                cropX = 1.0f,
                cropY = sourceAspect / targetAspect,
            )
        }
    }

    /**
     * Calcula o próximo deadline monotônico do frame pacer em nanossegundos, evitando:
     * - drift cumulativo de truncamento em 60 FPS (`16.666ms` vs `16ms`);
     * - rajadas de quadros acumulados após pausa/bloqueio da thread.
     */
    fun computeNextFrameSchedule(
        nowNs: Long,
        previousDeadlineNs: Long,
        frameIntervalNs: Long,
    ): FrameSchedule {
        val safeIntervalNs = frameIntervalNs.coerceAtLeast(1_000_000L)
        var nextDeadline = if (previousDeadlineNs <= 0L) {
            nowNs + safeIntervalNs
        } else {
            previousDeadlineNs + safeIntervalNs
        }

        if (nextDeadline <= nowNs) {
            val missedIntervals = ((nowNs - nextDeadline) / safeIntervalNs) + 1L
            nextDeadline += missedIntervals * safeIntervalNs
        }

        val remainingNs = (nextDeadline - nowNs).coerceAtLeast(0L)
        val delayMs = ((remainingNs + 500_000L) / 1_000_000L).coerceAtLeast(1L)
        return FrameSchedule(nextDeadlineNs = nextDeadline, delayMs = delayMs)
    }

    /**
     * Determina se uma sessão Camera2 já aberta pode ser preservada sem fechamento/reabertura
     * durante hot-swap (ex.: `dual <-> back` quando cameraId, resolução e FPS já coincidem).
     */
    fun shouldKeepCameraOpen(
        activeSpec: CameraSessionSpec?,
        desiredSpec: CameraSessionSpec?,
    ): Boolean {
        return activeSpec != null && desiredSpec != null && activeSpec == desiredSpec
    }
}
