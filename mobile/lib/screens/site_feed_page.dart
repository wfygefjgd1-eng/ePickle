import 'package:flutter/material.dart';
import '../services/source_catalog.dart';
import 'site_tag_directory_page.dart';

/// Source entry always opens its category directory; no bottom navigation.
class SiteFeedPage extends StatelessWidget {
  const SiteFeedPage({super.key, required this.site});
  final SiteDef site;
  @override
  Widget build(BuildContext context) => SiteTagDirectoryPage(site: site);
}
