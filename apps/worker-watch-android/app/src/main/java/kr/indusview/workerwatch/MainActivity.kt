package kr.indusview.workerwatch

import android.Manifest
import android.app.PendingIntent
import android.content.Intent
import android.content.IntentFilter
import android.content.Context
import android.content.pm.PackageManager
import android.nfc.NdefMessage
import android.nfc.NfcAdapter
import android.nfc.Tag
import android.nfc.tech.Ndef
import android.os.BatteryManager
import android.os.Bundle
import android.provider.Settings
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.CreditCard
import androidx.compose.material.icons.filled.Bolt
import androidx.compose.material.icons.filled.Info
import androidx.compose.material.icons.filled.MonitorHeart
import androidx.compose.material.icons.filled.NotificationsActive
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.DialogProperties
import androidx.core.app.ActivityCompat
import androidx.lifecycle.lifecycleScope
import kr.indusview.workerwatch.data.VitalPublisher
import kr.indusview.workerwatch.domain.VitalSample
import kr.indusview.workerwatch.sensor.SensorMonitor
import kr.indusview.workerwatch.sensor.SensorMonitorListener
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import java.net.HttpURLConnection
import java.net.URL
import java.time.Instant
import java.util.Locale
import java.util.Timer
import java.util.UUID
import kotlin.concurrent.timer

private const val CONFIG_PREFS = "safetywatch.watch.config"
private const val KEY_WORKER_ID = "worker_id"
private const val KEY_WORKER_NAME = "worker_name"
private const val KEY_EMPLOYEE_ID = "employee_id"
private const val KEY_JOB_TITLE = "job_title"
private const val KEY_ENDPOINT = "receiver_url"

data class FallCandidateState(
    val peakG: Double,
    val rotation: Double,
    val stillSec: Double,
    val freefallPreceded: Boolean,
)

private object WatchUi {
    val bgTop = Color(0xFF111111)
    val bgBottom = Color(0xFF1B1B21)
    val card = Color(0xFF191D24)
    val glassFill = Color(0xCC21242B)
    val glassStroke = Color(0x33FFFFFF)
    val textPrimary = Color(0xFFF3F5F8)
    val textSecondary = Color(0xFFA7AFB8)
    val textMuted = Color(0xFF8D98A5)
    val ok = Color(0xFF2EE59A)
    val warn = Color(0xFFFFC26A)
    val danger = Color(0xFFFF6C6F)
    val accent = Color(0xFFFFF176)
    val action = Color(0xFF0E6C4A)
    val panelGradient = listOf(
        Color(0xFF22252D),
        Color(0xFF171A22),
    )
}

class MainActivity : ComponentActivity(), SensorMonitorListener {
    private lateinit var publisher: VitalPublisher
    private lateinit var monitor: SensorMonitor
    private val settings by lazy { getSharedPreferences(CONFIG_PREFS, Context.MODE_PRIVATE) }
    private val defaultWorkerId by lazy {
        val seed = runCatching {
            Settings.Secure.getString(contentResolver, Settings.Secure.ANDROID_ID)
        }.getOrNull()?.takeLast(6) ?: "000001"
        "WORKER-$seed"
    }

    private var isRunning by mutableStateOf(false)
    private var lastStatus by mutableStateOf("대기")
    private var queueCount by mutableStateOf(0)
    private var workerId by mutableStateOf("EMP-WATCH-01")
    private var workerName by mutableStateOf("")
    private var employeeId by mutableStateOf("")
    private var jobTitle by mutableStateOf("")
    private var endpointUrl by mutableStateOf("")

    private var latestHeartRate by mutableStateOf<Int?>(null)
    private var latestSpo2 by mutableStateOf<Int?>(null)
    private var latestTemp by mutableStateOf<Double?>(null)
    private var latestRespiratoryRate by mutableStateOf<Double?>(null)
    private var latestBatteryPct by mutableStateOf<Int?>(null)
    private var lastFallCandidate by mutableStateOf<FallCandidateState?>(null)
    @Volatile private var latestHeartRateRaw: Int? = null
    @Volatile private var latestSpo2Raw: Int? = null
    @Volatile private var latestTempRaw: Double? = null
    @Volatile private var latestRespiratoryRateRaw: Double? = null

    private var showSettings by mutableStateOf(false)
    private var endpointField by mutableStateOf("")
    private var workerIdField by mutableStateOf("")
    private var workerNameField by mutableStateOf("")
    private var employeeIdField by mutableStateOf("")
    private var jobTitleField by mutableStateOf("")
    private var testStatus by mutableStateOf("")
    private var isTesting by mutableStateOf(false)
    private var sendCount by mutableStateOf(0)
    private var isNfcScanning by mutableStateOf(false)
    private var nfcScanSummary by mutableStateOf("")
    private var nfcScanError by mutableStateOf("")
    private var showNfcResult by mutableStateOf(false)

    private var timer: Timer? = null

    private val nfcAdapter: NfcAdapter? by lazy {
        NfcAdapter.getDefaultAdapter(this)
    }
    private val nfcPendingIntent: PendingIntent by lazy {
        val flags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        PendingIntent.getActivity(
            this,
            0,
            Intent(this, javaClass).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            flags,
        )
    }
    private val nfcIntentFilters: Array<IntentFilter> by lazy {
        arrayOf(
            IntentFilter(NfcAdapter.ACTION_TAG_DISCOVERED).apply {
                addCategory(Intent.CATEGORY_DEFAULT)
            },
            IntentFilter(NfcAdapter.ACTION_NDEF_DISCOVERED).apply {
                addDataType("*/*")
            },
        )
    }
    private val nfcTechLists = arrayOf(
        arrayOf(android.nfc.tech.Ndef::class.java.name),
        arrayOf(android.nfc.tech.NdefFormatable::class.java.name),
        arrayOf(android.nfc.tech.MifareClassic::class.java.name),
        arrayOf(android.nfc.tech.MifareUltralight::class.java.name),
        arrayOf(android.nfc.tech.IsoDep::class.java.name),
        arrayOf(android.nfc.tech.NfcA::class.java.name),
        arrayOf(android.nfc.tech.NfcB::class.java.name),
        arrayOf(android.nfc.tech.NfcF::class.java.name),
        arrayOf(android.nfc.tech.NfcV::class.java.name),
    )

    private val requestBodySensorPermission = registerForActivityResult(
        ActivityResultContracts.RequestPermission()
    ) { granted ->
        if (!granted) {
            lastStatus = "바디 센서 권한 필요"
            return@registerForActivityResult
        }
        startSamplingUnlocked()
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)

        publisher = VitalPublisher(this)
        monitor = SensorMonitor(this, this)
        publisher.onStats = { sent, backlog ->
            runOnUiThread {
                sendCount += sent
                queueCount = backlog
            }
        }
        publisher.onStatus = { status ->
            runOnUiThread {
                lastStatus = status
            }
        }

        loadSettings()
        queueCount = publisher.loadQueueCount()

        setContent {
            MaterialTheme {
                val glass = Brush.verticalGradient(
                    colors = WatchUi.panelGradient
                )

                Scaffold(
                    containerColor = Color.Transparent,
                    modifier = Modifier
                        .fillMaxSize()
                        .background(glass)
                        .padding(8.dp),
                ) { inset ->
                    HealthWatchScreen(
                        status = lastStatus,
                        isRunning = isRunning,
                        workerId = workerId,
                        workerName = workerName,
                        employeeId = employeeId,
                        jobTitle = jobTitle,
                        heartbeat = latestHeartRate,
                        spo2 = latestSpo2,
                        wristTemp = latestTemp,
                        respiratoryRate = latestRespiratoryRate,
                        batteryPct = latestBatteryPct,
                        queueCount = queueCount,
                        sendCount = sendCount,
                        lastFallCandidate = lastFallCandidate,
                        onStart = { startPolling() },
                        onStop = { stopPolling() },
                        onManualSos = { publishManualSos() },
                        onManualFall = { publishManualFall() },
                        onOpenSettings = { openSettings() },
                        onStartNfcScan = { requestNfcScan() },
                        nfcScanSummary = nfcScanSummary,
                        nfcScanError = nfcScanError,
                        nfcScanMode = isNfcScanning,
                        modifier = Modifier.padding(inset),
                    )
                }

                if (showSettings) {
                    SettingsDialog(
                        endpoint = endpointField,
                        workerId = workerIdField,
                        workerName = workerNameField,
                        employeeId = employeeIdField,
                        jobTitle = jobTitleField,
                        testStatus = testStatus,
                        isTesting = isTesting,
                        onClose = { showSettings = false },
                        onEndpointChange = { endpointField = it },
                        onWorkerIdChange = { workerIdField = it },
                        onWorkerNameChange = { workerNameField = it },
                        onEmployeeIdChange = { employeeIdField = it },
                        onJobTitleChange = { jobTitleField = it },
                        onSave = {
                            saveSettings()
                            showSettings = false
                            endpointUrl = endpointField.trim()
                            workerId = workerIdField.trim().ifBlank { defaultWorkerId }
                            workerName = workerNameField.trim()
                            employeeId = employeeIdField.trim()
                            jobTitle = jobTitleField.trim()
                            publisher.setEndpoint(endpointUrl)
                            lastStatus = if (endpointUrl.isBlank()) {
                                "연동 URL 미설정"
                            } else {
                                "설정 저장됨"
                            }
                        },
                        onTest = { testReceiver() },
                    )
                }
            }
        }

    }

    override fun onResume() {
        super.onResume()
        if (nfcAdapter != null) {
            runCatching {
                nfcAdapter?.enableForegroundDispatch(
                    this,
                    nfcPendingIntent,
                    nfcIntentFilters,
                    nfcTechLists,
                )
            }
        }
    }

    override fun onPause() {
        super.onPause()
        nfcAdapter?.disableForegroundDispatch(this)
    }

    override fun onNewIntent(intent: Intent?) {
        super.onNewIntent(intent)
        if (!isNfcScanning) {
            return
        }
        if (intent == null) return

        val action = intent.action
        if (action == null ||
            (action != NfcAdapter.ACTION_TAG_DISCOVERED &&
                action != NfcAdapter.ACTION_NDEF_DISCOVERED &&
                action != NfcAdapter.ACTION_TECH_DISCOVERED)
        ) {
            return
        }

        val tag = if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.TIRAMISU) {
            intent.getParcelableExtra(NfcAdapter.EXTRA_TAG, Tag::class.java)
        } else {
            intent.getParcelableExtra<Tag>(NfcAdapter.EXTRA_TAG)
        }

        if (tag == null) {
            isNfcScanning = false
            nfcScanError = "TAG 객체를 읽지 못했습니다."
            showNfcResult = true
            return
        }

        val summary = summarizeNfcTag(tag)
        isNfcScanning = false
        nfcScanSummary = summary
        nfcScanError = ""
        showNfcResult = true
    }

    private fun requestNfcScan() {
        if (isNfcScanning) {
            nfcScanError = "현재 스캔이 진행 중입니다."
            showNfcResult = true
            return
        }

        val adapter = nfcAdapter
        if (adapter == null) {
            nfcScanError = "이 기기는 NFC 미지원 기기입니다."
            showNfcResult = true
            return
        }

        if (!adapter.isEnabled) {
            nfcScanError = "NFC가 비활성 상태입니다. 설정에서 NFC를 켜주세요."
            showNfcResult = true
            return
        }

        nfcScanError = ""
        nfcScanSummary = "태그를 태그 영역에 대주세요"
        isNfcScanning = true
        showNfcResult = false
    }

    private fun clearNfcResult() {
        showNfcResult = false
        nfcScanError = ""
    }

    private fun summarizeNfcTag(tag: Tag): String {
        val id = tag.id.joinToString("") { byte ->
            (byte.toInt() and 0xFF).toString(16).padStart(2, '0').uppercase(Locale.getDefault())
        }
        val techs = tag.techList.joinToString(", ")
        val ndefInfo = readNdefSummary(tag)

        return buildString {
            appendLine("태그 유형: ${tag.techList.firstOrNull() ?: "unknown"}")
            appendLine("Tag ID: $id")
            appendLine("기술 스택: $techs")
            if (ndefInfo.isNotBlank()) {
                appendLine("NDEF: $ndefInfo")
            }
            appendLine("스캔 시각: ${Instant.now()}")
        }
    }

    private fun readNdefSummary(tag: Tag): String {
        val ndef = Ndef.get(tag)
        if (ndef == null) {
            return ""
        }

        return runCatching {
            if (!ndef.isConnected) ndef.connect()
            val ndefMessage = ndef.ndefMessage ?: return@runCatching "NDEF 메시지 없음"
            val message = summarizeNdefMessage(ndefMessage)
            ndef.close()
            message
        }.getOrElse { "NDEF 읽기 실패: ${it.message}" }
    }

    private fun summarizeNdefMessage(ndefMessage: NdefMessage): String {
        return buildString {
            val records = ndefMessage.records
            append("레코드 ${records.size}개")
            records.forEachIndexed { index, record ->
                val type = runCatching { String(record.type, Charsets.UTF_8) }
                    .getOrDefault("unknown")
                val payload = runCatching {
                    when (type) {
                        "T" -> {
                            String(record.payload, Charsets.UTF_8)
                        }

                        else -> {
                            android.util.Base64.encodeToString(record.payload, android.util.Base64.NO_WRAP)
                        }
                    }
                }.getOrDefault("[payload decode fail]")
                val preview = if (payload.length > 120) {
                    payload.take(120)
                } else {
                    payload
                }

                appendLine()
                append("#$index 타입=$type, 크기=${record.payload.size} bytes, 미리보기=$preview")
            }
        }
    }

    private fun loadSettings() {
        workerId = settings.getString(KEY_WORKER_ID, defaultWorkerId) ?: defaultWorkerId
        workerName = settings.getString(KEY_WORKER_NAME, "작업자") ?: "작업자"
        employeeId = settings.getString(KEY_EMPLOYEE_ID, "") ?: ""
        jobTitle = settings.getString(KEY_JOB_TITLE, "") ?: ""
        endpointUrl = settings.getString(KEY_ENDPOINT, "") ?: ""

        endpointField = endpointUrl
        workerIdField = workerId
        workerNameField = workerName
        employeeIdField = employeeId
        jobTitleField = jobTitle

        publisher.setEndpoint(endpointUrl)
        lastStatus = if (endpointUrl.isBlank()) "연동 URL 미설정" else "대기"
    }

    private fun saveSettings() {
        settings.edit()
            .putString(KEY_WORKER_ID, workerIdField.trim().ifEmpty { defaultWorkerId })
            .putString(KEY_WORKER_NAME, workerNameField.trim())
            .putString(KEY_EMPLOYEE_ID, employeeIdField.trim())
            .putString(KEY_JOB_TITLE, jobTitleField.trim())
            .putString(KEY_ENDPOINT, endpointField.trim())
            .apply()
    }

    private fun openSettings() {
        showSettings = true
        endpointField = endpointUrl
        workerIdField = workerId
        workerNameField = workerName
        employeeIdField = employeeId
        jobTitleField = jobTitle
    }

    override fun onDestroy() {
        super.onDestroy()
        stopPolling()
    }

    private fun hasBodySensorPermission(): Boolean {
        return ActivityCompat.checkSelfPermission(
            this,
            Manifest.permission.BODY_SENSORS
        ) == PackageManager.PERMISSION_GRANTED
    }

    private fun startPolling() {
        if (isRunning) return
        if (endpointUrl.isBlank()) {
            lastStatus = "연동 URL을 먼저 입력하세요."
            openSettings()
            return
        }

        if (!hasBodySensorPermission()) {
            requestBodySensorPermission.launch(Manifest.permission.BODY_SENSORS)
            return
        }

        startSamplingUnlocked()
    }

    private fun startSamplingUnlocked() {
        isRunning = true
        lastStatus = "측정 시작"
        sendCount = 0

        monitor.start()
        publishSample(manualSos = false)
        timer = timer(period = 5000L, initialDelay = 0L) {
            publishSample(manualSos = false)
        }
    }

    private fun stopPolling() {
        isRunning = false
        timer?.cancel()
        timer = null
        runCatching { monitor.stop() }
        lastStatus = "수집 정지"
    }

    private fun currentBatteryPercent(): Int? {
        val bm = getSystemService(Context.BATTERY_SERVICE) as? BatteryManager
        val pct = bm?.getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY)
        return if (pct in 0..100) pct else null
    }

    private fun publishSample(
        manualSos: Boolean = false,
        candidate: FallCandidateState? = null,
    ) {
        val batteryPct = currentBatteryPercent()
        val bpAlert = bloodPressureAlert(latestHeartRateRaw)
        val sample = VitalSample(
            workerId = workerId.ifBlank { defaultWorkerId },
            workerName = workerName.ifBlank { null },
            employeeId = employeeId.ifBlank { null },
            jobTitle = jobTitle.ifBlank { null },
            ts = Instant.now().toString(),
            heartRate = latestHeartRateRaw,
            spo2 = latestSpo2Raw,
            skinTempC = latestTempRaw,
            respiratoryRate = latestRespiratoryRateRaw,
            ecgStatus = if (isRunning) "recording_ready" else "idle",
            bloodPressureAlert = bpAlert,
            manualSos = manualSos,
            fallDetected = false,
            fallCandidate = candidate != null,
            fallCandidateId = candidate?.let { UUID.randomUUID().toString() },
            freefallPreceded = candidate?.freefallPreceded,
            peakRotationRadS = candidate?.rotation,
            accelMagnitudeG = candidate?.peakG,
            motionStillSec = candidate?.stillSec,
            batteryPct = batteryPct,
        )
        publisher.queue(sample)
        runOnUiThread {
            latestBatteryPct = batteryPct
            if (candidate != null) {
                lastFallCandidate = candidate
            }
        }
    }

    private fun bloodPressureAlert(heartRate: Int?): String {
        return when {
            heartRate != null && heartRate >= 118 -> "상승 주의"
            isRunning -> "정상 알림"
            else -> "대기"
        }
    }

    private fun publishManualSos() {
        publishSample(manualSos = true)
    }

    private fun publishManualFall() {
        publishSample(
            candidate = FallCandidateState(
                peakG = 4.7,
                rotation = 2.9,
                stillSec = 2.3,
                freefallPreceded = false,
            )
        )
    }

    override fun onSampleChanged(
        heartRate: Int?,
        spo2: Int?,
        wristTemp: Double?,
        fallCandidateDetected: Boolean,
        candidatePeakG: Double?,
        candidateRotation: Double?,
        stillSec: Double?,
        freefallPreceded: Boolean,
    ) {
        latestHeartRateRaw = heartRate
        latestSpo2Raw = spo2
        latestTempRaw = wristTemp
        runOnUiThread {
            latestHeartRate = heartRate
            latestSpo2 = spo2
            latestTemp = wristTemp
        }

        if (fallCandidateDetected) {
            candidatePeakG ?: return
            publishSample(
                candidate = FallCandidateState(
                    peakG = candidatePeakG,
                    rotation = candidateRotation ?: 0.0,
                    stillSec = stillSec ?: 0.0,
                    freefallPreceded = freefallPreceded,
                ),
            )
            return
        }
    }

    private fun testReceiver() {
            if (endpointField.isBlank()) {
            testStatus = "연동 URL 미설정"
            return
        }
        isTesting = true
        testStatus = "연결 테스트 중"
        lifecycleScope.launch(Dispatchers.IO) {
            runCatching {
                val url = URL(endpointField.trim())
                val conn = (url.openConnection() as HttpURLConnection).apply {
                    requestMethod = "GET"
                    connectTimeout = 3000
                    readTimeout = 3000
                }
                try {
                    val code = conn.responseCode
                    if (code in 200..299) {
                        "연결 OK"
                    } else {
                        "연결 실패 코드: $code"
                    }
                } finally {
                    conn.disconnect()
                }
            }.onSuccess { msg ->
                runOnUiThread {
                    testStatus = msg
                }
            }.onFailure { error ->
                runOnUiThread {
                    testStatus = "연결 실패: ${error.message}"
                }
            }.also {
                runOnUiThread { isTesting = false }
            }
        }
    }

    @Composable
    private fun HealthWatchScreen(
        status: String,
        isRunning: Boolean,
        workerId: String,
        workerName: String,
        employeeId: String,
        jobTitle: String,
        heartbeat: Int?,
        spo2: Int?,
        wristTemp: Double?,
        respiratoryRate: Double?,
        batteryPct: Int?,
        queueCount: Int,
        sendCount: Int,
        lastFallCandidate: FallCandidateState?,
        onStart: () -> Unit,
        onStop: () -> Unit,
        onManualSos: () -> Unit,
        onManualFall: () -> Unit,
        onOpenSettings: () -> Unit,
        onStartNfcScan: () -> Unit,
        nfcScanSummary: String,
        nfcScanError: String,
        nfcScanMode: Boolean,
        modifier: Modifier = Modifier,
    ) {
        Column(
            modifier = modifier
                .fillMaxSize()
                .verticalScroll(rememberScrollState())
                .padding(8.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .height(52.dp),
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Button(
                    onClick = onStartNfcScan,
                    colors = ButtonDefaults.buttonColors(
                        containerColor = WatchUi.glassFill,
                    ),
                ) {
                    androidx.compose.material3.Icon(
                        imageVector = Icons.Default.CreditCard,
                        contentDescription = null,
                        tint = WatchUi.textPrimary,
                    )
                    Text("NFC", color = WatchUi.textPrimary)
                }
                Column(
                    modifier = Modifier.weight(1f),
                    verticalArrangement = Arrangement.spacedBy(2.dp),
                ) {
                    Text(
                        "VitAlGuard-근로자 Watch",
                        color = WatchUi.textPrimary,
                        style = MaterialTheme.typography.titleLarge,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                    Text(
                        "워치 센서 · 폰 앱 · 웹 대시보드 연결",
                        color = WatchUi.textSecondary,
                        style = MaterialTheme.typography.bodySmall,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
                Button(
                    onClick = onOpenSettings,
                    colors = ButtonDefaults.buttonColors(
                        containerColor = WatchUi.glassFill,
                    ),
                ) {
                    androidx.compose.material3.Icon(
                        imageVector = Icons.Default.Settings,
                        contentDescription = null,
                        tint = WatchUi.textPrimary,
                    )
                    Text("설정", color = WatchUi.textPrimary)
                }
            }

            if (showNfcResult) {
                Card(
                    colors = CardDefaults.cardColors(containerColor = WatchUi.card.copy(alpha = 0.88f)),
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Column(
                        modifier = Modifier.padding(10.dp),
                        verticalArrangement = Arrangement.spacedBy(4.dp),
                    ) {
                        Text(
                            if (nfcScanError.isNotBlank()) "NFC 조회 실패" else "NFC 태그 정보",
                            color = WatchUi.textSecondary,
                            style = MaterialTheme.typography.labelSmall,
                        )
                        if (nfcScanError.isNotBlank()) {
                            Text(
                                nfcScanError,
                                color = WatchUi.warn,
                                style = MaterialTheme.typography.bodySmall,
                                maxLines = 6,
                                overflow = TextOverflow.Ellipsis,
                            )
                        } else {
                            Text(
                                nfcScanSummary.ifBlank { "요약 없음" },
                                color = WatchUi.textPrimary,
                                style = MaterialTheme.typography.bodySmall,
                                maxLines = 6,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }
                        TextButton(onClick = { clearNfcResult() }) {
                            Text("닫기")
                        }
                    }
                }
            } else if (nfcScanMode) {
                Card(
                    colors = CardDefaults.cardColors(containerColor = WatchUi.card.copy(alpha = 0.7f)),
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Text(
                        "NFC 태그 스캔 대기 중 · 상단 NFC 버튼을 누른 상태로 태그에 가까이 대주세요",
                        color = WatchUi.textPrimary,
                        modifier = Modifier.padding(10.dp),
                        style = MaterialTheme.typography.bodySmall,
                    )
                }
            }

            SensorSummaryCard(
                heartbeat = heartbeat,
                spo2 = spo2,
                wristTemp = wristTemp,
                respiratoryRate = respiratoryRate,
                bpAlert = bloodPressureAlert(heartbeat),
                ecgStatus = if (isRunning) "기록 대기" else "대기",
                fallStatus = lastFallCandidate?.let { "주의" } ?: "정상",
                batteryPct = batteryPct,
                queueCount = queueCount,
            )

            Card(
                colors = CardDefaults.cardColors(containerColor = WatchUi.card.copy(alpha = 0.72f)),
                modifier = Modifier.fillMaxWidth()
            ) {
                Column(modifier = Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Text(
                        "작업자",
                        color = WatchUi.textSecondary,
                        style = MaterialTheme.typography.labelSmall,
                    )
                    Text(
                        "$workerName($workerId)",
                        color = WatchUi.textPrimary,
                        style = MaterialTheme.typography.titleMedium,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                    if (employeeId.isNotBlank()) {
                        Text(
                            "사원번호: $employeeId",
                            color = WatchUi.textMuted,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                    if (jobTitle.isNotBlank()) {
                        Text(
                            "직책: $jobTitle",
                            color = WatchUi.textMuted,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                }
            }

            Card(
                colors = CardDefaults.cardColors(containerColor = WatchUi.card.copy(alpha = 0.9f)),
                modifier = Modifier.fillMaxWidth(),
            ) {
                Column(modifier = Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Text("상태", color = WatchUi.textSecondary, style = MaterialTheme.typography.labelSmall)
                    Text(status, color = WatchUi.textPrimary, maxLines = 2, overflow = TextOverflow.Ellipsis)
                    if (sendCount > 0) {
                        Text("누적 전송: $sendCount 건", color = WatchUi.textMuted, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    }
                    if (lastFallCandidate != null) {
                        val text = "마지막 낙상 후보 · ${"%.1f".format(lastFallCandidate.peakG)}G / 회전 ${"%.1f".format(lastFallCandidate.rotation)} / 정지 ${"%.1f".format(lastFallCandidate.stillSec)}s"
                        Text(text, color = WatchUi.warn, maxLines = 2, overflow = TextOverflow.Ellipsis)
                    }
                }
            }

            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Button(
                    onClick = { if (isRunning) onStop() else onStart() },
                    modifier = Modifier.weight(1f),
                    colors = ButtonDefaults.buttonColors(
                        containerColor = if (isRunning) WatchUi.textSecondary else WatchUi.action,
                    ),
                ) {
                    Text(if (isRunning) "측정 중단" else "측정 시작")
                }
                Button(
                    onClick = onManualSos,
                    modifier = Modifier.weight(1f),
                    colors = ButtonDefaults.buttonColors(containerColor = WatchUi.danger),
                ) {
                    Text("SOS")
                }
            }

            Button(
                onClick = onManualFall,
                modifier = Modifier.fillMaxWidth(),
                colors = ButtonDefaults.buttonColors(containerColor = WatchUi.warn),
            ) {
                Text("낙상 테스트")
            }
        }
    }

    @Composable
    private fun SensorSummaryCard(
        heartbeat: Int?,
        spo2: Int?,
        wristTemp: Double?,
        respiratoryRate: Double?,
        bpAlert: String,
        ecgStatus: String,
        fallStatus: String,
        batteryPct: Int?,
        queueCount: Int,
    ) {
        Card(
            colors = CardDefaults.cardColors(containerColor = WatchUi.card.copy(alpha = 0.84f)),
            modifier = Modifier.fillMaxWidth(),
        ) {
            Column(
                modifier = Modifier.padding(12.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Column(modifier = Modifier.weight(1f)) {
                        Text(
                            "워치 센서 전체",
                            color = WatchUi.textPrimary,
                            style = MaterialTheme.typography.titleMedium,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                        Text(
                            "스마트폰 앱 · 웹 대시보드 동시 연동",
                            color = WatchUi.textMuted,
                            style = MaterialTheme.typography.labelSmall,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                    Spacer(modifier = Modifier.width(6.dp))
                    Text(
                        if (heartbeat != null || spo2 != null) "동기화" else "대기",
                        color = if (heartbeat != null || spo2 != null) WatchUi.ok else WatchUi.textMuted,
                        style = MaterialTheme.typography.labelSmall,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }

                Row(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.fillMaxWidth()) {
                    CompactSensorTile("심박", heartbeat?.toString() ?: "--", "bpm", Icons.Default.MonitorHeart, WatchUi.danger, Modifier.weight(1f))
                    CompactSensorTile("SpO₂", spo2?.toString() ?: "--", "%", Icons.Default.Bolt, WatchUi.accent, Modifier.weight(1f))
                }
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.fillMaxWidth()) {
                    CompactSensorTile("ECG", ecgStatus, "", Icons.Default.MonitorHeart, WatchUi.ok, Modifier.weight(1f))
                    CompactSensorTile("혈압 알림", bpAlert, "", Icons.Default.Info, WatchUi.warn, Modifier.weight(1f))
                }
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.fillMaxWidth()) {
                    CompactSensorTile("손목 온도", wristTemp?.let { "%.1f".format(it) } ?: "--", "°C", Icons.Default.Info, WatchUi.warn, Modifier.weight(1f))
                    CompactSensorTile("호흡", respiratoryRate?.let { "%.1f".format(it) } ?: "--", "/분", Icons.Default.Bolt, WatchUi.accent, Modifier.weight(1f))
                }
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.fillMaxWidth()) {
                    CompactSensorTile("낙상/모션", fallStatus, "", Icons.Default.NotificationsActive, if (fallStatus == "정상") WatchUi.ok else WatchUi.warn, Modifier.weight(1f))
                    CompactSensorTile("배터리·큐", "${batteryPct?.toString() ?: "--"} / $queueCount", "%·건", Icons.Default.Bolt, WatchUi.ok, Modifier.weight(1f))
                }
            }
        }
    }

    @Composable
    private fun CompactSensorTile(
        title: String,
        value: String,
        unit: String,
        icon: androidx.compose.ui.graphics.vector.ImageVector,
        accent: Color,
        modifier: Modifier = Modifier,
    ) {
        Card(
            modifier = modifier,
            colors = CardDefaults.cardColors(containerColor = WatchUi.glassFill),
        ) {
            Column(
                modifier = Modifier
                    .padding(9.dp)
                    .height(56.dp),
                verticalArrangement = Arrangement.SpaceBetween,
            ) {
                Row(horizontalArrangement = Arrangement.spacedBy(5.dp), verticalAlignment = Alignment.CenterVertically) {
                    androidx.compose.material3.Icon(
                        imageVector = icon,
                        contentDescription = null,
                        tint = accent,
                        modifier = Modifier.size(14.dp),
                    )
                    Text(
                        title,
                        color = WatchUi.textMuted,
                        style = MaterialTheme.typography.labelSmall,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
                Row(verticalAlignment = Alignment.Bottom) {
                    Text(
                        value,
                        color = WatchUi.textPrimary,
                        style = MaterialTheme.typography.titleMedium,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                    if (unit.isNotBlank()) {
                        Text(
                            unit,
                            color = accent,
                            modifier = Modifier.padding(start = 3.dp, bottom = 2.dp),
                            style = MaterialTheme.typography.labelSmall,
                        )
                    }
                }
            }
        }
    }

    @Composable
    private fun GlassMetricCard(
        title: String,
        value: String,
        unit: String,
        icon: androidx.compose.ui.graphics.vector.ImageVector,
    ) {
        Card(
            modifier = Modifier.weight(1f),
            colors = CardDefaults.cardColors(containerColor = WatchUi.card.copy(alpha = 0.85f)),
        ) {
            Column(
                modifier = Modifier
                    .padding(10.dp)
                    .height(86.dp),
                verticalArrangement = Arrangement.SpaceBetween,
            ) {
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                    androidx.compose.material3.Icon(
                        imageVector = icon,
                        contentDescription = null,
                        tint = WatchUi.accent,
                    )
                    Text(title, color = WatchUi.textMuted, style = MaterialTheme.typography.labelSmall)
                }
                Row(verticalAlignment = Alignment.Bottom) {
                    Text(value, color = WatchUi.textPrimary, style = MaterialTheme.typography.headlineSmall)
                    Text(unit, color = WatchUi.textMuted, modifier = Modifier.padding(start = 4.dp, bottom = 4.dp))
                }
            }
        }
    }

    @Composable
    private fun SettingsDialog(
        endpoint: String,
        workerId: String,
        workerName: String,
        employeeId: String,
        jobTitle: String,
        testStatus: String,
        isTesting: Boolean,
        onClose: () -> Unit,
        onEndpointChange: (String) -> Unit,
        onWorkerIdChange: (String) -> Unit,
        onWorkerNameChange: (String) -> Unit,
        onEmployeeIdChange: (String) -> Unit,
        onJobTitleChange: (String) -> Unit,
        onSave: () -> Unit,
        onTest: () -> Unit,
    ) {
        AlertDialog(
            onDismissRequest = onClose,
            title = { Text("환경 설정") },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    OutlinedTextField(
                        value = endpoint,
                        onValueChange = onEndpointChange,
                        label = { Text("연동 URL (/api/mock/vital)") },
                        singleLine = true,
                    )
                    OutlinedTextField(
                        value = workerId,
                        onValueChange = onWorkerIdChange,
                        label = { Text("workerId") },
                        singleLine = true,
                    )
                    OutlinedTextField(
                        value = workerName,
                        onValueChange = onWorkerNameChange,
                        label = { Text("작업자명") },
                        singleLine = true,
                    )
                    OutlinedTextField(
                        value = employeeId,
                        onValueChange = onEmployeeIdChange,
                        label = { Text("사원번호") },
                        singleLine = true,
                    )
                    OutlinedTextField(
                        value = jobTitle,
                        onValueChange = onJobTitleChange,
                        label = { Text("직책") },
                        singleLine = true,
                    )
                    Row(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
                        Button(onClick = onTest, enabled = !isTesting) {
                            if (isTesting) {
                                CircularProgressIndicator(modifier = Modifier.size(14.dp), strokeWidth = 2.dp)
                            } else {
                                Text("연결 테스트")
                            }
                        }
                        Text(
                            testStatus,
                            color = if (isTesting) WatchUi.textMuted else WatchUi.textPrimary,
                            style = MaterialTheme.typography.bodySmall,
                        )
                    }
                }
            },
            confirmButton = {
                TextButton(onClick = onSave) {
                    Text("저장")
                }
            },
            dismissButton = {
                TextButton(onClick = onClose) {
                    Text("닫기")
                }
            },
            containerColor = WatchUi.card,
            properties = DialogProperties(usePlatformDefaultWidth = false),
        )
    }
}
