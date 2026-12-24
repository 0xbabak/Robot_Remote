import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:video_player/video_player.dart';

/// Plays back the video recorded during a test.
class VideoScreen extends StatefulWidget {
  const VideoScreen({super.key, required this.file, required this.title});
  final File file;
  final String title;

  @override
  State<VideoScreen> createState() => _VideoScreenState();
}

class _VideoScreenState extends State<VideoScreen> {
  late final VideoPlayerController _c;
  String? _error;

  @override
  void initState() {
    super.initState();
    _c = VideoPlayerController.file(widget.file)
      ..addListener(() {
        if (mounted) setState(() {});
      });
    _c.initialize().then((_) => _c.play()).catchError((Object e) {
      if (mounted) setState(() => _error = 'Video açılamadı: $e');
    });
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  String _fmt(Duration d) => '${d.inMinutes.toString().padLeft(2, '0')}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    final v = _c.value;
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        title: Text(widget.title),
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
      ),
      body: _error != null
          ? Center(child: Text(_error!, style: const TextStyle(color: Colors.white)))
          : !v.isInitialized
              ? const Center(child: CircularProgressIndicator(color: Colors.white))
              : Column(children: [
                  Expanded(child: Center(child: AspectRatio(aspectRatio: v.aspectRatio, child: VideoPlayer(_c)))),
                  VideoProgressIndicator(_c, allowScrubbing: true, padding: const EdgeInsets.symmetric(horizontal: 16)),
                  Padding(
                    padding: const EdgeInsets.all(8),
                    child: Row(children: [
                      IconButton(
                        color: Colors.white,
                        iconSize: 36,
                        icon: Icon(v.isPlaying ? Icons.pause_circle : Icons.play_circle),
                        onPressed: () => v.isPlaying ? _c.pause() : _c.play(),
                      ),
                      Text('${_fmt(v.position)} / ${_fmt(v.duration)}', style: const TextStyle(color: Colors.white)),
                    ]),
                  ),
                ]),
    );
  }
}
