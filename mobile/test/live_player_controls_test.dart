import 'package:epickle/services/app_settings.dart';
import 'package:epickle/widgets/forward_45_icon.dart';
import 'package:epickle/widgets/video_player_page.dart';
import 'package:epickle/utils/playback_helpers.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  for (final live in [false, true]) {
    for (final immersive in [false, true]) {
      testWidgets(
        'live=$live immersive=$immersive controls',
        (tester) async {
          SharedPreferences.setMockInitialValues({});
          var taps = 0;
          final page = PageController();
          final slider = ValueNotifier<double>(0);
          final current = ValueNotifier<String>('0:00');
          final total = ValueNotifier<String>('0:00');
          final speed = ValueNotifier<String>('');
          final settings = AppSettings();
          await settings.load();
          expect(settings.showMuteButton, isTrue);
          await tester.pumpWidget(
            ChangeNotifierProvider.value(
              value: settings,
              child: MaterialApp(
                home: Scaffold(
                  body: VideoPlayerPage(
                    items: const [],
                    currentIndex: 0,
                    controller: null,
                    pageLoading: false,
                    muted: false,
                    immersive: immersive,
                    isLive: live,
                    pageCtrl: page,
                    sliderValue: slider,
                    currentTime: current,
                    totalTime: total,
                    titleText: '',
                    speedLabel: speed,
                    livePaused: false,
                    onPageChanged: (_) {},
                    onMute: () => taps++,
                    onFastForward: () {},
                    onFullscreen: () {},
                    onBack: () {},
                    onOpenSettings: () {},
                    onLiveToggle: () {},
                    onSeekPreview: (_) {},
                    onSeekStart: () {},
                    onSeekEnd: (_) {},
                  ),
                ),
              ),
            ),
          );
          await tester.pump();
          if (immersive) {
            await tester.tapAt(const Offset(300, 300));
            await tester.pump(const Duration(milliseconds: 350));
          }
          expect(
            find.byIcon(Icons.settings),
            live ? findsNothing : findsOneWidget,
          );
          expect(find.byType(Forward45Icon), findsNothing);
          final mute = find.byKey(const ValueKey('player_mute'));
          expect(mute, findsOneWidget);
          expect(tester.getSize(mute), const Size.square(84));
          expect(
            tester.getBottomLeft(mute),
            immersive ? const Offset(707, 458) : const Offset(710, 394),
          );
          await tester.tap(mute);
          expect(taps, 1);
          expect(
            find.byType(FeedProgressBar),
            live ? findsNothing : findsOneWidget,
          );
          await tester.pumpWidget(const SizedBox.shrink());
          page.dispose();
          slider.dispose();
          current.dispose();
          total.dispose();
          speed.dispose();
          settings.dispose();
        },
        variant: TargetPlatformVariant({
          TargetPlatform.android,
          TargetPlatform.iOS,
        }),
      );
    }
  }
}
