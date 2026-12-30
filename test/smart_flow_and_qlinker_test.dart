import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mspot_flutter/qlinker_engine.dart';
import 'package:mspot_flutter/qlinker_screen.dart';

class MockQLinkerTrack implements QLinkerTrackData {
  @override
  final String id;
  @override
  final String filename;
  @override
  final String title;
  @override
  final String artist;
  @override
  final String album;
  @override
  final int duration;
  @override
  final String category;
  @override
  final int isFavorite;
  @override
  final int playCount;
  @override
  final String? lastPlayedAt;
  @override
  final bool isAvailableOffline;
  @override
  final bool isPinnedDownload;
  @override
  final bool isSmartCached;

  const MockQLinkerTrack({
    required this.id,
    required this.title,
    required this.artist,
    required this.category,
    this.duration = 210,
    this.isFavorite = 0,
    this.playCount = 5,
    this.lastPlayedAt,
    this.isAvailableOffline = true,
    this.isPinnedDownload = false,
    this.isSmartCached = true,
  })  : filename = '$id.mp3',
        album = '';
}

void main() {
  final sampleTracks = <MockQLinkerTrack>[
    const MockQLinkerTrack(
      id: 't1',
      title: 'Riptide',
      artist: 'Vance Joy',
      category: 'pop',
      playCount: 18,
      isFavorite: 1,
    ),
    const MockQLinkerTrack(
      id: 't2',
      title: 'Another Love',
      artist: 'Tom Odell',
      category: 'pop',
      playCount: 14,
      isFavorite: 1,
    ),
    const MockQLinkerTrack(
      id: 't3',
      title: 'Believer',
      artist: 'Imagine Dragons',
      category: 'pop',
      playCount: 6,
    ),
    const MockQLinkerTrack(
      id: 't4',
      title: 'Way Maker',
      artist: 'Sinach',
      category: 'gospel',
      playCount: 22,
      isFavorite: 1,
    ),
    const MockQLinkerTrack(
      id: 't5',
      title: 'Oceans',
      artist: 'Hillsong United',
      category: 'gospel',
      playCount: 12,
    ),
  ];

  test('predictSmartFlowNext stays within supplied candidates and uses Markov transition profile', () {
    final engine = MSpotQLinkerEngine<MockQLinkerTrack>(
      db: null,
      getTracks: () => sampleTracks,
      isGatewayOnline: () => false,
      getSmartProfile: () => {
        'track_edges': [
          ['t1', 't2', 9.0],
        ],
      },
    );

    // Strictly scoped to Gospel candidates -> must NEVER leak Pop tracks
    final gospelCandidates =
        sampleTracks.where((t) => t.category == 'gospel').toList();
    final catPick = engine.predictSmartFlowNext(
      candidates: gospelCandidates,
      anchor: sampleTracks[0],
    );
    expect(catPick, isNotNull);
    expect(catPick!.track.category, 'gospel');

    // Full library prediction anchored on t1 (Vance Joy)
    final libPick = engine.predictSmartFlowNext(
      candidates: sampleTracks.where((t) => t.id != 't1').toList(),
      anchor: sampleTracks[0],
      recordArtistCooldown: true,
    );
    expect(libPick, isNotNull);
    expect(libPick!.track.id, isNot('t1'));
    expect(libPick.confidence, inInclusiveRange(76, 98));
    expect(libPick.reason, isNotEmpty);
  });

  testWidgets('QLinker Mini Now-Playing bar expands Now Playing on tap', (tester) async {
    final engine = MSpotQLinkerEngine<MockQLinkerTrack>(
      db: null,
      getTracks: () => sampleTracks,
      isGatewayOnline: () => true,
    );
    final npNotifier = ValueNotifier(const QLinkerNowPlayingSnapshot(
      trackId: 't1',
      title: 'Riptide',
      artist: 'Vance Joy',
      isPlaying: true,
      isOfflineReady: true,
      modeLabel: 'Smart Flow ON',
    ));

    bool expanded = false;
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: MSpotQLinkerScreen<MockQLinkerTrack>(
          engine: engine,
          findTrackById: (id) =>
              sampleTracks.where((t) => t.id == id).firstOrNull,
          onInstaPlay: (t, {categoryScope}) async {},
          onQueueNext: (_) {},
          onTogglePlayPause: () {},
          onSkipNext: () {},
          onOpenNowPlaying: () => expanded = true,
          nowPlayingListenable: npNotifier,
          isGatewayOnline: () => true,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Riptide'), findsOneWidget);
    expect(find.text('Vance Joy • Smart Flow ON'), findsOneWidget);

    await tester.tap(find.text('Riptide'));
    await tester.pumpAndSettle();
    expect(expanded, isTrue);

    npNotifier.dispose();
  });
}
