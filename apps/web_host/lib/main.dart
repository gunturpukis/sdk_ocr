
// Log console sengaja dipakai untuk debugging bridge di dalam iframe.
// ignore_for_file: avoid_print

import 'dart:convert';
import 'dart:js_interop';
import 'dart:math' as math;
import 'dart:typed_data';
 
import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';
// Test-harness dependency (transitif via ocr_core): fetch gambar benchmark
// nyata yang diserve oleh models server lokal.
import 'package:http/http.dart' as http;
import 'package:ocr_core/ocr_core.dart';
import 'package:web/web.dart' as web;
 
// CATATAN VALIDASI (baca sebelum deploy):
// File ini ditulis tanpa akses compiler Flutter Web di sandbox saya, sama
// seperti disclaimer di README utama repo ini. Bagian yang PALING perlu
// dicek ulang terhadap versi `package:web` yang benar-benar Anda pakai:
//   - signature `web.window.addEventListener` / `EventListener` typedef
//   - `MessageEvent.data` (tipe JSAny? -> cast ke JSString)
//   - `web.window.parent` (WindowProxy non-null di spec, tapi cek versi)
// Anggap sebagai starting point protokol postMessage, bukan kode final.
//
// PERUBAHAN DARI VERSI SEBELUMNYA:
// `OcrScanScreen` dari `ocr_ui` sudah TIDAK dipakai di sini. Widget itu
// black-box (source-nya tidak tersedia saat file ini disesuaikan), jadi
// tidak bisa dipastikan implementasi takePicture()-nya sudah benar untuk
// web (mirror, resolusi, dst). Sebagai gantinya, host app ini sekarang
// punya capture flow sendiri (_ScanHomeScreen + _LiveCameraCaptureScreen)
// yang sudah menerapkan fix mirror & resolusi yang sama dengan demo
// sebelumnya, lalu memanggil `client.scan()` langsung.
//
// REKOMENDASI: terapkan fix yang sama (flip bytes saat mirrored, cek
// previewSize, tap-to-focus dengan try-catch) di source asli
// `OcrScanScreen` pada package `ocr_ui`, supaya semua consumer lain yang
// masih memakai widget itu langsung ikut kebagian fix-nya juga — jangan
// cuma di host app ini.
 
void main() {
  runApp(const OcrWebHostApp());
}
 
/// App Flutter Web tunggal yang dibungkus sebagai `<iframe>` oleh host app
/// (React/Next.js/vanilla apa pun) — lihat `web-sdk-bridge/` untuk wrapper
/// JS/React di sisi host.
///
/// FORMAT postMessage — FLAT, bukan nested (penting, sempat jadi bug):
/// ```js
/// window.postMessage(JSON.stringify({
///   type: 'OCR_INIT',
///   apiKey: '...',
///   baseUrl: '...',
///   modelManifestUrl: '...',
/// }), '*');
/// ```
///
/// Alur:
/// 1. Host kirim `OCR_INIT` (format di atas).
/// 2. App ini bikin `OcrClient`, panggil `prepare()`, lalu tampilkan
///    `_ScanHomeScreen` (capture kustom, bukan lagi `OcrScanScreen`).
/// 3. Tiap hasil scan dikirim balik ke host via
///    `postMessage({type:'OCR_RESULT', payload: ocrResult.toJson()})`.
///
/// PENTING SOAL KEAMANAN: `baseUrl` di sini SEHARUSNYA menunjuk ke backend
/// proxy milik Anda sendiri (bukan cloud OCR provider langsung), supaya API
/// key asli tidak pernah keluar dari server dan tidak pernah lewat
/// postMessage / terlihat di devtools browser pengguna. `apiKey` di sini
/// HANYA untuk fase testing lokal langsung ke services/ocr-cloud-api.
class OcrWebHostApp extends StatefulWidget {
  const OcrWebHostApp({super.key});
 
  @override
  State<OcrWebHostApp> createState() => _OcrWebHostAppState();
}
 
class _OcrWebHostAppState extends State<OcrWebHostApp> {
  // Default hybrid: on-device dulu (butuh onnxruntime-web — script tag
  // SUDAH aktif di web/index.html), fallback cloud kalau confidence di
  // bawah threshold / init on-device gagal. Bridge (web-sdk-bridge)
  // mengirim `forceCloud` di OCR_INIT; nilai di bawah hanya fallback
  // kalau field tidak ada di message.
  bool _forceCloud = false;
  /// Flag parser/deteksi: null=auto, 'KTP'/'ID_CARD', 'NPWP'.
  OcrDocumentType? _documentTypeHint;
  OcrClient? _client;
  bool _initInProgress = false;
  String? _initError;

  /// Status hook dev OCR_SCAN/OCR_BENCH.
  ///
  /// Perintah ini SENGAJA dijalankan langsung dari state ini, bukan lewat
  /// widget. postMessage bisa datang saat tab/iframe sedang hidden, dan
  /// Flutter web tidak menjalankan frame sama sekali dalam kondisi itu
  /// (requestAnimationFrame di-throttle browser). Versi lama hook ini
  /// digerakkan ValueNotifier yang hanya dibaca listener milik
  /// `_ScanHomeScreen`; selama widget itu belum ter-mount, perintahnya hilang
  /// tanpa jejak — itulah penyebab "kadang berhasil, kadang diabaikan".
  /// Jalur di bawah tidak butuh frame: cukup event loop + postMessage.
  bool _scanInFlight = false;
  bool _scanQueued = false;
  bool _benchInFlight = false;

  /// Referensi JS listener yang STABIL. `_handleMessage.toJS` membuat fungsi
  /// JS baru setiap dipanggil, jadi memanggilnya ulang di
  /// `removeEventListener` TIDAK melepas listener lama — akibatnya state lama
  /// tetap ikut memproses pesan. Simpan sekali di sini.
  late final JSExportedDartFunction _messageListener = _handleMessage.toJS;

  /// Origin parent yang diizinkan mengirim/menerima pesan. Diisi dari query
  /// param `?hostOrigin=...` yang disisipkan OcrScannerBridge. Kalau dibuka
  /// langsung tanpa param (dev), dikunci ke origin pesan pertama.
  String? _hostOrigin;

  /// True kalau [value] berbentuk origin valid (`scheme://host[:port]`, tanpa
  /// path/query/fragment) — mencegah nilai aneh disuntikkan lewat URL.
  static bool _isValidOrigin(String value) {
    final uri = Uri.tryParse(value);
    return uri != null &&
        (uri.scheme == 'http' || uri.scheme == 'https') &&
        uri.host.isNotEmpty &&
        (uri.path.isEmpty || uri.path == '/') &&
        uri.query.isEmpty &&
        uri.fragment.isEmpty;
  }

  @override
  void initState() {
    super.initState();
    final requestedHostOrigin = Uri.base.queryParameters['hostOrigin'];
    if (requestedHostOrigin != null && _isValidOrigin(requestedHostOrigin)) {
      _hostOrigin = requestedHostOrigin;
      print('🔒 hostOrigin dari query param: $requestedHostOrigin');
    } else if (requestedHostOrigin != null) {
      print('⚠️ hostOrigin tidak valid, diabaikan: $requestedHostOrigin');
    }
    web.window.addEventListener('message', _messageListener);
    // Dikirim langsung dari initState, BUKAN dari postFrameCallback: kalau tab
    // sedang hidden, browser menahan requestAnimationFrame dan frame pertama
    // tidak pernah jalan — handshake jadi menggantung sebelum OCR_INIT. Listener
    // di atas sudah terpasang sebelum pesan ini keluar, jadi balasan OCR_INIT
    // dari host tidak mungkin terlewat.
    _postToHost({'type': 'OCR_HOST_READY'});
    print('🟢 OCR_HOST_READY dikirim');
  }
 
  @override
  void dispose() {
    web.window.removeEventListener('message', _messageListener);
    _client?.dispose();
    super.dispose();
  }
 
  void _handleMessage(web.Event event) {
    final messageEvent = event as web.MessageEvent;

    // Validasi origin SEBELUM memproses apa pun. Tanpa ini, halaman mana pun
    // yang punya referensi ke window iframe bisa mengirim OCR_INIT (config
    // injection) atau membaca balasan hasil scan (PII).
    final messageOrigin = messageEvent.origin;
    final allowedOrigin = _hostOrigin;
    if (allowedOrigin != null) {
      if (messageOrigin != allowedOrigin) {
        print('⚠️ Pesan dari origin tidak dikenal diabaikan: $messageOrigin');
        return;
      }
    } else if (_isValidOrigin(messageOrigin)) {
      // Mode dev: dibuka langsung tanpa ?hostOrigin. Kunci ke origin pesan
      // pertama supaya pesan berikutnya tetap tervalidasi.
      _hostOrigin = messageOrigin;
      print('🔒 hostOrigin dikunci dari pesan pertama: $messageOrigin');
    } else {
      // Origin opaque ("null") / tidak valid tidak bisa dipakai sebagai
      // targetOrigin postMessage — abaikan daripada membuat balasan error.
      print('⚠️ Origin pesan tidak valid, diabaikan: $messageOrigin');
      return;
    }

    final rawData = messageEvent.data;
    if (rawData is! JSString) {
      print('⚠️ Message bukan JSString, diabaikan');
      return;
    }
 
    late final Map<String, dynamic> data;
    try {
      final decoded = jsonDecode(rawData.toDart);
      if (decoded is! Map) {
        print('⚠️ Format message bukan JSON object, diabaikan');
        return;
      }
      data = Map<String, dynamic>.from(decoded);
    } catch (e) {
      print('❌ Gagal parse message JSON: $e');
      return;
    }
 
    print('📨 MESSAGE TYPE: ${data['type']}');
    switch (data['type']) {
      case 'OCR_INIT':
        _handleOcrInit(data); // 'data' itu sendiri sudah flat — LIHAT dokumentasi di atas class
      case 'OCR_DISPOSE':
        _client?.dispose();
        _client = null;
      case 'OCR_SCAN':
        // TEST HOOK: scan gambar sintetis tanpa dialog kamera/file, supaya
        // pipeline bisa di-automasi dari luar (harness).
        _runSyntheticScan();
      case 'OCR_BENCH':
        // TEST HOOK: benchmark suite latency & confidence.
        _runBenchSuite(data);
    }
  }

  /// Scan gambar sintetis (teks hitam di atas putih, digambar pakai
  /// package:image) lewat jalur produksi `client.scan()` penuh. Hasilnya
  /// dikirim sebagai OCR_RESULT; kegagalan apa pun jadi OCR_ERROR supaya
  /// harness tidak pernah menggantung tanpa kabar.
  Future<void> _runSyntheticScan() async {
    // Pegang client di variabel lokal: OCR_DISPOSE bisa mengosongkan _client
    // saat scan masih berjalan.
    final client = _client;
    if (client == null) {
      _postToHost({
        'type': 'OCR_ERROR',
        'message': 'OCR_SCAN ditolak: belum ada client — kirim OCR_INIT dulu dan tunggu OCR_READY',
      });
      return;
    }
    // Guard: scan saat init on-device masih berjalan akan langsung jatuh ke
    // cloud (readiness default cloudOnlyFallback) dan gagal membingungkan
    // (mis. 401 saat API key kosong). Tolak dengan pesan jelas — user cukup
    // menunggu OCR_READY lalu scan lagi.
    if (_initInProgress) {
      _postToHost({
        'type': 'OCR_ERROR',
        'message': 'OCR_SCAN ditolak: init on-device masih berjalan — tunggu OCR_READY lalu scan lagi',
      });
      return;
    }
    if (_scanInFlight) {
      // Jangan buang perintah: jalankan sekali lagi setelah scan ini selesai.
      _scanQueued = true;
      print('⏳ OCR_SCAN diterima saat scan berjalan — dijadwalkan ulang');
      return;
    }
    _scanInFlight = true;
    try {
      final image = img.Image(width: 640, height: 400);
      img.fill(image, color: img.ColorRgb8(255, 255, 255));
      img.drawString(
        image,
        'HELLO WORLD 123',
        font: img.arial48,
        x: 40,
        y: 150,
        color: img.ColorRgb8(0, 0, 0),
      );
      final bytes = Uint8List.fromList(img.encodeJpg(image));
      _postToHost({
        'type': 'OCR_LOG',
        'message': 'scan mulai: ${bytes.length} bytes, forceCloud=$_forceCloud',
      });
      final result = await client.scan(
        bytes,
        forceCloud: _forceCloud,
        documentType: _documentTypeHint,
      );
      _postToHost({'type': 'OCR_RESULT', 'payload': result.toJson()});
    } catch (e) {
      _postToHost({'type': 'OCR_ERROR', 'message': 'OCR_SCAN gagal: $e'});
    } finally {
      _scanInFlight = false;
      if (_scanQueued) {
        _scanQueued = false;
        _runSyntheticScan();
      }
    }
  }

  /// Benchmark suite: latency & confidence per gambar, beberapa repetisi.
  /// Menggunakan jalur produksi client.scan() penuh (preprocess → det →
  /// crop → rec → CTC). OcrResult.processingTimeMs mengukur pipeline engine
  /// saja; wallMs tambah overhead decode+await di atasnya.
  Future<void> _runBenchSuite(Map<String, dynamic> cfg) async {
    final client = _client;
    if (client == null) {
      _postToHost({
        'type': 'OCR_ERROR',
        'message': 'OCR_BENCH ditolak: belum ada client — kirim OCR_INIT dulu dan tunggu OCR_READY',
      });
      return;
    }
    if (_benchInFlight) {
      _postToHost({'type': 'OCR_LOG', 'message': 'BENCH diabaikan: benchmark lain sedang berjalan'});
      return;
    }
    _benchInFlight = true;
    final totalSw = Stopwatch()..start();
    try {
      final reps = (cfg['reps'] as num?)?.toInt() ?? 3;
      final realBase = (cfg['realImageBaseUrl'] as String?) ?? 'http://localhost:9090/bench';
      final realImages = (cfg['realImages'] as List?)?.cast<String>() ?? const <String>[];

      _postToHost({'type': 'OCR_LOG', 'message': 'BENCH: mulai (reps=$reps, real=${realImages.length})'});

      final cases = _buildSyntheticBenchImages();
      for (final name in realImages) {
        try {
          final resp = await http.get(Uri.parse('$realBase/$name'));
          if (resp.statusCode != 200) {
            _postToHost({'type': 'OCR_LOG', 'message': 'BENCH: fetch $name gagal HTTP ${resp.statusCode}'});
            continue;
          }
          cases.add(('real_$name', resp.bodyBytes));
        } catch (e) {
          _postToHost({'type': 'OCR_LOG', 'message': 'BENCH: fetch $name error: $e'});
        }
      }

      final records = <Map<String, dynamic>>[];
      for (final caseEntry in cases) {
        for (var rep = 1; rep <= reps; rep++) {
          final sw = Stopwatch()..start();
          OcrResult result;
          try {
            result = await client.scan(
              caseEntry.$2,
              forceCloud: _forceCloud,
              documentType: _documentTypeHint,
            );
          } catch (e) {
            result = OcrResult(
              success: false,
              source: OcrSource.onDevice,
              confidence: 0,
              rawText: '',
              error: OcrError(code: 'SCAN_THROW', detail: e.toString()),
            );
          }
          sw.stop();
          records.add({
            'case': caseEntry.$1,
            'rep': rep,
            'ok': result.success,
            'source': result.source == OcrSource.cloud ? 'cloud' : 'onDevice',
            'confidence': result.confidence,
            'engineMs': result.processingTimeMs,
            'wallMs': sw.elapsedMilliseconds,
            'imageBytes': caseEntry.$2.length,
            'charCount': result.rawText.length,
            'errorCode': result.error?.code,
            'text': result.rawText.length > 120 ? result.rawText.substring(0, 120) : result.rawText,
          });
          _postToHost({
            'type': 'OCR_LOG',
            'message': 'BENCH: ${caseEntry.$1} #$rep → ok=${result.success} '
                'src=${result.source.name} conf=${result.confidence.toStringAsFixed(1)} '
                'wall=${sw.elapsedMilliseconds}ms engine=${result.processingTimeMs ?? '-'}ms',
          });
        }
      }

      _postToHost({
        'type': 'OCR_BENCH_DONE',
        'reps': reps,
        'totalMs': totalSw.elapsedMilliseconds,
        'records': records,
      });
    } catch (e) {
      _postToHost({'type': 'OCR_ERROR', 'message': 'OCR_BENCH gagal: $e'});
    } finally {
      _benchInFlight = false;
    }
  }

  /// Suite gambar sintetis untuk benchmark: spektrum kesulitan dari
  /// teks besar bersih sampai noise/rotasi/kontras rendah/kosong.
  List<(String, Uint8List)> _buildSyntheticBenchImages() {
    Uint8List encode(img.Image image) => Uint8List.fromList(img.encodeJpg(image, quality: 92));
    final cases = <(String, Uint8List)>[];

    // 1. Teks besar bersih — baseline paling mudah.
    final c1 = img.Image(width: 640, height: 400);
    img.fill(c1, color: img.ColorRgb8(255, 255, 255));
    img.drawString(c1, 'HELLO WORLD 123', font: img.arial48, x: 40, y: 150, color: img.ColorRgb8(0, 0, 0));
    cases.add(('synth_clean_large', encode(c1)));

    // 2. Teks kecil 14px — simulasi dokumen dipindai dengan teks rapat.
    final cSmall = img.Image(width: 480, height: 320);
    img.fill(cSmall, color: img.ColorRgb8(255, 255, 255));
    img.drawString(cSmall, 'Invoice No: 2024-0817', font: img.arial14, x: 24, y: 48, color: img.ColorRgb8(0, 0, 0));
    img.drawString(cSmall, 'Total: USD 1,250.00', font: img.arial14, x: 24, y: 78, color: img.ColorRgb8(0, 0, 0));
    img.drawString(cSmall, 'Thank you for your business', font: img.arial14, x: 24, y: 108, color: img.ColorRgb8(0, 0, 0));
    cases.add(('synth_small_14px', encode(cSmall)));

    // 3. Formulir multi-baris 24px.
    final cForm = img.Image(width: 640, height: 480);
    img.fill(cForm, color: img.ColorRgb8(255, 255, 255));
    img.drawString(cForm, 'Name: Budi Santoso', font: img.arial24, x: 40, y: 60, color: img.ColorRgb8(0, 0, 0));
    img.drawString(cForm, 'Address: Jl. Merdeka No. 45', font: img.arial24, x: 40, y: 110, color: img.ColorRgb8(0, 0, 0));
    img.drawString(cForm, 'Phone: +62 812 3456 7890', font: img.arial24, x: 40, y: 160, color: img.ColorRgb8(0, 0, 0));
    img.drawString(cForm, 'DOB: 17-08-1945', font: img.arial24, x: 40, y: 210, color: img.ColorRgb8(0, 0, 0));
    cases.add(('synth_form_24px', encode(cForm)));

    // 4. Kontras rendah (abu muda di abu) — simulasi scan pudar.
    final c2 = img.Image(width: 640, height: 400);
    img.fill(c2, color: img.ColorRgb8(215, 215, 215));
    img.drawString(c2, 'LOW CONTRAST TEXT 456', font: img.arial24, x: 40, y: 160, color: img.ColorRgb8(165, 165, 165));
    cases.add(('synth_low_contrast', encode(c2)));

    // 5. Noise gaussian — simulasi foto kamera buruk.
    final c3 = img.Image(width: 640, height: 400);
    img.fill(c3, color: img.ColorRgb8(255, 255, 255));
    img.drawString(c3, 'NOISY SCAN 789', font: img.arial48, x: 40, y: 150, color: img.ColorRgb8(0, 0, 0));
    cases.add(('synth_noisy', encode(img.noise(c3, 28, type: img.NoiseType.gaussian))));

    // 6. Rotasi kecil ~4 derajat — simulasi dokumen tidak lurus.
    final cRot = img.Image(width: 760, height: 520);
    img.fill(cRot, color: img.ColorRgb8(255, 255, 255));
    img.drawString(cRot, 'ROTATED DOCUMENT 321', font: img.arial24, x: 80, y: 230, color: img.ColorRgb8(0, 0, 0));
    cases.add(('synth_rotated_4deg', encode(img.copyRotate(cRot, angle: 4))));

    // 7. Kosong — harus gagal dengan NO_TEXT_DETECTED.
    final c4 = img.Image(width: 640, height: 400);
    img.fill(c4, color: img.ColorRgb8(255, 255, 255));
    cases.add(('synth_blank', encode(c4)));

    return cases;
  }

  Future<void> _handleOcrInit(Map<String, dynamic> data) async {
    if (_client != null) {
      print('⚠️ OcrClient sudah diinisialisasi, OCR_INIT diabaikan');
      return;
    }
 
    if (_initInProgress) {
      print('⚠️ OCR_INIT diabaikan: init sebelumnya masih berjalan');
      return;
    }
    _initInProgress = true;
    try {
      // PENTING: baca langsung dari 'data' (top-level), BUKAN dari
      // data['payload'] — format OCR_INIT itu flat. Baca dari 'payload'
      // yang gak ada di message akan selalu balik {} dan bikin apiKey
      // (dan field lain) jadi kosong tanpa error yang jelas.
      final apiKey = data['apiKey'] as String? ?? '';
      final baseUrl = data['baseUrl'] as String?;
      final modelManifestUrl = data['modelManifestUrl'] as String?;
      final confidenceThreshold = (data['confidenceThreshold'] as num?)?.toDouble() ?? 85.0;
      final forceCloud = data['forceCloud'] as bool? ?? true;
      final documentTypeHint = _parseDocumentTypeHint(data['documentType']);

      // JANGAN log isi/panjang apiKey ke console — log ini terlihat di
      // DevTools browser user. Cukup indikator ada/tidaknya.
      print('BASE URL: $baseUrl');
      print('MODEL MANIFEST: $modelManifestUrl');
      print('FORCE CLOUD: $forceCloud (apiKey ${apiKey.isEmpty ? "❌ KOSONG — scan cloud akan 401" : "✅ diset"})');
      print('DOCUMENT TYPE HINT: ${documentTypeHint?.name ?? "auto"}');
 
      if (baseUrl == null || baseUrl.isEmpty) {
        throw Exception('baseUrl wajib diisi');
      }
      if (modelManifestUrl == null || modelManifestUrl.isEmpty) {
        throw Exception('modelManifestUrl wajib diisi');
      }
 
      final client = OcrClient(
        apiKey: apiKey,
        baseUrl: baseUrl,
        modelManifestUrl: modelManifestUrl,
        confidenceThreshold: confidenceThreshold,
        logger: (message, {error, stackTrace}) {
          _postToHost({
            'type': 'OCR_LOG',
            'message': message,
            if (error != null) 'error': error.toString(),
          });
        },
      );
 
      if (!mounted) {
        client.dispose();
        return;
      }
      setState(() {
        _client = client;
        _forceCloud = forceCloud;
        _documentTypeHint = documentTypeHint;
        _initError = null;
      });
 
      await client.prepare(
        onProgress: (p) => _postToHost({'type': 'OCR_MODEL_PROGRESS', 'progress': p}),
      );
 
      print('✅ OCR READY: ${client.readiness.name}');
      _postToHost({'type': 'OCR_READY', 'readiness': client.readiness.name});
    } catch (e, stackTrace) {
      print('❌ OCR_INIT ERROR: $e');
      print(stackTrace);
      if (!mounted) return;
      setState(() => _initError = e.toString());
      _postToHost({'type': 'OCR_ERROR', 'message': e.toString()});
    } finally {
      _initInProgress = false;
    }
  }
 
  void _postToHost(Map<String, dynamic> message) {
    // Kirim hanya ke origin parent yang sudah tervalidasi. Fallback '*' HANYA
    // dipakai untuk OCR_HOST_READY saat dibuka langsung tanpa ?hostOrigin
    // (dev) — pesan itu tidak berisi data dokumen; setelah pesan masuk
    // pertama, _hostOrigin terkunci dan semua balasan jadi terarah.
    final targetOrigin = _hostOrigin ?? '*';
    web.window.parent?.postMessage(jsonEncode(message).toJS, targetOrigin.toJS);
  }

  static OcrDocumentType? _parseDocumentTypeHint(dynamic raw) {
    if (raw is! String) return null;
    switch (raw.trim().toUpperCase()) {
      case 'KTP':
      case 'ID_CARD':
      case 'IDCARD':
        return OcrDocumentType.idCard;
      case 'NPWP':
        return OcrDocumentType.npwp;
      case 'AUTO':
      case '':
      case 'GENERIC':
        return null;
      default:
        return null;
    }
  }
 
  @override
  Widget build(BuildContext context) {
    final client = _client;
    final error = _initError;
 
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      home: error != null
          ? Scaffold(
              backgroundColor: Colors.black,
              body: Center(
                child: Text(error, style: const TextStyle(color: Colors.white), textAlign: TextAlign.center),
              ),
            )
          : client == null
              ? const Scaffold(
                  backgroundColor: Colors.black,
                  body: Center(child: CircularProgressIndicator(color: Colors.white)),
                )
              : _ScanHomeScreen(
                  client: client,
                  forceCloud: _forceCloud,
                  documentType: _documentTypeHint,
                  onResult: (result) => _postToHost({'type': 'OCR_RESULT', 'payload': result.toJson()}),
                ),
    );
  }
}
 
/// Menggantikan `OcrScanScreen` bawaan `ocr_ui`. Menyediakan dua cara
/// capture:
/// - Native camera (`image_picker` → `<input capture>`) — kualitas
///   setara galeri, direkomendasikan untuk OCR akurasi tinggi.
/// - Live preview (`camera` / `camera_web`) — UI kustom dengan overlay
///   guide, tapi resolusinya dibatasi video track dan butuh mirror-fix
///   di web (lihat `_LiveCameraCaptureScreen`).
class _ScanHomeScreen extends StatefulWidget {
  const _ScanHomeScreen({
    required this.client,
    required this.forceCloud,
    required this.onResult,
    this.documentType,
  });

  final OcrClient client;

  /// true = selalu scan via cloud API; false = hybrid on-device dulu
  /// (lihat catatan di _OcrWebHostAppState).
  final bool forceCloud;

  /// Flag parser: null=auto, idCard=KTP, npwp=NPWP.
  final OcrDocumentType? documentType;

  final void Function(OcrResult result) onResult;

  @override
  State<_ScanHomeScreen> createState() => _ScanHomeScreenState();
}

class _ScanHomeScreenState extends State<_ScanHomeScreen> {
  bool _isScanning = false;
  String? _statusMessage;
  bool _lastScanSuccess = false;

  Future<void> _scanFromNativeCamera() async {
    final picker = ImagePicker();
    final file = await picker.pickImage(source: ImageSource.camera);
    if (file == null) return;

    final bytes = await file.readAsBytes();
    await _runScan(bytes);
  }

  Future<void> _scanFromLivePreview() async {
    final bytes = await Navigator.of(context).push<Uint8List>(
      MaterialPageRoute(builder: (_) => const _LiveCameraCaptureScreen()),
    );
    if (bytes == null) return;

    await _runScan(bytes);
  }

  Future<void> _runScan(Uint8List bytes) async {
    setState(() {
      _isScanning = true;
      _statusMessage = 'Memproses dokumen...';
      _lastScanSuccess = false;
    });

    try {
      final result = await widget.client.scan(
        bytes,
        forceCloud: widget.forceCloud,
        documentType: widget.documentType,
      );
      widget.onResult(result);
      setState(() {
        _lastScanSuccess = result.success;
        _statusMessage = result.success
            ? 'Berhasil (${result.confidence.toStringAsFixed(1)}% yakin)'
            : 'Gagal: ${result.error?.detail ?? "tidak ada teks terbaca"}';
      });
    } catch (e) {
      setState(() {
        _lastScanSuccess = false;
        _statusMessage = 'Error: $e';
      });
    } finally {
      setState(() => _isScanning = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      backgroundColor: const Color(0xFF0F1115),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Container(
                    width: 72,
                    height: 72,
                    decoration: BoxDecoration(
                      color: const Color(0xFF1E2A3D),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: const Icon(
                      Icons.document_scanner_outlined,
                      color: Color(0xFF6EA8FE),
                      size: 36,
                    ),
                  ),
                  const SizedBox(height: 20),
                  Text(
                    'Scan Dokumen',
                    style: theme.textTheme.headlineSmall?.copyWith(
                      color: Colors.white,
                      fontWeight: FontWeight.w700,
                    ),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Pilih cara ambil foto KTP/dokumen. Pastikan teks terbaca jelas dan pencahayaan cukup.',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: const Color(0xFF9AA3B2),
                      height: 1.4,
                    ),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 28),
                  _CaptureOptionCard(
                    icon: Icons.photo_camera_rounded,
                    title: 'Capture Kamera',
                    subtitle:
                        'Buka kamera perangkat. Cocok untuk hasil foto paling jelas.',
                    accent: const Color(0xFF4F8CFF),
                    enabled: !_isScanning,
                    primary: true,
                    onTap: _scanFromNativeCamera,
                  ),
                  const SizedBox(height: 12),
                  _CaptureOptionCard(
                    icon: Icons.videocam_rounded,
                    title: 'Capture (Live Preview)',
                    subtitle:
                        'Preview langsung dengan bingkai panduan sebelum ambil foto.',
                    accent: const Color(0xFF37C6A5),
                    enabled: !_isScanning,
                    primary: false,
                    onTap: _scanFromLivePreview,
                  ),
                  const SizedBox(height: 20),
                  AnimatedSwitcher(
                    duration: const Duration(milliseconds: 180),
                    child: _isScanning
                        ? Container(
                            key: const ValueKey('scanning'),
                            padding: const EdgeInsets.all(14),
                            decoration: BoxDecoration(
                              color: const Color(0xFF161A22),
                              borderRadius: BorderRadius.circular(12),
                              border:
                                  Border.all(color: const Color(0xFF2A2F3A)),
                            ),
                            child: const Row(
                              children: [
                                SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2.2,
                                    color: Color(0xFF6EA8FE),
                                  ),
                                ),
                                SizedBox(width: 12),
                                Expanded(
                                  child: Text(
                                    'Memproses dokumen, mohon tunggu...',
                                    style: TextStyle(color: Colors.white),
                                  ),
                                ),
                              ],
                            ),
                          )
                        : (_statusMessage != null
                            ? Container(
                                key: ValueKey(_statusMessage),
                                padding: const EdgeInsets.all(14),
                                decoration: BoxDecoration(
                                  color: _lastScanSuccess
                                      ? const Color(0xFF122219)
                                      : const Color(0xFF221416),
                                  borderRadius: BorderRadius.circular(12),
                                  border: Border.all(
                                    color: _lastScanSuccess
                                        ? const Color(0xFF2E7D57)
                                        : const Color(0xFF7A3A3A),
                                  ),
                                ),
                                child: Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Icon(
                                      _lastScanSuccess
                                          ? Icons.check_circle_outline
                                          : Icons.error_outline,
                                      color: _lastScanSuccess
                                          ? const Color(0xFF5DD39E)
                                          : const Color(0xFFFF8A8A),
                                      size: 20,
                                    ),
                                    const SizedBox(width: 10),
                                    Expanded(
                                      child: Text(
                                        _statusMessage!,
                                        style: TextStyle(
                                          color: _lastScanSuccess
                                              ? const Color(0xFFD7F5E7)
                                              : const Color(0xFFFFD7D7),
                                          height: 1.35,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              )
                            : const SizedBox.shrink()),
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

class _CaptureOptionCard extends StatelessWidget {
  const _CaptureOptionCard({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.accent,
    required this.enabled,
    required this.primary,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final Color accent;
  final bool enabled;
  final bool primary;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final bg = primary ? const Color(0xFF182235) : const Color(0xFF161A22);
    final border = primary ? accent.withValues(alpha: 0.55) : const Color(0xFF2A2F3A);
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: enabled ? onTap : null,
        borderRadius: BorderRadius.circular(16),
        child: Ink(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: enabled ? bg : bg.withValues(alpha: 0.55),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: border),
          ),
          child: Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(icon, color: accent, size: 24),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        color: enabled ? Colors.white : Colors.white54,
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      subtitle,
                      style: TextStyle(
                        color: enabled
                            ? const Color(0xFF9AA3B2)
                            : const Color(0xFF6C7480),
                        fontSize: 13,
                        height: 1.35,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Icon(
                Icons.chevron_right_rounded,
                color: enabled ? Colors.white54 : Colors.white24,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
 
/// Layar live-preview kamera pakai package `camera` (camera_web di web).
///
/// Fix yang diterapkan di sini (sama seperti demo sebelumnya):
/// - `ResolutionPreset.max` + log `previewSize` aktual dari browser.
/// - `setFocusMode`/`setExposureMode`/`setFocusPoint` dibungkus try-catch
///   karena camera_web belum mengimplementasikannya (UnimplementedError).
/// - Preview di-mirror SECARA VISUAL untuk kamera non-"back" (webcam
///   laptop/depan) supaya nyaman dipakai aiming.
/// - PENTING: bytes hasil `takePicture()` DI WEB TERNYATA JUGA MIRROR
///   (terbukti dari teks "ALIA" terbaca "AIJA" di OCR) — bukan cuma
///   preview-nya. Jadi bytes-nya di-flip balik pakai package `image`
///   sebelum dikembalikan, supaya OCR menerima orientasi yang benar.
class _LiveCameraCaptureScreen extends StatefulWidget {
  const _LiveCameraCaptureScreen();
 
  @override
  State<_LiveCameraCaptureScreen> createState() => _LiveCameraCaptureScreenState();
}
 
class _LiveCameraCaptureScreenState extends State<_LiveCameraCaptureScreen> {
  CameraController? _controller;
  Future<void>? _initFuture;
  bool _isCapturing = false;
  String? _errorMessage;
  Size? _achievedResolution;
  bool _isMirrored = false;
 
  @override
  void initState() {
    super.initState();
    _initFuture = _initCamera();
  }
 
  Future<void> _initCamera() async {
    try {
      final cameras = await availableCameras();
      if (cameras.isEmpty) {
        setState(() =>
            _errorMessage = 'Tidak ada kamera yang terdeteksi oleh browser.');
        return;
      }
 
      final selected = cameras.firstWhere(
        (c) => c.lensDirection == CameraLensDirection.back,
        orElse: () => cameras.first,
      );
 
      final controller = CameraController(
        selected,
        ResolutionPreset.max,
        enableAudio: false,
      );
 
      await controller.initialize();
      if (!mounted) return;
 
      try {
        await controller.setFocusMode(FocusMode.auto);
      } catch (e) {
        debugPrint('setFocusMode tidak didukung: $e');
      }
      try {
        await controller.setExposureMode(ExposureMode.auto);
      } catch (e) {
        debugPrint('setExposureMode tidak didukung: $e');
      }
 
      final achieved = controller.value.previewSize;
      debugPrint('Resolusi preview yang didapat dari browser: $achieved');
 
      // Kamera "back" (di HP) tidak perlu di-mirror. Selain itu (front,
      // atau webcam laptop/desktop yang browser anggap default), mirror
      // preview-nya secara visual DAN flip bytes hasil capture-nya —
      // keduanya terbukti mirror di camera_web, bukan cuma salah satu.
      final isMirrored = selected.lensDirection != CameraLensDirection.back;
 
      setState(() {
        _controller = controller;
        _achievedResolution = achieved;
        _isMirrored = isMirrored;
      });
    } catch (e) {
      if (!mounted) return;
      final message = e.toString().contains('NotAllowedError') ||
              e.toString().contains('Permission')
          ? 'Izin kamera ditolak. Aktifkan izin kamera untuk situs ini di pengaturan browser, lalu muat ulang halaman.'
          : 'Gagal membuka kamera: $e';
      setState(() => _errorMessage = message);
    }
  }
 
  Future<void> _focusAndExpose(
      TapUpDetails details, BoxConstraints constraints) async {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) return;
 
    var dx = details.localPosition.dx / constraints.maxWidth;
    final dy = details.localPosition.dy / constraints.maxHeight;
    if (_isMirrored) dx = 1 - dx;
 
    try {
      await controller.setFocusPoint(Offset(dx, dy));
      await controller.setExposurePoint(Offset(dx, dy));
    } catch (e) {
      debugPrint('Tap-to-focus tidak didukung di device ini: $e');
    }
  }
 
  Future<void> _capture() async {
    final controller = _controller;
    if (controller == null ||
        !controller.value.isInitialized ||
        _isCapturing) {
      return;
    }
 
    setState(() => _isCapturing = true);
    try {
      await Future.delayed(const Duration(milliseconds: 300));
 
      final file = await controller.takePicture();
      var bytes = await file.readAsBytes();
 
      // Bytes hasil takePicture() di camera_web ikut mirror — flip
      // balik di sini sebelum dikirim ke OCR.
      if (_isMirrored) {
        final decoded = img.decodeImage(bytes);
        if (decoded != null) {
          final flipped = img.flipHorizontal(decoded);
          bytes = Uint8List.fromList(img.encodeJpg(flipped, quality: 95));
        }
      }
 
      if (!mounted) return;
      Navigator.of(context).pop(bytes);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isCapturing = false;
        _errorMessage = 'Gagal mengambil foto: $e';
      });
    }
  }
 
  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }
 
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: const Text('Capture Foto (Live Preview)'),
      ),
      body: FutureBuilder<void>(
        future: _initFuture,
        builder: (context, snapshot) {
          if (_errorMessage != null) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.videocam_off_outlined,
                        color: Color(0xFFFF8A8A), size: 48),
                    const SizedBox(height: 16),
                    Text(
                      _errorMessage!,
                      style: const TextStyle(color: Colors.white, height: 1.4),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 16),
                    OutlinedButton(
                      onPressed: () => Navigator.of(context).maybePop(),
                      child: const Text('Kembali'),
                    ),
                  ],
                ),
              ),
            );
          }

          final controller = _controller;
          if (snapshot.connectionState != ConnectionState.done ||
              controller == null ||
              !controller.value.isInitialized) {
            return const Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  CircularProgressIndicator(color: Colors.white),
                  SizedBox(height: 14),
                  Text('Menyiapkan kamera...',
                      style: TextStyle(color: Colors.white70)),
                ],
              ),
            );
          }

          return LayoutBuilder(
            builder: (context, constraints) {
              final guideWidth = constraints.maxWidth * 0.86;
              final guideHeight = guideWidth * 0.63; // rasio kartu/KTP
              return Stack(
                fit: StackFit.expand,
                children: [
                  GestureDetector(
                    onTapUp: (details) => _focusAndExpose(details, constraints),
                    child: Transform(
                      alignment: Alignment.center,
                      transform: _isMirrored
                          ? Matrix4.rotationY(math.pi)
                          : Matrix4.identity(),
                      child: CameraPreview(controller),
                    ),
                  ),
                  // bingkai panduan dokumen
                  Center(
                    child: Container(
                      width: guideWidth,
                      height: guideHeight,
                      decoration: BoxDecoration(
                        color: Colors.transparent,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(
                          color: const Color(0xFF6EA8FE),
                          width: 2.5,
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.35),
                            blurRadius: 0,
                            spreadRadius: 999,
                          ),
                        ],
                      ),
                    ),
                  ),
                  Positioned(
                    top: 16,
                    left: 16,
                    right: 16,
                    child: Column(
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 12, vertical: 8),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.55),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            _achievedResolution != null
                                ? 'Posisikan dokumen di dalam bingkai • ${_achievedResolution!.width.toInt()}x${_achievedResolution!.height.toInt()}'
                                : 'Posisikan dokumen di dalam bingkai',
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                                color: Colors.white, fontSize: 12),
                          ),
                        ),
                        if (_isMirrored) ...[
                          const SizedBox(height: 6),
                          const Text(
                            'Preview di-mirror (hasil foto tetap benar)',
                            style:
                                TextStyle(color: Colors.white70, fontSize: 11),
                          ),
                        ],
                      ],
                    ),
                  ),
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: Container(
                      padding: const EdgeInsets.fromLTRB(24, 20, 24, 28),
                      decoration: const BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [Colors.transparent, Color(0xCC000000)],
                        ),
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Text(
                            'Ketuk area dokumen untuk fokus',
                            style:
                                TextStyle(color: Colors.white70, fontSize: 12),
                          ),
                          const SizedBox(height: 14),
                          SizedBox(
                            width: 72,
                            height: 72,
                            child: FloatingActionButton(
                              backgroundColor: Colors.white,
                              foregroundColor: Colors.black87,
                              onPressed: _isCapturing ? null : _capture,
                              child: _isCapturing
                                  ? const SizedBox(
                                      height: 24,
                                      width: 24,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2.5,
                                        color: Colors.black54,
                                      ),
                                    )
                                  : const Icon(Icons.camera_alt, size: 32),
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            _isCapturing ? 'Mengambil foto...' : 'Ambil Foto',
                            style: const TextStyle(color: Colors.white),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              );
            },
          );
        },
      ),
    );
  }
}