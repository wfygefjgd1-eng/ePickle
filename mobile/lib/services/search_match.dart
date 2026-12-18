import '../models/video_item.dart';

/// Search pages can be filled entirely with recommendations, even with a
/// successful status. Use only card text and the path, never the search box,
/// tracking parameters or referrer, as evidence for a literal match.
class SearchMatch {
  SearchMatch(String query)
    : _terms = _words(query).split(' ').where((t) => t.isNotEmpty).toList();

  final List<String> _terms;
  static final _separators = RegExp(r'[^\p{L}\p{N}]+', unicode: true);
  static String _words(String text) =>
      text.toLowerCase().replaceAll(_separators, ' ').trim();

  bool matches(String text) {
    final candidate = _words(text);
    return _terms.isNotEmpty && _terms.every(candidate.contains);
  }

  bool matchesVideo(VideoItem item) {
    if (matches(item.title)) return true;
    final path = Uri.tryParse(item.url)?.path ?? '';
    try {
      return matches('${item.title} ${Uri.decodeComponent(path)}');
    } on ArgumentError {
      return matches('${item.title} $path');
    }
  }

  /// Tag and short-drama searches can match a synopsis, character name or
  /// traditional spelling. Keep server matches there, with title hits first.
  List<VideoItem> order(Iterable<VideoItem> items, {bool literalOnly = false}) {
    final hits = <VideoItem>[];
    final related = <VideoItem>[];
    for (final item in items) {
      if (matchesVideo(item)) {
        hits.add(item);
      } else if (!literalOnly) {
        related.add(item);
      }
    }
    return hits..addAll(related);
  }
}
