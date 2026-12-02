import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'pages/camera_page.dart';

const Color frost = Color(0xFFE6F1FA);
const Color icedDenim = Color(0xFF5798D7);
const Color pistachio = Color(0xFFB9C255);
const Color navy = Color(0xFF10243E);
const Color slate = Color(0xFF4A6484);

void main() {
  WidgetsFlutterBinding.ensureInitialized();

  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: frost,
      statusBarIconBrightness: Brightness.dark,
      systemNavigationBarColor: frost,
      systemNavigationBarIconBrightness: Brightness.dark,
    ),
  );

  runApp(const SmartAssistVision());
}

class SmartAssistVision extends StatelessWidget {
  const SmartAssistVision({super.key});

  @override
  Widget build(BuildContext context) {
    final colorScheme = ColorScheme.fromSeed(
      seedColor: icedDenim,
      brightness: Brightness.light,
    ).copyWith(
      primary: icedDenim,
      onPrimary: navy,
      secondary: pistachio,
      onSecondary: navy,
      surface: frost,
      onSurface: navy,
      outline: slate,
    );

    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'SmartAssist Vision',
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: colorScheme,
        scaffoldBackgroundColor: frost,
        appBarTheme: const AppBarTheme(
          backgroundColor: frost,
          foregroundColor: navy,
          elevation: 0,
          centerTitle: true,
          titleTextStyle: TextStyle(
            color: navy,
            fontSize: 20,
            fontWeight: FontWeight.bold,
          ),
        ),
        switchTheme: SwitchThemeData(
          thumbColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.selected)) {
              return navy;
            }
            return slate;
          }),
          trackColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.selected)) {
              return pistachio;
            }
            return Colors.white;
          }),
        ),
        elevatedButtonTheme: ElevatedButtonThemeData(
          style: ElevatedButton.styleFrom(
            backgroundColor: icedDenim,
            foregroundColor: navy,
            disabledBackgroundColor: slate.withValues(alpha: 0.25),
            disabledForegroundColor: slate,
            elevation: 0,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
            ),
            textStyle: const TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.bold,
            ),
          ),
        ),
      ),
      home: const CameraPage(),
    );
  }
}
