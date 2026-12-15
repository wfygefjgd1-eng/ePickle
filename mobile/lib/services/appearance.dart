import 'dart:convert';

import 'package:flutter/foundation.dart';

enum AppTone {
  system('跟随系统'),
  light('浅色'),
  blue('深空蓝'),
  orange('经典橙');

  const AppTone(this.label);
  final String label;
}

enum HomeLayout { grid, grouped, original }

enum TagLayout { horizontal, sidebar }

enum VideoLayout { grid, list, original }

enum SearchLayout { unified, original }

/// A preset changes presentation only. Platform visibility, order and playback
/// preferences belong to their own settings and are left untouched.
enum LayoutPreset {
  cards('双列卡片', HomeLayout.grid, TagLayout.horizontal, VideoLayout.grid, true),
  grouped(
    '分组列表',
    HomeLayout.grouped,
    TagLayout.sidebar,
    VideoLayout.list,
    true,
  ),
  original(
    '原版布局',
    HomeLayout.original,
    TagLayout.sidebar,
    VideoLayout.original,
    false,
  );

  const LayoutPreset(
    this.label,
    this.home,
    this.tags,
    this.videos,
    this.liveFirst,
  );
  final String label;
  final HomeLayout home;
  final TagLayout tags;
  final VideoLayout videos;
  final bool liveFirst;
}

@immutable
class Appearance {
  const Appearance({
    this.tone = AppTone.system,
    this.home = HomeLayout.grid,
    this.tags = TagLayout.horizontal,
    this.videos = VideoLayout.grid,
    this.search = SearchLayout.unified,
    this.liveFirst = true,
  });

  final AppTone tone;
  final HomeLayout home;
  final TagLayout tags;
  final VideoLayout videos;
  final SearchLayout search;
  final bool liveFirst;

  // Search is independent of the home, tag and video layout presets.
  LayoutPreset? get preset => LayoutPreset.values
      .where(
        (p) =>
            p.home == home &&
            p.tags == tags &&
            p.videos == videos &&
            p.liveFirst == liveFirst,
      )
      .firstOrNull;

  Appearance withPreset(LayoutPreset preset) => Appearance(
    tone: tone,
    home: preset.home,
    tags: preset.tags,
    videos: preset.videos,
    search: search,
    liveFirst: preset.liveFirst,
  );

  Appearance copyWith({
    AppTone? tone,
    HomeLayout? home,
    TagLayout? tags,
    VideoLayout? videos,
    SearchLayout? search,
    bool? liveFirst,
  }) => Appearance(
    tone: tone ?? this.tone,
    home: home ?? this.home,
    tags: tags ?? this.tags,
    videos: videos ?? this.videos,
    search: search ?? this.search,
    liveFirst: liveFirst ?? this.liveFirst,
  );

  String encode() => jsonEncode({
    'tone': tone.name,
    'home': home.name,
    'tags': tags.name,
    'videos': videos.name,
    'search': search.name,
    'liveFirst': liveFirst,
  });

  static Appearance decode(String? stored, {bool? legacyOrange}) {
    final fallback = switch (legacyOrange) {
      true => const Appearance(tone: AppTone.orange),
      false => const Appearance(tone: AppTone.blue),
      null => const Appearance(),
    };
    if (stored == null) return fallback;
    try {
      final values = jsonDecode(stored);
      if (values is! Map<String, dynamic>) return fallback;
      T? read<T extends Enum>(String key, List<T> options) =>
          options.where((v) => v.name == values[key]).firstOrNull;
      return fallback.copyWith(
        tone: read('tone', AppTone.values),
        home: read('home', HomeLayout.values),
        tags: read('tags', TagLayout.values),
        videos: read('videos', VideoLayout.values),
        search: read('search', SearchLayout.values),
        liveFirst: values['liveFirst'] is bool
            ? values['liveFirst'] as bool
            : null,
      );
    } on FormatException {
      return fallback;
    }
  }
}
