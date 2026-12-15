import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';

Future<void> _checkIcon(String path, int size, {bool opaque = false}) async {
  final bytes = await File(path).readAsBytes();
  final codec = await ui.instantiateImageCodec(bytes);
  try {
    final frame = await codec.getNextFrame();
    try {
      expect(frame.image.width, size, reason: path);
      expect(frame.image.height, size, reason: path);
      if (opaque) {
        // Apple's app icon catalog requires a PNG without an alpha channel.
        expect(bytes[25], 2, reason: '$path must be RGB');
      }
    } finally {
      frame.image.dispose();
    }
  } finally {
    codec.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'iPhone, iPad and marketing icons match the Xcode asset catalog',
    () async {
      const dir = 'ios/Runner/Assets.xcassets/AppIcon.appiconset';
      final catalog = jsonDecode(
        await File('$dir/Contents.json').readAsString(),
      );
      final entries = (catalog['images'] as List).cast<Map<String, dynamic>>();
      final store = entries.singleWhere((e) => e['idiom'] == 'ios-marketing');
      expect(store['size'], '1024x1024');
      expect(store['scale'], '1x');
      for (final entry in entries) {
        final points = double.parse(entry['size'].split('x').first);
        final scale = int.parse(entry['scale'].split('x').first);
        await _checkIcon(
          '$dir/${entry['filename']}',
          (points * scale).round(),
          opaque: true,
        );
      }
    },
  );

  test('Android launcher icons cover legacy and adaptive densities', () async {
    const res = 'android/app/src/main/res';
    const densities = {
      'mdpi': 1.0,
      'hdpi': 1.5,
      'xhdpi': 2.0,
      'xxhdpi': 3.0,
      'xxxhdpi': 4.0,
    };
    for (final entry in densities.entries) {
      await _checkIcon(
        '$res/mipmap-${entry.key}/ic_launcher.png',
        (48 * entry.value).round(),
      );
      await _checkIcon(
        '$res/drawable-${entry.key}/ic_launcher_foreground.png',
        (108 * entry.value).round(),
      );
    }
  });
}
