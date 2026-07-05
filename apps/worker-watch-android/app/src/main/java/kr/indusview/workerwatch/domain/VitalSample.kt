package kr.indusview.workerwatch.domain

import java.time.Instant
import kotlin.math.roundToInt

data class VitalSample(
    val workerId: String,
    val workerName: String?,
    val employeeId: String?,
    val jobTitle: String?,
    val ts: String,
    val heartRate: Int? = null,
    val spo2: Int? = null,
    val skinTempC: Double? = null,
    val respiratoryRate: Double? = null,
    val ecgStatus: String? = null,
    val bloodPressureAlert: String? = null,
    val batteryPct: Int? = null,
    val manualSos: Boolean = false,
    val fallDetected: Boolean = false,
    val fallCandidate: Boolean = false,
    val fallCandidateId: String? = null,
    val fallDecision: String? = null,
    val fallUpdatePhase: String? = null,
    val fallPromptOutcome: String? = null,
    val fallPromptResponseSec: Double? = null,
    val freefallPreceded: Boolean? = null,
    val peakRotationRadS: Double? = null,
    val accelMagnitudeG: Double? = null,
    val motionStillSec: Double? = null,
    val latitude: Double? = null,
    val longitude: Double? = null,
) {
    fun toJsonMap(): Map<String, Any?> {
        val map = linkedMapOf(
            "workerId" to workerId,
            "ts" to ts,
            "heartRate" to heartRate,
            "spo2" to spo2,
            "skinTempC" to skinTempC,
            "respiratoryRate" to respiratoryRate,
            "ecgStatus" to ecgStatus,
            "bloodPressureAlert" to bloodPressureAlert,
            "manualSos" to (if (manualSos) true else null),
            "fallDetected" to (if (fallDetected) true else null),
        )

        if (!workerName.isNullOrBlank()) map["workerName"] = workerName
        if (!employeeId.isNullOrBlank()) map["employeeId"] = employeeId
        if (!jobTitle.isNullOrBlank()) map["jobTitle"] = jobTitle
        if (batteryPct != null) map["batteryPct"] = batteryPct
        if (fallCandidate) map["fallCandidate"] = true
        if (fallCandidateId != null) map["fallCandidateId"] = fallCandidateId
        if (fallDecision != null) map["fallDecision"] = fallDecision
        if (fallUpdatePhase != null) map["fallUpdatePhase"] = fallUpdatePhase
        if (fallPromptOutcome != null) map["fallPromptOutcome"] = fallPromptOutcome
        if (fallPromptResponseSec != null) map["fallPromptResponseSec"] = fallPromptResponseSec
        if (freefallPreceded != null) map["freefallPreceded"] = freefallPreceded
        if (peakRotationRadS != null) map["peakRotationRadS"] = peakRotationRadS
        if (accelMagnitudeG != null) map["accelMagnitudeG"] = accelMagnitudeG
        if (motionStillSec != null) map["motionStillSec"] = motionStillSec
        if (latitude != null) map["latitude"] = latitude
        if (longitude != null) map["longitude"] = longitude

        return map
    }

    companion object {
        fun now(
            workerId: String,
            workerName: String?,
            employeeId: String?,
            jobTitle: String?,
        ) = VitalSample(
            workerId = workerId,
            workerName = workerName,
            employeeId = employeeId,
            jobTitle = jobTitle,
            ts = Instant.now().toString(),
        )
    }
}

fun roundOne(value: Double): Double = (value * 10.0).roundToInt() / 10.0
