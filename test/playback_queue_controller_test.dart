import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:mspot_flutter/playback_queue_controller.dart';

class FakeTrack implements PlaybackTrackData {
  @override
  final String id;
  @override
  final String category;
  @override
  final bool isAvailableOffline;

  const FakeTrack(
    this.id,
    this.category, {
    this.isAvailableOffline = true,
  });
}

void main() {
  group('PlaybackQueueController — Persistence, Category-First & Smart Flow', () {
    final library = <FakeTrack>[
      const FakeTrack('g1', 'gospel', isAvailableOffline: true),
      const FakeTrack('g2', 'gospel', isAvailableOffline: true),
      const FakeTrack('g3', 'gospel', isAvailableOffline: true),
      const FakeTrack('g4', 'gospel', isAvailableOffline: false),
      const FakeTrack('g5', 'gospel', isAvailableOffline: true),
      const FakeTrack('p1', 'pop', isAvailableOffline: true),
      const FakeTrack('p2', 'pop', isAvailableOffline: true),
      const FakeTrack('p3', 'pop', isAvailableOffline: false),
      const FakeTrack('h1', 'hiphop', isAvailableOffline: true),
      const FakeTrack('a1', 'amapiano', isAvailableOffline: true),
    ];
    final trackMap = {for (final t in library) t.id: t};

    test('persists and restores Up Next queue, history, Smart Flow & category progress across restart', () {
      final original = PlaybackQueueController<FakeTrack>(random: Random(42));
      original.setSmartFlowMode(true);
      original.repeatMode = 1;
      original.enqueue(library[5]); // p1
      original.enqueue(library[8]); // h1
      original.enqueue(library[9]); // a1
      original.enterCategoryScope('gospel', initialTrackId: 'g1');
      original.recordTrackStarted(library[1], previousTrack: library[0]);

      final exported = original.exportState();

      // Simulate full app kill & restart with one deleted track removed from catalog
      final reducedMap = Map<String, FakeTrack>.from(trackMap)..remove('h1');
      final restored = PlaybackQueueController<FakeTrack>(random: Random(42));
      restored.restoreState(exported, reducedMap);

      expect(restored.manualQueue.map((t) => t.id).toList(), ['p1', 'a1']);
      expect(restored.playHistory.map((t) => t.id).toList(), ['g1']);
      expect(restored.smartFlowMode, isTrue);
      expect(restored.shuffleMode, isFalse);
      expect(restored.repeatMode, 1);
      expect(restored.activeCategoryScope, 'gospel');
      expect(restored.categoryPlayedIds, containsAll(['g1', 'g2']));
    });

    test('Category-First WITH Shuffle ON exhausts every song in category before jumping to main library', () {
      final ctrl = PlaybackQueueController<FakeTrack>(
        random: Random(7),
        shuffleMode: true,
        smartFlowMode: false,
      );

      // Start playing Gospel track g1 with Shuffle ON
      FakeTrack current = library[0]; // g1
      ctrl.enterCategoryScope('gospel', initialTrackId: current.id);
      ctrl.recordTrackStarted(current, recordHistory: false);

      final playedGospelIds = <String>{current.id};
      // There are 5 total Gospel tracks (g1..g5). Next 4 MUST stay strictly in Gospel with zero repeats!
      for (int step = 0; step < 4; step++) {
        final next = ctrl.consumeNext(
          currentTrack: current,
          libraryPool: library,
          offlineOnly: false,
        );
        expect(next, isNotNull);
        expect(next!.source, NextTrackSource.categoryShuffle);
        expect(next.track.category, 'gospel');
        expect(next.justExhaustedCategory, isNull);
        expect(playedGospelIds.add(next.track.id), isTrue);

        ctrl.recordTrackStarted(next.track, previousTrack: current);
        current = next.track;
      }

      expect(playedGospelIds, {'g1', 'g2', 'g3', 'g4', 'g5'});

      // On the 5th advance, Gospel is 100% exhausted -> must jump to main library cleanly!
      final afterExhaust = ctrl.consumeNext(
        currentTrack: current,
        libraryPool: library,
        offlineOnly: false,
      );
      expect(afterExhaust, isNotNull);
      expect(afterExhaust!.justExhaustedCategory, 'gospel');
      expect(afterExhaust.source, NextTrackSource.libraryShuffle);
      expect(ctrl.activeCategoryScope, isNull);
    });

    test('Category-First WITH Smart Flow ON uses Smart Flow inside category then jumps to main library', () {
      final ctrl = PlaybackQueueController<FakeTrack>(
        random: Random(99),
        shuffleMode: false,
        smartFlowMode: true,
      );

      FakeTrack current = library[0]; // g1
      ctrl.enterCategoryScope('gospel', initialTrackId: current.id);
      ctrl.recordTrackStarted(current, recordHistory: false);

      SmartFlowPick<FakeTrack>? mockPredictor(
        List<FakeTrack> candidates,
        FakeTrack? anchor,
      ) {
        if (candidates.isEmpty) return null;
        return SmartFlowPick(
          track: candidates.last,
          reason: 'Predicted transition',
          confidence: 94,
        );
      }

      // Remaining 4 gospel tracks picked strictly via categorySmartFlow
      for (int i = 0; i < 4; i++) {
        final res = ctrl.consumeNext(
          currentTrack: current,
          libraryPool: library,
          offlineOnly: false,
          smartFlowPicker: mockPredictor,
        );
        expect(res, isNotNull);
        expect(res!.source, NextTrackSource.categorySmartFlow);
        expect(res.track.category, 'gospel');
        expect(res.reason, 'Predicted transition');
        ctrl.recordTrackStarted(res.track, previousTrack: current);
        current = res.track;
      }

      // Next pick exhausts Gospel and hands off to librarySmartFlow
      final overflow = ctrl.consumeNext(
        currentTrack: current,
        libraryPool: library,
        offlineOnly: false,
        smartFlowPicker: mockPredictor,
      );
      expect(overflow, isNotNull);
      expect(overflow!.justExhaustedCategory, 'gospel');
      expect(overflow.source, NextTrackSource.librarySmartFlow);
      expect(ctrl.activeCategoryScope, isNull);
    });

    test('Offline mode exhausts only offline-ready tracks in category before jumping to offline main library', () {
      final ctrl = PlaybackQueueController<FakeTrack>(
        random: Random(12),
        shuffleMode: true,
      );
      FakeTrack current = library[0]; // g1 (offline)
      ctrl.enterCategoryScope('gospel', initialTrackId: current.id);
      ctrl.recordTrackStarted(current, recordHistory: false);

      // Offline gospel tracks are g1, g2, g3, g5 (g4 is online-only!) -> 3 remaining
      final seenOfflineGospel = <String>{'g1'};
      for (int i = 0; i < 3; i++) {
        final res = ctrl.consumeNext(
          currentTrack: current,
          libraryPool: library,
          offlineOnly: true,
        );
        expect(res, isNotNull);
        expect(res!.track.isAvailableOffline, isTrue);
        expect(res.track.category, 'gospel');
        expect(res.track.id, isNot('g4'));
        seenOfflineGospel.add(res.track.id);
        ctrl.recordTrackStarted(res.track, previousTrack: current);
        current = res.track;
      }
      expect(seenOfflineGospel, {'g1', 'g2', 'g3', 'g5'});

      // Next advance exhausts offline Gospel and picks an offline main library track
      final next = ctrl.consumeNext(
        currentTrack: current,
        libraryPool: library,
        offlineOnly: true,
      );
      expect(next, isNotNull);
      expect(next!.justExhaustedCategory, 'gospel');
      expect(next.track.isAvailableOffline, isTrue);
    });

    test('Manual Up Next queue takes top priority and preserves online queued songs while offline', () {
      final ctrl = PlaybackQueueController<FakeTrack>(random: Random(5));
      ctrl.enterCategoryScope('gospel', initialTrackId: 'g1');

      // Queue an online-only song (p3) followed by an offline song (h1)
      expect(ctrl.enqueue(library[7]), QueueEnqueueResult.added); // p3 (online-only)
      expect(ctrl.enqueue(library[8]), QueueEnqueueResult.added); // h1 (offline)
      expect(ctrl.enqueue(library[8]), QueueEnqueueResult.alreadyQueued);

      // While offline, skips p3 WITHOUT deleting it, and plays h1!
      final offlineNext = ctrl.consumeNext(
        currentTrack: library[0],
        libraryPool: library,
        offlineOnly: true,
      );
      expect(offlineNext, isNotNull);
      expect(offlineNext!.source, NextTrackSource.manualQueue);
      expect(offlineNext.track.id, 'h1');
      // p3 is STILL safely preserved in manualQueue for when Wi-Fi returns!
      expect(ctrl.manualQueue.map((t) => t.id).toList(), ['p3']);

      // Back online: p3 plays next!
      final onlineNext = ctrl.consumeNext(
        currentTrack: library[8],
        libraryPool: library,
        offlineOnly: false,
      );
      expect(onlineNext, isNotNull);
      expect(onlineNext!.track.id, 'p3');
      expect(ctrl.manualQueue, isEmpty);
    });

    test('Deterministic lookahead: peekNext() and consumeNext() return the exact same track', () {
      final ctrl = PlaybackQueueController<FakeTrack>(
        random: Random(1234),
        shuffleMode: true,
      );
      final peeked = ctrl.peekNext(
        currentTrack: library[0],
        libraryPool: library,
        offlineOnly: false,
      );
      expect(peeked, isNotNull);

      final consumed = ctrl.consumeNext(
        currentTrack: library[0],
        libraryPool: library,
        offlineOnly: false,
      );
      expect(consumed, isNotNull);
      expect(consumed!.track.id, peeked!.track.id);
    });

    test('Shuffle and Smart Flow are mutually exclusive, and queue reorder works cleanly', () {
      final ctrl = PlaybackQueueController<FakeTrack>(shuffleMode: true);
      expect(ctrl.shuffleMode, isTrue);
      expect(ctrl.smartFlowMode, isFalse);

      ctrl.setSmartFlowMode(true);
      expect(ctrl.smartFlowMode, isTrue);
      expect(ctrl.shuffleMode, isFalse);

      ctrl.setShuffleMode(true);
      expect(ctrl.shuffleMode, isTrue);
      expect(ctrl.smartFlowMode, isFalse);

      ctrl.enqueue(library[0]);
      ctrl.enqueue(library[1]);
      ctrl.enqueue(library[2]);
      ctrl.reorderQueue(2, 0);
      expect(ctrl.manualQueue.map((t) => t.id).toList(), ['g3', 'g1', 'g2']);

      expect(ctrl.enqueue(library[1], playNext: true), QueueEnqueueResult.movedToFront);
      expect(ctrl.manualQueue.map((t) => t.id).toList(), ['g2', 'g3', 'g1']);
    });
  });
}
