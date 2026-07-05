import 'dart:async';
import 'dart:convert';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';
import 'package:geolocator/geolocator.dart';

import 'theme/app_tokens.dart';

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
const double _koreaSouthLat = 32.98;
const double _koreaNorthLat = 38.98;
const double _koreaWestLon = 124.00;
const double _koreaEastLon = 132.10;

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const AdminPhoneApp());
}

class AdminPhoneApp extends StatelessWidget {
  const AdminPhoneApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'VitAlGuard-관리자',
      debugShowCheckedModeBanner: false,
      themeMode: ThemeMode.system,
      theme: _theme(Brightness.light),
      darkTheme: _theme(Brightness.dark),
      home: const AdminHomePage(),
    );
  }

  ThemeData _theme(Brightness brightness) {
    final isDark = brightness == Brightness.dark;
    return ThemeData(
      brightness: brightness,
      colorScheme: ColorScheme.fromSeed(
        seedColor: AppTokens.ink,
        brightness: brightness,
      ),
      scaffoldBackgroundColor: isDark ? AppTokens.ink : AppTokens.bgTop,
      fontFamily: 'Helvetica Neue',
      useMaterial3: true,
    );
  }
}

class AdminHomePage extends StatefulWidget {
  const AdminHomePage({super.key});

  @override
  State<AdminHomePage> createState() => _AdminHomePageState();
}

class _AdminHomePageState extends State<AdminHomePage> {
  static const workers = [
    _WorkerStatus('김도윤', '78 bpm · 98%', '정상', AppTokens.ok),
    _WorkerStatus('박서연', '112 bpm · 94%', '주의', AppTokens.warn),
    _WorkerStatus('이하준', '136 bpm · 89%', '위험', AppTokens.danger),
  ];

  static const cameras = [
    _CameraStatus('북문 게이트', 'CCTV-01 · 진입 12명', 'LIVE', AppTokens.ok),
    _CameraStatus('크레인 하부', 'CCTV-04 · 안전거리 주의', '주의', AppTokens.warn),
    _CameraStatus('AED 존', 'CCTV-08 · 구급함 접근 감지', '확인', AppTokens.chipBlueFg),
  ];

  _WeatherNow? _weatherNow;
  String? _weatherError;
  bool _weatherLoading = false;
  Timer? _weatherTimer;

  @override
  void initState() {
    super.initState();
    unawaited(_refreshWeather());
    _weatherTimer = Timer.periodic(
      const Duration(minutes: 10),
      (_) => unawaited(_refreshWeather()),
    );
  }

  @override
  void dispose() {
    _weatherTimer?.cancel();
    super.dispose();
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

      return Geolocator.getCurrentPosition(desiredAccuracy: LocationAccuracy.high);
    } catch (_) {
      return null;
    }
  }

  bool _isWithinKoreaScope(double lat, double lon) {
    if (lat >= _koreaSouthLat &&
        lat <= _koreaNorthLat &&
        lon >= _koreaWestLon &&
        lon <= _koreaEastLon) {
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

  String _dashboardWeatherPageUrl({double? lat, double? lon}) {
    if (lat == null || lon == null) {
      return _dashboardBaseUrl;
    }
    final latText = lat.toStringAsFixed(6);
    final lonText = lon.toStringAsFixed(6);
    return '$_dashboardBaseUrl/weather?lat=$latText&lon=$lonText';
  }

  Future<void> _openWeather() async {
    final pos = await _currentWeatherPosition();
    final uri = Uri.parse(
      _dashboardWeatherPageUrl(
        lat: pos?.latitude,
        lon: pos?.longitude,
      ),
    );
    bool opened = false;
    try {
      opened = await launchUrl(uri, mode: LaunchMode.inAppWebView);
    } catch (_) {
      // 무시
    }
    if (!opened) {
      try {
        opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
      } catch (_) {
        // 무시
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
    if (_weatherLoading) return;
    final pos = await _currentWeatherPosition();
    if (pos == null) {
      if (mounted) {
        setState(() => _weatherError = '작업 위치를 확인할 수 없어 날씨 조회 보류');
      }
      return;
    }
    if (!mounted) return;
    setState(() => _weatherLoading = true);

    try {
      final snapshot = await _fetchWeatherNow(
        lat: pos.latitude,
        lon: pos.longitude,
      );
      if (!mounted) return;
      setState(() {
        _weatherNow = snapshot;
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
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final textColor = isDark ? Colors.white : AppTokens.ink;
    final subColor = isDark ? AppTokens.stone : AppTokens.textMuted;

    return Scaffold(
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(18, 12, 18, 28),
          children: [
            _Header(
              title: 'VitAlGuard-관리자',
              subtitle: '작업자 관제 · 현장 CCTV · 대시보드 연결됨',
              isDark: isDark,
            ),
            const SizedBox(height: 10),
            _HeroCard(isDark: isDark),
            const SizedBox(height: 10),
            _SiteWeatherCard(
              isDark: isDark,
              weather: _weatherNow,
              weatherLoading: _weatherLoading,
              weatherError: _weatherError,
              onOpenWeather: () => unawaited(_openWeather()),
              onRefresh: () => unawaited(_refreshWeather()),
            ),
            const SizedBox(height: 10),
            Row(
              children: const [
                Expanded(child: _MetricCard(title: '심박', value: '102', unit: 'bpm', accent: AppTokens.danger)),
                SizedBox(width: 8),
                Expanded(child: _MetricCard(title: 'SpO₂', value: '94', unit: '%', accent: AppTokens.chipBlueFg)),
                SizedBox(width: 8),
                Expanded(child: _MetricCard(title: '체온', value: '36.9', unit: '℃', accent: AppTokens.warn)),
              ],
            ),
            const SizedBox(height: 10),
            _Panel(
              title: '작업자 모니터링',
              trailing: 'Worker grid',
              isDark: isDark,
              children: workers.map((worker) => _WorkerRow(worker: worker)).toList(),
            ),
            const SizedBox(height: 10),
            _Panel(
              title: '현장 CCTV',
              trailing: 'Live camera',
              isDark: isDark,
              children: cameras.map((camera) => _CameraRow(camera: camera)).toList(),
            ),
            const SizedBox(height: 10),
            AppCard(
              useGlass: true,
              color: isDark ? Colors.white.withOpacity(0.10) : Colors.white.withOpacity(0.66),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('대시보드 연동', style: TextStyle(color: textColor, fontSize: 20, fontWeight: FontWeight.w900)),
                  const SizedBox(height: 6),
                  Text('localhost:3000 / api / mock / vital', style: TextStyle(color: subColor, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 18),
                  Row(
                    children: [
                      _Pill(label: '수집 시작', filled: true, isDark: isDark),
                      const SizedBox(width: 8),
                      _Pill(label: '낙상 시연', isDark: isDark),
                      const Spacer(),
                      _Pill(label: 'SOS', danger: true, isDark: isDark),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({
    required this.title,
    required this.subtitle,
    required this.isDark,
  });

  final String title;
  final String subtitle;
  final bool isDark;

  @override
  Widget build(BuildContext context) {
    final logo = isDark
        ? 'assets/brand/vitalguard-logo-dark.png'
        : 'assets/brand/vitalguard-logo-light.png';
    final textColor = isDark ? Colors.white : AppTokens.ink;
    return SizedBox(
      height: 58,
      child: Row(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(14),
            child: BackdropFilter(
              filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
              child: Container(
                width: 46,
                height: 46,
                decoration: AppTokens.glassDecoration(radius: 14),
                child: Transform.scale(
                  scale: 1.18,
                  child: Image.asset(logo, fit: BoxFit.cover),
                ),
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: textColor, fontSize: 22, fontWeight: FontWeight.w900),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: isDark ? AppTokens.stone : AppTokens.textMuted, fontWeight: FontWeight.w700),
                ),
              ],
            ),
          ),
          _Pill(label: '설정', isDark: isDark),
        ],
      ),
    );
  }
}

class _HeroCard extends StatelessWidget {
  const _HeroCard({required this.isDark});

  final bool isDark;

  @override
  Widget build(BuildContext context) {
    return AppCard(
      useGlass: true,
      color: isDark ? AppTokens.charcoalGlass : Colors.white.withOpacity(0.72),
      padding: const EdgeInsets.all(18),
      child: SizedBox(
        height: 244,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _Pill(label: 'LIVE SAFETY', isDark: isDark),
            const Spacer(),
            Text(
              'WORK\nSAFE',
              style: TextStyle(
                color: isDark ? Colors.white : AppTokens.ink,
                fontSize: 54,
                height: 1.05,
                fontWeight: FontWeight.w900,
              ),
            ),
            const Spacer(),
            Row(
              children: [
                _Pill(label: '측정 시작', isDark: isDark),
                const Spacer(),
                const Flexible(
                  child: Text(
                    '주의 1 · 위험 1',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.right,
                    style: TextStyle(color: AppTokens.danger, fontWeight: FontWeight.w900),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _SiteWeatherCard extends StatelessWidget {
  const _SiteWeatherCard({
    required this.isDark,
    required this.weather,
    required this.weatherLoading,
    required this.weatherError,
    required this.onOpenWeather,
    required this.onRefresh,
  });

  final bool isDark;
  final _WeatherNow? weather;
  final bool weatherLoading;
  final String? weatherError;
  final VoidCallback onOpenWeather;
  final VoidCallback onRefresh;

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
    final textColor = isDark ? Colors.white : AppTokens.ink;
    final subColor = isDark ? AppTokens.stone : AppTokens.textMuted;

    return AppCard(
      useGlass: true,
      color: isDark ? Colors.white.withOpacity(0.10) : Colors.white.withOpacity(0.66),
      padding: const EdgeInsets.all(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onRefresh,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '작업 구역 기상',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: subColor,
                          fontSize: 13,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        '광주 북구 전체 작업 구역',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: textColor,
                          fontSize: 18,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        '관제 대시보드 날씨',
                        style: TextStyle(
                          color: textColor,
                          fontSize: 16,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                    ),
                    const SizedBox(height: 6),
                    _Pill(label: '탭하여 새로고침', danger: true, isDark: isDark),
                  ],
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
            if (weatherLoading) const SizedBox(height: 8),
            if (weather == null)
              Text(
                '기상 데이터를 불러오지 못했습니다. 카드 탭으로 새로고침하세요.',
                maxLines: 2,
                style: TextStyle(
                  color: subColor,
                  fontWeight: FontWeight.w700,
                  fontSize: 11.5,
                ),
              )
            else
              LayoutBuilder(
                builder: (context, constraints) {
                  final metricItems = <Widget>[
                    _WeatherMetricItem(
                      label: '기온',
                      value: _metricText(weather!.temperatureC, '°C'),
                      sub: '체감 ${_metricText(weather!.apparentTempC, '°C')}',
                    ),
                    _WeatherMetricItem(
                      label: '습도',
                      value: '${weather!.humidityPct.toStringAsFixed(0)} %',
                    ),
                    _WeatherMetricItem(
                      label: '강수량',
                      value: _metricText(weather!.precipitationMm, 'mm/h'),
                    ),
                    _WeatherMetricItem(
                      label: '미세먼지',
                      value: _metricText(weather!.pm10, '㎍/m³'),
                    ),
                    _WeatherMetricItem(
                      label: '초미세먼지',
                      value: _metricText(weather!.pm25, '㎍/m³'),
                    ),
                    _WeatherMetricItem(label: 'UV 지수', value: _metricText(weather!.uvIndex, '')),
                    _WeatherMetricItem(
                      label: '풍속',
                      value: _metricText(weather!.windSpeedKmh, 'km/h'),
                    ),
                  ];
                  return Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: metricItems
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
                  ? '관제 대시보드 상세로 확인'
                  : '마지막 갱신 ${_lastUpdatedText(weather!.updatedAt)}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: subColor,
                fontSize: 11,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 6),
            InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: onOpenWeather,
              child: _Pill(
                label: '관제 대시보드 날씨 열기',
                danger: true,
                isDark: isDark,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MetricCard extends StatelessWidget {
  const _MetricCard({
    required this.title,
    required this.value,
    required this.unit,
    required this.accent,
  });

  final String title;
  final String value;
  final String unit;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return AppCard(
      useGlass: true,
      padding: const EdgeInsets.all(14),
      color: isDark ? Colors.white.withOpacity(0.10) : Colors.white.withOpacity(0.66),
      child: SizedBox(
        height: 76,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(width: 10, height: 10, decoration: BoxDecoration(color: accent, shape: BoxShape.circle)),
                const SizedBox(width: 8),
                Text(title, style: TextStyle(color: isDark ? AppTokens.stone : AppTokens.textMuted, fontWeight: FontWeight.w900)),
              ],
            ),
            const Spacer(),
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: RichText(
                text: TextSpan(
                  text: value,
                  style: TextStyle(color: isDark ? Colors.white : AppTokens.ink, fontSize: 28, fontWeight: FontWeight.w900),
                  children: [
                    TextSpan(text: ' $unit', style: TextStyle(color: accent, fontSize: 13, fontWeight: FontWeight.w900)),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Panel extends StatelessWidget {
  const _Panel({
    required this.title,
    required this.trailing,
    required this.children,
    required this.isDark,
  });

  final String title;
  final String trailing;
  final List<Widget> children;
  final bool isDark;

  @override
  Widget build(BuildContext context) {
    return AppCard(
      useGlass: true,
      color: isDark ? Colors.white.withOpacity(0.10) : Colors.white.withOpacity(0.66),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: isDark ? Colors.white : AppTokens.ink, fontSize: 20, fontWeight: FontWeight.w900),
                ),
              ),
              const SizedBox(width: 10),
              Text(
                trailing,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: isDark ? AppTokens.stone : AppTokens.textMuted, fontWeight: FontWeight.w800),
              ),
            ],
          ),
          const SizedBox(height: 18),
          for (var index = 0; index < children.length; index++) ...[
            children[index],
            if (index != children.length - 1) const SizedBox(height: 8),
          ],
        ],
      ),
    );
  }
}

class _WorkerRow extends StatelessWidget {
  const _WorkerRow({required this.worker});

  final _WorkerStatus worker;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return _GlassRow(
      leadingColor: worker.color,
      title: worker.name,
      subtitle: worker.metrics,
      trailing: worker.status,
      trailingColor: worker.color,
      isDark: isDark,
    );
  }
}

class _CameraRow extends StatelessWidget {
  const _CameraRow({required this.camera});

  final _CameraStatus camera;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return _GlassRow(
      leadingColor: camera.color,
      title: camera.name,
      subtitle: camera.meta,
      trailing: camera.state,
      trailingColor: camera.color,
      isDark: isDark,
      cameraPreview: true,
    );
  }
}

class _GlassRow extends StatelessWidget {
  const _GlassRow({
    required this.leadingColor,
    required this.title,
    required this.subtitle,
    required this.trailing,
    required this.trailingColor,
    required this.isDark,
    this.cameraPreview = false,
  });

  final Color leadingColor;
  final String title;
  final String subtitle;
  final String trailing;
  final Color trailingColor;
  final bool isDark;
  final bool cameraPreview;

  @override
  Widget build(BuildContext context) {
    final lead = cameraPreview
        ? Container(
            width: 66,
            height: 38,
            decoration: BoxDecoration(
              color: isDark ? Colors.black.withOpacity(0.34) : const Color(0xE8EAEFF2),
              borderRadius: BorderRadius.circular(15),
              border: Border.all(color: AppTokens.glassBorder),
            ),
            alignment: Alignment.topLeft,
            padding: const EdgeInsets.all(9),
            child: Container(width: 8, height: 8, decoration: BoxDecoration(color: leadingColor, shape: BoxShape.circle)),
          )
        : Container(width: 10, height: 10, decoration: BoxDecoration(color: leadingColor, shape: BoxShape.circle));

    return ClipRRect(
      borderRadius: BorderRadius.circular(24),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
        child: Container(
          constraints: const BoxConstraints(minHeight: 54),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: isDark ? Colors.black.withOpacity(0.18) : Colors.white.withOpacity(0.56),
            borderRadius: BorderRadius.circular(24),
            border: Border.all(color: AppTokens.glassBorder, width: 1.2),
          ),
          child: Row(
            children: [
              lead,
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: isDark ? Colors.white : AppTokens.ink, fontSize: 15, fontWeight: FontWeight.w900),
                    ),
                    if (cameraPreview) ...[
                      const SizedBox(height: 3),
                      Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: isDark ? AppTokens.stone : AppTokens.textMuted, fontSize: 11, fontWeight: FontWeight.w700),
                      ),
                    ],
                  ],
                ),
              ),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    trailing,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: trailingColor, fontWeight: FontWeight.w900),
                  ),
                  if (!cameraPreview) ...[
                    const SizedBox(height: 3),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: isDark ? AppTokens.stone : AppTokens.textMuted, fontWeight: FontWeight.w900),
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Pill extends StatelessWidget {
  const _Pill({
    required this.label,
    required this.isDark,
    this.filled = false,
    this.danger = false,
  });

  final String label;
  final bool isDark;
  final bool filled;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final bg = danger
        ? AppTokens.danger
        : filled
            ? AppTokens.ink
            : isDark
                ? Colors.white.withOpacity(0.10)
                : Colors.white.withOpacity(0.72);
    final fg = (filled || danger) ? Colors.white : (isDark ? Colors.white : AppTokens.ink);
    return Container(
      height: 36,
      padding: const EdgeInsets.symmetric(horizontal: 20),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(AppTokens.rChip),
        border: Border.all(color: AppTokens.glassBorder),
      ),
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(color: fg, fontWeight: FontWeight.w900),
      ),
    );
  }
}

class _WorkerStatus {
  const _WorkerStatus(this.name, this.metrics, this.status, this.color);

  final String name;
  final String metrics;
  final String status;
  final Color color;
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

class _CameraStatus {
  const _CameraStatus(this.name, this.meta, this.state, this.color);

  final String name;
  final String meta;
  final String state;
  final Color color;
}
