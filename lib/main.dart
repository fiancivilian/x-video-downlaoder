import 'dart:convert';
import 'dart:math';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:gal/gal.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

void main() {
  runApp(const XDownloaderApp());
}

class XDownloaderApp extends StatelessWidget {
  const XDownloaderApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'X Video Downloader',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: Colors.blueAccent,
          brightness: Brightness.dark,
        ),
        useMaterial3: true,
      ),
      home: const DownloaderHomePage(),
    );
  }
}

class VideoQuality {
  final String label;
  final int height;
  final String url;

  VideoQuality({
    required this.label,
    required this.height,
    required this.url,
  });
}

class FetchResult {
  final String author;
  final String sourceName;
  final List<VideoQuality> qualities;

  FetchResult({
    required this.author,
    required this.sourceName,
    required this.qualities,
  });
}

class DownloaderHomePage extends StatefulWidget {
  const DownloaderHomePage({super.key});

  @override
  State<DownloaderHomePage> createState() => _DownloaderHomePageState();
}

class _DownloaderHomePageState extends State<DownloaderHomePage> {
  final TextEditingController _urlController = TextEditingController();
  bool _isLoading = false;
  bool _isDownloading = false;
  double _downloadProgress = 0.0;
  String? _statusMessage;
  String? _videoAuthor;
  String? _usedSource;
  List<VideoQuality> _qualities = [];

  final Map<String, String> _headers = const {
    'User-Agent':
        'Mozilla/5.0 (Linux; Android 14; Mobile) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Mobile Safari/537.36',
    'Accept': 'application/json',
  };

  Future<void> _pasteLink() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    if (data?.text != null && data!.text!.isNotEmpty) {
      setState(() {
        _urlController.text = data.text!.trim();
      });
    }
  }

  String? _extractTweetId(String url) {
    final regex = RegExp(r'status/(\d+)');
    final match = regex.firstMatch(url);
    return match?.group(1);
  }

  List<VideoQuality> _parseVariants(List<dynamic> variants, {String? fallbackUrl}) {
    final Map<String, VideoQuality> mappedQualities = {};

    for (final v in variants) {
      final contentType = v['content_type']?.toString() ?? '';
      final url = v['url']?.toString();

      if (contentType == 'video/mp4' && url != null && url.isNotEmpty) {
        int height = _extractHeightFromUrl(url);

        String label;
        if (height > 0 && height <= 360) {
          label = '360p';
        } else if (height > 360 && height <= 540) {
          label = '480p';
        } else if (height > 540 && height <= 720) {
          label = '720p';
        } else if (height > 720) {
          label = '1080p';
        } else {
          label = 'Standar';
        }

        if (!mappedQualities.containsKey(label) ||
            height > mappedQualities[label]!.height) {
          mappedQualities[label] = VideoQuality(
            label: label,
            height: height,
            url: url,
          );
        }
      }
    }

    if (mappedQualities.isEmpty && fallbackUrl != null && fallbackUrl.isNotEmpty) {
      final height = _extractHeightFromUrl(fallbackUrl);
      mappedQualities['Auto'] = VideoQuality(
        label: height > 0 ? '${height}p (Terbaik)' : 'Kualitas Terbaik',
        height: height > 0 ? height : 720,
        url: fallbackUrl,
      );
    }

    final sortedList = mappedQualities.values.toList()
      ..sort((a, b) => a.height.compareTo(b.height));
    return sortedList;
  }

  int _extractHeightFromUrl(String url) {
    final resMatch = RegExp(r'(\d+)x(\d+)').firstMatch(url);
    if (resMatch != null) {
      final w = int.tryParse(resMatch.group(1)!) ?? 0;
      final h = int.tryParse(resMatch.group(2)!) ?? 0;
      return w < h ? w : h;
    }
    return 0;
  }

  String _generateSyndicationToken(String tweetId) {
    final double numVal = (double.parse(tweetId) / 1e15) * pi;
    final int intPart = numVal.floor();
    double fracPart = numVal - intPart;
    final buffer = StringBuffer(intPart.toRadixString(36));
    for (int i = 0; i < 10 && fracPart > 0; i++) {
      fracPart *= 36;
      final digit = fracPart.floor();
      buffer.write(digit.toRadixString(36));
      fracPart -= digit;
    }
    return buffer.toString().replaceAll(RegExp(r'(0+|\.)'), '');
  }

  Future<FetchResult?> _tryFxTwitter(String tweetId) async {
    try {
      final res = await http
          .get(
            Uri.parse('https://api.fxtwitter.com/status/$tweetId'),
            headers: _headers,
          )
          .timeout(const Duration(seconds: 10));

      if (res.statusCode != 200) return null;

      final data = jsonDecode(res.body);
      final tweet = data['tweet'];
      final videos = tweet?['media']?['videos'] as List?;
      if (videos == null || videos.isEmpty) return null;

      final firstVideo = videos.first;
      final variants = firstVideo['variants'] as List? ?? [];
      final qualities = _parseVariants(
        variants,
        fallbackUrl: firstVideo['url']?.toString(),
      );

      if (qualities.isEmpty) return null;

      return FetchResult(
        author: tweet['author']?['name']?.toString() ?? 'Pengguna X',
        sourceName: 'Server 1 (FxTwitter)',
        qualities: qualities,
      );
    } catch (_) {
      return null;
    }
  }

  Future<FetchResult?> _trySyndication(String tweetId) async {
    try {
      final token = _generateSyndicationToken(tweetId);
      final url = Uri.parse(
        'https://cdn.syndication.twimg.com/tweet-result?id=$tweetId&lang=en&token=$token',
      );

      final res = await http
          .get(url, headers: _headers)
          .timeout(const Duration(seconds: 10));

      if (res.statusCode != 200) return null;

      final data = jsonDecode(res.body);
      final mediaDetails = data['mediaDetails'] as List?;
      if (mediaDetails == null || mediaDetails.isEmpty) return null;

      final videoMedia = mediaDetails.firstWhere(
        (m) => m['type'] == 'video' || m['type'] == 'animated_gif',
        orElse: () => null,
      );

      if (videoMedia == null) return null;

      final variants = videoMedia['video_info']?['variants'] as List? ?? [];
      final qualities = _parseVariants(variants);
      if (qualities.isEmpty) return null;

      return FetchResult(
        author: data['user']?['name']?.toString() ?? 'Pengguna X',
        sourceName: 'Server 2 (Syndication)',
        qualities: qualities,
      );
    } catch (_) {
      return null;
    }
  }

  Future<FetchResult?> _tryVxTwitter(String tweetId) async {
    try {
      final res = await http
          .get(
            Uri.parse('https://api.vxtwitter.com/Twitter/status/$tweetId'),
            headers: _headers,
          )
          .timeout(const Duration(seconds: 10));

      if (res.statusCode != 200) return null;

      final data = jsonDecode(res.body);
      final mediaList = data['media_extended'] as List?;
      if (mediaList == null || mediaList.isEmpty) return null;

      final videoMedia = mediaList.firstWhere(
        (m) => m['type'] == 'video' || m['type'] == 'gif',
        orElse: () => null,
      );

      if (videoMedia == null || videoMedia['url'] == null) return null;

      final videoUrl = videoMedia['url'].toString();
      final qualities = _parseVariants([], fallbackUrl: videoUrl);
      if (qualities.isEmpty) return null;

      return FetchResult(
        author: data['user_name']?.toString() ?? 'Pengguna X',
        sourceName: 'Server 3 (VxTwitter)',
        qualities: qualities,
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> _fetchVideoInfo() async {
    final inputUrl = _urlController.text.trim();
    final tweetId = _extractTweetId(inputUrl);

    if (tweetId == null) {
      setState(() {
        _statusMessage =
            'Link tidak valid. Pastikan link berasal dari postingan X.';
        _qualities = [];
      });
      return;
    }

    setState(() {
      _isLoading = true;
      _qualities = [];
      _videoAuthor = null;
      _usedSource = null;
      _statusMessage = 'Mencoba Server 1 (FxTwitter)...';
    });

    FetchResult? result;

    result = await _tryFxTwitter(tweetId);

    if (result == null && mounted) {
      setState(() {
        _statusMessage = 'Server 1 gagal. Mencoba Server 2 (Syndication)...';
      });
      result = await _trySyndication(tweetId);
    }

    if (result == null && mounted) {
      setState(() {
        _statusMessage = 'Server 2 gagal. Mencoba Server 3 (VxTwitter)...';
      });
      result = await _tryVxTwitter(tweetId);
    }

    if (!mounted) return;

    if (result != null) {
      setState(() {
        _videoAuthor = result!.author;
        _usedSource = result.sourceName;
        _qualities = result.qualities;
        _statusMessage = 'Video ditemukan! Pilih resolusi untuk mengunduh:';
        _isLoading = false;
      });
    } else {
      setState(() {
        _statusMessage =
            'Semua server gagal mengambil video.\nKemungkinan video terkunci umur ketat (butuh login/cookie), akun privat, atau postingan tidak memiliki video.';
        _isLoading = false;
      });
    }
  }

  Future<void> _downloadVideo(VideoQuality quality) async {
    setState(() {
      _isDownloading = true;
      _downloadProgress = 0.0;
      _statusMessage = 'Mengunduh video (${quality.label})...';
    });

    try {
      final tempDir = await getTemporaryDirectory();
      final cleanLabel = quality.label.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '');
      final fileName =
          'x_video_${DateTime.now().millisecondsSinceEpoch}_$cleanLabel.mp4';
      final savePath = '${tempDir.path}/$fileName';

      final dio = Dio();
      await dio.download(
        quality.url,
        savePath,
        options: Options(headers: _headers),
        onReceiveProgress: (received, total) {
          if (total > 0 && mounted) {
            setState(() {
              _downloadProgress = received / total;
            });
          }
        },
      );

      await Gal.putVideo(savePath);

      if (mounted) {
        setState(() {
          _statusMessage =
              'Berhasil! Video (${quality.label}) tersimpan di Galeri.';
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Video ${quality.label} berhasil disimpan ke Galeri!'),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _statusMessage = 'Gagal mengunduh video: $e';
        });
      }
    } finally {
      if (mounted) {
        setState(() {
          _isDownloading = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('X Video Downloader'),
        centerTitle: true,
      ),
      body: Padding(
        padding: const EdgeInsets.all(20.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: _urlController,
              decoration: InputDecoration(
                labelText: 'Tempel Link Video X di sini',
                hintText: 'https://x.com/username/status/...',
                border: const OutlineInputBorder(),
                suffixIcon: IconButton(
                  icon: const Icon(Icons.paste),
                  tooltip: 'Tempel Link',
                  onPressed: _pasteLink,
                ),
              ),
            ),
            const SizedBox(height: 14),
            FilledButton.icon(
              onPressed: _isLoading || _isDownloading ? null : _fetchVideoInfo,
              icon: _isLoading
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.search),
              label: const Text('Cek & Ambil Video'),
            ),
            const SizedBox(height: 20),
            if (_statusMessage != null)
              Text(
                _statusMessage!,
                style: const TextStyle(fontSize: 14),
                textAlign: TextAlign.center,
              ),
            if (_videoAuthor != null) ...[
              const SizedBox(height: 8),
              Text(
                'Kreator: $_videoAuthor',
                style: const TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 16,
                ),
                textAlign: TextAlign.center,
              ),
            ],
            if (_usedSource != null) ...[
              const SizedBox(height: 4),
              Text(
                'Sumber: $_usedSource',
                style: TextStyle(
                  fontSize: 12,
                  color: Colors.grey[400],
                ),
                textAlign: TextAlign.center,
              ),
            ],
            const SizedBox(height: 16),
            if (_isDownloading) ...[
              LinearProgressIndicator(value: _downloadProgress),
              const SizedBox(height: 8),
              Text(
                '${(_downloadProgress * 100).toStringAsFixed(0)}%',
                textAlign: TextAlign.center,
              ),
            ],
            if (_qualities.isNotEmpty && !_isDownloading)
              Expanded(
                child: ListView.separated(
                  itemCount: _qualities.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 10),
                  itemBuilder: (context, index) {
                    final q = _qualities[index];
                    return ElevatedButton.icon(
                      onPressed: () => _downloadVideo(q),
                      icon: const Icon(Icons.download),
                      label: Text('Download ${q.label}'),
                      style: ElevatedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 14),
                      ),
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }
}
