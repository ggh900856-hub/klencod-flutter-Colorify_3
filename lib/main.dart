import 'dart:io';
import 'dart:ui' as ui;

import 'package:ffmpeg_kit_flutter_new/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new/return_code.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:gal/gal.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:video_player/video_player.dart';

void main() => runApp(const ColorifyApp());

class ColorifyApp extends StatelessWidget {
  const ColorifyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'لوّن',
      theme: ThemeData(
        useMaterial3: true,
        colorSchemeSeed: const Color(0xFF4B2FBF),
        brightness: Brightness.dark,
      ),
      builder: (context, child) =>
          Directionality(textDirection: TextDirection.rtl, child: child!),
      home: const EditorPage(),
    );
  }
}

enum MediaType { none, image, video }

class EditorPage extends StatefulWidget {
  const EditorPage({super.key});

  @override
  State<EditorPage> createState() => _EditorPageState();
}

class _EditorPageState extends State<EditorPage> {
  final GlobalKey _captureKey = GlobalKey();
  final ImagePicker _picker = ImagePicker();

  MediaType _type = MediaType.none;
  File? _file;
  VideoPlayerController? _video;

  double _contrast = 1.0; // 1 = بدون تغيير
  double _saturation = 1.0; // 1 = بدون تغيير

  bool _saving = false;
  double _progress = 0; // تقدم تصدير الفيديو (0 → 1)

  @override
  void dispose() {
    _video?.dispose();
    super.dispose();
  }

  // ---------- مصفوفات الألوان (للمعاينة) ----------

  List<double> _saturationMatrix(double s) {
    const double r = 0.213, g = 0.715, b = 0.072;
    return [
      r + (1 - r) * s, g - g * s, b - b * s, 0, 0,
      r - r * s, g + (1 - g) * s, b - b * s, 0, 0,
      r - r * s, g - g * s, b + (1 - b) * s, 0, 0,
      0, 0, 0, 1, 0,
    ];
  }

  List<double> _contrastMatrix(double c) {
    final double t = 128.0 * (1.0 - c);
    return [
      c, 0, 0, 0, t,
      0, c, 0, 0, t,
      0, 0, c, 0, t,
      0, 0, 0, 1, 0,
    ];
  }

  double _at(List<double> m, int row, int col) {
    if (row == 4) return col == 4 ? 1.0 : 0.0;
    return m[row * 5 + col];
  }

  // نتيجة = a × b (يعني b تتطبق الأول وبعدها a)
  List<double> _multiply(List<double> a, List<double> b) {
    final result = List<double>.filled(20, 0);
    for (int row = 0; row < 4; row++) {
      for (int col = 0; col < 5; col++) {
        double sum = 0;
        for (int k = 0; k < 5; k++) {
          sum += _at(a, row, k) * _at(b, k, col);
        }
        result[row * 5 + col] = sum;
      }
    }
    return result;
  }

  List<double> get _combinedMatrix =>
      _multiply(_contrastMatrix(_contrast), _saturationMatrix(_saturation));

  // ---------- رسائل ----------

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(msg),
          duration: const Duration(seconds: 8),
        ),
      );
  }

  // ---------- اختيار الملفات ----------

  Future<void> _pickImage() async {
    try {
      final XFile? picked =
          await _picker.pickImage(source: ImageSource.gallery);
      if (picked == null) {
        _toast('لم يتم اختيار صورة');
        return;
      }

      await _video?.dispose();
      if (!mounted) return;
      setState(() {
        _video = null;
        _file = File(picked.path);
        _type = MediaType.image;
        _contrast = 1.0;
        _saturation = 1.0;
      });
    } catch (e) {
      _toast('خطأ في اختيار الصورة: $e');
    }
  }

  Future<void> _pickVideo() async {
    try {
      final XFile? picked =
          await _picker.pickVideo(source: ImageSource.gallery);
      if (picked == null) {
        _toast('لم يتم اختيار فيديو');
        return;
      }

      await _video?.dispose();
      final controller = VideoPlayerController.file(File(picked.path));
      await controller.initialize();
      await controller.setLooping(true);
      await controller.play();

      if (!mounted) return;
      setState(() {
        _video = controller;
        _file = File(picked.path);
        _type = MediaType.video;
        _contrast = 1.0;
        _saturation = 1.0;
      });
    } catch (e) {
      _toast('خطأ في اختيار الفيديو: $e');
    }
  }

  void _reset() {
    setState(() {
      _contrast = 1.0;
      _saturation = 1.0;
    });
  }

  // ---------- الحفظ ----------

  Future<void> _save() async {
    if (_type == MediaType.image) {
      await _saveImage();
    } else if (_type == MediaType.video) {
      await _saveVideo();
    }
  }

  Future<void> _saveImage() async {
    setState(() => _saving = true);
    try {
      final boundary = _captureKey.currentContext!.findRenderObject()
          as RenderRepaintBoundary;
      final ui.Image img = await boundary.toImage(pixelRatio: 3.0);
      final byteData =
          await img.toByteData(format: ui.ImageByteFormat.png);
      final bytes = byteData!.buffer.asUint8List();

      await Gal.putImageBytes(
        bytes,
        name: 'colorify_${DateTime.now().millisecondsSinceEpoch}.png',
      );
      _toast('تم حفظ الصورة في المعرض ✅');
    } catch (e) {
      _toast('فشل الحفظ: $e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _saveVideo() async {
    final input = _file;
    final controller = _video;
    if (input == null || controller == null) return;

    await controller.pause();
    setState(() {
      _saving = true;
      _progress = 0;
    });

    final dir = await getTemporaryDirectory();
    final outPath =
        '${dir.path}/colorify_${DateTime.now().millisecondsSinceEpoch}.mp4';
    final totalMs = controller.value.duration.inMilliseconds;

    final c = _contrast.toStringAsFixed(2);
    final s = _saturation.toStringAsFixed(2);

    final command = '-y -i "${input.path}" '
        '-vf "eq=contrast=$c:saturation=$s" '
        '-c:v libx264 -preset veryfast -crf 18 -pix_fmt yuv420p '
        '-c:a copy "$outPath"';

    await FFmpegKit.executeAsync(
      command,
      (session) async {
        final code = await session.getReturnCode();
        if (ReturnCode.isSuccess(code)) {
          try {
            await Gal.putVideo(outPath);
            _toast('تم حفظ الفيديو في المعرض ✅');
          } catch (e) {
            _toast('فشل الحفظ في المعرض: $e');
          }
          try {
            await File(outPath).delete();
          } catch (_) {}
        } else {
          final logs = await session.getAllLogsAsString();
          debugPrint('FFmpeg error: $logs');
          _toast('فشل تصدير الفيديو ❌');
        }
        if (mounted) {
          setState(() => _saving = false);
          controller.play();
        }
      },
      null,
      (stats) {
        if (totalMs > 0 && mounted) {
          setState(() {
            _progress = (stats.getTime() / totalMs).clamp(0.0, 1.0);
          });
        }
      },
    );
  }

  // ---------- الواجهة ----------

  Widget _buildPreview() {
    switch (_type) {
      case MediaType.none:
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.perm_media_outlined, size: 80),
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: _pickImage,
              icon: const Icon(Icons.image),
              label: const Text('اختر صورة'),
            ),
            const SizedBox(height: 8),
            FilledButton.tonalIcon(
              onPressed: _pickVideo,
              icon: const Icon(Icons.videocam),
              label: const Text('اختر فيديو'),
            ),
          ],
        );

      case MediaType.image:
        return RepaintBoundary(
          key: _captureKey,
          child: ColorFiltered(
            colorFilter: ColorFilter.matrix(_combinedMatrix),
            child: Image.file(_file!, fit: BoxFit.contain),
          ),
        );

      case MediaType.video:
        final v = _video!;
        return Stack(
          alignment: Alignment.center,
          children: [
            AspectRatio(
              aspectRatio: v.value.aspectRatio,
              child: ColorFiltered(
                colorFilter: ColorFilter.matrix(_combinedMatrix),
                child: VideoPlayer(v),
              ),
            ),
            Positioned(
              bottom: 8,
              child: IconButton.filledTonal(
                onPressed: _saving
                    ? null
                    : () => setState(() {
                          v.value.isPlaying ? v.pause() : v.play();
                        }),
                icon: Icon(
                    v.value.isPlaying ? Icons.pause : Icons.play_arrow),
              ),
            ),
          ],
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    final hasMedia = _type != MediaType.none;

    return Scaffold(
      appBar: AppBar(
        title: const Text('لوّن'),
        actions: [
          IconButton(
            tooltip: 'إعادة ضبط',
            onPressed: hasMedia && !_saving ? _reset : null,
            icon: const Icon(Icons.restart_alt),
          ),
          IconButton(
            tooltip: 'حفظ',
            onPressed: (hasMedia && !_saving) ? _save : null,
            icon: _saving
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.save_alt),
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            if (_saving && _type == MediaType.video)
              Column(
                children: [
                  LinearProgressIndicator(value: _progress),
                  Padding(
                    padding: const EdgeInsets.all(6),
                    child: Text(
                        'جاري تصدير الفيديو... ${(_progress * 100).toStringAsFixed(0)}%'),
                  ),
                ],
              ),
            Expanded(child: Center(child: _buildPreview())),
            if (hasMedia)
              Container(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _buildSlider(
                      icon: Icons.contrast,
                      label: 'التباين',
                      value: _contrast,
                      onChanged: (v) => setState(() => _contrast = v),
                    ),
                    _buildSlider(
                      icon: Icons.color_lens,
                      label: 'التشبع',
                      value: _saturation,
                      onChanged: (v) => setState(() => _saturation = v),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: _saving ? null : _pickImage,
                            icon: const Icon(Icons.image),
                            label: const Text('صورة'),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: _saving ? null : _pickVideo,
                            icon: const Icon(Icons.videocam),
                            label: const Text('فيديو'),
                          ),
                        ),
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

  Widget _buildSlider({
    required IconData icon,
    required String label,
    required double value,
    required ValueChanged<double> onChanged,
  }) {
    return Row(
      children: [
        Icon(icon),
        const SizedBox(width: 8),
        SizedBox(width: 56, child: Text(label)),
        Expanded(
          child: Slider(
            value: value,
            min: 0.0,
            max: 2.0,
            divisions: 200,
            onChanged: _saving ? null : onChanged,
          ),
        ),
        SizedBox(
          width: 44,
          child: Text(
            value.toStringAsFixed(2),
            textAlign: TextAlign.center,
          ),
        ),
      ],
    );
  }
}