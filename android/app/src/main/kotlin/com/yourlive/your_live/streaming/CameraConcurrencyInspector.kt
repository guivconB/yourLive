package com.yourlive.your_live.streaming

import android.content.Context
import android.graphics.SurfaceTexture
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraManager
import android.os.Build
import android.util.Range
import android.util.Size
import kotlin.math.abs

data class CameraHardwareProfile(
    val hasBackCamera: Boolean,
    val hasFrontCamera: Boolean,
    val supportsConcurrentCameras: Boolean,
    val primaryBackId: String?,
    val primaryFrontId: String?,
    val concurrentBackId: String?,
    val concurrentFrontId: String?,
    val maxConcurrentWidth: Int,
    val maxConcurrentHeight: Int,
    val maxConcurrentFps: Int,
    val fallbackReason: String?,
) {
    fun toMap(): Map<String, Any?> = mapOf(
        "hasBackCamera" to hasBackCamera,
        "hasFrontCamera" to hasFrontCamera,
        "supportsConcurrentCameras" to supportsConcurrentCameras,
        "backCameraId" to (concurrentBackId ?: primaryBackId),
        "frontCameraId" to (concurrentFrontId ?: primaryFrontId),
        "maxConcurrentWidth" to maxConcurrentWidth,
        "maxConcurrentHeight" to maxConcurrentHeight,
        "maxConcurrentFps" to maxConcurrentFps,
        "fallbackReason" to fallbackReason,
    )
}

/**
 * Inspeciona capacidades reais da Camera2 no Android 17 (API 37) / One UI 9,
 * validando `CameraManager.getConcurrentCameraIds()` e resoluções/FPS seguros
 * para evitar falhas de abertura em modo Dual Camera (Galaxy S25 FE / Tab S10 Lite).
 */
object CameraConcurrencyInspector {

    fun inspect(context: Context): CameraHardwareProfile {
        val manager = context.getSystemService(Context.CAMERA_SERVICE) as CameraManager
        val allIds = runCatching { manager.cameraIdList.toList() }.getOrDefault(emptyList())

        val backCandidates = mutableListOf<String>()
        val frontCandidates = mutableListOf<String>()

        for (id in allIds) {
            val chars = runCatching { manager.getCameraCharacteristics(id) }.getOrNull() ?: continue
            when (chars.get(CameraCharacteristics.LENS_FACING)) {
                CameraCharacteristics.LENS_FACING_BACK -> backCandidates.add(id)
                CameraCharacteristics.LENS_FACING_FRONT -> frontCandidates.add(id)
            }
        }

        val primaryBack = pickPrimaryWideCamera(manager, backCandidates)
        val primaryFront = pickPrimaryWideCamera(manager, frontCandidates)

        if (primaryBack == null || primaryFront == null) {
            return CameraHardwareProfile(
                hasBackCamera = primaryBack != null,
                hasFrontCamera = primaryFront != null,
                supportsConcurrentCameras = false,
                primaryBackId = primaryBack,
                primaryFrontId = primaryFront,
                concurrentBackId = null,
                concurrentFrontId = null,
                maxConcurrentWidth = 1280,
                maxConcurrentHeight = 720,
                maxConcurrentFps = 30,
                fallbackReason = "O dispositivo não possui câmeras frontal e traseira disponíveis simultaneamente.",
            )
        }

        // Android 11+ (API 30+): verifica conjuntos oficiais de câmeras concorrentes
        var matchedBack: String? = null
        var matchedFront: String? = null

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val concurrentSets: Set<Set<String>> =
                runCatching { manager.concurrentCameraIds }.getOrDefault(emptySet())

            for (set in concurrentSets) {
                val backInSet = set.filter { it in backCandidates }
                val frontInSet = set.filter { it in frontCandidates }
                if (backInSet.isNotEmpty() && frontInSet.isNotEmpty()) {
                    matchedBack = if (primaryBack in backInSet) primaryBack else backInSet.first()
                    matchedFront = if (primaryFront in frontInSet) primaryFront else frontInSet.first()
                    break
                }
            }
        }

        val supportsConcurrent = matchedBack != null && matchedFront != null
        if (!supportsConcurrent) {
            return CameraHardwareProfile(
                hasBackCamera = true,
                hasFrontCamera = true,
                supportsConcurrentCameras = false,
                primaryBackId = primaryBack,
                primaryFrontId = primaryFront,
                concurrentBackId = null,
                concurrentFrontId = null,
                maxConcurrentWidth = 1280,
                maxConcurrentHeight = 720,
                maxConcurrentFps = 30,
                fallbackReason = "Este dispositivo não expõe suporte a Dual Camera simultânea na API Camera2. Modo câmera única ativo com troca rápida (Hot-Swap).",
            )
        }

        // Determina resolução concorrente segura (especificação Android garante até 720p/1440p PRIV <= 30fps)
        val backSize = pickBestSurfaceSize(
            manager = manager,
            cameraId = matchedBack!!,
            targetLong = 1280,
            targetShort = 720,
        )
        val frontSize = pickBestSurfaceSize(
            manager = manager,
            cameraId = matchedFront!!,
            targetLong = 1280,
            targetShort = 720,
        )
        val safeW = minOf(backSize.width, frontSize.width).coerceAtLeast(640)
        val safeH = minOf(backSize.height, frontSize.height).coerceAtLeast(480)
        val safeFps = minOf(
            pickBestFpsRange(manager, matchedBack, 30).upper,
            pickBestFpsRange(manager, matchedFront, 30).upper,
        ).coerceIn(15, 30)

        return CameraHardwareProfile(
            hasBackCamera = true,
            hasFrontCamera = true,
            supportsConcurrentCameras = true,
            primaryBackId = primaryBack,
            primaryFrontId = primaryFront,
            concurrentBackId = matchedBack,
            concurrentFrontId = matchedFront,
            maxConcurrentWidth = safeW,
            maxConcurrentHeight = safeH,
            maxConcurrentFps = safeFps,
            fallbackReason = null,
        )
    }

    /**
     * Em aparelhos Samsung com múltiplas lentes (wide, ultrawide, tele, macro),
     * o primeiro ID lógico de cada face (ex.: "0" traseira, "1" frontal) normalmente é
     * o sensor principal wide-angle estabilizado.
     */
    private fun pickPrimaryWideCamera(
        manager: CameraManager,
        candidates: List<String>,
    ): String? {
        if (candidates.isEmpty()) return null
        if (candidates.size == 1) return candidates.first()

        // Prioriza a lente padrão ("0" ou "1") que suporte SurfaceTexture em 720p/1080p
        for (preferred in listOf("0", "1")) {
            if (preferred in candidates && supportsStandardVideoSize(manager, preferred)) {
                return preferred
            }
        }
        return candidates.firstOrNull { supportsStandardVideoSize(manager, it) } ?: candidates.first()
    }

    private fun supportsStandardVideoSize(manager: CameraManager, cameraId: String): Boolean {
        val chars = runCatching { manager.getCameraCharacteristics(cameraId) }.getOrNull() ?: return false
        val map = chars.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP) ?: return false
        val sizes = map.getOutputSizes(SurfaceTexture::class.java) ?: return false
        return sizes.any { (it.width == 1280 && it.height == 720) || (it.width == 1920 && it.height == 1080) }
    }

    fun pickBestSurfaceSize(
        manager: CameraManager,
        cameraId: String,
        targetLong: Int,
        targetShort: Int,
    ): Size {
        val chars = runCatching { manager.getCameraCharacteristics(cameraId) }.getOrNull()
            ?: return Size(targetLong, targetShort)
        val map = chars.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP)
            ?: return Size(targetLong, targetShort)
        val sizes = map.getOutputSizes(SurfaceTexture::class.java)?.toList().orEmpty()
        if (sizes.isEmpty()) return Size(targetLong, targetShort)

        // Match exato
        sizes.firstOrNull { it.width == targetLong && it.height == targetShort }?.let { return it }

        val targetRatio = targetLong.toFloat() / targetShort.toFloat()
        val targetPixels = targetLong * targetShort

        // Prioriza mesmo aspect ratio (16:9) sem ultrapassar excessivamente os pixels pedidos
        return sizes.minByOrNull { candidate ->
            val ratio = candidate.width.toFloat() / candidate.height.toFloat()
            val ratioPenalty = abs(ratio - targetRatio) * 1_000_000f
            val pixelDiff = abs((candidate.width * candidate.height) - targetPixels).toFloat()
            val oversizePenalty = if (candidate.width > targetLong * 1.25f) 500_000f else 0f
            ratioPenalty + pixelDiff + oversizePenalty
        } ?: Size(targetLong, targetShort)
    }

    fun pickBestFpsRange(
        manager: CameraManager,
        cameraId: String,
        desiredFps: Int,
    ): Range<Int> {
        val chars = runCatching { manager.getCameraCharacteristics(cameraId) }.getOrNull()
            ?: return Range(30, 30)
        val ranges = chars.get(CameraCharacteristics.CONTROL_AE_AVAILABLE_TARGET_FPS_RANGES)
            ?.toList().orEmpty()
        if (ranges.isEmpty()) return Range(desiredFps, desiredFps)

        // 1. Tenta range fixo exato [60, 60] ou [30, 30] para cadência estável de live
        ranges.firstOrNull { it.lower == desiredFps && it.upper == desiredFps }?.let { return it }
        // 2. Tenta range cujo topo é o desiredFps com maior piso possível (evita queda brusca em pouca luz)
        val matchingUpper = ranges.filter { it.upper == desiredFps }.maxByOrNull { it.lower }
        if (matchingUpper != null) return matchingUpper

        // 3. Fallback para o range mais próximo <= desiredFps ou 30fps
        return ranges
            .filter { it.upper <= desiredFps }
            .maxByOrNull { it.upper * 100 + it.lower }
            ?: ranges.maxByOrNull { it.upper }
            ?: Range(30, 30)
    }

    fun getSensorOrientation(manager: CameraManager, cameraId: String): Int {
        val chars = runCatching { manager.getCameraCharacteristics(cameraId) }.getOrNull()
        return chars?.get(CameraCharacteristics.SENSOR_ORIENTATION) ?: 90
    }
}
