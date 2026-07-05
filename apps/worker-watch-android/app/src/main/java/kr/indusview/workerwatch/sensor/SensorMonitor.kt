package kr.indusview.workerwatch.sensor

import android.content.Context
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.os.SystemClock
import kr.indusview.workerwatch.domain.roundOne
import kotlin.math.abs
import kotlin.math.pow
import kotlin.math.sqrt

interface SensorMonitorListener {
    fun onSampleChanged(
        heartRate: Int?,
        spo2: Int?,
        wristTemp: Double?,
        fallCandidateDetected: Boolean,
        candidatePeakG: Double?,
        candidateRotation: Double?,
        stillSec: Double?,
        freefallPreceded: Boolean,
    )
}

class SensorMonitor(
    context: Context,
    private val listener: SensorMonitorListener,
) : SensorEventListener {

    private val sensorManager =
        context.getSystemService(Context.SENSOR_SERVICE) as SensorManager

    private var heartRate: Int? = null
    private var spo2: Int? = null
    private var tempC: Double? = null
    private var accelPeak = 0.0

    private var lastAccelAt = 0L
    private var lastImpactAt = 0L
    private var freefallAt = 0L
    private var stillStartedAt = SystemClock.elapsedRealtime()
    private var stillSec = 0.0

    private var lastRotationZ = 0.0
    private var maxRotation = 0.0
    private val gravity = FloatArray(3)

    private var started = false

    private val heartSensor by lazy { sensorManager.getDefaultSensor(Sensor.TYPE_HEART_RATE) }
    private val spo2Sensor by lazy { sensorManager.getDefaultSensor(0x0000004d) } // TYPE_BLOOD_OXYGEN = 77
    private val tempSensor by lazy { sensorManager.getDefaultSensor(Sensor.TYPE_AMBIENT_TEMPERATURE) }
    private val accelSensor by lazy { sensorManager.getDefaultSensor(Sensor.TYPE_ACCELEROMETER) }
    private val gyroSensor by lazy { sensorManager.getDefaultSensor(Sensor.TYPE_GYROSCOPE) }

    fun start() {
        if (started) return
        started = true
        registerOrThrow(heartSensor, SensorManager.SENSOR_DELAY_NORMAL)
        registerOrThrow(spo2Sensor, SensorManager.SENSOR_DELAY_NORMAL)
        registerOrThrow(tempSensor, SensorManager.SENSOR_DELAY_NORMAL)
        registerOrThrow(accelSensor, SensorManager.SENSOR_DELAY_GAME)
        registerOrThrow(gyroSensor, SensorManager.SENSOR_DELAY_GAME)
        notifyIfPossible()
    }

    fun stop() {
        if (!started) return
        started = false
        sensorManager.unregisterListener(this)
    }

    private fun registerOrThrow(sensor: Sensor?, delay: Int) {
        sensor ?: return
        sensorManager.registerListener(this, sensor, delay)
    }

    fun latestHeartRate() = heartRate
    fun latestSpo2() = spo2
    fun latestTemp() = tempC

    fun simulateFallOnce() {
        processFallCandidate(
            peakG = 4.8,
            rotation = 3.1,
            freefallPreceded = false,
        )
    }

    override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {}

    override fun onSensorChanged(event: SensorEvent) {
        if (!started) return
        when (event.sensor.type) {
            Sensor.TYPE_HEART_RATE -> {
                heartRate = event.values.firstOrNull()?.toInt()?.coerceIn(20, 220)
                notifyIfPossible()
            }
            0x0000004d -> { // TYPE_BLOOD_OXYGEN
                val value = event.values.firstOrNull()?.toInt()?.coerceIn(70, 100)
                spo2 = value
                notifyIfPossible()
            }
            Sensor.TYPE_AMBIENT_TEMPERATURE -> {
                tempC = event.values.firstOrNull()?.toDouble()
            }
            Sensor.TYPE_ACCELEROMETER -> {
                val g = vectorG(event.values)
                accelPeak = maxOf(accelPeak, g)
                onAcceleration(g)
            }
            Sensor.TYPE_GYROSCOPE -> {
                val rot = event.values.maxAbs().toDouble()
                maxRotation = maxOf(maxRotation, rot)
            }
        }
    }

    private fun onAcceleration(g: Double) {
        val now = SystemClock.elapsedRealtime()
        if (g <= 0.6) {
            freefallAt = now
        }
        if (g >= 2.9 && now - lastImpactAt > 500L) {
            val freefallPreceded = freefallAt > 0 && (now - freefallAt) <= 1200L
            lastImpactAt = now
            val still = stillSec
            val peak = g
            val rotation = maxRotation
            processFallCandidate(peak, rotation, freefallPreceded, still)
            maxRotation = 0.0
        }
        updateStill(now)
    }

    private fun updateStill(now: Long) {
        val hasMotion = accelPeak > 1.05
        if (hasMotion) {
            stillStartedAt = now
            stillSec = 0.0
            return
        }
        stillSec = ((now - stillStartedAt) / 1000.0).coerceAtLeast(stillSec)
        accelPeak = 0.0
        if (stillSec < 0.0) stillSec = 0.0
    }

    private fun processFallCandidate(peakG: Double, rotation: Double, freefallPreceded: Boolean, stillAtImpact: Double = stillSec) {
        listener.onSampleChanged(
            heartRate = heartRate,
            spo2 = spo2,
            wristTemp = tempC,
            fallCandidateDetected = true,
            candidatePeakG = roundOne(peakG),
            candidateRotation = roundOne(rotation),
            stillSec = stillAtImpact,
            freefallPreceded = freefallPreceded,
        )
    }

    private fun notifyIfPossible() {
        listener.onSampleChanged(
            heartRate = heartRate,
            spo2 = spo2,
            wristTemp = tempC,
            fallCandidateDetected = false,
            candidatePeakG = null,
            candidateRotation = null,
            stillSec = stillSec,
            freefallPreceded = false,
        )
    }

    private fun vectorG(values: FloatArray): Double {
        val x = values[0].toDouble()
        val y = values[1].toDouble()
        val z = values[2].toDouble()
        val norm = sqrt(x * x + y * y + z * z)
        return norm / SensorManager.GRAVITY_EARTH
    }

    private fun FloatArray.maxAbs(): Float {
        var max = abs(this[0])
        for (i in 1 until size) max = maxOf(max, abs(this[i]))
        return max
    }
}
