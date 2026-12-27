import 'dart:collection';
import 'dart:typed_data';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import '../utils/http_client.dart';
import '../utils/http_headers.dart';

class WindowsCover extends StatefulWidget {
  const WindowsCover({
    super.key,
    required this.url,
    required this.page,
    required this.width,
  });
  final String url, page;
  final int width;
  @override
  State<WindowsCover> createState() => _CoverState();
}

class _CoverState extends State<WindowsCover> {
  static final client = AppHttpClient.create(
    connectTimeout: const Duration(seconds: 5),
    receiveTimeout: const Duration(seconds: 7),
  );
  static final queue = Queue<_CoverState>();
  static int active = 0;
  final cancel = CancelToken();
  Uint8List? bytes;
  bool failed = false;
  @override
  void initState() {
    super.initState();
    enqueue();
  }

  void enqueue() {
    queue.add(this);
    pump();
  }

  static void pump() {
    while (active < 4 && queue.isNotEmpty) {
      active++;
      queue.removeFirst().load().whenComplete(() {
        active--;
        pump();
      });
    }
  }

  Future<void> load() async {
    for (var attempt = 0; attempt < 2 && !cancel.isCancelled; attempt++) {
      try {
        final headers = AppHttpHeaders.forMediaUrl(
          widget.url,
          pageUrl: widget.page,
        );
        final result = await client.get<List<int>>(
          widget.url,
          cancelToken: cancel,
          options: Options(
            responseType: ResponseType.bytes,
            headers: {
              if (attempt == 0)
                ...headers
              else
                'Referer': '${Uri.parse(widget.page).origin}/',
              'Accept': 'image/webp,image/png,image/jpeg,image/*;q=0.8',
            },
          ),
        );
        final data = result.data;
        if (!mounted) return;
        if (result.statusCode == 200 &&
            data != null &&
            data.isNotEmpty &&
            !(result.headers.value('content-type') ?? '').startsWith('text/')) {
          setState(
            () => bytes = data is Uint8List ? data : Uint8List.fromList(data),
          );
          return;
        }
        if (result.statusCode == 404 || result.statusCode == 429) break;
      } catch (_) {
        if (cancel.isCancelled) return;
      }
    }
    if (mounted) setState(() => failed = true);
  }

  @override
  void dispose() {
    queue.remove(this);
    cancel.cancel();
    super.dispose();
  }

  Widget retry() => Center(
    child: IconButton(
      tooltip: '重新加载封面',
      icon: const Icon(Icons.refresh),
      onPressed: () {
        setState(() {
          failed = false;
          bytes = null;
        });
        enqueue();
      },
    ),
  );
  @override
  Widget build(BuildContext context) {
    if (failed) return retry();
    if (bytes == null) return const SizedBox.expand();
    return Image.memory(
      bytes!,
      cacheWidth: widget.width,
      fit: BoxFit.cover,
      errorBuilder: (_, e, s) => retry(),
    );
  }
}
