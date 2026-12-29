package com.yourlive.your_live.streaming

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class StreamingPureMathTest {

    @Test
    fun `sanitizeErrorReason masks active endpoint and raw stream key`() {
        val endpoint = "rtmps://a.rtmps.youtube.com:443/live2/abcd-secret-key-9988"
        val raw =
            "SocketException: Connection failed to rtmps://a.rtmps.youtube.com:443/live2/abcd-secret-key-9988 (token=abcd-secret-key-9988)"

        val sanitized = StreamingPureMath.sanitizeErrorReason(raw, endpoint)

        assertFalse(sanitized.contains("abcd-secret-key-9988"))
        assertTrue(sanitized.contains("[endpoint-protegido]"))
        assertTrue(sanitized.contains("***"))
    }

    @Test
    fun `sanitizeErrorReason masks inline rtmp urls even without activeEndpointUrl`() {
        val raw = "Handshake error on rtmps://ingest.global-contribute.live-video.net:443/app/live_991122_secretKeyXYZ"

        val sanitized = StreamingPureMath.sanitizeErrorReason(raw, activeEndpointUrl = null)

        assertFalse(sanitized.contains("live_991122_secretKeyXYZ"))
        assertTrue(sanitized.contains("rtmps://ingest.global-contribute.live-video.net:443/app/***"))
    }

    @Test
    fun `sanitizeErrorReason truncates overly verbose stack messages`() {
        val longRaw = "IOException: " + "x".repeat(300)
        val sanitized = StreamingPureMath.sanitizeErrorReason(longRaw, null, maxLength = 160)

        assertEquals(160, sanitized.length)
    }

    @Test
    fun `pickBestDimensions selects exact match or closest 16 by 9 without 4K oversize`() {
        val candidates = listOf(
            3840 to 2160,
            1920 to 1440,
            1600 to 900,
            1280 to 720,
            640 to 480,
        )

        assertEquals(1280 to 720, StreamingPureMath.pickBestDimensions(candidates, 1280, 720))
        // Quando 1920x1080 não existe na lista, prefere 16:9 (1600x900) em vez de 4:3 (1920x1440) ou 4K
        assertEquals(1600 to 900, StreamingPureMath.pickBestDimensions(candidates, 1920, 1080))
    }

    @Test
    fun `pickBestFpsBounds prefers fixed target range then highest floor`() {
        val withFixed60 = listOf(15 to 30, 30 to 30, 30 to 60, 60 to 60)
        assertEquals(60 to 60, StreamingPureMath.pickBestFpsBounds(withFixed60, 60))

        val withoutFixed30 = listOf(15 to 30, 24 to 30, 15 to 24)
        assertEquals(24 to 30, StreamingPureMath.pickBestFpsBounds(withoutFixed30, 30))

        val max30Only = listOf(15 to 30, 30 to 30)
        assertEquals(30 to 30, StreamingPureMath.pickBestFpsBounds(max30Only, 60))
    }

    @Test
    fun `computeCenterCropScale preserves aspect ratio across portrait and landscape rotations`() {
        // Sensor 90° em retrato (ROTATION_0 = 0°): buffer 1280x720 vira 720x1280 em pé -> 1:1 com viewport 720x1280
        val portraitMatch = StreamingPureMath.computeCenterCropScale(
            bufferWidth = 1280,
            bufferHeight = 720,
            sensorOrientation = 90,
            displayRotDeg = 0,
            viewportWidth = 720,
            viewportHeight = 1280,
        )
        assertEquals(1.0f, portraitMatch.cropX, 0.0001f)
        assertEquals(1.0f, portraitMatch.cropY, 0.0001f)

        // Sensor 90° em paisagem (ROTATION_90 = 90°): (90+90)%180 == 0 -> 1280x720 -> 1:1 com viewport 1280x720
        val landscapeMatch = StreamingPureMath.computeCenterCropScale(
            bufferWidth = 1280,
            bufferHeight = 720,
            sensorOrientation = 90,
            displayRotDeg = 90,
            viewportWidth = 1280,
            viewportHeight = 720,
        )
        assertEquals(1.0f, landscapeMatch.cropX, 0.0001f)
        assertEquals(1.0f, landscapeMatch.cropY, 0.0001f)

        // Sensor 16:9 renderizado num PiP quadrado 300x300 -> corta horizontalmente (cropX < 1, cropY == 1)
        val squarePipCrop = StreamingPureMath.computeCenterCropScale(
            bufferWidth = 1280,
            bufferHeight = 720,
            sensorOrientation = 90,
            displayRotDeg = 90,
            viewportWidth = 300,
            viewportHeight = 300,
        )
        assertEquals(9f / 16f, squarePipCrop.cropX, 0.001f)
        assertEquals(1.0f, squarePipCrop.cropY, 0.0001f)
    }

    @Test
    fun `computeNextFrameSchedule avoids 60fps drift and skips bursts after long pause`() {
        val interval60Ns = 1_000_000_000L / 60L // 16_666_666 ns
        var nowNs = 1_000_000_000L
        var deadlineNs = 0L

        for (i in 0 until 60) {
            val schedule = StreamingPureMath.computeNextFrameSchedule(
                nowNs = nowNs,
                previousDeadlineNs = deadlineNs,
                frameIntervalNs = interval60Ns,
            )
            deadlineNs = schedule.nextDeadlineNs
            assertTrue(schedule.delayMs in 15L..18L)
            nowNs = deadlineNs - 1_000_000L // simula término 1ms antes do próximo deadline
        }

        // 60 intervalos exatos de 16_666_666ns = ~1s sem perda de 60 * 0.666ms (40ms)
        val elapsedSpanNs = deadlineNs - 1_000_000_000L
        assertEquals(60L * interval60Ns, elapsedSpanNs)

        // Simula pausa de 3 segundos na thread: não deve gerar rajada de frames atrasados
        val pausedNowNs = deadlineNs + 3_000_000_000L
        val afterPause = StreamingPureMath.computeNextFrameSchedule(
            nowNs = pausedNowNs,
            previousDeadlineNs = deadlineNs,
            frameIntervalNs = interval60Ns,
        )
        assertTrue(afterPause.nextDeadlineNs > pausedNowNs)
        assertTrue(afterPause.nextDeadlineNs <= pausedNowNs + interval60Ns)
        assertTrue(afterPause.delayMs in 1L..17L)
    }

    @Test
    fun `shouldKeepCameraOpen preserves compatible back session across dual and back hot swap`() {
        val dualBack720p30 = CameraSessionSpec(
            cameraId = "0",
            targetLong = 1280,
            targetShort = 720,
            targetFps = 30,
        )
        val singleBack720p30 = CameraSessionSpec(
            cameraId = "0",
            targetLong = 1280,
            targetShort = 720,
            targetFps = 30,
        )
        val singleBack1080p60 = CameraSessionSpec(
            cameraId = "0",
            targetLong = 1920,
            targetShort = 1080,
            targetFps = 60,
        )

        assertTrue(StreamingPureMath.shouldKeepCameraOpen(dualBack720p30, singleBack720p30))
        assertFalse(StreamingPureMath.shouldKeepCameraOpen(dualBack720p30, singleBack1080p60))
        assertFalse(StreamingPureMath.shouldKeepCameraOpen(null, singleBack720p30))
    }
}
