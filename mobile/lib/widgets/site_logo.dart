import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../services/source_catalog.dart';

/// Favicon / site mark for catalog entries.
class SiteLogo extends StatelessWidget {
  const SiteLogo({
    super.key,
    required this.site,
    this.size = 44,
    this.local = false,
  });

  final SiteDef site;
  final double size;
  final bool local;

  String get _faviconUrl {
    final host = Uri.tryParse(site.primaryHost)?.host;
    if (host == null || host.isEmpty) {
      return '';
    }
    // Public favicon proxy — works without CORS issues in Flutter network image.
    return 'https://www.google.com/s2/favicons?domain=$host&sz=128';
  }

  @override
  Widget build(BuildContext context) {
    if (local) return _Letter(site: site, size: size);
    final url = _faviconUrl;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final decodeWidth = (size * dpr).round().clamp(1, 128);
    return ClipRRect(
      borderRadius: BorderRadius.circular(size * 0.22),
      child: Container(
        width: size,
        height: size,
        color: const Color(0xFF2A2A2A),
        child: url.isEmpty
            ? _Letter(site: site, size: size)
            : CachedNetworkImage(
                imageUrl: url,
                width: size,
                height: size,
                memCacheWidth: decodeWidth,
                fit: BoxFit.cover,
                fadeInDuration: const Duration(milliseconds: 150),
                placeholder: (_, __) => _Letter(site: site, size: size),
                errorWidget: (_, __, ___) => _Letter(site: site, size: size),
              ),
      ),
    );
  }
}

class _Letter extends StatelessWidget {
  const _Letter({required this.site, required this.size});

  final SiteDef site;
  final double size;

  @override
  Widget build(BuildContext context) {
    final mark = switch (site.id) {
      'md91' => '91',
      'ro85' => '85',
      'huangguo' => '果',
      _ => site.letter,
    };
    final base = Color(site.color);
    final hsl = HSLColor.fromColor(base);
    final light = base.computeLuminance() > .36;
    final top = hsl
        .withLightness((hsl.lightness + .14).clamp(.42, light ? .64 : .55))
        .toColor();
    final bottom = hsl
        .withLightness(hsl.lightness.clamp(.27, light ? .5 : .42))
        .toColor();
    return ExcludeSemantics(
      child: Container(
        width: size,
        height: size,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(size * .265),
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [top, bottom],
          ),
        ),
        child: Text(
          mark,
          textScaler: TextScaler.noScaling,
          maxLines: 1,
          style: TextStyle(
            color: light ? const Color(0xFF32210B) : Colors.white,
            fontWeight: FontWeight.w800,
            fontSize: size * (mark.length > 1 ? .43 : .52),
            height: 1,
            letterSpacing: -.5,
          ),
        ),
      ),
    );
  }
}
