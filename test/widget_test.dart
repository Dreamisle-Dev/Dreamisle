import 'dart:typed_data';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import 'package:dreamisle/src/rust/models.dart';
import 'package:dreamisle/state/playback_clock.dart';
import 'package:dreamisle/theme/dream_tokens.dart';
import 'package:dreamisle/theme/liquid_glass_system.dart';
import 'package:dreamisle/widgets/synced_lyrics.dart';

void main() {
  test('DreamTokens formats durations, concentric radius, and EQ labels', () {
    expect(formatDurationInt(0), '0:00');
    expect(formatDurationInt(125000), '2:05');
    expect(formatDurationMs(BigInt.from(220000)), '3:40');
    expect(concentricRadius(24, 10), 14.0);
    expect(concentricRadius(12, 10), 8.0);
    expect(eqPresetLabel('hifi'), 'Hi-Fi');
    expect(eqPresetLabel('acg'), 'ACG');
  });

  test('Liquid Glass optical recipes separate 2D standard and 3D premium', () {
    final standard = resolveDreamGlassSettings(
      level: DreamGlassLevel.regular,
      isLight: true,
      quality: GlassQuality.standard,
    );
    expect(standard.frost, 0.0);
    expect(standard.rimLight, 0.0);
    expect(standard.bodyShade, 0.0);
    expect(standard.thickness, inInclusiveRange(9.0, 12.0));

    final premium = resolveDreamGlassSettings(
      level: DreamGlassLevel.regular,
      isLight: true,
      quality: GlassQuality.premium,
    );
    expect(premium.lensModel, GlassLensModel.spherical);
    expect(premium.thickness, greaterThanOrEqualTo(22.0));
  });

  testWidgets('DreamGlassTextField retains focus on first tap', (tester) async {
    final controller = TextEditingController();
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      CupertinoApp(
        home: CupertinoPageScaffold(
          child: Center(
            child: SizedBox(
              width: 240,
              child: DreamGlassTextField(
                controller: controller,
                placeholder: 'Search',
                prefixIcon: CupertinoIcons.search,
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.byType(CupertinoTextField));
    await tester.pump();
    await tester.enterText(find.byType(CupertinoTextField), 'Dreamisle');
    await tester.pump();

    expect(controller.text, 'Dreamisle');
  });

  testWidgets(
      'PlaybackClock compensates latency, rejects stale anchors, and halts on status sync',
      (tester) async {
    final clock = PlaybackClock();
    clock.updateLyrics([
      LyricLine(
        timeMs: BigInt.from(1000),
        text: 'First',
        words: const [],
        isStatic: false,
      ),
      LyricLine(
        timeMs: BigInt.from(5000),
        text: 'Second',
        words: const [],
        isStatic: false,
      ),
    ]);

    // 5030ms raw position with 60ms output latency => 4970ms heard => still line 0
    clock.applyAnchor(
      PlaybackClockEvent(
        seq: BigInt.from(10),
        generation: BigInt.from(2),
        positionMs: BigInt.from(5030),
        durationMs: BigInt.from(10000),
        outputLatencyMs: 60,
        isPlaying: true,
        speed: 1.0,
        anchorMonotonicMs: BigInt.from(100),
      ),
    );
    expect(clock.positionMs.value, closeTo(4970.0, 0.1));
    expect(clock.activeLyricIndex.value, 0);
    expect(clock.isPlaying, isTrue);

    // Stale generation (gen=1 < gen=2) must be rejected
    clock.applyAnchor(
      PlaybackClockEvent(
        seq: BigInt.from(99),
        generation: BigInt.from(1),
        positionMs: BigInt.from(1000),
        durationMs: BigInt.from(10000),
        outputLatencyMs: 60,
        isPlaying: true,
        speed: 1.0,
        anchorMonotonicMs: BigInt.from(200),
      ),
    );
    expect(clock.positionMs.value, closeTo(4970.0, 0.1));

    // Stale seq within same generation (seq=5 < seq=10) must be rejected
    clock.applyAnchor(
      PlaybackClockEvent(
        seq: BigInt.from(5),
        generation: BigInt.from(2),
        positionMs: BigInt.from(2000),
        durationMs: BigInt.from(10000),
        outputLatencyMs: 60,
        isPlaying: true,
        speed: 1.0,
        anchorMonotonicMs: BigInt.from(250),
      ),
    );
    expect(clock.positionMs.value, closeTo(4970.0, 0.1));

    // Authoritative snapshot transitioning to Paused immediately halts clock
    clock.syncStatus(
      PlaybackSnapshot(
        stateSeq: BigInt.from(20),
        queueVersion: BigInt.one,
        generation: BigInt.from(2),
        status: PlaybackStatus.paused,
        currentIndex: 0,
        queueLength: 1,
        activeQueue: const ActiveQueueInfo(
          kind: ActiveQueueKind.library_,
          title: 'Test',
        ),
        playMode: PlayMode.listLoop,
        sortMode: SortMode.title,
        durationMs: BigInt.from(10000),
        volume: 0.75,
        muted: false,
        ambientPalette: const [],
        lyrics: const [],
        lyricsHasTranslation: false,
        eq: EqState(
          enabled: false,
          gains: Float64List(10),
          presetId: 'flat',
          preampDb: 0.0,
        ),
      ),
    );
    expect(clock.isPlaying, isFalse);

    // Pause anchor snaps cleanly without latency subtraction
    clock.applyAnchor(
      PlaybackClockEvent(
        seq: BigInt.from(11),
        generation: BigInt.from(2),
        positionMs: BigInt.from(5200),
        durationMs: BigInt.from(10000),
        outputLatencyMs: 60,
        isPlaying: false,
        speed: 0.0,
        anchorMonotonicMs: BigInt.from(300),
      ),
    );
    expect(clock.positionMs.value, closeTo(5200.0, 0.1));
    expect(clock.activeLyricIndex.value, 1);

    clock.dispose();
  });

  testWidgets('SyncedLyricsWidget never drifts on unrelated taps or new List instances',
      (tester) async {
    final clock = PlaybackClock();
    addTearDown(clock.dispose);

    List<LyricLine> buildLyrics() => List.generate(
          20,
          (i) => LyricLine(
            timeMs: BigInt.from(i * 4000),
            text: 'Line $i text for drift verification',
            words: const [],
            isStatic: false,
          ),
        );

    final initialLyrics = buildLyrics();
    clock.updateLyrics(initialLyrics);
    clock.applyAnchor(
      PlaybackClockEvent(
        seq: BigInt.from(1),
        generation: BigInt.from(1),
        positionMs: BigInt.from(10 * 4000),
        durationMs: BigInt.from(80000),
        outputLatencyMs: 0,
        isPlaying: false,
        speed: 0.0,
        anchorMonotonicMs: BigInt.from(50),
      ),
    );
    expect(clock.activeLyricIndex.value, 10);

    int tapCounter = 0;
    List<LyricLine> currentLyrics = initialLyrics;
    late StateSetter outerSetState;

    await tester.pumpWidget(
      CupertinoApp(
        home: StatefulBuilder(
          builder: (context, setState) {
            outerSetState = setState;
            return CupertinoPageScaffold(
              child: Column(
                children: [
                  CupertinoButton(
                    onPressed: () {
                      setState(() {
                        tapCounter++;
                        // Simulate Rust emitting a fresh snapshot with a new List instance
                        currentLyrics = buildLyrics();
                      });
                    },
                    child: Text('Tap $tapCounter'),
                  ),
                  SizedBox(
                    width: 480,
                    height: 360,
                    child: SyncedLyricsWidget(
                      trackId: 'track-1',
                      lyrics: currentLyrics,
                      clock: clock,
                      showTranslation: false,
                      performanceMode: true,
                      onSeekMs: (_) {},
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    final scrollableBefore = tester.widget<SingleChildScrollView>(
      find.byType(SingleChildScrollView),
    );
    final offsetBefore = scrollableBefore.controller!.offset;
    expect(offsetBefore, greaterThan(150.0));

    // Tap unrelated button & rebuild with new List<LyricLine> instance
    await tester.tap(find.text('Tap 0'));
    await tester.pumpAndSettle();
    outerSetState(() {
      currentLyrics = buildLyrics();
    });
    await tester.pumpAndSettle();

    final offsetAfter = scrollableBefore.controller!.offset;
    expect(offsetAfter, closeTo(offsetBefore, 1.0));
  });
}
