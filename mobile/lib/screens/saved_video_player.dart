import 'package:flutter/material.dart';

import '../services/layout_settings.dart';
import '../services/source_catalog.dart';
import '../services/watch_history.dart';
import 'search_feed_screen.dart';
import 'video_feed_screen.dart';

/// Resolve the original adapter again, including hidden and custom platforms.
/// The player will request a fresh stream instead of opening a stale signed URL.
Widget? savedVideoPlayer(SavedVideo entry, LayoutSettings layout) {
  final uri = Uri.tryParse(entry.item.url);
  if (uri == null ||
      uri.host.isEmpty ||
      (uri.scheme != 'http' && uri.scheme != 'https')) {
    return null;
  }
  final sites = layout.allManagedSites;
  final id = entry.siteId;
  SiteDef? site;
  if (id != null) {
    site = sites.where((s) => s.id == id).firstOrNull;
    if (site == null) return null;
  } else {
    // Old records have no site ID. A custom domain may still be registered.
    site = sites
        .where(
          (s) => s.mirrors.any((base) => Uri.tryParse(base)?.host == uri.host),
        )
        .firstOrNull;
  }
  if (site?.kind == SiteKind.live) {
    return VideoFeedScreen(
      site: site,
      initialItems: [entry.item],
      autoStart: true,
      initialItemsOnly: true,
    );
  }
  return SearchFeedScreen(
    items: [entry.item],
    source: site == null ? SearchSource.generic : SearchSource.forSite(site),
    title: site?.name ?? entry.title,
    site: site,
  );
}
