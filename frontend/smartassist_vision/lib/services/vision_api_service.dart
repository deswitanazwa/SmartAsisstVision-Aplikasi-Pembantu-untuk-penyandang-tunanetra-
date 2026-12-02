import 'dart:convert';
import 'dart:typed_data';

import 'package:camera/camera.dart';
import 'package:http/http.dart' as http;
import 'package:http_parser/http_parser.dart';

class VisionApiService {
  // Pastikan IP ini sama dengan IPv4 laptop yang menjalankan FastAPI.
  static const String baseUrl = 'http://192.168.100.27:8000';

  // Mengirim frame kamera untuk panduan posisi.
  Future<Map<String, dynamic>> guideCameraBytes(
    Uint8List jpegBytes,
  ) async {
    return _sendBytes('/guide', jpegBytes);
  }

  // Mengirim foto final untuk proses OCR.
  Future<Map<String, dynamic>> readText(XFile image) async {
    return _sendFile('/ocr', image);
  }

  // Mengirim foto final untuk deteksi objek.
  Future<Map<String, dynamic>> detectObjects(XFile image) async {
    return _sendFile('/detect', image);
  }

  Future<Map<String, dynamic>> _sendBytes(
    String endpoint,
    Uint8List bytes,
  ) async {
    try {
      final uri = Uri.parse('$baseUrl$endpoint');
      final request = http.MultipartRequest('POST', uri);

      request.files.add(
        http.MultipartFile.fromBytes(
          'file',
          bytes,
          filename: 'camera_frame.jpg',
          contentType: MediaType('image', 'jpeg'),
        ),
      );

      final streamedResponse = await request.send().timeout(
        const Duration(seconds: 30),
      );

      final response = await http.Response.fromStream(streamedResponse);
      return _parseResponse(response);
    } catch (e) {
      throw Exception('Gagal mengirim frame ke server: $e');
    }
  }

  Future<Map<String, dynamic>> _sendFile(
    String endpoint,
    XFile image,
  ) async {
    try {
      final uri = Uri.parse('$baseUrl$endpoint');
      final request = http.MultipartRequest('POST', uri);

      request.files.add(
        await http.MultipartFile.fromPath(
          'file',
          image.path,
          contentType: MediaType('image', 'jpeg'),
        ),
      );

      final streamedResponse = await request.send().timeout(
        const Duration(seconds: 60),
      );

      final response = await http.Response.fromStream(streamedResponse);
      return _parseResponse(response);
    } catch (e) {
      throw Exception('Gagal mengirim gambar ke server: $e');
    }
  }

  Map<String, dynamic> _parseResponse(http.Response response) {
    dynamic responseData;

    try {
      responseData = jsonDecode(response.body);
    } catch (_) {
      throw Exception('Respons server tidak valid: ${response.body}');
    }

    if (response.statusCode >= 200 && response.statusCode < 300) {
      if (responseData is! Map) {
        throw Exception('Format respons server tidak sesuai.');
      }

      return Map<String, dynamic>.from(responseData);
    }

    final detail = responseData is Map
        ? responseData['detail'] ?? response.body
        : response.body;

    throw Exception('API Error: $detail');
  }
}
