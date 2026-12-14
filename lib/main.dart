import 'package:flutter/material.dart';

import 'screens/home_screen.dart';

void main() => runApp(const LifeStoryApp());

/// 配色：暖色纸张感，高对比，字大
class AppColors {
  static const paper = Color(0xFFFAF6EF);
  static const ink = Color(0xFF2B2420);
  static const inkSoft = Color(0xFF6B5E55);
  static const accent = Color(0xFFB5542D); // 赭红
  static const bubbleAi = Colors.white;
  static const bubbleMe = Color(0xFFF3E1D3);
  static const line = Color(0xFFE6DCCF);
}

class LifeStoryApp extends StatelessWidget {
  const LifeStoryApp({super.key});

  @override
  Widget build(BuildContext context) {
    final base = ThemeData(
      useMaterial3: true,
      colorScheme: ColorScheme.fromSeed(
        seedColor: AppColors.accent,
        primary: AppColors.accent,
        surface: AppColors.paper,
      ),
      scaffoldBackgroundColor: AppColors.paper,
    );
    return MaterialApp(
      title: '人生故事',
      debugShowCheckedModeBanner: false,
      theme: base.copyWith(
        textTheme: base.textTheme.apply(bodyColor: AppColors.ink, displayColor: AppColors.ink).copyWith(
              bodyLarge: const TextStyle(fontSize: 20, height: 1.6, color: AppColors.ink),
              bodyMedium: const TextStyle(fontSize: 18, height: 1.5, color: AppColors.ink),
              titleLarge: const TextStyle(fontSize: 24, fontWeight: FontWeight.w600, color: AppColors.ink),
            ),
        appBarTheme: const AppBarTheme(
          backgroundColor: AppColors.paper,
          foregroundColor: AppColors.ink,
          elevation: 0,
          centerTitle: true,
          titleTextStyle: TextStyle(fontSize: 22, fontWeight: FontWeight.w600, color: AppColors.ink),
        ),
        filledButtonTheme: FilledButtonThemeData(
          style: FilledButton.styleFrom(
            minimumSize: const Size(64, 56),
            textStyle: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          ),
        ),
        outlinedButtonTheme: OutlinedButtonThemeData(
          style: OutlinedButton.styleFrom(
            minimumSize: const Size(64, 52),
            foregroundColor: AppColors.ink,
            side: const BorderSide(color: AppColors.line, width: 1.5),
            textStyle: const TextStyle(fontSize: 18),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          ),
        ),
      ),
      home: const HomeScreen(),
    );
  }
}
