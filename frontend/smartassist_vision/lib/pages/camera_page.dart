
import 'dart:async';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:image/image.dart' as img;

import '../services/vision_api_service.dart';

const Color frost = Color(0xFFE6F1FA);
const Color icedDenim = Color(0xFF5798D7);
const Color pistachio = Color(0xFFB9C255);
const Color navy = Color(0xFF10243E);
const Color slate = Color(0xFF4A6484);

class DetectedBox {
  final double x1;
  final double y1;
  final double x2;
  final double y2;
  final double conf;

  const DetectedBox({
    required this.x1,
    required this.y1,
    required this.x2,
    required this.y2,
    required this.conf,
  });

  factory DetectedBox.fromMap(Map<dynamic, dynamic> map) {
    return DetectedBox(
      x1: (map['x1'] as num?)?.toDouble() ?? 0,
      y1: (map['y1'] as num?)?.toDouble() ?? 0,
      x2: (map['x2'] as num?)?.toDouble() ?? 0,
      y2: (map['y2'] as num?)?.toDouble() ?? 0,
      conf: (map['conf'] as num?)?.toDouble() ?? 0,
    );
  }
}

class CameraPage extends StatefulWidget {
  const CameraPage({super.key});

  @override
  State<CameraPage> createState() => _CameraPageState();
}

class _CameraPageState extends State<CameraPage>
    with WidgetsBindingObserver {
  CameraController? _cameraController;

  final VisionApiService _apiService = VisionApiService();
  final FlutterTts _tts = FlutterTts();

  Timer? _resumeGuidanceTimer;

  bool _isCameraReady = false;
  bool _isGuiding = false;
  bool _isProcessing = false;
  bool _isStartingStream = false;
  bool _autoGuideEnabled = true;
  bool _isInitializingCamera = false;

  DateTime _lastSampleTime =
      DateTime.fromMillisecondsSinceEpoch(0);

  DateTime _postOcrPauseUntil =
      DateTime.fromMillisecondsSinceEpoch(0);

  static const Duration _samplingInterval =
      Duration(milliseconds: 1400);

  static const Duration _ocrPause =
      Duration(seconds: 6);

  String? _errorMessage;

  String _resultText = '';

  String _statusMessage =
      'Arahkan kamera ke bagian depan kemasan.';

  String _currentGuidanceState = 'NO_TEXT';

  String _lastSpokenGuidance = '';

  int _readyStreak = 0;

  List<DetectedBox> _detectedBoxes = [];

  bool _roiDetected = false;

  @override
  void initState() {
    super.initState();

    WidgetsBinding.instance.addObserver(this);

    _initializeAssistant();
  }

  // ============================================================
  // 1. INISIALISASI APLIKASI
  // ============================================================

  Future<void> _initializeAssistant() async {
    try {
      await _initializeTts();
    } catch (e) {
      debugPrint('Inisialisasi TTS gagal: $e');
    }

    if (mounted) {
      await _initializeCamera();
    }
  }

  Future<void> _initializeTts() async {
    await _tts.setLanguage('id-ID');
    await _tts.setSpeechRate(0.45);
    await _tts.setVolume(1.0);
    await _tts.setPitch(1.0);
    await _tts.awaitSpeakCompletion(true);
  }

  Future<void> _initializeCamera() async {
    if (_isInitializingCamera) return;

    _isInitializingCamera = true;

    CameraController? controller;

    try {
      if (mounted) {
        setState(() {
          _isCameraReady = false;
          _errorMessage = null;
        });
      }

      final cameras = await availableCameras();

      if (cameras.isEmpty) {
        throw Exception('Kamera tidak ditemukan.');
      }

      final backCamera = cameras.firstWhere(
        (camera) =>
            camera.lensDirection == CameraLensDirection.back,
        orElse: () => cameras.first,
      );

      controller = CameraController(
        backCamera,
        ResolutionPreset.high,
        enableAudio: false,
        imageFormatGroup: ImageFormatGroup.yuv420,
      );

      _cameraController = controller;

      await controller.initialize();

      if (!mounted || _cameraController != controller) {
        await controller.dispose();
        return;
      }

      setState(() {
        _isCameraReady = true;
        _statusMessage =
            'Arahkan kamera ke bagian depan kemasan.';
      });

      if (_autoGuideEnabled) {
        await _startGuidanceStream();
      }
    } catch (e) {
      if (controller != null) {
        try {
          await controller.dispose();
        } catch (_) {}
      }

      if (!mounted) return;

      _cameraController = null;

      setState(() {
        _errorMessage = e.toString();
        _isCameraReady = false;
      });
    } finally {
      _isInitializingCamera = false;
    }
  }

  // ============================================================
  // 2. IMAGE STREAM
  // ============================================================

  Future<void> _startGuidanceStream() async {
    final controller = _cameraController;

    if (controller == null ||
        !controller.value.isInitialized ||
        _isProcessing ||
        !_autoGuideEnabled ||
        _isStartingStream ||
        controller.value.isStreamingImages) {
      return;
    }

    _isStartingStream = true;

    try {
      _readyStreak = 0;

      _lastSampleTime =
          DateTime.fromMillisecondsSinceEpoch(0);

      await controller.startImageStream(_onCameraImage);

      if (!mounted) return;

      setState(() {
        _statusMessage =
            'Mencari area tulisan pada kemasan...';
      });
    } catch (e) {
      debugPrint('Gagal memulai image stream: $e');

      if (mounted) {
        setState(() {
          _statusMessage =
              'Panduan kamera gagal dimulai.';
        });
      }
    } finally {
      _isStartingStream = false;
    }
  }

  Future<void> _stopGuidanceStream() async {
    final controller = _cameraController;

    if (controller == null) return;

    try {
      if (controller.value.isStreamingImages) {
        await controller.stopImageStream();
      }
    } catch (e) {
      debugPrint('Gagal menghentikan image stream: $e');
    }
  }

  // ============================================================
  // 3. MENERIMA FRAME KAMERA
  // ============================================================

  void _onCameraImage(CameraImage cameraImage) {
    if (!_autoGuideEnabled ||
        _isProcessing ||
        _isGuiding) {
      return;
    }

    final now = DateTime.now();

    if (now.isBefore(_postOcrPauseUntil)) return;

    if (now.difference(_lastSampleTime) <
        _samplingInterval) {
      return;
    }

    _lastSampleTime = now;

    _isGuiding = true;

    unawaited(_analyzeCameraFrame(cameraImage));
  }

  // ============================================================
  // 4. KONVERSI YUV420 KE JPEG
  // ============================================================

  Uint8List? _convertYuv420ToJpeg(
    CameraImage cameraImage,
  ) {
    try {
      if (cameraImage.planes.length < 3) {
        debugPrint('Frame bukan format YUV420 tiga plane.');
        return null;
      }

      final width = cameraImage.width;
      final height = cameraImage.height;

      final yPlane = cameraImage.planes[0];
      final uPlane = cameraImage.planes[1];
      final vPlane = cameraImage.planes[2];

      final rgbImage = img.Image(
        width: width,
        height: height,
      );

      for (int y = 0; y < height; y++) {
        for (int x = 0; x < width; x++) {
          final yIndex =
              y * yPlane.bytesPerRow +
              x * (yPlane.bytesPerPixel ?? 1);

          final uvX = x ~/ 2;
          final uvY = y ~/ 2;

          final uIndex =
              uvY * uPlane.bytesPerRow +
              uvX * (uPlane.bytesPerPixel ?? 1);

          final vIndex =
              uvY * vPlane.bytesPerRow +
              uvX * (vPlane.bytesPerPixel ?? 1);

          if (yIndex >= yPlane.bytes.length ||
              uIndex >= uPlane.bytes.length ||
              vIndex >= vPlane.bytes.length) {
            continue;
          }

          final yValue = yPlane.bytes[yIndex];
          final uValue = uPlane.bytes[uIndex];
          final vValue = vPlane.bytes[vIndex];

          final yAdjusted = (yValue - 16).clamp(0, 255);
          final uAdjusted = uValue - 128;
          final vAdjusted = vValue - 128;

          final r = (
            1.164 * yAdjusted +
            1.596 * vAdjusted
          ).round().clamp(0, 255);

          final g = (
            1.164 * yAdjusted -
            0.392 * uAdjusted -
            0.813 * vAdjusted
          ).round().clamp(0, 255);

          final b = (
            1.164 * yAdjusted +
            2.017 * uAdjusted
          ).round().clamp(0, 255);

          rgbImage.setPixelRgb(x, y, r, g, b);
        }
      }

      // Mengikuti orientasi sensor kamera.
      final rotation =
          _cameraController?.description.sensorOrientation ?? 0;

      img.Image orientedImage = rgbImage;

      if (rotation != 0) {
        orientedImage = img.copyRotate(
          rgbImage,
          angle: rotation,
        );
      }

      // Memperkecil gambar agar pengiriman lebih ringan.
      if (orientedImage.width > 640) {
        orientedImage = img.copyResize(
          orientedImage,
          width: 640,
        );
      }

      return Uint8List.fromList(
        img.encodeJpg(
          orientedImage,
          quality: 70,
        ),
      );
    } catch (e) {
      debugPrint('Konversi frame gagal: $e');
      return null;
    }
  }

  // ============================================================
  // 5. PANDUAN KAMERA MELALUI ENDPOINT /guide
  // ============================================================

  Future<void> _analyzeCameraFrame(
    CameraImage cameraImage,
  ) async {
    try {
      final jpegBytes =
          _convertYuv420ToJpeg(cameraImage);

      if (jpegBytes == null || jpegBytes.isEmpty) {
        return;
      }

      final response =
          await _apiService.guideCameraBytes(jpegBytes);

      final result = Map<String, dynamic>.from(
        response['result'] ?? {},
      );

      final state =
          (result['state'] ?? 'NO_TEXT').toString();

      final guidance = (
        result['guidance_text'] ??
        'Arahkan kamera ke bagian depan kemasan.'
      ).toString();

      final parsedBoxes = <DetectedBox>[];

      final rawBoxes = result['boxes'];

      if (rawBoxes is List) {
        for (final item in rawBoxes) {
          if (item is Map) {
            parsedBoxes.add(
              DetectedBox.fromMap(item),
            );
          }
        }
      }

      if (!mounted) return;

      setState(() {
        _currentGuidanceState = state;
        _detectedBoxes = parsedBoxes;
        _statusMessage = guidance;
      });

      // Membacakan instruksi hanya ketika pesannya berubah.
      if (guidance != _lastSpokenGuidance) {
        _lastSpokenGuidance = guidance;

        await _tts.stop();
        await _tts.speak(guidance);
      }

      if (!mounted) return;

      // Dua frame READY berturut-turut sebelum pemindaian otomatis.
      if (state == 'READY') {
        _readyStreak++;
      } else {
        _readyStreak = 0;
      }

      if (_readyStreak >= 2 &&
          !_isProcessing &&
          _autoGuideEnabled) {
        await _processImage(isAutoTriggered: true);
      }
    } catch (e) {
      debugPrint('Analisis panduan gagal: $e');

      if (mounted) {
        setState(() {
          _statusMessage =
              'Koneksi panduan terganggu. Periksa server.';
        });
      }
    } finally {
      _isGuiding = false;
    }
  }

  // ============================================================
  // 6. PENGAMBILAN GAMBAR DAN OCR
  // ============================================================

  Future<void> _processImage({
    bool isAutoTriggered = false,
  }) async {
    final controller = _cameraController;

    if (controller == null ||
        !controller.value.isInitialized ||
        _isProcessing) {
      return;
    }

    _isProcessing = true;
    _readyStreak = 0;

    _resumeGuidanceTimer?.cancel();

    try {
      if (mounted) {
        setState(() {
          _resultText = '';
          _detectedBoxes = [];
          _roiDetected = false;

          _statusMessage = isAutoTriggered
              ? 'Posisi tulisan siap. Mengambil gambar...'
              : 'Mengambil gambar...';
        });
      }

      // Hentikan stream sebelum mengambil foto.
      await _stopGuidanceStream();

      await _tts.stop();

      final image = await controller.takePicture();

      if (!mounted) return;

      setState(() {
        _statusMessage =
            'Sedang membaca teks pada kemasan...';
      });

      // Hanya menggunakan endpoint OCR.
      final response = await _apiService.readText(image);

      final result = Map<String, dynamic>.from(
        response['result'] ?? {},
      );

      final outputText =
          (result['text'] ?? '').toString().trim();

      final state = (
        result['state'] ??
        (outputText.isNotEmpty
            ? 'OCR_SUCCESS'
            : 'OCR_FAILED')
      ).toString();

      final parsedBoxes = <DetectedBox>[];

      final rawBoxes = result['boxes'];

      if (rawBoxes is List) {
        for (final item in rawBoxes) {
          if (item is Map) {
            parsedBoxes.add(
              DetectedBox.fromMap(item),
            );
          }
        }
      }

      final hasRoi = result['roi_detected'] == true;

      final output = outputText.isNotEmpty
          ? outputText
          : (
              result['message'] ??
              'Tidak ada teks yang berhasil dibaca.'
            ).toString();

      if (!mounted) return;

      setState(() {
        _resultText = output;
        _detectedBoxes = parsedBoxes;
        _roiDetected = hasRoi;
        _currentGuidanceState = state;

        _statusMessage = outputText.isNotEmpty
            ? 'Pembacaan teks selesai.'
            : 'Teks belum berhasil dibaca. Silakan coba lagi.';
      });

      // Getaran singkat ketika proses OCR berhasil.
      if (outputText.isNotEmpty) {
        await HapticFeedback.mediumImpact();
      }

      // Membacakan hasil OCR.
      await _tts.stop();
      await _tts.speak(output);
    } catch (e) {
      debugPrint('Pemrosesan OCR gagal: $e');

      if (!mounted) return;

      setState(() {
        _resultText =
            'Terjadi kesalahan saat memproses gambar.';

        _currentGuidanceState = 'OCR_FAILED';
        _statusMessage =
            'Pemrosesan gagal. Silakan coba kembali.';
      });

      await _tts.stop();

      await _tts.speak(
        'Pemrosesan gambar gagal. Silakan coba kembali.',
      );
    } finally {
      _isProcessing = false;

      if (mounted) {
        setState(() {});
      }

      // Beri jeda sebelum panduan otomatis dimulai kembali.
      if (_autoGuideEnabled && mounted) {
        _postOcrPauseUntil =
            DateTime.now().add(_ocrPause);

        _resumeGuidanceTimer?.cancel();

        _resumeGuidanceTimer = Timer(
          _ocrPause,
          () async {
            if (!mounted ||
                !_autoGuideEnabled ||
                _isProcessing) {
              return;
            }

            _lastSpokenGuidance = '';
            _readyStreak = 0;

            await _startGuidanceStream();
          },
        );
      }
    }
  }

  // ============================================================
  // 7. PENGATURAN PANDUAN DAN SUARA
  // ============================================================

  Future<void> _speakResult() async {
    if (_resultText.isEmpty) return;

    await _tts.stop();
    await _tts.speak(_resultText);
  }

  Future<void> _toggleAutoGuide(bool enabled) async {
    if (_isProcessing) return;

    setState(() {
      _autoGuideEnabled = enabled;
    });

    if (enabled) {
      _lastSpokenGuidance = '';
      _readyStreak = 0;

      await _startGuidanceStream();
    } else {
      _resumeGuidanceTimer?.cancel();

      await _stopGuidanceStream();
      await _tts.stop();

      if (!mounted) return;

      setState(() {
        _statusMessage =
            'Panduan suara otomatis dinonaktifkan.';
      });
    }
  }

  // ============================================================
  // 8. STATUS DAN WARNA
  // ============================================================

  Color get _stateAccentColor {
  switch (_currentGuidanceState) {
    case 'READY':
    case 'OCR_SUCCESS':
      return pistachio;

    case 'BLURRY':
    case 'CROPPED':
    case 'TOO_SMALL':
      return icedDenim;
    case 'OCR_FAILED':
      return const Color(0xFFC56B60);

    default:
      return slate;
    }
  }

  String get _stateBadgeLabel {
    switch (_currentGuidanceState) {
      case 'READY':
        return 'POSISI SIAP';

      case 'OCR_SUCCESS':
        return 'TEKS TERBACA';

      case 'OCR_FAILED':
        return 'GAGAL MEMBACA';

      case 'BLURRY':
        return 'KURANG FOKUS';

      case 'CROPPED':
        return 'TEKS TERPOTONG';

      case 'TOO_SMALL':
        return 'TERLALU JAUH';

      default:
        return 'MENCARI TEKS';
    }
  }

  // ============================================================
  // 9. LIFECYCLE APLIKASI
  // ============================================================

  Future<void> _handleCameraPause() async {
    _resumeGuidanceTimer?.cancel();

    final controller = _cameraController;

    _cameraController = null;
    _isCameraReady = false;
    _isGuiding = false;
    _isStartingStream = false;

    if (mounted) {
      setState(() {});
    }

    if (controller != null) {
      try {
        await controller.dispose();
      } catch (e) {
        debugPrint('Dispose kamera gagal: $e');
      }
    }
  }

  @override
  void didChangeAppLifecycleState(
    AppLifecycleState state,
  ) {
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused) {
      unawaited(_handleCameraPause());
    } else if (state == AppLifecycleState.resumed) {
      if (_cameraController == null &&
          !_isInitializingCamera) {
        unawaited(_initializeCamera());
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);

    _resumeGuidanceTimer?.cancel();

    final controller = _cameraController;

    if (controller != null) {
      unawaited(controller.dispose());
    }

    unawaited(_tts.stop());

    super.dispose();
  }

  // ============================================================
  // 10. TAMPILAN UTAMA
  // ============================================================

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('SmartAssist Vision'),
        leading: Padding(
          padding: const EdgeInsets.only(left: 14),
          child: Icon(
            Icons.document_scanner_rounded,
            color: icedDenim,
            size: 27,
          ),
        ),
      ),
      body: SafeArea(
        child: Column(
          children: [
            _buildIntro(),

            _buildGuideControl(),

            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(
                  16,
                  10,
                  16,
                  8,
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(22),
                  child: Container(
                    color: navy,
                    width: double.infinity,
                    child: _buildCameraPreview(),
                  ),
                ),
              ),
            ),

            _buildStatusPanel(),

            if (_resultText.isNotEmpty)
              _buildResultCard(),

            _buildScanButton(),
          ],
        ),
      ),
    );
  }

  // ============================================================
  // 11. HEADER
  // ============================================================

  Widget _buildIntro() {
    return const Padding(
      padding: EdgeInsets.fromLTRB(20, 2, 20, 8),
      child: Column(
        children: [
          Text(
            'Pembaca Teks Kemasan Produk',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: navy,
              fontSize: 17,
              fontWeight: FontWeight.bold,
            ),
          ),
          SizedBox(height: 4),
          Text(
            'Arahkan kamera untuk membantu membaca informasi pada kemasan.',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: slate,
              fontSize: 12,
              height: 1.4,
            ),
          ),
        ],
      ),
    );
  }

  // ============================================================
  // 12. KONTROL PANDUAN OTOMATIS
  // ============================================================

  Widget _buildGuideControl() {
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 16),
      padding: const EdgeInsets.symmetric(
        horizontal: 15,
        vertical: 9,
      ),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: icedDenim.withValues(alpha: 0.20),
        ),
      ),
      child: Row(
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: frost,
              borderRadius: BorderRadius.circular(12),
            ),
            child: const Icon(
              Icons.volume_up_rounded,
              color: icedDenim,
              size: 21,
            ),
          ),

          const SizedBox(width: 12),

          const Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Panduan Suara Otomatis',
                  style: TextStyle(
                    color: navy,
                    fontSize: 13,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                SizedBox(height: 2),
                Text(
                  'Instruksi posisi kamera melalui suara',
                  style: TextStyle(
                    color: slate,
                    fontSize: 11,
                  ),
                ),
              ],
            ),
          ),

          Semantics(
            label: 'Panduan suara otomatis',
            value: _autoGuideEnabled
                ? 'Aktif'
                : 'Nonaktif',
            child: Switch(
              value: _autoGuideEnabled,
              onChanged: _isProcessing
                  ? null
                  : _toggleAutoGuide,
            ),
          ),
        ],
      ),
    );
  }

  // ============================================================
  // 13. CAMERA PREVIEW
  // ============================================================

  Widget _buildCameraPreview() {
    if (_errorMessage != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.camera_alt_outlined,
                color: Colors.white,
                size: 48,
              ),
              const SizedBox(height: 12),
              Text(
                'Kamera tidak dapat dibuka:\n$_errorMessage',
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 13,
                ),
              ),
              const SizedBox(height: 16),
              ElevatedButton.icon(
                onPressed: _initializeCamera,
                icon: const Icon(Icons.refresh),
                label: const Text('Coba Lagi'),
              ),
            ],
          ),
        ),
      );
    }

    if (!_isCameraReady || _cameraController == null) {
      return const Center(
        child: CircularProgressIndicator(
          color: pistachio,
        ),
      );
    }

    final previewSize =
        _cameraController!.value.previewSize;

    final previewWidth = previewSize?.height ?? 720;
    final previewHeight = previewSize?.width ?? 1280;

    return Stack(
      fit: StackFit.expand,
      children: [
        FittedBox(
          fit: BoxFit.cover,
          child: SizedBox(
            width: previewWidth,
            height: previewHeight,
            child: Stack(
              fit: StackFit.expand,
              children: [
                CameraPreview(_cameraController!),

                CustomPaint(
                  painter: _DetectionOverlayPainter(
                    detectedBoxes: _detectedBoxes,
                    guideColor: _stateAccentColor,
                  ),
                ),
              ],
            ),
          ),
        ),

        Positioned(
          top: 14,
          left: 14,
          child: _buildDetectionBadge(),
        ),

        if (_isProcessing)
          Positioned.fill(
            child: Container(
              color: navy.withValues(alpha: 0.40),
              child: const Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    CircularProgressIndicator(
                      color: pistachio,
                    ),
                    SizedBox(height: 12),
                    Text(
                      'Sedang membaca teks...',
                      style: TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildDetectionBadge() {
    final hasBoxes = _detectedBoxes.isNotEmpty;

    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: 12,
        vertical: 8,
      ),
      decoration: BoxDecoration(
        color: navy.withValues(alpha: 0.88),
        borderRadius: BorderRadius.circular(30),
        border: Border.all(
          color: hasBoxes ? pistachio : icedDenim,
          width: 1.3,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            hasBoxes
                ? Icons.check_circle_rounded
                : Icons.center_focus_weak_rounded,
            size: 15,
            color: hasBoxes ? pistachio : icedDenim,
          ),
          const SizedBox(width: 7),
          Text(
            hasBoxes
                ? '${_detectedBoxes.length} Area Teks'
                : 'Mencari Area Teks',
            style: const TextStyle(
              color: Colors.white,
              fontSize: 11,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }

  // ============================================================
  // 14. STATUS PANDUAN
  // ============================================================

  Widget _buildStatusPanel() {
    return Semantics(
      liveRegion: true,
      label: 'Status panduan kamera',
      value: _statusMessage,
      child: Container(
        width: double.infinity,
        margin: const EdgeInsets.fromLTRB(16, 3, 16, 5),
        padding: const EdgeInsets.symmetric(
          horizontal: 14,
          vertical: 11,
        ),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: _stateAccentColor.withValues(alpha: 0.55),
          ),
        ),
        child: Row(
          children: [
            Container(
              width: 35,
              height: 35,
              decoration: BoxDecoration(
                color: _stateAccentColor.withValues(alpha: 0.20),
                borderRadius: BorderRadius.circular(11),
              ),
              child: Icon(
                _currentGuidanceState == 'READY' ||
                        _currentGuidanceState == 'OCR_SUCCESS'
                    ? Icons.check_circle_rounded
                    : Icons.info_outline_rounded,
                color: navy,
                size: 20,
              ),
            ),

            const SizedBox(width: 11),

            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _stateBadgeLabel,
                    style: const TextStyle(
                      color: slate,
                      fontSize: 10,
                      fontWeight: FontWeight.bold,
                      letterSpacing: 0.6,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    _statusMessage,
                    style: const TextStyle(
                      color: navy,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ============================================================
  // 15. HASIL OCR
  // ============================================================

  Widget _buildResultCard() {
    return Container(
      width: double.infinity,
      constraints: const BoxConstraints(
        maxHeight: 145,
      ),
      margin: const EdgeInsets.fromLTRB(16, 5, 16, 5),
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: _roiDetected
              ? pistachio
              : icedDenim.withValues(alpha: 0.35),
          width: 1.3,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(
                Icons.text_snippet_rounded,
                color: icedDenim,
                size: 19,
              ),
              const SizedBox(width: 7),
              const Expanded(
                child: Text(
                  'Hasil Pembacaan',
                  style: TextStyle(
                    color: navy,
                    fontSize: 13,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              if (_roiDetected)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 9,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: pistachio.withValues(alpha: 0.35),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: const Text(
                    'Area Teks Terdeteksi',
                    style: TextStyle(
                      color: navy,
                      fontSize: 9,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
            ],
          ),

          const SizedBox(height: 8),

          Expanded(
            child: SingleChildScrollView(
              child: Text(
                _resultText,
                style: const TextStyle(
                  color: navy,
                  fontSize: 13,
                  height: 1.5,
                ),
              ),
            ),
          ),

          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              onPressed: _speakResult,
              icon: const Icon(
                Icons.volume_up_rounded,
                size: 18,
              ),
              label: const Text('Bacakan'),
              style: TextButton.styleFrom(
                foregroundColor: icedDenim,
                visualDensity: VisualDensity.compact,
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ============================================================
  // 16. TOMBOL PEMINDAIAN
  // ============================================================

  Widget _buildScanButton() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 7, 16, 13),
      child: SizedBox(
        width: double.infinity,
        height: 54,
        child: ElevatedButton.icon(
          onPressed: _isCameraReady && !_isProcessing
              ? () => _processImage()
              : null,
          icon: _isProcessing
              ? const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(
                    color: navy,
                    strokeWidth: 2,
                  ),
                )
              : const Icon(
                  Icons.document_scanner_rounded,
                  size: 22,
                ),
          label: Text(
            _isProcessing
                ? 'Sedang Memproses...'
                : 'Ambil Gambar & Baca Teks',
          ),
        ),
      ),
    );
  }
}

// ================================================================
// 17. PAINTER UNTUK AREA DETEKSI TEKS
// ================================================================

class _DetectionOverlayPainter extends CustomPainter {
  final List<DetectedBox> detectedBoxes;
  final Color guideColor;

  _DetectionOverlayPainter({
    required this.detectedBoxes,
    required this.guideColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final guideRect = Rect.fromLTWH(
      size.width * 0.10,
      size.height * 0.22,
      size.width * 0.80,
      size.height * 0.56,
    );

    // Bingkai panduan kamera.
    final guidePaint = Paint()
      ..color = guideColor.withValues(alpha: 0.50)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.5;

    canvas.drawRRect(
      RRect.fromRectAndRadius(
        guideRect,
        const Radius.circular(18),
      ),
      guidePaint,
    );

    // Sudut bingkai.
    final cornerPaint = Paint()
      ..color = guideColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 6
      ..strokeCap = StrokeCap.round;

    const cornerLength = 36.0;

    canvas.drawLine(
      guideRect.topLeft,
      guideRect.topLeft + const Offset(cornerLength, 0),
      cornerPaint,
    );

    canvas.drawLine(
      guideRect.topLeft,
      guideRect.topLeft + const Offset(0, cornerLength),
      cornerPaint,
    );

    canvas.drawLine(
      guideRect.topRight,
      guideRect.topRight + const Offset(-cornerLength, 0),
      cornerPaint,
    );

    canvas.drawLine(
      guideRect.topRight,
      guideRect.topRight + const Offset(0, cornerLength),
      cornerPaint,
    );

    canvas.drawLine(
      guideRect.bottomLeft,
      guideRect.bottomLeft + const Offset(cornerLength, 0),
      cornerPaint,
    );

    canvas.drawLine(
      guideRect.bottomLeft,
      guideRect.bottomLeft + const Offset(0, -cornerLength),
      cornerPaint,
    );

    canvas.drawLine(
      guideRect.bottomRight,
      guideRect.bottomRight + const Offset(-cornerLength, 0),
      cornerPaint,
    );

    canvas.drawLine(
      guideRect.bottomRight,
      guideRect.bottomRight + const Offset(0, -cornerLength),
      cornerPaint,
    );

    // Kotak hasil deteksi area teks.
    if (detectedBoxes.isEmpty) return;

    final boxPaint = Paint()
      ..color = pistachio
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3.5;

    final fillPaint = Paint()
      ..color = pistachio.withValues(alpha: 0.15)
      ..style = PaintingStyle.fill;

    for (final box in detectedBoxes) {
      final rect = Rect.fromLTRB(
        box.x1 * size.width,
        box.y1 * size.height,
        box.x2 * size.width,
        box.y2 * size.height,
      );

      canvas.drawRect(rect, fillPaint);
      canvas.drawRect(rect, boxPaint);

      final textPainter = TextPainter(
        text: TextSpan(
          text: ' Teks ${(box.conf * 100).toInt()}% ',
          style: const TextStyle(
            color: navy,
            backgroundColor: pistachio,
            fontSize: 16,
            fontWeight: FontWeight.bold,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();

      final labelY = (
        rect.top - textPainter.height - 4
      ).clamp(
        0.0,
        size.height - textPainter.height,
      );

      textPainter.paint(
        canvas,
        Offset(rect.left, labelY),
      );
    }
  }

  @override
  bool shouldRepaint(
    covariant _DetectionOverlayPainter oldDelegate,
  ) {
    return oldDelegate.guideColor != guideColor ||
        oldDelegate.detectedBoxes != detectedBoxes;
  }
}
