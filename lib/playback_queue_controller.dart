import 'dart:math';

/// Minimal track contract needed by PlaybackQueueController so playback rules
/// stay cleanly decoupled from UI/SQLite and 100% unit-testable.
abstract class PlaybackTrackData {
  String get id;
  String get category;
  bool get isAvailableOffline;
}

enum NextTrackSource {
  manualQueue,
  categorySmartFlow,
  categoryShuffle,
  categorySequential,
  librarySmartFlow,
  libraryShuffle,
  librarySequential,
}

enum QueueEnqueueResult {
  added,
  movedToFront,
  alreadyQueued,
}

class NextTrackResolution<T extends PlaybackTrackData> {
  final T track;
  final NextTrackSource source;
  final String? activeCategory;
  final int? remainingInCategory;
  final String? justExhaustedCategory;
  final String? reason;

  const NextTrackResolution({
    required this.track,
    required this.source,
    this.activeCategory,
    this.remainingInCategory,
    this.justExhaustedCategory,
    this.reason,
  });
}

class SmartFlowPick<T extends PlaybackTrackData> {
  final T track;
  final String reason;
  final int confidence;

  const SmartFlowPick({
    required this.track,
    required this.reason,
    this.confidence = 88,
  });
}

/// Manages:
/// 1. Persistent Up Next manual queue + play history (survives app restarts)
/// 2. Category-first exhaustion playback (works under Shuffle, Smart Flow, and Sequential)
/// 3. Mutually exclusive Shuffle vs Smart Flow playback modes
/// 4. Deterministic next-track lookahead so cover art & audio pre-cache match the exact swipe target
class PlaybackQueueController<T extends PlaybackTrackData> {
  final Random _rng;

  final List<T> manualQueue = [];
  final List<T> playHistory = [];
  final Set<String> predictedQueueIds = {};

  String? activeCategoryScope;
  final Set<String> categoryPlayedIds = {};
  final Set<String> libraryVisitedIds = {};

  bool shuffleMode;
  bool smartFlowMode;
  int repeatMode; // 0 = off, 1 = repeat all, 2 = repeat one

  // Cached deterministic lookahead so peekNext() and consumeNext() agree
  // (enables instant zero-flash cover art pre-caching before swipe/completion).
  NextTrackResolution<T>? _cachedPeek;
  String? _cachedPeekAnchorId;
  String? _cachedPeekSignature;

  static const int maxHistorySize = 50;

  PlaybackQueueController({
    Random? random,
    this.shuffleMode = true,
    this.smartFlowMode = false,
    this.repeatMode = 0,
  }) : _rng = random ?? Random() {
    if (smartFlowMode && shuffleMode) {
      shuffleMode = false;
    }
  }

  static String normalizeCategory(String? cat) {
    final c = (cat ?? '').toLowerCase().trim();
    return c.isEmpty ? 'other' : c;
  }

  void invalidateLookahead() {
    _cachedPeek = null;
    _cachedPeekAnchorId = null;
    _cachedPeekSignature = null;
  }

  // ── MODE TOGGLES ──────────────────────────────────────────────────────────

  void setShuffleMode(bool enabled) {
    shuffleMode = enabled;
    if (enabled) {
      smartFlowMode = false;
    }
    invalidateLookahead();
  }

  void setSmartFlowMode(bool enabled) {
    smartFlowMode = enabled;
    if (enabled) {
      shuffleMode = false;
    }
    invalidateLookahead();
  }

  void cycleRepeatMode() {
    repeatMode = (repeatMode + 1) % 3;
    invalidateLookahead();
  }

  // ── PERSISTENCE SERIALIZATION ─────────────────────────────────────────────

  Map<String, dynamic> exportState() {
    return {
      'up_next_ids': manualQueue.map((t) => t.id).toList(),
      'predicted_ids': predictedQueueIds.toList(),
      'history_ids': playHistory.map((t) => t.id).toList(),
      'shuffle_mode': shuffleMode,
      'smart_flow_mode': smartFlowMode,
      'repeat_mode': repeatMode,
      'active_category': activeCategoryScope,
      'category_played_ids': categoryPlayedIds.toList(),
      'library_visited_ids': libraryVisitedIds.take(300).toList(),
    };
  }

  void restoreState(
    Map<String, dynamic> data,
    Map<String, T> trackById,
  ) {
    manualQueue.clear();
    predictedQueueIds.clear();
    playHistory.clear();
    categoryPlayedIds.clear();
    libraryVisitedIds.clear();

    final savedUpNext = data['up_next_ids'];
    if (savedUpNext is List) {
      final seen = <String>{};
      for (final rawId in savedUpNext) {
        final id = rawId.toString();
        final track = trackById[id];
        if (track != null && seen.add(id)) {
          manualQueue.add(track);
        }
      }
    }

    final savedPred = data['predicted_ids'];
    if (savedPred is List) {
      for (final rawId in savedPred) {
        final id = rawId.toString();
        if (trackById.containsKey(id)) {
          predictedQueueIds.add(id);
        }
      }
    }

    final savedHistory = data['history_ids'];
    if (savedHistory is List) {
      for (final rawId in savedHistory) {
        final track = trackById[rawId.toString()];
        if (track != null) {
          playHistory.add(track);
        }
      }
      if (playHistory.length > maxHistorySize) {
        playHistory.removeRange(0, playHistory.length - maxHistorySize);
      }
    }

    if (data['smart_flow_mode'] is bool) {
      smartFlowMode = data['smart_flow_mode'] as bool;
    }
    if (data['shuffle_mode'] is bool) {
      shuffleMode = data['shuffle_mode'] as bool;
    }
    if (smartFlowMode && shuffleMode) {
      shuffleMode = false;
    }
    if (data['repeat_mode'] is num) {
      repeatMode = (data['repeat_mode'] as num).toInt().clamp(0, 2);
    }

    final savedCat = data['active_category']?.toString().trim();
    if (savedCat != null && savedCat.isNotEmpty) {
      activeCategoryScope = normalizeCategory(savedCat);
      final savedCatPlayed = data['category_played_ids'];
      if (savedCatPlayed is List) {
        for (final rawId in savedCatPlayed) {
          final id = rawId.toString();
          if (trackById.containsKey(id)) {
            categoryPlayedIds.add(id);
          }
        }
      }
    } else {
      activeCategoryScope = null;
    }

    final savedVisited = data['library_visited_ids'];
    if (savedVisited is List) {
      for (final rawId in savedVisited) {
        final id = rawId.toString();
        if (trackById.containsKey(id)) {
          libraryVisitedIds.add(id);
        }
      }
    }

    invalidateLookahead();
  }

  /// Refreshes queued/history references after a catalog reload from SQLite
  /// so updated play counts / local cache paths stay live without losing order.
  void rebindTracks(Map<String, T> trackById) {
    final reboundQueue = <T>[];
    final seenQ = <String>{};
    for (final t in manualQueue) {
      final fresh = trackById[t.id];
      if (fresh != null && seenQ.add(fresh.id)) {
        reboundQueue.add(fresh);
      }
    }
    manualQueue
      ..clear()
      ..addAll(reboundQueue);

    final reboundHistory = <T>[];
    for (final t in playHistory) {
      final fresh = trackById[t.id];
      if (fresh != null) {
        reboundHistory.add(fresh);
      }
    }
    playHistory
      ..clear()
      ..addAll(reboundHistory);

    invalidateLookahead();
  }

  // ── MANUAL QUEUE OPERATIONS ───────────────────────────────────────────────

  QueueEnqueueResult enqueue(T track, {bool playNext = false}) {
    final existingIdx = manualQueue.indexWhere((q) => q.id == track.id);
    if (existingIdx >= 0) {
      predictedQueueIds.remove(track.id);
      if (playNext) {
        final item = manualQueue.removeAt(existingIdx);
        manualQueue.insert(0, item);
        invalidateLookahead();
        return QueueEnqueueResult.movedToFront;
      }
      return QueueEnqueueResult.alreadyQueued;
    }

    predictedQueueIds.remove(track.id);
    if (playNext) {
      manualQueue.insert(0, track);
    } else {
      manualQueue.add(track);
    }
    invalidateLookahead();
    return QueueEnqueueResult.added;
  }

  /// Inserts QLinker predicted-flow follow-up songs at the front of Up Next
  /// while preserving user's manually queued tracks.
  void setPredictedFlowTail(List<T> followers) {
    if (followers.isEmpty) return;
    final followIds = followers.map((t) => t.id).toSet();
    manualQueue.removeWhere(
      (q) => predictedQueueIds.contains(q.id) || followIds.contains(q.id),
    );
    predictedQueueIds
      ..clear()
      ..addAll(followIds);
    manualQueue.insertAll(0, followers);
    invalidateLookahead();
  }

  T? removeQueueAt(int index) {
    if (index < 0 || index >= manualQueue.length) return null;
    final removed = manualQueue.removeAt(index);
    predictedQueueIds.remove(removed.id);
    invalidateLookahead();
    return removed;
  }

  void reorderQueue(int oldIndex, int newIndex) {
    if (oldIndex < 0 || oldIndex >= manualQueue.length) return;
    var target = newIndex;
    if (target > oldIndex) target -= 1;
    moveQueueItem(oldIndex, target);
  }

  /// Moves item at `oldIndex` directly to final `targetIndex`
  /// (matches Flutter's modern `ReorderableListView.onReorderItem`).
  void moveQueueItem(int oldIndex, int targetIndex) {
    if (oldIndex < 0 || oldIndex >= manualQueue.length) return;
    final target = targetIndex.clamp(0, manualQueue.length - 1);
    final item = manualQueue.removeAt(oldIndex);
    manualQueue.insert(target, item);
    invalidateLookahead();
  }

  void clearQueue() {
    manualQueue.clear();
    predictedQueueIds.clear();
    invalidateLookahead();
  }

  // ── CATEGORY SCOPE & PLAY TRACKING ────────────────────────────────────────

  void enterCategoryScope(String category, {String? initialTrackId}) {
    final norm = normalizeCategory(category);
    if (activeCategoryScope != norm) {
      activeCategoryScope = norm;
      categoryPlayedIds.clear();
    }
    if (initialTrackId != null && initialTrackId.isNotEmpty) {
      categoryPlayedIds.add(initialTrackId);
    }
    invalidateLookahead();
  }

  void clearCategoryScope() {
    activeCategoryScope = null;
    categoryPlayedIds.clear();
    invalidateLookahead();
  }

  void recordTrackStarted(
    T track, {
    T? previousTrack,
    bool recordHistory = true,
  }) {
    if (recordHistory && previousTrack != null && previousTrack.id != track.id) {
      playHistory.add(previousTrack);
      if (playHistory.length > maxHistorySize) {
        playHistory.removeAt(0);
      }
    }
    libraryVisitedIds.add(track.id);
    if (activeCategoryScope != null &&
        normalizeCategory(track.category) == activeCategoryScope) {
      categoryPlayedIds.add(track.id);
    }
    invalidateLookahead();
  }

  T? popPreviousTrack() {
    if (playHistory.isEmpty) return null;
    invalidateLookahead();
    return playHistory.removeLast();
  }

  T? peekPreviousTrack() {
    if (playHistory.isEmpty) return null;
    return playHistory.last;
  }

  /// Counts how many playable tracks remain unplayed inside the active category.
  int remainingUnplayedInActiveCategory(
    List<T> playablePool, {
    String? currentTrackId,
  }) {
    final scope = activeCategoryScope;
    if (scope == null) return 0;
    int count = 0;
    for (final t in playablePool) {
      if (normalizeCategory(t.category) == scope &&
          !categoryPlayedIds.contains(t.id) &&
          t.id != currentTrackId) {
        count++;
      }
    }
    return count;
  }

  // ── NEXT TRACK RESOLUTION (MANUAL QUEUE -> CATEGORY-FIRST -> MAIN LIBRARY) ─

  String _buildSignature(List<T> pool, bool offlineOnly) {
    final firstId = pool.isNotEmpty ? pool.first.id : '';
    final lastId = pool.isNotEmpty ? pool.last.id : '';
    return '${pool.length}|$firstId|$lastId|$offlineOnly|$shuffleMode|$smartFlowMode|$activeCategoryScope|${categoryPlayedIds.length}|${manualQueue.length}';
  }

  /// Deterministic peek: resolves the exact next track WITHOUT mutating queue or scope,
  /// and caches the result so `consumeNext()` returns the exact same pre-cached track.
  NextTrackResolution<T>? peekNext({
    required T? currentTrack,
    required List<T> libraryPool,
    required bool offlineOnly,
    SmartFlowPick<T>? Function(List<T> candidates, T? anchor)? smartFlowPicker,
  }) {
    final sig = _buildSignature(libraryPool, offlineOnly);
    if (_cachedPeek != null &&
        _cachedPeekAnchorId == currentTrack?.id &&
        _cachedPeekSignature == sig) {
      final cachedTrack = _cachedPeek!.track;
      final stillPlayable = !offlineOnly || cachedTrack.isAvailableOffline;
      if (stillPlayable) {
        return _cachedPeek;
      }
    }

    final resolved = _resolveNextInternal(
      currentTrack: currentTrack,
      libraryPool: libraryPool,
      offlineOnly: offlineOnly,
      smartFlowPicker: smartFlowPicker,
      consume: false,
    );
    _cachedPeek = resolved;
    _cachedPeekAnchorId = currentTrack?.id;
    _cachedPeekSignature = sig;
    return resolved;
  }

  /// Consumes and returns the next track, advancing manual queue / category exhaustion
  /// cleanly. If `peekNext()` already chose a valid track for this state, consumes that
  /// exact same track so cover-art pre-caching is always 100% in sync.
  NextTrackResolution<T>? consumeNext({
    required T? currentTrack,
    required List<T> libraryPool,
    required bool offlineOnly,
    SmartFlowPick<T>? Function(List<T> candidates, T? anchor)? smartFlowPicker,
  }) {
    final sig = _buildSignature(libraryPool, offlineOnly);
    final preselected = (_cachedPeek != null &&
            _cachedPeekAnchorId == currentTrack?.id &&
            _cachedPeekSignature == sig)
        ? _cachedPeek
        : null;

    final resolved = _resolveNextInternal(
      currentTrack: currentTrack,
      libraryPool: libraryPool,
      offlineOnly: offlineOnly,
      smartFlowPicker: smartFlowPicker,
      consume: true,
      preselected: preselected,
    );
    invalidateLookahead();
    return resolved;
  }

  NextTrackResolution<T>? _resolveNextInternal({
    required T? currentTrack,
    required List<T> libraryPool,
    required bool offlineOnly,
    required bool consume,
    SmartFlowPick<T>? Function(List<T> candidates, T? anchor)? smartFlowPicker,
    NextTrackResolution<T>? preselected,
  }) {
    // 1. Manual Up Next Queue ALWAYS has top priority.
    // When offline, skip over uncached queued items without deleting them so they
    // remain safely queued for when Wi-Fi returns!
    for (int i = 0; i < manualQueue.length; i++) {
      final candidate = manualQueue[i];
      if (!offlineOnly || candidate.isAvailableOffline) {
        if (consume) {
          manualQueue.removeAt(i);
          predictedQueueIds.remove(candidate.id);
        }
        return NextTrackResolution<T>(
          track: candidate,
          source: NextTrackSource.manualQueue,
          activeCategory: activeCategoryScope,
          reason: predictedQueueIds.contains(candidate.id)
              ? 'Predicted Up Next'
              : 'From your Up Next queue',
        );
      }
    }

    // Effective playable pool (strictly respects offlineOnly)
    final playablePool = offlineOnly
        ? libraryPool.where((t) => t.isAvailableOffline).toList()
        : libraryPool;
    if (playablePool.isEmpty) return null;

    String? justExhausted;

    // 2. Category-First Exhaustion Rule (applies for Shuffle, Smart Flow, AND Sequential!)
    final scope = activeCategoryScope;
    if (scope != null) {
      final catPool = playablePool
          .where((t) => normalizeCategory(t.category) == scope)
          .toList();
      final unplayedInCat = catPool
          .where((t) =>
              !categoryPlayedIds.contains(t.id) && t.id != currentTrack?.id)
          .toList();

      if (unplayedInCat.isNotEmpty) {
        final picked = _selectFromCandidates(
          candidates: unplayedInCat,
          orderedPool: catPool,
          currentTrack: currentTrack,
          smartFlowPicker: smartFlowPicker,
          preselected: preselected,
          isCategoryScope: true,
        );
        if (consume) {
          categoryPlayedIds.add(picked.track.id);
        }
        final remainingAfter =
            max(0, unplayedInCat.length - (consume ? 1 : 0));
        return NextTrackResolution<T>(
          track: picked.track,
          source: smartFlowMode
              ? NextTrackSource.categorySmartFlow
              : (shuffleMode
                  ? NextTrackSource.categoryShuffle
                  : NextTrackSource.categorySequential),
          activeCategory: scope,
          remainingInCategory: remainingAfter,
          reason: picked.reason,
        );
      } else {
        // Every playable song in this category has been played — jump cleanly to main library!
        justExhausted = scope;
        if (consume) {
          activeCategoryScope = null;
          categoryPlayedIds.clear();
        }
      }
    }

    // 3. Main Library Fallback / Standard Playback
    final nonCurrent = playablePool.length > 1 && currentTrack != null
        ? playablePool.where((t) => t.id != currentTrack.id).toList()
        : playablePool;

    if (smartFlowMode && smartFlowPicker != null) {
      // Avoid repeating very recently played library tracks when possible
      final freshSmart = nonCurrent
          .where((t) => !libraryVisitedIds.contains(t.id))
          .toList();
      final smartCands = freshSmart.length >= 3 ? freshSmart : nonCurrent;

      if (preselected != null &&
          preselected.source == NextTrackSource.librarySmartFlow &&
          smartCands.any((t) => t.id == preselected.track.id)) {
        return NextTrackResolution<T>(
          track: preselected.track,
          source: NextTrackSource.librarySmartFlow,
          justExhaustedCategory: justExhausted,
          reason: preselected.reason,
        );
      }

      final pick = smartFlowPicker(smartCands, currentTrack);
      if (pick != null) {
        return NextTrackResolution<T>(
          track: pick.track,
          source: NextTrackSource.librarySmartFlow,
          justExhaustedCategory: justExhausted,
          reason: pick.reason,
        );
      }
    }

    if (shuffleMode || smartFlowMode) {
      var unvisited = nonCurrent
          .where((t) => !libraryVisitedIds.contains(t.id))
          .toList();
      if (unvisited.isEmpty) {
        if (consume) {
          libraryVisitedIds.clear();
          if (currentTrack != null) {
            libraryVisitedIds.add(currentTrack.id);
          }
        }
        unvisited = nonCurrent;
      }

      if (preselected != null &&
          unvisited.any((t) => t.id == preselected.track.id)) {
        return NextTrackResolution<T>(
          track: preselected.track,
          source: NextTrackSource.libraryShuffle,
          justExhaustedCategory: justExhausted,
          reason: preselected.reason,
        );
      }

      final picked = unvisited[_rng.nextInt(unvisited.length)];
      return NextTrackResolution<T>(
        track: picked,
        source: NextTrackSource.libraryShuffle,
        justExhaustedCategory: justExhausted,
        reason: 'Cosmic Shuffle',
      );
    }

    // Sequential main library playback
    final idx = currentTrack == null
        ? -1
        : playablePool.indexWhere((t) => t.id == currentTrack.id);
    final nextIdx = (idx + 1) < playablePool.length ? (idx + 1) : 0;
    return NextTrackResolution<T>(
      track: playablePool[nextIdx],
      source: NextTrackSource.librarySequential,
      justExhaustedCategory: justExhausted,
      reason: 'Next in library',
    );
  }

  ({T track, String reason}) _selectFromCandidates({
    required List<T> candidates,
    required List<T> orderedPool,
    required T? currentTrack,
    required bool isCategoryScope,
    SmartFlowPick<T>? Function(List<T> candidates, T? anchor)? smartFlowPicker,
    NextTrackResolution<T>? preselected,
  }) {
    if (preselected != null &&
        candidates.any((t) => t.id == preselected.track.id)) {
      return (
        track: preselected.track,
        reason: preselected.reason ?? 'Up Next in category',
      );
    }

    if (smartFlowMode && smartFlowPicker != null) {
      final pick = smartFlowPicker(candidates, currentTrack);
      if (pick != null) {
        return (track: pick.track, reason: pick.reason);
      }
    }

    if (shuffleMode || smartFlowMode) {
      final picked = candidates[_rng.nextInt(candidates.length)];
      return (
        track: picked,
        reason: isCategoryScope ? 'Shuffling inside category' : 'Cosmic Shuffle',
      );
    }

    // Sequential inside category: find first unplayed track after currentTrack's position
    final candidateIds = candidates.map((t) => t.id).toSet();
    final curIdx = currentTrack == null
        ? -1
        : orderedPool.indexWhere((t) => t.id == currentTrack.id);
    if (curIdx >= 0) {
      for (int offset = 1; offset <= orderedPool.length; offset++) {
        final t = orderedPool[(curIdx + offset) % orderedPool.length];
        if (candidateIds.contains(t.id)) {
          return (track: t, reason: 'Next in category');
        }
      }
    }
    return (track: candidates.first, reason: 'Next in category');
  }
}
