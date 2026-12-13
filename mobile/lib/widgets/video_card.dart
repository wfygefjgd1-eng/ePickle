import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../models/video_item.dart';
import '../utils/http_headers.dart';

class VideoCard extends StatefulWidget {
  final VideoItem item;
  final VoidCallback onTap;

  /// Optional lazy duration resolver for sites whose list HTML has no
  /// duration badge (currently fangsung). Called when [item.duration] is '-'.
  final Future<String?> Function(VideoItem item)? resolveDuration;

  const VideoCard({
    super.key,
    required this.item,
    required this.onTap,
    this.resolveDuration,
  });

  @override
  State<VideoCard> createState() => _VideoCardState();
}

class _VideoCardState extends State<VideoCard> {
  String? _resolvedDuration;
  Object? _durationRequest;

  @override
  void initState() {
    super.initState();
    _maybeResolveDuration();
  }

  @override
  void didUpdateWidget(covariant VideoCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item.url != widget.item.url ||
        oldWidget.item.duration != widget.item.duration ||
        (oldWidget.resolveDuration == null) != (widget.resolveDuration == null)) {
      _resolvedDuration = null;
      _durationRequest = null;
      _maybeResolveDuration();
    }
  }

  void _maybeResolveDuration() {
    final resolver = widget.resolveDuration;
    final item = widget.item;
    if (resolver == null || item.duration != '-') return;
    final request = Object();
    _durationRequest = request;
    unawaited(() async {
      try {
        final label = await resolver(item);
        if (!mounted || !identical(_durationRequest, request)) return;
        if (label != null && label.isNotEmpty && label != '-') {
          setState(() => _resolvedDuration = label);
        }
      } catch (_) {
        // Keep the '-' placeholder; the service negative-caches the miss so
        // a rebuild does not retry the same page.
      }
    }());
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final duration = _resolvedDuration ?? item.duration;
    final label = duration == '-' || duration.trim().isEmpty ? item.badge : duration;
    final headers = AppHttpHeaders.forMediaUrl(
      item.thumb ?? item.url,
      pageUrl: item.url,
    );
    return RepaintBoundary(
      child: Card(
        color: Theme.of(context).cardColor,
        elevation: 0,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        clipBehavior: Clip.antiAlias,
        margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
        child: InkWell(
          onTap: widget.onTap,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final thumbnailWidth = (constraints.maxWidth * 0.4).clamp(
                88.0,
                140.0,
              );
              final thumbnailHeight = thumbnailWidth * 88 / 140;
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: thumbnailWidth,
                    height: thumbnailHeight,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        if (item.thumb != null && item.thumb!.isNotEmpty)
                          CachedNetworkImage(
                            imageUrl: item.thumb!,
                            httpHeaders: headers,
                            fit: BoxFit.cover,
                            memCacheWidth: 200,
                            memCacheHeight: 125,
                            placeholder: (_, __) =>
                                Container(color: const Color(0xFF1A1A1A)),
                            errorWidget: (_, __, ___) => Container(
                              color: const Color(0xFF1A1A1A),
                              child: const Icon(
                                Icons.broken_image,
                                color: Colors.grey,
                              ),
                            ),
                          )
                        else
                          Container(
                            color: const Color(0xFF1A1A1A),
                            child: const Icon(
                              Icons.play_circle_outline,
                              color: Colors.grey,
                              size: 36,
                            ),
                          ),
                        if (label != null && label.isNotEmpty) Positioned(
                          right: 4,
                          bottom: 4,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 4,
                              vertical: 1,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.black87,
                              borderRadius: BorderRadius.circular(3),
                            ),
                            child: Text(
                              label,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 11,
                                fontFeatures: [FontFeature.tabularFigures()],
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
                      child: Text(
                        item.title,
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Color(0xFFEEEEEE),
                          fontSize: 14,
                          height: 1.3,
                        ),
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}
