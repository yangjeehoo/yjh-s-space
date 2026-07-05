package kr.indusview.workerwatch.data

import android.content.Context
import android.content.SharedPreferences
import android.util.Log
import kr.indusview.workerwatch.domain.VitalSample
import org.json.JSONArray
import org.json.JSONObject
import java.io.BufferedOutputStream
import java.net.HttpURLConnection
import java.net.URL
import kotlin.text.Charsets.UTF_8

private const val PREFS_FILE = "safetywatch.watch.backlog"
private const val BACKLOG_KEY = "pending_payload_json"

class VitalPublisher(
    context: Context,
) {
    private val prefs: SharedPreferences =
        context.getSharedPreferences(PREFS_FILE, Context.MODE_PRIVATE)

    private var endpoint: String? = null
    private val backlog: ArrayDeque<VitalSample> = ArrayDeque()
    private val maxBacklog = 200

    var onStatus: ((String) -> Unit)? = null
    var onStats: ((Int, Int) -> Unit)? = null

    init {
        restoreBacklog()
    }

    fun setEndpoint(raw: String?) {
        endpoint = raw?.trim()?.takeIf { it.isNotBlank() }
    }

    fun queue(sample: VitalSample) {
        backlog.addLast(sample)
        trimBacklog()
        persistBacklog()
        flush()
    }

    fun flush() {
        if (backlog.isEmpty()) {
            onStatus?.invoke("큐가 비어있음")
            onStats?.invoke(0, 0)
            return
        }
        val url = endpoint
        if (url.isNullOrBlank()) {
            onStatus?.invoke("연동 URL 미설정")
            onStats?.invoke(0, backlog.size)
            return
        }

        var sent = 0
        while (backlog.isNotEmpty()) {
            val sample = backlog.removeFirst()
            if (!send(sample, url)) {
                backlog.addFirst(sample)
                persistBacklog()
                onStatus?.invoke("전송 실패 — 오프라인 큐 유지 ${backlog.size}건")
                onStats?.invoke(sent, backlog.size)
                return
            }
            sent += 1
        }

        persistBacklog()
        onStatus?.invoke("전송 완료 / 큐 비움")
        onStats?.invoke(sent, 0)
    }

    private fun send(sample: VitalSample, endpoint: String): Boolean {
        return try {
            val url = URL(endpoint)
            val conn = (url.openConnection() as HttpURLConnection).apply {
                requestMethod = "POST"
                connectTimeout = 4000
                readTimeout = 4000
                doOutput = true
                setRequestProperty("Content-Type", "application/json")
            }

            val body = JSONObject(sample.toJsonMap().filterValues { it != null } as Map<out String, *>).toString()
            BufferedOutputStream(conn.outputStream).use { out ->
                val bytes = body.toByteArray(UTF_8)
                out.write(bytes)
                out.flush()
            }

            val code = conn.responseCode
            if (code in 200..299) {
                conn.inputStream.bufferedReader(UTF_8).use { it.readText() }
                Log.d("VitalPublisher", "POST ok code=$code")
                conn.disconnect()
                true
            } else {
                val err = conn.errorStream?.bufferedReader(UTF_8)?.readText() ?: ""
                Log.w("VitalPublisher", "POST failed code=$code body=$err")
                conn.disconnect()
                false
            }
        } catch (error: Exception) {
            Log.w("VitalPublisher", "POST exception", error)
            false
        }
    }

    fun loadQueueCount(): Int = backlog.size

    private fun trimBacklog() {
        while (backlog.size > maxBacklog) {
            backlog.removeFirst()
        }
    }

    private fun persistBacklog() {
        val jsonArray = JSONArray()
        for (sample in backlog) {
            val map = sample.toJsonMap().filterValues { it != null }
            jsonArray.put(JSONObject(map))
        }
        prefs.edit().putString(BACKLOG_KEY, jsonArray.toString()).apply()
    }

    private fun restoreBacklog() {
        val raw = prefs.getString(BACKLOG_KEY, null) ?: return
        try {
            val array = JSONArray(raw)
            for (i in 0 until array.length()) {
                val obj = array.getJSONObject(i)
                val sample = VitalSample(
                    workerId = obj.optString("workerId"),
                    workerName = obj.optStringOrNull("workerName"),
                    employeeId = obj.optStringOrNull("employeeId"),
                    jobTitle = obj.optStringOrNull("jobTitle"),
                    ts = obj.optString("ts"),
                    heartRate = obj.optIntOrNull("heartRate"),
                    spo2 = obj.optIntOrNull("spo2"),
                    skinTempC = obj.optDoubleOrNull("skinTempC"),
                    respiratoryRate = obj.optDoubleOrNull("respiratoryRate"),
                    ecgStatus = obj.optStringOrNull("ecgStatus"),
                    bloodPressureAlert = obj.optStringOrNull("bloodPressureAlert"),
                    manualSos = obj.optBooleanOrFalse("manualSos"),
                    fallDetected = obj.optBooleanOrFalse("fallDetected"),
                    batteryPct = obj.optIntOrNull("batteryPct"),
                    fallCandidate = obj.optBooleanOrFalse("fallCandidate"),
                    fallCandidateId = obj.optStringOrNull("fallCandidateId"),
                    fallDecision = obj.optStringOrNull("fallDecision"),
                    fallUpdatePhase = obj.optStringOrNull("fallUpdatePhase"),
                    fallPromptOutcome = obj.optStringOrNull("fallPromptOutcome"),
                    fallPromptResponseSec = obj.optDoubleOrNull("fallPromptResponseSec"),
                    freefallPreceded = obj.optBooleanOrNull("freefallPreceded"),
                    peakRotationRadS = obj.optDoubleOrNull("peakRotationRadS"),
                    accelMagnitudeG = obj.optDoubleOrNull("accelMagnitudeG"),
                    motionStillSec = obj.optDoubleOrNull("motionStillSec"),
                    latitude = obj.optDoubleOrNull("latitude"),
                    longitude = obj.optDoubleOrNull("longitude"),
                )
                backlog.addLast(sample)
            }
            trimBacklog()
        } catch (error: Exception) {
            Log.w("VitalPublisher", "backlog restore failed", error)
            prefs.edit().remove(BACKLOG_KEY).apply()
            backlog.clear()
        }
    }

    private fun JSONObject.optIntOrNull(key: String): Int? {
        if (isNull(key)) return null
        return try {
            getInt(key)
        } catch (_: Exception) {
            null
        }
    }

    private fun JSONObject.optDoubleOrNull(key: String): Double? {
        if (isNull(key)) return null
        return try {
            getDouble(key)
        } catch (_: Exception) {
            null
        }
    }

    private fun JSONObject.optBooleanOrFalse(key: String): Boolean {
        return try {
            getBoolean(key)
        } catch (_: Exception) {
            false
        }
    }

    private fun JSONObject.optBooleanOrNull(key: String): Boolean? {
        if (isNull(key)) return null
        return try {
            getBoolean(key)
        } catch (_: Exception) {
            null
        }
    }

    private fun JSONObject.optStringOrNull(key: String): String? {
        if (isNull(key)) return null
        return try {
            val raw = getString(key)
            if (raw.isBlank()) null else raw
        } catch (_: Exception) {
            null
        }
    }
}
