import 'package:flutter/services.dart';
import 'package:flutter_tts/flutter_tts.dart';

class AssistiveTtsManager {
  final FlutterTts _tts = FlutterTts();

  String _lastGuidanceState = '';
  DateTime _lastGuidanceTime = DateTime.fromMillisecondsSinceEpoch(0);
  bool _isSpeakingPriorityResult = false;
  int _consecutiveReadyCount = 0;

  // Jeda minimum sebelum mengulang instruksi suara untuk kondisi yang sama
  final Duration repeatCooldown;

  AssistiveTtsManager({
    this.repeatCooldown = const Duration(seconds: 5),
  });

  Future<void> initialize() async {
    await _tts.setLanguage('id-ID');
    await _tts.setSpeechRate(0.46);
    await _tts.setVolume(1.0);
    await _tts.setPitch(1.0);
    await _tts.awaitSpeakCompletion(true);

    _tts.setCompletionHandler(() {
      _isSpeakingPriorityResult = false;
    });

    _tts.setCancelHandler(() {
      _isSpeakingPriorityResult = false;
    });

    _tts.setErrorHandler((_) {
      _isSpeakingPriorityResult = false;
    });
  }

  /// Menangani respons status dari endpoint /guide (panduan real-time).
  /// Mengembalikan `true` jika posisi kamera sudah stabil READY selama 2 siklus
  /// sehingga aplikasi dapat memicu pengambilan gambar /ocr secara otomatis.
  Future<bool> handleGuidanceState({
    required String state,
    required String guidanceText,
    bool enableHaptics = true,
  }) async {
    // Jangan ganggu jika sedang membacakan hasil informasi produk
    if (_isSpeakingPriorityResult) {
      return false;
    }

    if (state == 'READY') {
      _consecutiveReadyCount++;
    } else {
      _consecutiveReadyCount = 0;
    }

    final now = DateTime.now();
    final isSameState = state == _lastGuidanceState;
    final isCooldownActive = now.difference(_lastGuidanceTime) < repeatCooldown;

    // Anti-repetisi: lewati suara jika status belum berubah dan cooldown belum habis
    if (!isSameState || !isCooldownActive) {
      _lastGuidanceState = state;
      _lastGuidanceTime = now;

      if (enableHaptics) {
        if (state == 'READY') {
          await HapticFeedback.mediumImpact();
        } else if (state == 'CROPPED' || state == 'TOO_SMALL') {
          await HapticFeedback.selectionClick();
        }
      }

      if (guidanceText.isNotEmpty) {
        await _tts.stop();
        await _tts.speak(guidanceText);
      }
    }

    // Picu auto-capture setelah posisi READY stabil minimal 2 kali pemeriksaan
    return _consecutiveReadyCount >= 2;
  }

  /// Membacakan hasil utama ekstraksi OCR dengan prioritas tertinggi.
  Future<void> speakOcrResult(
    String text, {
    bool isSuccess = true,
    bool enableHaptics = true,
  }) async {
    if (text.trim().isEmpty) return;

    _consecutiveReadyCount = 0;
    _isSpeakingPriorityResult = true;

    if (enableHaptics) {
      if (isSuccess) {
        await HapticFeedback.heavyImpact();
      } else {
        await HapticFeedback.lightImpact();
      }
    }

    await _tts.stop();
    await _tts.speak(text);
    _isSpeakingPriorityResult = false;
  }

  /// Reset status saat pengguna berpindah mode (misal dari Baca Teks ke Kenali Objek)
  Future<void> reset() async {
    _lastGuidanceState = '';
    _consecutiveReadyCount = 0;
    _isSpeakingPriorityResult = false;
    await _tts.stop();
  }

  Future<void> dispose() async {
    await _tts.stop();
  }
}