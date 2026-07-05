// 작업자 폰 메인 — Health 폴링·게이트웨이 전송·설정 (이름·사원번호) 관리 진입점
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:http_parser/http_parser.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:url_launcher/url_launcher.dart';

import 'models/vital_sample.dart';
import 'services/background_keepalive.dart';
import 'services/health_vitals_service.dart';
import 'services/vital_publisher.dart';
import 'main_admin.dart' show AdminHomePage;
import 'theme/app_tokens.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const WorkerPhoneApp());
}

class WorkerPhoneApp extends StatelessWidget {
  const WorkerPhoneApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'VitAlGuard',
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: AppTokens.ink,
          brightness: Brightness.light,
        ),
        scaffoldBackgroundColor: AppTokens.bgTop,
        fontFamily: 'Helvetica Neue',
        appBarTheme: AppBarTheme(
          backgroundColor: Colors.transparent,
          surfaceTintColor: Colors.transparent,
          foregroundColor: AppTokens.textPrimary,
          elevation: 0,
        ),
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: AppTokens.softCloud,
          contentPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(AppTokens.rInput),
            borderSide: const BorderSide(color: AppTokens.hairlineSoft),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(AppTokens.rInput),
            borderSide: const BorderSide(color: AppTokens.hairlineSoft),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(AppTokens.rInput),
            borderSide: const BorderSide(color: AppTokens.ink, width: 1.6),
          ),
        ),
        cardTheme: CardTheme(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppTokens.rCard)),
          elevation: 0,
          color: AppTokens.canvas,
        ),
        useMaterial3: true,
      ),
      home: const RoleLoginGate(),
    );
  }
}

enum _Role {
  admin,
  worker,
}

class _WeatherNow {
  const _WeatherNow({
    required this.temperatureC,
    required this.apparentTempC,
    required this.humidityPct,
    required this.windSpeedKmh,
    required this.precipitationMm,
    required this.uvIndex,
    required this.pm10,
    required this.pm25,
    required this.updatedAt,
  });

  final double temperatureC;
  final double apparentTempC;
  final double humidityPct;
  final double windSpeedKmh;
  final double precipitationMm;
  final double uvIndex;
  final double? pm10;
  final double? pm25;
  final DateTime? updatedAt;
}

double? _toDouble(Object? value) {
  if (value == null) {
    return null;
  }
  if (value is num) {
    return value.toDouble();
  }
  return double.tryParse(value.toString());
}

const String _dashboardBaseUrl =
    'https://vitalguard-dashboard-569797426568.asia-northeast3.run.app';
const String _scanUploadPath = '/api/scan/upload';
const double _koreaSouthLat = 32.98;
const double _koreaNorthLat = 38.98;
const double _koreaWestLon = 124.00;
const double _koreaEastLon = 132.10;

class RoleLoginGate extends StatefulWidget {
  const RoleLoginGate({super.key});

  @override
  State<RoleLoginGate> createState() => _RoleLoginGateState();
}

class _RoleLoginGateState extends State<RoleLoginGate> {
  final _idController = TextEditingController();
  _Role? _role;
  String? _error;

  @override
  void dispose() {
    _idController.dispose();
    super.dispose();
  }

  void _login() {
    final role = _roleForId(_idController.text);
    if (role == null) {
      setState(() => _error = '대시보드 계정 기준으로 관리자/근로자 ID를 입력하세요.');
      return;
    }
    setState(() {
      _role = role;
      _error = null;
    });
  }

  _Role? _roleForId(String raw) {
    final id = raw.trim().toLowerCase();
    if (id.startsWith('admin') || id.startsWith('adm') || id.startsWith('manager') || raw.contains('관리자')) {
      return _Role.admin;
    }
    if (id.startsWith('worker') || id.startsWith('wkr') || id.startsWith('emp') || raw.contains('근로자')) {
      return _Role.worker;
    }
    return null;
  }

  Future<void> _openSignup() async {
    if (!mounted) return;

    final signupCandidates = <Uri>[
      Uri.parse('$_dashboardBaseUrl/signup'),
      Uri.parse('$_dashboardBaseUrl/register'),
      Uri.parse(_dashboardBaseUrl),
    ];

    bool opened = false;
    Exception? lastError;

    for (final candidate in signupCandidates) {
      try {
        opened = await launchUrl(candidate, mode: LaunchMode.inAppWebView);
        if (opened) break;
      } catch (e) {
        lastError = e is Exception ? e : Exception(e.toString());
      }
    }

    if (!opened) {
      for (final candidate in signupCandidates) {
        try {
          opened = await launchUrl(candidate, mode: LaunchMode.externalApplication);
          if (opened) break;
        } catch (e) {
          lastError = e is Exception ? e : Exception(e.toString());
        }
      }
    }

    if (!opened && mounted) {
      final message = lastError == null
          ? '브라우저에서 열어주세요.'
          : '브라우저에서 열어주세요. (${lastError.runtimeType})';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('회원가입 페이지를 열지 못했습니다. $message')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_role == _Role.admin) {
      return const AdminHomePage();
    }
    if (_role == _Role.worker) {
      return const WorkerHomePage();
    }

    final isDark = MediaQuery.platformBrightnessOf(context) == Brightness.dark;
    final textColor = isDark ? Colors.white : AppTokens.ink;
    return Scaffold(
      backgroundColor: isDark ? AppTokens.ink : AppTokens.bgTop,
      body: SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: AppCard(
              useGlass: true,
              color: isDark ? AppTokens.charcoalGlass : AppTokens.glassFill,
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'VitAlGuard',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: textColor, fontSize: 34, fontWeight: FontWeight.w900),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Industrial Safety OS',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: isDark ? AppTokens.stone : AppTokens.textMuted, fontWeight: FontWeight.w800),
                  ),
                  const SizedBox(height: 28),
                  TextField(
                    controller: _idController,
                    textInputAction: TextInputAction.go,
                    onSubmitted: (_) => _login(),
                    decoration: const InputDecoration(labelText: '관리자 ID 또는 근로자 ID'),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    '대시보드 계정 기준 관리자/근로자 ID를 입력하세요.',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: isDark ? AppTokens.stone : AppTokens.textMuted, fontWeight: FontWeight.w700),
                  ),
                  if (_error != null) ...[
                    const SizedBox(height: 10),
                    Text(_error!, style: const TextStyle(color: AppTokens.danger, fontWeight: FontWeight.w800)),
                  ],
                  const SizedBox(height: 24),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Expanded(
                        child: Semantics(
                          label: '회원가입 버튼',
                          button: true,
                          child: OutlinedButton(
                            onPressed: _openSignup,
                            child: const Text('회원가입'),
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Semantics(
                          label: '로그인 버튼',
                          button: true,
                          child: FilledButton(
                            onPressed: _login,
                            child: const Text('로그인'),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '회원가입 버튼은 대시보드 계정 생성 페이지(웹)로 이동합니다.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: isDark ? AppTokens.stone : AppTokens.textMuted),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    _dashboardBaseUrl,
                    textAlign: TextAlign.center,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: isDark ? AppTokens.stone : AppTokens.textMuted,
                      fontSize: 11,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class WorkerHomePage extends StatefulWidget {
  const WorkerHomePage({super.key});

  @override
  State<WorkerHomePage> createState() => _WorkerHomePageState();
}

class _WorkerHomePageState extends State<WorkerHomePage>
    with WidgetsBindingObserver {
  static const _workerId = String.fromEnvironment(
    'WORKER_ID',
    defaultValue: 'demo_ios_01',
  );
  static const _mockReceiverUrl = String.fromEnvironment(
    'MOCK_RECEIVER_URL',
    defaultValue: '',
  );
  static const _storageKeyReceiverUrl = 'mock_receiver_url';
  static const _storageKeyWorkerName = 'worker_name';
  static const _storageKeyEmployeeId = 'employee_id';
  static const _storageKeyJobTitle = 'job_title';
  static const _storageKeyGuardianName = 'guardian_name';
  static const _storageKeyGuardianPhone = 'guardian_phone';
  // 자동 재개 플래그 — _startPolling 성공 시 'true', _stopPolling 시 'false'.
  // 앱 강제 종료 후 재시작 또는 폰 재부팅 시 initState 에서 읽어 자동 시작.
  static const _storageKeyAutoPolling = 'auto_polling';
  // 스트레스 입력 sub-cadence — 5초 폴링 N회마다 1회 수집 (12 → 60초 간격)
  static const _stressEveryNPolls = 12;

  final _healthVitals = HealthVitalsService();
  final _storage = const FlutterSecureStorage();
  final _keepalive = BackgroundKeepalive();
  late final VitalPublisher _publisher;
  final _imagePicker = ImagePicker();
  final _textRecognizer = TextRecognizer();
  final _connectivity = Connectivity();
  final _qrScannerController = MobileScannerController(
    detectionSpeed: DetectionSpeed.normal,
  );

  Timer? _timer;
  StreamSubscription<List<ConnectivityResult>>? _connSub;
  // 마지막 알려진 네트워크 상태 — offline → online 전이 감지용
  bool _online = true;
  VitalSample? _latest;
  // 5초 폴링 카운터 — _stressEveryNPolls 간격으로 스트레스 입력 수집 트리거
  int _pollTick = 0;
  // 마지막 전송 시각 — 위치 콜백 이중화 전송의 throttle 기준
  DateTime _lastPollTs = DateTime.fromMillisecondsSinceEpoch(0);
  String _connectionStatus = '대기';
  String _keepaliveStatus = '대기';
  bool _healthAuthorized = false;
  bool _polling = false;
  // SOS 전송 상태 — 전송 중/최종 실패 시 액션바 SOS 버튼에 표시(AF3).
  bool _sosSending = false;
  bool _sosFailed = false;
  String? _receiverUrl;
  String? _workerName;
  String? _employeeId;
  String? _jobTitle;
  String? _guardianName;
  String? _guardianPhone;
  _WeatherNow? _weatherNow;
  String? _weatherError;
  bool _weatherLoading = false;
  Timer? _weatherTimer;
  String? _scanStatus;
  String? _qrScanSummary;
  bool _isUploadingScan = false;
  bool _isQrScanning = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _publisher = VitalPublisher(
      workerId: _workerId,
      storage: _storage,
    );
    _initConnectivityWatch();
    unawaited(_refreshWeather());
    _weatherTimer = Timer.periodic(
      const Duration(minutes: 10),
      (_) => unawaited(_refreshWeather()),
    );
    // URL/프로파일 로딩을 순서대로 await 한 뒤 자동 시작 — _tryAutoStart 가
    // _receiverUrl 로드(_loadReceiverUrl) 완료 전에 실행돼 자동 시작이 누락되는 것 방지
    unawaited(_initAndAutoStart());
  }

  // 앱 lifecycle — 백그라운드에서 OS 가 Timer 를 정지시켰을 가능성 대비.
  // resumed (포그라운드 복귀) 시 polling 상태인데 Timer 가 죽어 있으면 즉시 재가동.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    if (!_polling) return;
    final isAlive = _timer?.isActive ?? false;
    if (!isAlive) {
      debugPrint('[auto-reconnect] resume + dead timer → restart');
      _timer = Timer.periodic(const Duration(seconds: 5), (_) => _pollOnce());
      // 5초 기다리지 않고 즉시 1회 트리거
      unawaited(_pollOnce());
    }
  }

  // 네트워크 변화 감시 — 오프라인 → 온라인 전이 시 즉시 _pollOnce 트리거 (자연 5초 대기 회피).
  Future<void> _initConnectivityWatch() async {
    try {
      final current = await _connectivity.checkConnectivity();
      _online = _isOnline(current);
    } catch (error) {
      debugPrint('[auto-reconnect] initial connectivity check failed: $error');
    }
    _connSub = _connectivity.onConnectivityChanged.listen(
      (results) {
        final nowOnline = _isOnline(results);
        if (!_online && nowOnline) {
          debugPrint('[auto-reconnect] network back online → immediate poll');
          if (_polling) {
            unawaited(_pollOnce());
          } else {
            // _polling 가 false 인데 auto_polling 영속 플래그가 true 면 자동 시작
            unawaited(_tryAutoStart());
          }
        }
        _online = nowOnline;
        if (mounted && !nowOnline) {
          setState(() => _connectionStatus = '네트워크 오프라인 — 복귀 대기');
        }
      },
      onError: (error) =>
          debugPrint('[auto-reconnect] connectivity stream error: $error'),
      cancelOnError: false,
    );
  }

  bool _isOnline(List<ConnectivityResult> results) {
    // wifi / mobile / ethernet / vpn 중 하나라도 있으면 online (none / bluetooth 만 = offline)
    return results.any((r) =>
        r == ConnectivityResult.wifi ||
        r == ConnectivityResult.mobile ||
        r == ConnectivityResult.ethernet ||
        r == ConnectivityResult.vpn);
  }

  // 앱 시작 시 — 마지막 polling 상태가 true 였으면 자동 _startPolling 호출
  // 초기화 순서 보장 — URL → 프로파일 로드 완료 후 자동 시작 시도.
  Future<void> _initAndAutoStart() async {
    await _loadReceiverUrl();
    await _loadProfile();
    await _tryAutoStart();
  }

  Future<void> _tryAutoStart() async {
    if (_polling) return;
    final flag = await _storage.read(key: _storageKeyAutoPolling);
    if (flag != 'true') return;
    if (_receiverUrl == null || _receiverUrl!.isEmpty) return;
    debugPrint('[auto-reconnect] auto-polling flag detected → start');
    await _startPolling();
  }

  Future<void> _loadReceiverUrl() async {
    final saved = await _storage.read(key: _storageKeyReceiverUrl);
    final initial = (saved != null && saved.isNotEmpty)
        ? saved
        : (_mockReceiverUrl.isNotEmpty ? _mockReceiverUrl : null);

    if (initial != null) {
      _publisher.setHttpFallbackUrl(Uri.tryParse(initial));
    }

    if (!mounted) {
      return;
    }

    setState(() {
      _receiverUrl = initial;
    });
  }

  Future<void> _loadProfile() async {
    final name = await _storage.read(key: _storageKeyWorkerName);
    final empId = await _storage.read(key: _storageKeyEmployeeId);
    final jobTitle = await _storage.read(key: _storageKeyJobTitle);
    final gName = await _storage.read(key: _storageKeyGuardianName);
    final gPhone = await _storage.read(key: _storageKeyGuardianPhone);
    if (!mounted) {
      return;
    }
    setState(() {
      _workerName = (name != null && name.isNotEmpty) ? name : null;
      _employeeId = (empId != null && empId.isNotEmpty) ? empId : null;
      _jobTitle = (jobTitle != null && jobTitle.isNotEmpty) ? jobTitle : null;
      _guardianName = (gName != null && gName.isNotEmpty) ? gName : null;
      _guardianPhone = (gPhone != null && gPhone.isNotEmpty) ? gPhone : null;
    });
  }

  Future<void> _saveReceiverUrl(String raw) async {
    final trimmed = raw.trim();
    final parsed = trimmed.isEmpty ? null : Uri.tryParse(trimmed);

    if (trimmed.isNotEmpty && (parsed == null || !parsed.hasScheme)) {
      setState(() => _connectionStatus = 'URL 형식 오류: $trimmed');
      return;
    }

    await _storage.write(key: _storageKeyReceiverUrl, value: trimmed);
    _publisher.setHttpFallbackUrl(parsed);

    setState(() {
      _receiverUrl = trimmed.isEmpty ? null : trimmed;
      _connectionStatus = trimmed.isEmpty ? 'URL 미설정' : 'URL 저장됨';
    });
  }

  Future<void> _saveProfile({
    required String? name,
    required String? employeeId,
    required String? jobTitle,
    required String? guardianName,
    required String? guardianPhone,
  }) async {
    final trimmedName = name?.trim();
    final trimmedEmp = employeeId?.trim();
    final trimmedJob = jobTitle?.trim();
    final trimmedGName = guardianName?.trim();
    final trimmedGPhone = guardianPhone?.trim();

    await _storage.write(key: _storageKeyWorkerName, value: trimmedName ?? '');
    await _storage.write(key: _storageKeyEmployeeId, value: trimmedEmp ?? '');
    await _storage.write(key: _storageKeyJobTitle, value: trimmedJob ?? '');
    await _storage.write(key: _storageKeyGuardianName, value: trimmedGName ?? '');
    await _storage.write(key: _storageKeyGuardianPhone, value: trimmedGPhone ?? '');

    if (!mounted) {
      return;
    }
    setState(() {
      _workerName =
          (trimmedName != null && trimmedName.isNotEmpty) ? trimmedName : null;
      _employeeId =
          (trimmedEmp != null && trimmedEmp.isNotEmpty) ? trimmedEmp : null;
      _jobTitle =
          (trimmedJob != null && trimmedJob.isNotEmpty) ? trimmedJob : null;
      _guardianName =
          (trimmedGName != null && trimmedGName.isNotEmpty) ? trimmedGName : null;
      _guardianPhone =
          (trimmedGPhone != null && trimmedGPhone.isNotEmpty) ? trimmedGPhone : null;
    });
  }

  Future<void> _openSettings() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => SettingsPage(
          initialName: _workerName,
          initialEmployeeId: _employeeId,
          initialJobTitle: _jobTitle,
          initialGuardianName: _guardianName,
          initialGuardianPhone: _guardianPhone,
          healthAuthorized: _healthAuthorized,
          initialReceiverUrl: _receiverUrl,
          onSave: _saveProfile,
          onSaveReceiverUrl: _saveReceiverUrl,
        ),
      ),
    );
  }

  Future<void> _openScanMenu() async {
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (context) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  '빠른 기능',
                  style: TextStyle(
                    fontWeight: FontWeight.w900,
                    fontSize: 17,
                  ),
                ),
                const SizedBox(height: 12),
                _ScanActionTile(
                  icon: Icons.qr_code_scanner,
                  title: 'QR 코드 스캔',
                  subtitle: 'URL이 포함된 QR을 스캔해 인앱 브라우저로 열기',
                  onTap: () {
                    Navigator.pop(context);
                    unawaited(_startQrScan());
                  },
                ),

                const SizedBox(height: 8),
                _ScanActionTile(
                  icon: Icons.article,
                  title: '문서 스캔(문서/신분증)',
                  subtitle: '카메라 촬영 후 OCR(최고 정확도) + PDF 업로드',
                  onTap: () {
                    Navigator.pop(context);
                    unawaited(_captureForUpload(scanType: 'document'));
                  },
                ),
                const SizedBox(height: 8),
                _ScanActionTile(
                  icon: Icons.photo_camera,
                  title: '사진 촬영',
                  subtitle: '증빙·현장 사진 OCR(최고 정확도) + PDF 업로드',
                  onTap: () {
                    Navigator.pop(context);
                    unawaited(_captureForUpload(scanType: 'photo'));
                  },
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  void _showQrResultDialog({
    required String title,
    required String content,
  }) {
    if (!mounted) {
      return;
    }

    showDialog<void>(
      context: context,
      builder: (context) {
        return AlertDialog(
          title: Row(
            children: [
              const Icon(Icons.qr_code, color: AppTokens.ink),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          content: Text(content),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('닫기'),
            ),
          ],
        );
      },
    );
  }

  Future<void> _captureForUpload({
    required String scanType,
  }) async {
    if (_receiverUrl == null || _receiverUrl!.isEmpty) {
      setState(() {
        _scanStatus = '연동 URL 미설정 — 먼저 설정에서 연동 URL을 입력하세요';
      });
      return;
    }

    if (_isUploadingScan) {
      setState(() {
        _scanStatus = '다른 업로드가 진행 중입니다';
      });
      return;
    }

    final picked = await _imagePicker.pickImage(
      source: ImageSource.camera,
      imageQuality: 95,
    );
    if (picked == null) {
      return;
    }

    setState(() {
      _isUploadingScan = true;
      _scanStatus = '촬영 완료 — OCR/업로드 진행 중';
    });

    try {
      final imageBytes = await picked.readAsBytes();
      final ocrText = await _extractOcrText(imageBytes);
      final pdfFile = await _convertImageToPdf(imageBytes, tag: scanType);
      await _uploadScanArtifact(
        scanType: scanType,
        file: pdfFile,
        ocrText: ocrText,
      );
    } catch (error) {
      setState(() {
        _scanStatus = '촬영/업로드 실패: $error';
      });
    } finally {
      if (mounted) {
        setState(() {
          _isUploadingScan = false;
        });
      }
    }
  }

  Future<void> _startQrScan() async {
    if (_isQrScanning) {
      return;
    }
    setState(() {
      _isQrScanning = true;
      _scanStatus = 'QR 코드를 화면에 맞춰 스캔하세요';
    });

    if (!mounted) {
      return;
    }

    final detected = await showDialog<String?>(
      context: context,
      barrierDismissible: true,
      builder: (sheetContext) {
        bool isHandled = false;

        return AlertDialog(
          title: const Text('QR 스캔'),
          content: SizedBox(
            width: double.maxFinite,
            height: 340,
            child: Stack(
              children: [
                MobileScanner(
                  controller: _qrScannerController,
                  onDetect: (capture) {
                    if (isHandled) {
                      return;
                    }
                    final code = capture.barcodes.isNotEmpty ? capture.barcodes.first : null;
                    final rawValue = code?.rawValue;
                    if (rawValue == null || rawValue.isEmpty) {
                      return;
                    }
                    isHandled = true;
                    Navigator.pop(sheetContext, rawValue);
                  },
                ),
                const Align(
                  alignment: Alignment.bottomCenter,
                  child: Padding(
                    padding: EdgeInsets.all(8),
                    child: Text(
                      '카메라로 QR 코드를 비춰주세요',
                      style: TextStyle(fontSize: 12, color: Colors.white),
                      textAlign: TextAlign.center,
                    ),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(sheetContext),
              child: const Text('취소'),
            ),
          ],
        );
      },
    );

    try {
      await _qrScannerController.stop();
    } catch (_) {
      // 카메라 해제 실패는 무시
    }

    if (!mounted) {
      return;
    }

    setState(() {
      _isQrScanning = false;
      _scanStatus = null;
    });

    final rawValue = detected?.trim();
    if (rawValue == null || rawValue.isEmpty) {
      setState(() {
        _scanStatus = '스캔이 취소되었거나 유효하지 않습니다.';
      });
      return;
    }
    await _openQrUrl(rawValue);
  }

  Future<void> _openQrUrl(String rawValue) async {
    final uri = Uri.tryParse(rawValue);
    if (uri == null || !uri.hasScheme) {
      setState(() {
        _scanStatus = '유효하지 않은 QR 링크입니다.';
      });
      if (mounted) {
        _showQrResultDialog(title: 'QR 스캔', content: '스캔 결과: $rawValue');
      }
      return;
    }

    final normalized = uri.toString();
    setState(() {
      _qrScanSummary = normalized;
      _scanStatus = 'QR 스캔 완료: ${_previewText(normalized)}';
    });

    if (!mounted) return;

    bool opened = false;
    try {
      opened = await launchUrl(uri, mode: LaunchMode.inAppWebView);
    } catch (_) {
      // 인앱에서 열리지 않으면 바로 fallback.
    }

    if (!opened) {
      try {
        opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
      } catch (_) {
        // ignore
      }
    }

    if (!opened && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('링크를 열지 못했습니다. 브라우저에서 다시 시도해주세요.')),
      );
      _showQrResultDialog(title: '링크 열기 실패', content: normalized);
    }
  }

  Future<void> _uploadScanArtifact({
    required String scanType,
    required File file,
    required String ocrText,
  }) async {
    final base = Uri.tryParse(_receiverUrl?.trim() ?? '');
    if (base == null) {
      throw Exception('연동 URL 형식 오류');
    }

    final endpointCandidates = <Uri>[
      base.replace(path: _scanUploadPath, query: null, fragment: null),
      base,
    ];

    final payload = {
      'workerId': _effectiveWorkerId,
      'workerName': _workerName,
      'employeeId': _employeeId,
      'jobTitle': _jobTitle,
      'scanType': scanType,
      'source': 'android_worker_phone',
      'scanAt': DateTime.now().toIso8601String(),
      'ocrText': ocrText,
      'ocrEnabled': 'true',
    };

    Exception? lastError;
    for (final endpoint in endpointCandidates) {
      final request = http.MultipartRequest('POST', endpoint)
        ..fields.addAll(payload.map((k, v) => MapEntry(k, v?.toString() ?? '')))
        ..files.add(
          await http.MultipartFile.fromPath(
            'file',
            file.path,
            filename: file.path.split('/').last,
            contentType: MediaType('application', 'pdf'),
          ),
        );

      final response = await request.send().timeout(const Duration(seconds: 30));
      final code = response.statusCode;
      if (code >= 200 && code < 300) {
        setState(() {
          _scanStatus = '업로드 완료 (scanType: $scanType)';
        });
        return;
      }

      final body = await response.stream.bytesToString();
      lastError = Exception('${endpoint.path} 응답 $code: ${_previewText(body)}');
    }

    throw lastError ?? Exception('모든 업로드 경로 실패');
  }

  Future<String> _extractOcrText(Uint8List imageBytes) async {
    final dir = await getTemporaryDirectory();
    final tempFile = File('${dir.path}/vitalguard-scan-${DateTime.now().millisecondsSinceEpoch}.jpg');
    await tempFile.writeAsBytes(imageBytes);

    final input = InputImage.fromFilePath(tempFile.path);
    final result = await _textRecognizer.processImage(input);
    final text = result.text.trim();

    try {
      await tempFile.delete();
    } catch (_) {
      // 임시 파일 삭제 실패는 무시
    }

    return text;
  }

  Future<File> _convertImageToPdf(Uint8List imageBytes, {required String tag}) async {
    final dir = await getTemporaryDirectory();
    final file = File('${dir.path}/vitalguard-${tag}-${DateTime.now().millisecondsSinceEpoch}.pdf');
    final doc = pw.Document();
    final image = pw.MemoryImage(imageBytes);
    doc.addPage(
      pw.Page(
        pageFormat: PdfPageFormat.a4,
        build: (pw.Context context) {
          return pw.Center(
            child: pw.Image(
              image,
              fit: pw.BoxFit.contain,
            ),
          );
        },
      ),
    );
    final pdfBytes = await doc.save();
    await file.writeAsBytes(pdfBytes);
    return file;
  }

  String _previewText(String text, {int max = 220}) {
    final normalized = text.trim();
    if (normalized.length <= max) return normalized;
    return '${normalized.substring(0, max)}...';
  }

  String _dashboardWeatherPageUrl({double? lat, double? lon}) {
    if (lat == null || lon == null) {
      return _dashboardBaseUrl;
    }
    final latText = lat.toStringAsFixed(6);
    final lonText = lon.toStringAsFixed(6);
    return '$_dashboardBaseUrl/weather?lat=$latText&lon=$lonText';
  }

  bool _isWithinKoreaScope(double lat, double lon) {
    if (lat >= _koreaSouthLat && lat <= _koreaNorthLat && lon >= _koreaWestLon && lon <= _koreaEastLon) {
      return true;
    }

    const landmarks = <(double, double)>[
      (37.2381, 131.8649),
      (37.4842, 130.8931),
      (33.1236, 126.2539),
      (37.9511, 124.7110),
    ];

    for (final point in landmarks) {
      final latDelta = lat - point.$1;
      final lonDelta = lon - point.$2;
      if ((latDelta * latDelta + lonDelta * lonDelta) <= 0.09) {
        return true;
      }
    }

    return false;
  }

  Future<LocationPermission> _ensureLocationPermissionForAlwaysPreferred() async {
    var permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
    }
    if (permission == LocationPermission.whileInUse) {
      try {
        permission = await Geolocator.requestPermission();
      } catch (_) {
        // 사용자가 거부해도 현재 위치 조회는 whileInUse로 계속 동작합니다.
      }
    }
    return permission;
  }

  Future<Position?> _currentWeatherPosition() async {
    try {
      final serviceEnabled = await Geolocator.isLocationServiceEnabled();
      if (!serviceEnabled) return null;

      final permission = await _ensureLocationPermissionForAlwaysPreferred();
      if (permission == LocationPermission.denied ||
          permission == LocationPermission.deniedForever) {
        return null;
      }

      return Geolocator.getCurrentPosition(
        desiredAccuracy: LocationAccuracy.high,
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> _openWeather() async {
    final realtimePos = await _currentWeatherPosition();
    final lastPos = realtimePos ?? _keepalive.lastPosition;
    final uri = Uri.parse(
      _dashboardWeatherPageUrl(
        lat: lastPos?.latitude,
        lon: lastPos?.longitude,
      ),
    );

    bool opened = false;
    try {
      opened = await launchUrl(uri, mode: LaunchMode.inAppWebView);
    } catch (_) {
      // 무시하고 fallback.
    }

    if (!opened) {
      try {
        opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
      } catch (_) {
        // 무시하고 하단 메시지.
      }
    }

    if (!opened && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('관제 대시보드 날씨를 열지 못했습니다. 브라우저에서 열어주세요.')),
      );
    }
  }

  Future<_WeatherNow> _fetchWeatherNow({
    required double lat,
    required double lon,
  }) async {
    if (!_isWithinKoreaScope(lat, lon)) {
      throw Exception('현재 위치는 대한민국 표시 범위를 벗어납니다.');
    }

    final forecastUrl = Uri.https(
      'vitalguard-dashboard-569797426568.asia-northeast3.run.app',
      '/api/weather',
      {
        'lat': lat.toString(),
        'lon': lon.toString(),
        'workers': '1',
      },
    );
    final forecastRes = await http
        .get(forecastUrl)
        .timeout(const Duration(seconds: 7));
    if (forecastRes.statusCode != 200) {
      throw Exception('기상 API 오류 (${forecastRes.statusCode})');
    }

    Map<String, dynamic> payload;
    try {
      payload = jsonDecode(forecastRes.body) as Map<String, dynamic>;
    } catch (error) {
      throw Exception('기상 데이터 파싱 실패: $error');
    }

    if (payload['ok'] != true) {
      throw Exception('기상 API 오류: ${payload['error'] ?? 'unknown'}');
    }

    final current = payload['current'] as Map<String, dynamic>?;
    if (current == null) {
      throw Exception('기상 현재값 없음');
    }

    final updatedAt = DateTime.tryParse(payload['fetchedAt']?.toString() ?? '');

    return _WeatherNow(
      temperatureC: _toDouble(current['temperatureC']) ?? 0,
      apparentTempC: _toDouble(current['apparentTempC']) ?? 0,
      humidityPct: _toDouble(current['humidityPct']) ?? 0,
      windSpeedKmh: _toDouble(current['windKmh']) ?? 0,
      precipitationMm: _toDouble(current['precipitationMm']) ?? 0,
      uvIndex: _toDouble(current['uvIndex']) ?? 0,
      pm10: _toDouble(current['pm10']),
      pm25: _toDouble(current['pm25']),
      updatedAt: updatedAt,
    );
  }

  Future<void> _refreshWeather() async {
    if (_weatherLoading) {
      return;
    }

    final realtimePos = await _currentWeatherPosition();
    final lastPos = realtimePos ?? _keepalive.lastPosition;
    if (lastPos == null) {
      if (mounted) {
        setState(() => _weatherError = '작업 위치를 확인할 수 없어 날씨 조회 보류');
      }
      return;
    }

    if (!mounted) return;
    setState(() => _weatherLoading = true);

    try {
      final weather = await _fetchWeatherNow(
        lat: lastPos.latitude,
        lon: lastPos.longitude,
      );
      if (!mounted) return;
      setState(() {
        _weatherNow = weather;
        _weatherError = null;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _weatherError = '기상 조회 실패: $error');
    } finally {
      if (mounted) {
        setState(() => _weatherLoading = false);
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _connSub?.cancel();
    _timer?.cancel();
    _weatherTimer?.cancel();
    _textRecognizer.close();
    _keepalive.stop();
    _qrScannerController.dispose();
    super.dispose();
  }

  Future<void> _startPolling() async {
    if (_polling) {
      return;
    }

    if (_receiverUrl == null || _receiverUrl!.isEmpty) {
      setState(() => _connectionStatus = '연동 URL을 먼저 저장하세요.');
      return;
    }

    setState(() {
      _polling = true;
      _connectionStatus = 'Health 권한 요청 중';
    });

    try {
      final authorized = await _healthVitals.requestReadAccess();
      if (!mounted) return;
      setState(() {
        _healthAuthorized = authorized;
        _connectionStatus = authorized ? '5초 폴링 중' : 'Health 권한 필요';
      });

      if (!authorized) {
        setState(() => _polling = false);
        return;
      }

      // 백그라운드/잠금 상태에서도 폴링 유지하기 위해 location 백그라운드 모드 활성화.
      // 권한 다이얼로그가 처음 1회 표시됨 — 사용자는 "항상 허용" 선택 필요.
      // 위치 업데이트마다 전송을 태우는 이중화 — 타이머가 지연/정지된 짧은 백그라운드
      // wake 창에서도 위치 콜백이 전송을 트리거 (4.5s throttle 로 중복 방지).
      final keepaliveMsg = await _keepalive.start(
        onUpdate: (_) => unawaited(_pollOnce(throttled: true)),
      );
      if (mounted) {
        setState(() => _keepaliveStatus = keepaliveMsg);
      }

      await _pollOnce();
      _timer = Timer.periodic(const Duration(seconds: 5), (_) => _pollOnce());

      // 시작 성공 — 다음 앱 실행 시 자동 재개되도록 영속 플래그 ON
      await _storage.write(key: _storageKeyAutoPolling, value: 'true');
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _polling = false;
        _connectionStatus = '시작 실패: $error';
      });
    }
  }

  // 수동 정지 — Timer 해제 + 영속 플래그 OFF (다음 앱 실행 때 자동 재개 안 함)
  Future<void> _stopPolling() async {
    _timer?.cancel();
    _timer = null;
    await _keepalive.stop();
    await _storage.write(key: _storageKeyAutoPolling, value: 'false');
    if (!mounted) return;
    setState(() {
      _polling = false;
      _connectionStatus = '정지됨';
      _keepaliveStatus = '대기';
    });
  }

  // 사원번호가 입력되어 있으면 그것을 workerId 로 사용 (폰 별 자동 분리).
  // 미입력 시 빌드 타임 default (`demo_ios_01` 등) 로 fallback.
  String get _effectiveWorkerId {
    final emp = _employeeId?.trim();
    return (emp != null && emp.isNotEmpty) ? emp : _workerId;
  }

  // payload 에 동봉할 보호자 + 위치 메타 — 매번 동일하게 적용하기 위해 헬퍼화
  Map<String, dynamic> _extraMeta() {
    final pos = _keepalive.lastPosition;
    return {
      'guardianName': _guardianName,
      'guardianPhone': _guardianPhone,
      'latitude': pos?.latitude,
      'longitude': pos?.longitude,
    };
  }

  // throttled=true (위치 콜백 이중화 트리거) 면 직전 전송 이후 최소 간격 미만일 때 skip —
  // 5초 타이머와 중복 전송 회피. 타이머·복구(resume/online) 트리거는 throttled=false 로 항상 전송.
  Future<void> _pollOnce({bool throttled = false}) async {
    final pollNow = DateTime.now();
    if (throttled &&
        pollNow.difference(_lastPollTs) < const Duration(milliseconds: 4500)) {
      return;
    }
    _lastPollTs = pollNow;
    VitalSample? base;
    try {
      base = await _healthVitals.readLatestVitals(
        workerId: _effectiveWorkerId,
        workerName: _workerName,
        employeeId: _employeeId,
      );
    } catch (error) {
      if (mounted) setState(() => _connectionStatus = 'Health 읽기 실패: $error');
      return;
    }

    final extra = _extraMeta();

    // 스트레스 입력은 60초 sub-cadence 로만 수집 (첫 폴 + 매 N번째). sparse 필드.
    _pollTick++;
    final collectStress = _pollTick == 1 || _pollTick % _stressEveryNPolls == 0;
    final stress =
        collectStress ? await _healthVitals.readStressInputs() : const StressInputs();

    final sample = VitalSample(
      workerId: base.workerId,
      workerName: base.workerName,
      employeeId: base.employeeId,
      jobTitle: _jobTitle,
      guardianName: extra['guardianName'] as String?,
      guardianPhone: extra['guardianPhone'] as String?,
      latitude: extra['latitude'] as double?,
      longitude: extra['longitude'] as double?,
      ts: base.ts,
      hr: base.hr,
      spo2: base.spo2,
      skinTempC: base.skinTempC,
      ambientTempC: base.ambientTempC,
      hrvSdnnMs: stress.hrvSdnnMs,
      restingHeartRate: stress.restingHeartRate,
      activeEnergyKcal: stress.activeEnergyKcal,
      steps: stress.steps,
      walkingHeartRate: stress.walkingHeartRate,
      flightsClimbed: stress.flightsClimbed,
      respiratoryRate: stress.respiratoryRate,
    );

    if (mounted) setState(() => _latest = sample);

    // 정확하게 수신된 데이터만 전송 — 센서가 없거나(예: Apple Watch SE 의 SpO₂·손목온도)
    // 측정값이 없는 메트릭은 시연용 값으로 채우지 않고 그대로 omit (toJson 이 null 필드 제외).
    // 관제 대시보드는 미수신 메트릭을 "--" 로 표시한다.
    final hasAnyVital =
        sample.hr != null || sample.spo2 != null || sample.skinTempC != null;

    try {
      await _publisher.publishVital(sample);
      if (!mounted) return;
      setState(
        () => _connectionStatus = hasAnyVital
            ? '전송 완료 ${_formatTime(sample.ts)}'
            : '수신 데이터 없음 — 빈 샘플 전송 ${_formatTime(sample.ts)}',
      );
    } catch (error) {
      // 전송 실패분은 _publisher 백로그에 보존되어 다음 성공 시 자동 재전송된다(AF2).
      if (!mounted) return;
      final n = _publisher.backlogCount;
      setState(
        () => _connectionStatus =
            '전송 실패 — 미전송 $n건 보존(복귀 시 자동 재전송)',
      );
    }
  }

  // SOS — 생명 직결 액션이라 (1) 실수 발신 방지를 위해 버튼은 3초 길게-누르기로만 트리거되고
  // (2) 전송 실패 시 즉시 자동 재시도(최대 3회, 1·2초 백오프)한다. 최종 실패해도 샘플은
  // _publisher 백로그에 보존되어 다음 폴에서 자동 재전송된다(_sosFailed 로 빨강 경고 유지).
  Future<void> _sendSos() async {
    if (_sosSending) return;
    setState(() {
      _sosSending = true;
      _sosFailed = false;
      _connectionStatus = 'SOS 전송 중...';
    });

    final extra = _extraMeta();
    final sample = VitalSample(
      workerId: _effectiveWorkerId,
      workerName: _workerName,
      employeeId: _employeeId,
      jobTitle: _jobTitle,
      guardianName: extra['guardianName'] as String?,
      guardianPhone: extra['guardianPhone'] as String?,
      latitude: extra['latitude'] as double?,
      longitude: extra['longitude'] as double?,
      ts: DateTime.now(),
      manualSos: true,
    );
    if (mounted) setState(() => _latest = sample);

    const maxAttempts = 3;
    for (var attempt = 1; attempt <= maxAttempts; attempt++) {
      try {
        // 1회차는 일반 경로(백로그 드레인 포함), 재시도는 백로그만 flush 해
        // 같은 SOS 샘플이 중복 enqueue 되지 않게 한다.
        if (attempt == 1) {
          await _publisher.publishVital(sample);
        } else {
          await _publisher.flushBacklog();
        }
        if (mounted) {
          setState(() {
            _sosSending = false;
            _sosFailed = false;
            _connectionStatus = 'SOS 전송 완료';
          });
        }
        return;
      } catch (error) {
        if (attempt < maxAttempts) {
          if (mounted) {
            setState(
              () => _connectionStatus = 'SOS 전송 재시도 $attempt/$maxAttempts...',
            );
          }
          await Future<void>.delayed(Duration(seconds: attempt));
        } else {
          if (mounted) {
            setState(() {
              _sosSending = false;
              _sosFailed = true;
              _connectionStatus = 'SOS 전송 실패 — 자동 재전송 대기(백로그 보존)';
            });
          }
        }
      }
    }
  }

  // 낙상 시연 — Apple Watch / Galaxy Watch native fall detection 은 외부 API 노출이 없어
  // 시연용으로 폰에서 직접 fallDetected:true payload 를 트리거.
  Future<void> _sendFall() async {
    final extra = _extraMeta();
    final sample = VitalSample(
      workerId: _effectiveWorkerId,
      workerName: _workerName,
      employeeId: _employeeId,
      jobTitle: _jobTitle,
      guardianName: extra['guardianName'] as String?,
      guardianPhone: extra['guardianPhone'] as String?,
      latitude: extra['latitude'] as double?,
      longitude: extra['longitude'] as double?,
      ts: DateTime.now(),
      fallDetected: true,
    );
    if (mounted) setState(() => _latest = sample);
    try {
      await _publisher.publishVital(sample);
      if (mounted) setState(() => _connectionStatus = '낙상 시연 전송 완료');
    } catch (error) {
      if (mounted) {
        setState(
          () => _connectionStatus = '낙상 전송 실패 — 미전송 ${_publisher.backlogCount}건 보존',
        );
      }
    }
  }

  String _safetyState(VitalSample? sample) {
    if (sample == null) return '미수신';
    if (sample.manualSos == true) return '위험: SOS 요청';
    if (sample.fallDetected == true) return '위험: 낙상 후보';

    final hr = sample.hr;
    final spo2 = sample.spo2;
    final temp = sample.skinTempC;

    if (hr != null && (hr >= 155 || hr <= 45)) return '심박 위험';
    if (hr != null && (hr >= 135 || hr <= 50)) return '심박 주의';
    if (spo2 != null && (spo2 < 90)) return '산소포화도 위험';
    if (spo2 != null && (spo2 < 95)) return '산소포화도 주의';
    if (temp != null && temp >= 37.6) return '체온 위험';
    if (temp != null && temp >= 37.2) return '체온 주의';

    return '정상';
  }

  Color _safetyStateColor(String state) {
    if (state.contains('위험')) return AppTokens.danger;
    if (state.contains('주의')) return AppTokens.warn;
    if (state == '미수신') return AppTokens.textMuted;
    return AppTokens.ok;
  }

  String _formatMetric(num? value, String unit) {
    if (value == null) {
      return '--';
    }
    return '${value.toStringAsFixed(value % 1 == 0 ? 0 : 1)} $unit';
  }

  String _formatTime(DateTime time) {
    final local = time.toLocal();
    return '${local.hour.toString().padLeft(2, '0')}:${local.minute.toString().padLeft(2, '0')}:${local.second.toString().padLeft(2, '0')}';
  }

  String get _workerDisplay {
    if (_workerName != null && _employeeId != null) {
      return '$_workerName ($_employeeId)';
    }
    return _workerName ?? _employeeId ?? _workerId;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppTokens.bgTop,
      body: Builder(
        builder: (context) {
          final isApple =
              Theme.of(context).platform == TargetPlatform.iOS;
          final background = isApple ? AppTokens.bgGradientApple : AppTokens.bgGradient;
          return Container(
            decoration: BoxDecoration(gradient: background),
            child: SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 10, 20, 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _TopBar(
                      workerDisplay: _workerDisplay,
                      onScanMenu: _openScanMenu,
                      onSettings: _openSettings,
                    ),
                    const SizedBox(height: 18),
                    Expanded(
                  child: SingleChildScrollView(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            // 히어로 — 핵심 지표(심박) 큰 숫자 + 수집 상태. raw 표시(분석은 서버).
                            _HeroCard(
                              hr: _latest?.hr,
                              polling: _polling,
                              connectionStatus: _connectionStatus,
                              iosGlass: isApple,
                              updatedLabel:
                                  _latest != null ? _formatTime(_latest!.ts) : null,
                            ),
                            const SizedBox(height: 14),
                            _WeatherCard(
                              lat: _keepalive.lastPosition?.latitude,
                              lon: _keepalive.lastPosition?.longitude,
                              weather: _weatherNow,
                              weatherLoading: _weatherLoading,
                              weatherError: _weatherError,
                              onOpenWeather: _openWeather,
                              useInApp: true,
                              useGlass: isApple,
                            ),
                            const SizedBox(height: 14),
                            const _AppleHealthReadinessCard(),
                            const SizedBox(height: 14),
                            Row(
                              children: [
                                Expanded(
                                  child: _MetricTile(
                                    label: 'SpO₂',
                                    value: _formatMetric(_latest?.spo2, '%'),
                                    icon: Icons.bloodtype,
                                    chipBg: AppTokens.chipBlueBg,
                                    chipFg: AppTokens.chipBlueFg,
                                    useGlass: isApple,
                                  ),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: _MetricTile(
                                    label: '손목 온도',
                                    value: _formatMetric(_latest?.skinTempC, '℃'),
                                    icon: Icons.device_thermostat,
                                    chipBg: AppTokens.chipOrangeBg,
                                    chipFg: AppTokens.chipOrangeFg,
                                    useGlass: isApple,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 14),
      _StatusPanel(
                              connectionStatus: _connectionStatus,
                              keepaliveStatus: _keepaliveStatus,
                              receiverUrl: _receiverUrl,
                              queueCount: _publisher.backlogCount,
                              scanStatus: _scanStatus,
                              qrScanSummary: _qrScanSummary,
                              safetyState: _safetyState(_latest),
                              safetyColor: _safetyStateColor(_safetyState(_latest)),
                              iosGlass: isApple,
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    _ActionBar(
                      polling: _polling,
                      onToggle: _polling ? _stopPolling : _startPolling,
                      onScanMenu: _openScanMenu,
                      onFall: _sendFall,
                      onSos: _sendSos,
                      sosSending: _sosSending,
                      sosFailed: _sosFailed,
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _AppleHealthReadinessCard extends StatelessWidget {
  const _AppleHealthReadinessCard();

  @override
  Widget build(BuildContext context) {
    final isDarkMode = MediaQuery.platformBrightnessOf(context) == Brightness.dark;
    final titleColor = isDarkMode ? Colors.white : AppTokens.ink;
    final mutedColor = isDarkMode ? AppTokens.stone : AppTokens.textMuted;

    return AppCard(
      padding: const EdgeInsets.fromLTRB(16, 15, 16, 15),
      color: isDarkMode ? AppTokens.charcoalGlass : AppTokens.glassFill,
      useGlass: Theme.of(context).platform == TargetPlatform.iOS,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const IconChip(
                icon: Icons.health_and_safety,
                bg: AppTokens.canvas,
                fg: AppTokens.ok,
                size: 38,
                borderColor: AppTokens.hairlineSoft,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Apple Health 연동 준비',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: titleColor,
                        fontSize: 15,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    Text(
                      'Wallet 배지는 검증 가능한 백신 기록 기능에서만 사용',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: mutedColor,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: AppTokens.ink,
                  borderRadius: BorderRadius.circular(AppTokens.rChip),
                ),
                child: const Text(
                  'READY',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 11,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: const [
              Expanded(
                child: _AppleCapabilityPill(
                  icon: Icons.favorite,
                  label: 'Health',
                  value: '생체 데이터',
                  fg: AppTokens.danger,
                ),
              ),
              SizedBox(width: 8),
              Expanded(
                child: _AppleCapabilityPill(
                  icon: Icons.account_balance_wallet,
                  label: 'Wallet',
                  value: '검증 기록 전용',
                  fg: AppTokens.ink,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _AppleCapabilityPill extends StatelessWidget {
  const _AppleCapabilityPill({
    required this.icon,
    required this.label,
    required this.value,
    required this.fg,
  });

  final IconData icon;
  final String label;
  final String value;
  final Color fg;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
      decoration: BoxDecoration(
        color: AppTokens.softCloud,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: AppTokens.hairlineSoft),
      ),
      child: Row(
        children: [
          Icon(icon, size: 17, color: fg),
          const SizedBox(width: 7),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w900,
                    color: AppTokens.textPrimary,
                  ),
                ),
                Text(
                  value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                    color: AppTokens.textMuted,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _MetricTile extends StatelessWidget {
  const _MetricTile({
    required this.label,
    required this.value,
    required this.icon,
    required this.chipBg,
    required this.chipFg,
    this.useGlass = false,
  });

  final String label;
  final String value;
  final IconData icon;
  final Color chipBg;
  final Color chipFg;
  final bool useGlass;

  @override
  Widget build(BuildContext context) {
    return AppCard(
      padding: const EdgeInsets.all(16),
      color: AppTokens.softCloud,
      useGlass: useGlass,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          IconChip(
            icon: icon,
            bg: chipBg,
            fg: chipFg,
            size: 38,
            borderColor: AppTokens.hairlineSoft,
          ),
          const SizedBox(height: 14),
          Text(
            label,
            style: const TextStyle(
              fontSize: 13,
              color: AppTokens.textMuted,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 22,
              fontWeight: FontWeight.w900,
              color: AppTokens.textPrimary,
            ),
          ),
        ],
      ),
    );
  }
}

class _StatusPanel extends StatelessWidget {
  const _StatusPanel({
    required this.connectionStatus,
    required this.keepaliveStatus,
    required this.receiverUrl,
    required this.queueCount,
    required this.scanStatus,
    required this.qrScanSummary,
    required this.safetyState,
    required this.safetyColor,
    this.iosGlass = false,
  });

  final String connectionStatus;
  final String keepaliveStatus;
  final String? receiverUrl;
  final int queueCount;
  final String? scanStatus;
  final String? qrScanSummary;
  final String safetyState;
  final Color safetyColor;
  final bool iosGlass;

  @override
  Widget build(BuildContext context) {
    return AppCard(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      useGlass: iosGlass,
      child: Column(
        children: [
          _StatusRow(
            icon: Icons.sync,
            bg: AppTokens.chipBlueBg,
            fg: AppTokens.chipBlueFg,
            label: '연결 상태',
            value: connectionStatus,
          ),
          _StatusRow(
            icon: Icons.route,
            bg: AppTokens.chipTealBg,
            fg: AppTokens.chipTealFg,
            label: '연동 URL',
            value: receiverUrl?.isEmpty == true || receiverUrl == null
                ? '미설정'
                : receiverUrl!,
          ),
          _StatusRow(
            icon: Icons.queue_play_next,
            bg: AppTokens.chipBlueBg,
            fg: AppTokens.chipBlueFg,
            label: '백로그',
            value: '$queueCount건 대기',
          ),
          _StatusRow(
            icon: Icons.bolt,
            bg: AppTokens.chipOrangeBg,
            fg: AppTokens.chipOrangeFg,
            label: '백그라운드',
            value: keepaliveStatus,
          ),
          _StatusRow(
            icon: Icons.health_and_safety,
            bg: AppTokens.chipOrangeBg,
            fg: AppTokens.chipOrangeFg,
            label: '산업안전',
            value: safetyState,
            valueColor: safetyColor,
          ),
          _StatusRow(
            icon: Icons.document_scanner,
            bg: AppTokens.chipBlueBg,
            fg: AppTokens.chipBlueFg,
            label: '스캔 상태',
            value: scanStatus ?? '대기',
          ),
          if (qrScanSummary != null)
            _StatusRow(
              icon: Icons.qr_code,
              bg: AppTokens.chipOrangeBg,
              fg: AppTokens.chipOrangeFg,
              label: '최근 QR',
              value: qrScanSummary == null
                  ? '--'
                  : (qrScanSummary!.length > 120
                      ? '${qrScanSummary!.substring(0, 120)}...'
                      : qrScanSummary!),
            ),
        ],
      ),
    );
  }
}

class _StatusRow extends StatelessWidget {
  const _StatusRow({
    required this.icon,
    required this.bg,
    required this.fg,
    required this.label,
    required this.value,
    this.valueColor,
  });

  final IconData icon;
  final Color bg;
  final Color fg;
  final String label;
  final String value;
  final Color? valueColor;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: [
          IconChip(icon: icon, bg: bg, fg: fg, size: 34),
          const SizedBox(width: 12),
          Text(
            label,
            style: const TextStyle(
              fontSize: 13,
              color: AppTokens.textSecondary,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              value,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.right,
              style: TextStyle(
                fontSize: 13,
                color: valueColor ?? AppTokens.textPrimary,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// 상단 바 — 로고/타이틀 + 작업자 표시 + 설정 버튼
class _TopBar extends StatelessWidget {
  const _TopBar({
    required this.workerDisplay,
    required this.onScanMenu,
    required this.onSettings,
  });

  final String workerDisplay;
  final VoidCallback onScanMenu;
  final VoidCallback onSettings;

  @override
  Widget build(BuildContext context) {
    final isDarkMode = MediaQuery.platformBrightnessOf(context) == Brightness.dark;
    final logoAsset = isDarkMode
        ? 'assets/brand/vitalguard-logo-dark.png'
        : 'assets/brand/vitalguard-logo-light.png';

    return Row(
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(14),
          child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
            child: Container(
              width: 46,
              height: 46,
              decoration: AppTokens.glassDecoration(radius: 14),
              clipBehavior: Clip.antiAlias,
              child: Transform.scale(
                scale: 1.18,
                child: Image.asset(
                  logoAsset,
                  fit: BoxFit.cover,
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'VitAlGuard-근로자',
                style: TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w900,
                  color: AppTokens.textPrimary,
                  letterSpacing: 0,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                workerDisplay,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13,
                  color: AppTokens.textMuted,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
        InkWell(
          onTap: onScanMenu,
          borderRadius: BorderRadius.circular(AppTokens.rChip),
          child: Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: AppTokens.softCloud,
              borderRadius: BorderRadius.circular(AppTokens.rChip),
              border: Border.all(color: AppTokens.hairlineSoft),
            ),
            child: const Icon(Icons.document_scanner, color: AppTokens.ink, size: 22),
          ),
        ),
        const SizedBox(width: 8),
        InkWell(
          onTap: onSettings,
          borderRadius: BorderRadius.circular(AppTokens.rChip),
          child: Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: AppTokens.softCloud,
              borderRadius: BorderRadius.circular(AppTokens.rChip),
              border: Border.all(color: AppTokens.hairlineSoft),
            ),
            child: const Icon(Icons.settings, color: AppTokens.ink, size: 22),
          ),
        ),
      ],
    );
  }
}

class _ScanActionTile extends StatelessWidget {
  const _ScanActionTile({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(14),
      child: AppCard(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
        color: AppTokens.softCloud,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, color: AppTokens.ink),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: const TextStyle(
                      color: AppTokens.ink,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    subtitle,
                    style: const TextStyle(
                      color: AppTokens.textMuted,
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
            ),
            const Icon(
              Icons.chevron_right,
              color: AppTokens.textMuted,
              size: 19,
            ),
          ],
        ),
      ),
    );
  }
}

// 히어로 카드 — 핵심 지표(심박) 큰 숫자 + 수집 상태 pill. raw 표시(분석은 서버).
class _HeroCard extends StatelessWidget {
  const _HeroCard({
    required this.hr,
    required this.polling,
    required this.connectionStatus,
    required this.updatedLabel,
    this.iosGlass = false,
  });

  final num? hr;
  final bool polling;
  final String connectionStatus;
  final String? updatedLabel;
  final bool iosGlass;

  @override
  Widget build(BuildContext context) {
    final hrText = hr == null ? '--' : hr!.round().toString();
    final isDarkMode = MediaQuery.platformBrightnessOf(context) == Brightness.dark;
    final heroTextColor = isDarkMode ? Colors.white : AppTokens.ink;
    final heroMutedColor = isDarkMode ? AppTokens.stone : AppTokens.textMuted;
    return AppCard(
      padding: const EdgeInsets.fromLTRB(22, 24, 22, 22),
      color: isDarkMode ? AppTokens.charcoalGlass : AppTokens.glassFill,
      useGlass: iosGlass,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Flexible(
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
                  decoration: BoxDecoration(
                    color: AppTokens.canvas,
                    borderRadius: BorderRadius.circular(AppTokens.rButton),
                  ),
                  child: const Text(
                    'INDUSTRIAL SAFETY OS',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: AppTokens.ink,
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              _StatusPill(polling: polling),
            ],
          ),
          const SizedBox(height: 24),
          Text(
            'WORK\nSAFE',
            style: TextStyle(
              color: heroTextColor,
              fontSize: 62,
              fontWeight: FontWeight.w900,
              height: 0.86,
              letterSpacing: 0,
            ),
          ),
          const SizedBox(height: 18),
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text(
                hrText,
                style: TextStyle(
                  fontSize: 42,
                  fontWeight: FontWeight.w900,
                  color: heroTextColor,
                  height: 1.0,
                ),
              ),
              const SizedBox(width: 6),
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  'bpm',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: heroMutedColor,
                  ),
                ),
              ),
              const Spacer(),
              const Icon(Icons.favorite, color: AppTokens.danger, size: 22),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            updatedLabel == null
                ? connectionStatus
                : '$connectionStatus · 측정 $updatedLabel',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12.5,
              color: heroMutedColor,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

class _WeatherCard extends StatelessWidget {
  const _WeatherCard({
    required this.lat,
    required this.lon,
    required this.weather,
    required this.weatherLoading,
    required this.weatherError,
    required this.onOpenWeather,
    required this.useInApp,
    this.useGlass = false,
  });

  final double? lat;
  final double? lon;
  final _WeatherNow? weather;
  final bool weatherLoading;
  final String? weatherError;
  final VoidCallback onOpenWeather;
  final bool useInApp;
  final bool useGlass;

  String _locationText() {
    if (lat == null || lon == null) {
      return '위치 동기화 대기 중';
    }
    return '위치 ${lat!.toStringAsFixed(4)}, ${lon!.toStringAsFixed(4)} · 실시간 위치 사용';
  }

  String _metricText(double? value, String unit) {
    if (value == null) return '--';
    if (value % 1 == 0) {
      return '${value.toStringAsFixed(0)} $unit';
    }
    return '${value.toStringAsFixed(1)} $unit';
  }

  String _lastUpdatedText(DateTime? when) {
    if (when == null) {
      return '--';
    }
    final local = when.toLocal();
    return '${local.hour.toString().padLeft(2, '0')}:${local.minute.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final isDarkMode = MediaQuery.platformBrightnessOf(context) == Brightness.dark;
    final metrics = <Widget>[
      _WeatherMetricItem(
        label: '기온',
        value: _metricText(weather?.temperatureC, '°C'),
        sub: '체감 ${_metricText(weather?.apparentTempC, '°C')}',
      ),
      _WeatherMetricItem(
        label: '습도',
        value: weather?.humidityPct == null
            ? '--'
            : '${weather!.humidityPct.toStringAsFixed(0)} %',
      ),
      _WeatherMetricItem(
        label: '강수량',
        value: _metricText(weather?.precipitationMm, 'mm/h'),
      ),
      _WeatherMetricItem(
        label: '미세먼지',
        value: _metricText(weather?.pm10, '㎍/m³'),
      ),
      _WeatherMetricItem(
        label: '초미세먼지',
        value: _metricText(weather?.pm25, '㎍/m³'),
      ),
      _WeatherMetricItem(
        label: 'UV 지수',
        value: _metricText(weather?.uvIndex, ''),
      ),
      _WeatherMetricItem(
        label: '풍속',
        value: _metricText(weather?.windSpeedKmh, 'km/h'),
      ),
    ];
    return AppCard(
      padding: const EdgeInsets.all(16),
      color: isDarkMode ? AppTokens.charcoalGlass : AppTokens.glassFill,
      useGlass: useGlass,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      '작업 위치 기상',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w900,
                        color: AppTokens.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      _locationText(),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w900,
                        color: isDarkMode ? Colors.white : AppTokens.ink,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              ElevatedButton(
                onPressed: onOpenWeather,
                style: ElevatedButton.styleFrom(
                  backgroundColor:
                      isDarkMode ? AppTokens.canvas : AppTokens.ink,
                  foregroundColor: isDarkMode ? AppTokens.ink : Colors.white,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  textStyle: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 12,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(AppTokens.rButton),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    const Text('관제 대시보드 날씨'),
                    Text(
                      useInApp ? '앱 내 열기' : '브라우저 열기',
                      style: const TextStyle(
                        fontSize: 9,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (weatherError != null) ...[
            const SizedBox(height: 8),
            Text(
              weatherError!,
              style: const TextStyle(
                color: AppTokens.danger,
                fontSize: 11,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
          const SizedBox(height: 10),
          if (weatherLoading) const LinearProgressIndicator(minHeight: 2),
          if (weatherLoading) const SizedBox(height: 10),
          LayoutBuilder(
            builder: (context, constraints) {
              return Wrap(
                spacing: 8,
                runSpacing: 8,
                children: weather == null
                    ? [
                        SizedBox(
                          width: constraints.maxWidth,
                          child: Text(
                            '실시간 지표를 불러오지 못했습니다. 탭하여 새로고침하세요.',
                            maxLines: 2,
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                              color: isDarkMode
                                  ? Colors.white
                                  : AppTokens.textMuted,
                            ),
                          ),
                        ),
                      ]
                    : metrics
                        .map(
                          (item) => SizedBox(
                            width: (constraints.maxWidth - 16) / 2,
                            child: item,
                          ),
                        )
                        .toList(),
              );
            },
          ),
          const SizedBox(height: 6),
          Text(
            weather == null
                ? '관제 대시보드로 상세 기상 확인'
                : '마지막 갱신 ${_lastUpdatedText(weather!.updatedAt)}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: AppTokens.textMuted,
            ),
          ),
        ],
      ),
    );
  }
}

class _WeatherMetricItem extends StatelessWidget {
  const _WeatherMetricItem({
    required this.label,
    required this.value,
    this.sub,
  });

  final String label;
  final String value;
  final String? sub;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: isDark ? Colors.white.withOpacity(0.10) : Colors.white.withOpacity(0.62),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppTokens.glassBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: isDark ? AppTokens.stone : AppTokens.textMuted,
              fontSize: 10.5,
              fontWeight: FontWeight.w900,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: isDark ? Colors.white : AppTokens.ink,
              fontWeight: FontWeight.w900,
              fontSize: 14,
            ),
          ),
          if (sub != null)
            Text(
              sub!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: isDark ? AppTokens.stone : AppTokens.textMuted,
                fontSize: 10,
                fontWeight: FontWeight.w700,
              ),
            ),
        ],
      ),
    );
  }
}

// 수집 상태 pill — 수집 중(녹) / 정지(회색). 연결 UI 상태일 뿐 위험 판정 아님.
class _StatusPill extends StatelessWidget {
  const _StatusPill({required this.polling});

  final bool polling;

  @override
  Widget build(BuildContext context) {
    final color = polling ? AppTokens.ok : AppTokens.textMuted;
    final bg = polling ? AppTokens.chipTealBg : const Color(0xFFE7EDEB);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 6),
          Text(
            polling ? '수집 중' : '정지',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}

// 하단 액션 바 — 수집 시작/정지 (딥틸) · 낙상 시연 (amber outline) · SOS (red)
class _ActionBar extends StatelessWidget {
  const _ActionBar({
    required this.polling,
    required this.onToggle,
    required this.onScanMenu,
    required this.onFall,
    required this.onSos,
    required this.sosSending,
    required this.sosFailed,
  });

  final bool polling;
  final VoidCallback onToggle;
  final VoidCallback onScanMenu;
  final VoidCallback onFall;
  final VoidCallback onSos;
  final bool sosSending;
  final bool sosFailed;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Row(
          children: [
            Expanded(
              child: SizedBox(
                height: 56,
                child: FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor:
                        polling ? const Color(0xFF7F8C9D) : AppTokens.ink,
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(AppTokens.rButton),
                    ),
                  ),
                  onPressed: onToggle,
                  icon: Icon(polling ? Icons.stop : Icons.play_arrow),
                  label: Text(
                    polling ? '측정 중단' : '측정 시작',
                    style: const TextStyle(fontWeight: FontWeight.w800),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 10),
            SizedBox(
              height: 56,
              width: 108,
              child: FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: AppTokens.softCloud,
                  foregroundColor: AppTokens.ink,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(AppTokens.rButton),
                    side: const BorderSide(color: AppTokens.hairlineSoft),
                  ),
                ),
                onPressed: onScanMenu,
                icon: const Icon(Icons.document_scanner, size: 18),
                label: const Text(
                  '스캔',
                  style: TextStyle(fontWeight: FontWeight.w800),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: SizedBox(
                height: 54,
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppTokens.warn,
                    side: const BorderSide(color: AppTokens.warn, width: 1.5),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(AppTokens.rButton),
                    ),
                  ),
                  onPressed: onFall,
                  icon: const Icon(Icons.personal_injury, size: 18),
                  label: const Text(
                    '낙상 시연',
                    style: TextStyle(fontWeight: FontWeight.w800),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 10),
            _SosHoldButton(
              onSos: onSos,
              sending: sosSending,
              failed: sosFailed,
            ),
          ],
        ),
      ],
    );
  }
}

// SOS 버튼 — 실수 발신 방지를 위해 3초 길게 눌러야 발신(누르는 동안 진행 게이지).
// 손을 떼면 취소. sending 중엔 잠금, failed 시 "재전송 대기" 빨강 표시.
class _SosHoldButton extends StatefulWidget {
  const _SosHoldButton({
    required this.onSos,
    required this.sending,
    required this.failed,
  });

  final VoidCallback onSos;
  final bool sending;
  final bool failed;

  @override
  State<_SosHoldButton> createState() => _SosHoldButtonState();
}

class _SosHoldButtonState extends State<_SosHoldButton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _hold;

  @override
  void initState() {
    super.initState();
    _hold = AnimationController(vsync: this, duration: const Duration(seconds: 3))
      ..addStatusListener((status) {
        if (status == AnimationStatus.completed) {
          widget.onSos();
          _hold.reset();
        }
      });
  }

  @override
  void dispose() {
    _hold.dispose();
    super.dispose();
  }

  void _startHold(_) {
    if (widget.sending) return;
    _hold.forward(from: 0);
  }

  void _cancelHold([_]) {
    if (_hold.isAnimating) _hold.reverse();
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTapDown: _startHold,
      onTapUp: _cancelHold,
      onTapCancel: _cancelHold,
      child: AnimatedBuilder(
        animation: _hold,
        builder: (context, _) {
          final holding = _hold.value > 0 && !widget.sending;
          return SizedBox(
            height: 56,
            width: 84,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: AppTokens.danger,
                borderRadius: BorderRadius.circular(AppTokens.rButton),
                border: widget.failed
                    ? Border.all(color: Colors.white, width: 2)
                    : null,
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(AppTokens.rButton),
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    // 누르는 동안 아래→위로 차오르는 진행 게이지
                    if (holding)
                      Align(
                        alignment: Alignment.bottomCenter,
                        child: FractionallySizedBox(
                          heightFactor: _hold.value,
                          widthFactor: 1,
                          child: Container(color: Colors.white24),
                        ),
                      ),
                    Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Text(
                          widget.sending ? '전송중' : 'SOS',
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w800,
                            fontSize: 16,
                          ),
                        ),
                        Text(
                          widget.failed
                              ? '재전송 대기'
                              : widget.sending
                                  ? '...'
                                  : holding
                                      ? '계속 누르세요'
                                      : '3초 길게',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 9,
                            height: 1.1,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class SettingsPage extends StatefulWidget {
  const SettingsPage({
    super.key,
    required this.initialName,
    required this.initialEmployeeId,
    required this.initialJobTitle,
    required this.initialGuardianName,
    required this.initialGuardianPhone,
    required this.healthAuthorized,
    required this.initialReceiverUrl,
    required this.onSave,
    required this.onSaveReceiverUrl,
  });

  final String? initialName;
  final String? initialEmployeeId;
  final String? initialJobTitle;
  final String? initialGuardianName;
  final String? initialGuardianPhone;
  final bool healthAuthorized;
  final String? initialReceiverUrl;
  final Future<void> Function({
    required String? name,
    required String? employeeId,
    required String? jobTitle,
    required String? guardianName,
    required String? guardianPhone,
  })
  onSave;
  final Future<void> Function(String) onSaveReceiverUrl;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  late final TextEditingController _nameController;
  late final TextEditingController _empController;
  late final TextEditingController _jobController;
  late final TextEditingController _guardianNameController;
  late final TextEditingController _guardianPhoneController;
  late final TextEditingController _urlController;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _nameController = TextEditingController(text: widget.initialName ?? '');
    _empController = TextEditingController(
      text: widget.initialEmployeeId ?? '',
    );
    _jobController = TextEditingController(
      text: widget.initialJobTitle ?? '',
    );
    _guardianNameController = TextEditingController(
      text: widget.initialGuardianName ?? '',
    );
    _guardianPhoneController = TextEditingController(
      text: widget.initialGuardianPhone ?? '',
    );
    _urlController = TextEditingController(
      text: widget.initialReceiverUrl ?? '',
    );
  }

  @override
  void dispose() {
    _nameController.dispose();
    _empController.dispose();
    _jobController.dispose();
    _guardianNameController.dispose();
    _guardianPhoneController.dispose();
    _urlController.dispose();
    super.dispose();
  }

  Future<void> _handleSave() async {
    setState(() => _saving = true);
    await widget.onSave(
      name: _nameController.text,
      employeeId: _empController.text,
      jobTitle: _jobController.text,
      guardianName: _guardianNameController.text,
      guardianPhone: _guardianPhoneController.text,
    );
    await widget.onSaveReceiverUrl(_urlController.text);
    if (!mounted) {
      return;
    }
    setState(() => _saving = false);
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('설정 저장됨 — 다음 전송부터 적용')),
    );
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppTokens.bgTop,
      appBar: AppBar(
        title: const Text(
          '설정',
          style: TextStyle(fontWeight: FontWeight.w700),
        ),
        surfaceTintColor: Colors.transparent,
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                '작업자 정보',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 4),
              const Text(
                '저장 후 다음 전송부터 관제 대시보드에 표시됩니다.',
                style: TextStyle(color: AppTokens.textSecondary, fontSize: 12),
              ),
              const SizedBox(height: 20),
              TextField(
                controller: _nameController,
                textInputAction: TextInputAction.next,
                maxLength: 40,
                decoration: const InputDecoration(
                  labelText: '작업자 이름',
                  hintText: '홍길동',
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _empController,
                textInputAction: TextInputAction.next,
                maxLength: 40,
                decoration: const InputDecoration(
                  labelText: '사원번호',
                  hintText: 'EMP-1024',
                ),
              ),
              TextField(
                controller: _jobController,
                textInputAction: TextInputAction.next,
                maxLength: 40,
                decoration: const InputDecoration(
                  labelText: '직급 / 직책',
                  hintText: '현장소장 · 안전관리자 · 철근공',
                ),
              ),
              const SizedBox(height: 24),
              const Text(
                '보호자 연락처',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 4),
              const Text(
                'SOS/낙상 발생 시 관제 대시보드에서 보호자에게 문자/전화를 발신합니다.',
                style: TextStyle(color: AppTokens.textSecondary, fontSize: 12),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _guardianNameController,
                textInputAction: TextInputAction.next,
                maxLength: 40,
                decoration: const InputDecoration(
                  labelText: '보호자 이름 / 관계',
                  hintText: '예: 김보호 (배우자)',
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _guardianPhoneController,
                textInputAction: TextInputAction.done,
                keyboardType: TextInputType.phone,
                maxLength: 40,
                decoration: const InputDecoration(
                  labelText: '보호자 전화번호',
                  hintText: '010-1234-5678',
                ),
                onSubmitted: (_) => _handleSave(),
              ),
              const SizedBox(height: 24),
              const Text(
                '연결 설정',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 4),
              const Text(
                '관제 서버 연동 URL · Health 권한 상태. 권한은 "측정 시작" 시 요청됩니다.',
                style: TextStyle(color: AppTokens.textSecondary, fontSize: 12),
              ),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 14,
                ),
                decoration: BoxDecoration(
                  color: AppTokens.softCloud,
                  borderRadius: BorderRadius.circular(AppTokens.rInput),
                  border: Border.all(color: AppTokens.hairlineSoft),
                ),
                child: Row(
                  children: [
                    const Icon(
                      Icons.health_and_safety,
                      color: AppTokens.chipTealFg,
                      size: 20,
                    ),
                    const SizedBox(width: 10),
                    const Text(
                      'Health 권한',
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        color: AppTokens.textPrimary,
                      ),
                    ),
                    const Spacer(),
                    Text(
                      widget.healthAuthorized ? '허용' : '대기',
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        color: widget.healthAuthorized
                            ? AppTokens.ok
                            : AppTokens.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _urlController,
                keyboardType: TextInputType.url,
                autocorrect: false,
                enableSuggestions: false,
                decoration: const InputDecoration(
                  labelText: '연동 서버 URL',
                  hintText: 'https://...trycloudflare.com/api/mock/vital',
                ),
              ),
              const SizedBox(height: 20),
              FilledButton.icon(
                onPressed: _saving ? null : _handleSave,
                icon: const Icon(Icons.save),
                label: Text(_saving ? '저장 중...' : '저장'),
                style: FilledButton.styleFrom(
                  backgroundColor: AppTokens.ink,
                  foregroundColor: Colors.white,
                  minimumSize: const Size.fromHeight(52),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(AppTokens.rButton),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
