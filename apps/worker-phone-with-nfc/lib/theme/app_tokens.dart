import 'package:flutter/material.dart';
import 'dart:ui';

// 작업자 폰 앱 디자인 토큰 — DESIGN-nike.md 기준의 단색 UI + pill 액션.
class AppTokens {
  AppTokens._();

  // 배경: 순백 캔버스와 Nike soft-cloud gray.
  static const bgTop = Color(0xFFFFFFFF);
  static const bgBottom = Color(0xFFF5F5F5);
  static const bgTopApple = Color(0xFFFFFFFF);
  static const bgBottomApple = Color(0xFFF5F5F5);

  // 표면/텍스트
  static const ink = Color(0xFF111111);
  static const softCloud = Color(0xFFF5F5F5);
  static const canvas = Color(0xFFFFFFFF);
  static const charcoalBlack = Color(0xFF212124);
  static const charcoalGlass = Color(0xDE212124);
  static const textPrimary = Color(0xFF111111);
  static const textSecondary = Color(0xFF39393B);
  static const textMuted = Color(0xFF707072);
  static const stone = Color(0xFF9E9EA0);
  static const hairline = Color(0xFFCACACB);
  static const hairlineSoft = Color(0xFFE5E5E5);

  // 강조/의미 색상
  static const surfaceDark = Color(0xFF111111);
  static const accentSecondary = Color(0xFF39393B);
  static const ok = Color(0xFF007D48);
  static const warn = Color(0xFFB46A00);
  static const danger = Color(0xFFD30005);
  static const sale = Color(0xFFD30005);

  // 평면 표면.
  static const surface = Color(0xFFF5F5F5);
  static const chipSurface = Color(0xFF111111);

  // 의미 색상은 작게만 사용한다.
  static const chipRedBg = Color(0xFFFFFFFF);
  static const chipRedFg = Color(0xFFD30005);
  static const chipBlueBg = Color(0xFFF5F5F5);
  static const chipBlueFg = Color(0xFF1151FF);
  static const chipOrangeBg = Color(0xFFF5F5F5);
  static const chipOrangeFg = Color(0xFFB46A00);
  static const chipTealBg = Color(0xFFF5F5F5);
  static const chipTealFg = Color(0xFF007D48);

  // 라운드 — iOS 특유의 continuous rounded rectangle 느낌.
  static const rCard = 28.0;
  static const rChip = 999.0;
  static const rButton = 30.0;
  static const rInput = 24.0;

  // Liquid Glass 계열 반투명 표면
  static const Color glassFill = Color(0xA8FFFFFF);
  static const Color glassBorder = Color(0xB8FFFFFF);
  static const Color glassShadow = Color(0x18000000);

  static const cardShadow = <BoxShadow>[
    BoxShadow(
      color: glassShadow,
      blurRadius: 22,
      offset: Offset(0, 10),
    ),
  ];

  static const bgGradient = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: [bgTop, bgBottom],
  );
  static const bgGradientApple = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: [bgTopApple, bgBottomApple],
  );

  static BoxDecoration glassDecoration({double radius = rCard}) {
    return BoxDecoration(
      color: glassFill,
      borderRadius: BorderRadius.circular(radius),
      border: Border.all(color: glassBorder),
      boxShadow: const [
        BoxShadow(
          color: glassShadow,
          blurRadius: 24,
          spreadRadius: 0,
          offset: Offset(0, 10),
        ),
      ],
    );
  }
}

// 평면 카드 — Nike식으로 그림자 없이 hairline만 사용.
class AppCard extends StatelessWidget {
  const AppCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(18),
    this.color,
    this.useGlass = false,
  });

  final Widget child;
  final EdgeInsets padding;
  final Color? color;
  final bool useGlass;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(AppTokens.rCard),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: useGlass ? 18 : 12, sigmaY: useGlass ? 18 : 12),
        child: _FlatCardShell(padding: padding, color: color, child: child),
      ),
    );
  }
}

class _FlatCardShell extends StatelessWidget {
  const _FlatCardShell({
    required this.child,
    required this.padding,
    this.color,
  });

  final Widget child;
  final EdgeInsets padding;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: padding,
      decoration: BoxDecoration(
        color: color ?? AppTokens.glassFill,
        borderRadius: BorderRadius.circular(AppTokens.rCard),
        border: Border.all(color: AppTokens.glassBorder, width: 1.2),
        boxShadow: AppTokens.cardShadow,
      ),
      child: child,
    );
  }
}

// pill/circle 아이콘 칩
class IconChip extends StatelessWidget {
  const IconChip({
    super.key,
    required this.icon,
    required this.bg,
    required this.fg,
    this.size = 44,
    this.borderColor = Colors.transparent,
  });

  final IconData icon;
  final Color bg;
  final Color fg;
  final double size;
  final Color borderColor;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(AppTokens.rChip),
        border: Border.all(color: borderColor),
      ),
      child: Icon(icon, color: fg, size: size * 0.5),
    );
  }
}
