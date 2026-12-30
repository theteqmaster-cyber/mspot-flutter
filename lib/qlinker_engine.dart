import 'dart:convert';
import 'dart:math';

import 'package:sqflite/sqflite.dart';

import 'top10_engine.dart';

/// Contract implemented by TrackItem so QLinker remains cleanly decoupled.
abstract class QLinkerTrackData {
  String get id;
  String get filename;
  String get title;
  String get artist;
  String get album;
  int get duration;
  String get category;
  int get isFavorite;
  int get playCount;
  String? get lastPlayedAt;
  bool get isAvailableOffline;
  bool get isPinnedDownload;
  bool get isSmartCached;
}

enum QLinkerFlowStep {
  root,
  awaitSearchQuery,
  awaitWishlistQuery,
}

class QLinkerQuickChip {
  final String command;
  final String label;
  final String iconKey;

  const QLinkerQuickChip({
    required this.command,
    required this.label,
    this.iconKey = 'bolt',
  });

  Map<String, dynamic> toJson() => {
        'command': command,
        'label': label,
        'icon_key': iconKey,
      };

  factory QLinkerQuickChip.fromJson(Map<String, dynamic> j) => QLinkerQuickChip(
        command: (j['command'] ?? '').toString(),
        label: (j['label'] ?? '').toString(),
        iconKey: (j['icon_key'] ?? 'bolt').toString(),
      );
}

class QLinkerCard {
  final String kind; // 'track' | 'wishlist'
  final String entityId; // trackId or wishlistId
  final String title;
  final String subtitle;
  final String category;
  final String? badge;
  final String sourceIntent; // 'search' | 'category' | 'recommend' | 'random' | 'wishlist'
  final String? telemetryEventId;
  final int shownAtMs;
  final bool isOfflineReady;
  final bool isPinned;
  final String? wishlistStatus;
  final int? flowStep; // 1, 2, 3 for Smart Predicted Flow
  final int? confidence; // 74..98 calibrated match %
  final String? flowReason; // e.g. "Played together in your past sessions"

  const QLinkerCard({
    required this.kind,
    required this.entityId,
    required this.title,
    required this.subtitle,
    this.category = '',
    this.badge,
    this.sourceIntent = 'search',
    this.telemetryEventId,
    this.shownAtMs = 0,
    this.isOfflineReady = false,
    this.isPinned = false,
    this.wishlistStatus,
    this.flowStep,
    this.confidence,
    this.flowReason,
  });

  Map<String, dynamic> toJson() => {
        'kind': kind,
        'entity_id': entityId,
        'title': title,
        'subtitle': subtitle,
        'category': category,
        'badge': badge,
        'source_intent': sourceIntent,
        'telemetry_event_id': telemetryEventId,
        'shown_at_ms': shownAtMs,
        'is_offline_ready': isOfflineReady,
        'is_pinned': isPinned,
        'wishlist_status': wishlistStatus,
        if (flowStep != null) 'flow_step': flowStep,
        if (confidence != null) 'confidence': confidence,
        if (flowReason != null && flowReason!.isNotEmpty) 'flow_reason': flowReason,
      };

  factory QLinkerCard.fromJson(Map<String, dynamic> j) => QLinkerCard(
        kind: (j['kind'] ?? 'track').toString(),
        entityId: (j['entity_id'] ?? '').toString(),
        title: (j['title'] ?? '').toString(),
        subtitle: (j['subtitle'] ?? '').toString(),
        category: (j['category'] ?? '').toString(),
        badge: j['badge']?.toString(),
        sourceIntent: (j['source_intent'] ?? 'search').toString(),
        telemetryEventId: j['telemetry_event_id']?.toString(),
        shownAtMs: (j['shown_at_ms'] as num?)?.toInt() ?? 0,
        isOfflineReady: j['is_offline_ready'] == true,
        isPinned: j['is_pinned'] == true,
        wishlistStatus: j['wishlist_status']?.toString(),
        flowStep: (j['flow_step'] as num?)?.toInt(),
        confidence: (j['confidence'] as num?)?.toInt(),
        flowReason: j['flow_reason']?.toString(),
      );
}

class QLinkerMessage {
  final String id;
  final String sessionId;
  final String role; // 'user' | 'bot'
  final String text;
  final String intent;
  final List<QLinkerCard> cards;
  final List<QLinkerQuickChip> chips;
  final bool isOffline;
  final DateTime createdAt;

  const QLinkerMessage({
    required this.id,
    required this.sessionId,
    required this.role,
    required this.text,
    this.intent = '',
    this.cards = const [],
    this.chips = const [],
    this.isOffline = false,
    required this.createdAt,
  });

  Map<String, dynamic> toSqliteMap({int synced = 0}) => {
        'id': id,
        'session_id': sessionId,
        'role': role,
        'text': text,
        'intent': intent,
        'cards_json': jsonEncode(cards.map((c) => c.toJson()).toList()),
        'chips_json': jsonEncode(chips.map((c) => c.toJson()).toList()),
        'is_offline': isOffline ? 1 : 0,
        'created_at': createdAt.toIso8601String(),
        'synced': synced,
      };

  factory QLinkerMessage.fromSqlite(Map<String, dynamic> row) {
    List<QLinkerCard> parsedCards = const [];
    List<QLinkerQuickChip> parsedChips = const [];
    try {
      final raw = jsonDecode((row['cards_json'] ?? '[]').toString());
      if (raw is List) {
        parsedCards = raw
            .whereType<Map>()
            .map((e) => QLinkerCard.fromJson(e.cast<String, dynamic>()))
            .toList();
      }
    } catch (_) {}
    try {
      final raw = jsonDecode((row['chips_json'] ?? '[]').toString());
      if (raw is List) {
        parsedChips = raw
            .whereType<Map>()
            .map((e) => QLinkerQuickChip.fromJson(e.cast<String, dynamic>()))
            .toList();
      }
    } catch (_) {}
    return QLinkerMessage(
      id: (row['id'] ?? '').toString(),
      sessionId: (row['session_id'] ?? '').toString(),
      role: (row['role'] ?? 'bot').toString(),
      text: (row['text'] ?? '').toString(),
      intent: (row['intent'] ?? '').toString(),
      cards: parsedCards,
      chips: parsedChips,
      isOffline: ((row['is_offline'] as num?)?.toInt() ?? 0) == 1,
      createdAt: DateTime.tryParse((row['created_at'] ?? '').toString()) ??
          DateTime.now(),
    );
  }
}

class QLinkerSession {
  final String id;
  final String title;
  final int messageCount;
  final String lastSnippet;
  final DateTime createdAt;
  final DateTime updatedAt;

  const QLinkerSession({
    required this.id,
    required this.title,
    required this.messageCount,
    required this.lastSnippet,
    required this.createdAt,
    required this.updatedAt,
  });

  factory QLinkerSession.fromSqlite(Map<String, dynamic> row) => QLinkerSession(
        id: (row['id'] ?? '').toString(),
        title: (row['title'] ?? 'QLinker Chat').toString(),
        messageCount: (row['message_count'] as num?)?.toInt() ?? 0,
        lastSnippet: (row['last_snippet'] ?? '').toString(),
        createdAt: DateTime.tryParse((row['created_at'] ?? '').toString()) ??
            DateTime.now(),
        updatedAt: DateTime.tryParse((row['updated_at'] ?? '').toString()) ??
            DateTime.now(),
      );
}

class WishlistEntry {
  final String id;
  final String queryText;
  final String status; // 'pending' | 'fetched' | 'dismissed'
  final String sourceDevice;
  final int requestedCount;
  final DateTime createdAt;
  final DateTime updatedAt;
  final bool synced;

  const WishlistEntry({
    required this.id,
    required this.queryText,
    required this.status,
    required this.sourceDevice,
    this.requestedCount = 1,
    required this.createdAt,
    required this.updatedAt,
    this.synced = false,
  });

  factory WishlistEntry.fromSqlite(Map<String, dynamic> row) => WishlistEntry(
        id: (row['id'] ?? '').toString(),
        queryText: (row['query_text'] ?? '').toString(),
        status: (row['status'] ?? 'pending').toString(),
        sourceDevice: (row['source_device'] ?? 'MSpot Mobile').toString(),
        requestedCount: (row['requested_count'] as num?)?.toInt() ?? 1,
        createdAt: DateTime.tryParse((row['created_at'] ?? '').toString()) ??
            DateTime.now(),
        updatedAt: DateTime.tryParse((row['updated_at'] ?? '').toString()) ??
            DateTime.now(),
        synced: ((row['synced'] as num?)?.toInt() ?? 0) == 1,
      );
}

class QLinkerTurnResult {
  final QLinkerMessage userMessage;
  final QLinkerMessage botMessage;
  final bool wishlistChanged;

  const QLinkerTurnResult({
    required this.userMessage,
    required this.botMessage,
    this.wishlistChanged = false,
  });
}

/// Safe additive SQLite schema creation for QLinker chats, telemetry, and wishlist.
/// Never touches or alters `tracks` or `pending_events`.
Future<void> ensureQLinkerSqliteTables(Database db) async {
  await db.execute('''
    CREATE TABLE IF NOT EXISTS music_wishlist (
      id TEXT PRIMARY KEY,
      query_text TEXT NOT NULL,
      normalized_query TEXT NOT NULL,
      artist_hint TEXT DEFAULT '',
      title_hint TEXT DEFAULT '',
      notes TEXT DEFAULT '',
      status TEXT NOT NULL DEFAULT 'pending',
      source_device TEXT DEFAULT 'Galaxy A17',
      requested_count INTEGER DEFAULT 1,
      created_at TEXT NOT NULL,
      updated_at TEXT NOT NULL,
      synced INTEGER DEFAULT 0,
      deleted INTEGER DEFAULT 0
    )
  ''');
  await db.execute(
    'CREATE INDEX IF NOT EXISTS idx_local_wl_norm ON music_wishlist(normalized_query)',
  );

  await db.execute('''
    CREATE TABLE IF NOT EXISTS qlinker_sessions (
      id TEXT PRIMARY KEY,
      title TEXT NOT NULL,
      message_count INTEGER DEFAULT 0,
      last_snippet TEXT DEFAULT '',
      created_at TEXT NOT NULL,
      updated_at TEXT NOT NULL,
      synced INTEGER DEFAULT 0
    )
  ''');

  await db.execute('''
    CREATE TABLE IF NOT EXISTS qlinker_messages (
      id TEXT PRIMARY KEY,
      session_id TEXT NOT NULL,
      role TEXT NOT NULL,
      text TEXT NOT NULL,
      intent TEXT DEFAULT '',
      cards_json TEXT DEFAULT '[]',
      chips_json TEXT DEFAULT '[]',
      is_offline INTEGER DEFAULT 0,
      created_at TEXT NOT NULL,
      synced INTEGER DEFAULT 0
    )
  ''');
  await db.execute(
    'CREATE INDEX IF NOT EXISTS idx_local_ql_msg_session ON qlinker_messages(session_id, created_at ASC)',
  );

  await db.execute('''
    CREATE TABLE IF NOT EXISTS qlinker_telemetry (
      id TEXT PRIMARY KEY,
      session_id TEXT DEFAULT '',
      event_type TEXT NOT NULL,
      intent TEXT DEFAULT '',
      query_text TEXT DEFAULT '',
      category TEXT DEFAULT '',
      track_id TEXT DEFAULT '',
      track_title TEXT DEFAULT '',
      track_artist TEXT DEFAULT '',
      result_count INTEGER DEFAULT 0,
      played INTEGER DEFAULT 0,
      play_latency_ms INTEGER DEFAULT 0,
      is_offline INTEGER DEFAULT 0,
      hour_of_day INTEGER DEFAULT 0,
      weekday INTEGER DEFAULT 1,
      created_at TEXT NOT NULL,
      synced INTEGER DEFAULT 0
    )
  ''');
  await db.execute(
    'CREATE INDEX IF NOT EXISTS idx_local_ql_tel_synced ON qlinker_telemetry(synced, created_at ASC)',
  );
}

/// 100% Offline-First Fast Music QLinker Bot Engine modeled after Zwanane's Quick Linker.
class MSpotQLinkerEngine<T extends QLinkerTrackData> {
  final Database? db;
  final List<T> Function() getTracks;
  final bool Function() isGatewayOnline;
  final String deviceName;
  final void Function()? onSyncRequested;
  final T? Function()? getCurrentTrack;
  final Map<String, dynamic> Function()? getSmartProfile;

  final Random _rng = Random();
  QLinkerFlowStep step = QLinkerFlowStep.root;
  final Set<String> _sessionSuggestedIds = {};
  final List<String> _recentRecommendedArtistKeys = [];
  final List<String> _liveSmartFlowArtistCooldown = [];

  // Cached local QLinker telemetry signals for <2ms synchronous Smart Flow playback
  Map<String, double> _cachedQlCatEngage = const {};
  Map<String, double> _cachedQlTrackBoost = const {};
  Map<String, double> _cachedQlArtistBoost = const {};
  Map<String, int> _cachedQlTrackIgnored = const {};
  Map<String, double> _cachedSearchTokens = const {};
  Map<String, Map<String, int>> _cachedWindowCatHits = const {};
  DateTime? _lastTelemetryCacheAt;

  static const List<QLinkerQuickChip> rootChips = [
    QLinkerQuickChip(command: 'cmd:search', label: 'Quick Search', iconKey: 'search'),
    QLinkerQuickChip(command: 'cmd:recommend', label: 'Smart Flow', iconKey: 'recommend'),
    QLinkerQuickChip(command: 'cmd:random', label: 'Random Song', iconKey: 'random'),
    QLinkerQuickChip(command: 'cmd:categories', label: 'By Category', iconKey: 'category'),
    QLinkerQuickChip(command: 'cmd:wishlist_add', label: 'Add Wishlist', iconKey: 'wishlist_add'),
    QLinkerQuickChip(command: 'cmd:wishlist_view', label: 'My Wishlist', iconKey: 'wishlist'),
  ];

  MSpotQLinkerEngine({
    required this.db,
    required this.getTracks,
    required this.isGatewayOnline,
    this.deviceName = 'Galaxy A17',
    this.onSyncRequested,
    this.getCurrentTrack,
    this.getSmartProfile,
  });

  String newId(String prefix) {
    final ts = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
    final rand = _rng.nextInt(1 << 24).toRadixString(36).padLeft(5, '0');
    return '${prefix}_${ts}_$rand';
  }

  void resetFlow() {
    step = QLinkerFlowStep.root;
  }

  bool get _isOffline => !isGatewayOnline();

  List<T> _playablePool() {
    final all = getTracks();
    if (_isOffline) {
      return all.where((t) => t.isAvailableOffline).toList();
    }
    return all;
  }

  QLinkerMessage createInitialGreeting(String sessionId) {
    final all = getTracks();
    final offlineReady = all.where((t) => t.isAvailableOffline).length;
    final statusLine = _isOffline
        ? 'Offline Mode • $offlineReady songs instant-playable on phone (full ${all.length}-track index searchable).'
        : 'LAN Ready • ${all.length} songs indexed ($offlineReady cached offline).';
    return QLinkerMessage(
      id: newId('msg'),
      sessionId: sessionId,
      role: 'bot',
      text:
          'MSpot QLinker ready. $statusLine\nPick a quick action below or type any song, artist, or genre for instant play.',
      intent: 'menu',
      chips: rootChips,
      isOffline: _isOffline,
      createdAt: DateTime.now(),
    );
  }

  Future<void> logQLinkerOpen(String sessionId) async {
    await _insertTelemetry(
      sessionId: sessionId,
      eventType: 'open',
      intent: 'menu',
      resultCount: getTracks().length,
    );
  }

  /// Refreshes cached local QLinker telemetry signals asynchronously so
  /// live Now Playing Smart Flow can predict next tracks synchronously in <2ms.
  Future<void> refreshSmartFlowTelemetry({bool force = false}) async {
    final now = DateTime.now();
    if (!force &&
        _lastTelemetryCacheAt != null &&
        now.difference(_lastTelemetryCacheAt!).inSeconds < 45) {
      return;
    }
    final d = db;
    if (d == null) return;

    final nowSec = now.millisecondsSinceEpoch ~/ 1000;
    final qlCatEngage = <String, double>{};
    final qlTrackBoost = <String, double>{};
    final qlArtistBoost = <String, double>{};
    final qlTrackIgnored = <String, int>{};
    final searchTokens = <String, double>{};
    final winCatHits = <String, Map<String, int>>{};

    try {
      final telRows = await d.query(
        'qlinker_telemetry',
        columns: [
          'event_type',
          'intent',
          'query_text',
          'category',
          'track_id',
          'track_artist',
          'played',
          'hour_of_day',
          'created_at',
        ],
        orderBy: 'created_at DESC',
        limit: 500,
      );
      for (final tel in telRows) {
        final evType = (tel['event_type'] ?? '').toString();
        final intent = (tel['intent'] ?? '').toString();
        final tid = (tel['track_id'] ?? '').toString();
        final cat = (tel['category'] ?? '').toString().toLowerCase().trim();
        final ak = _normArtistKey((tel['track_artist'] ?? '').toString());
        final ts = _parseEpochSec(tel['created_at']?.toString());
        final ageDays = ts > 0 ? max(0.0, (nowSec - ts) / 86400.0) : 7.0;
        final decay = exp(-ageDays / 21.0);

        if (evType == 'card_played' || evType == 'queue_add') {
          final w = (evType == 'card_played' ? 1.5 : 1.15) * decay;
          if (cat.isNotEmpty) qlCatEngage[cat] = (qlCatEngage[cat] ?? 0.0) + w;
          if (tid.isNotEmpty) qlTrackBoost[tid] = (qlTrackBoost[tid] ?? 0.0) + w;
          if (ak.isNotEmpty) qlArtistBoost[ak] = (qlArtistBoost[ak] ?? 0.0) + w;
          final hr = (tel['hour_of_day'] as num?)?.toInt() ?? -1;
          if (hr >= 0 && cat.isNotEmpty) {
            final win = _timeWindow(hr);
            final wm = winCatHits.putIfAbsent(win, () => <String, int>{});
            wm[cat] = (wm[cat] ?? 0) + 1;
          }
        } else if (evType == 'card_shown' &&
            ((tel['played'] as num?)?.toInt() ?? 0) == 0 &&
            tid.isNotEmpty &&
            ageDays <= 14.0) {
          qlTrackIgnored[tid] = (qlTrackIgnored[tid] ?? 0) + 1;
        } else if (evType == 'query' && intent == 'search' && ageDays <= 30.0) {
          final qText = (tel['query_text'] ?? '').toString().toLowerCase().trim();
          if (qText.isNotEmpty) {
            final sDecay = exp(-ageDays / 14.0);
            for (final tok in qText.split(RegExp(r'[^a-z0-9]+'))) {
              if (tok.length < 3 || _searchStopWords.contains(tok)) continue;
              searchTokens[tok] = min(3.0, (searchTokens[tok] ?? 0.0) + sDecay);
            }
          }
        }
      }
      _cachedQlCatEngage = qlCatEngage;
      _cachedQlTrackBoost = qlTrackBoost;
      _cachedQlArtistBoost = qlArtistBoost;
      _cachedQlTrackIgnored = qlTrackIgnored;
      _cachedSearchTokens = searchTokens;
      _cachedWindowCatHits = winCatHits;
      _lastTelemetryCacheAt = now;
    } catch (_) {}
  }

  /// Synchronous mathematical Smart Flow next-track predictor used by the live
  /// Now Playing Smart Flow toggle (works both inside an active category AND
  /// across the full playable library, 100% offline-capable!).
  ({T track, String reason, int confidence})? predictSmartFlowNext({
    required List<T> candidates,
    T? anchor,
    List<T> recentTracks = const [],
    bool recordArtistCooldown = false,
  }) {
    if (candidates.isEmpty) return null;
    if (candidates.length == 1) {
      return (
        track: candidates.first,
        reason: 'Smart Flow • ${MSpotCategories.label(candidates.first.category)}',
        confidence: 92,
      );
    }

    final now = DateTime.now();
    final nowSec = now.millisecondsSinceEpoch ~/ 1000;
    final curWin = _timeWindow(now.hour);
    final curWinLabel = _timeWindowLabel(curWin);

    final allTracks = getTracks();
    final artKeyById = <String, String>{};
    final catById = <String, String>{};
    final tsById = <String, int>{};
    final vibeById = <String, Set<String>>{};

    final catPlays = <String, int>{};
    final catFavs = <String, int>{};
    final artistPlaysSum = <String, int>{};
    final artistSongCount = <String, int>{};
    final artistFavs = <String, int>{};

    for (final t in allTracks) {
      final cat = t.category.toLowerCase().trim().isEmpty
          ? 'other'
          : t.category.toLowerCase().trim();
      final ak = _normArtistKey(t.artist);
      artKeyById[t.id] = ak;
      catById[t.id] = cat;
      final ts = _parseEpochSec(t.lastPlayedAt);
      if (ts > 0) tsById[t.id] = ts;
      vibeById[t.id] = _extractVibeTags(t);

      catPlays[cat] = (catPlays[cat] ?? 0) + max(0, t.playCount);
      if (t.isFavorite == 1) catFavs[cat] = (catFavs[cat] ?? 0) + 1;
      if (ak.isNotEmpty) {
        artistPlaysSum[ak] = (artistPlaysSum[ak] ?? 0) + max(0, t.playCount);
        artistSongCount[ak] = (artistSongCount[ak] ?? 0) + 1;
        if (t.isFavorite == 1) artistFavs[ak] = (artistFavs[ak] ?? 0) + 1;
      }
    }

    // Cross-device synced Markov transitions & time-window profile
    final trackTrans = <String, Map<String, double>>{};
    final artistTrans = <String, Map<String, double>>{};
    final catTransProb = <String, Map<String, double>>{};
    final catWindowPlays = <String, int>{
      ...?_cachedWindowCatHits[curWin],
    };

    final profile = getSmartProfile?.call() ?? const <String, dynamic>{};
    try {
      final winMap = profile['window_cats'];
      if (winMap is Map && winMap[curWin] is Map) {
        (winMap[curWin] as Map).forEach((k, v) {
          final ck = k.toString().toLowerCase();
          catWindowPlays[ck] = (catWindowPlays[ck] ?? 0) + ((v as num?)?.toInt() ?? 0);
        });
      }
      final ctMap = profile['cat_trans'];
      if (ctMap is Map) {
        ctMap.forEach((fromC, targets) {
          if (targets is Map) {
            final sub = <String, double>{};
            targets.forEach((toC, prob) {
              sub[toC.toString().toLowerCase()] = (prob as num?)?.toDouble() ?? 0.0;
            });
            catTransProb[fromC.toString().toLowerCase()] = sub;
          }
        });
      }
      final tEdges = profile['track_edges'];
      if (tEdges is List) {
        for (final e in tEdges) {
          if (e is List && e.length >= 3) {
            final a = e[0].toString();
            final b = e[1].toString();
            final w = (e[2] as num?)?.toDouble() ?? 0.0;
            if (w > 0) {
              (trackTrans[a] ??= {})[b] = ((trackTrans[a] ?? {})[b] ?? 0.0) + w;
              (trackTrans[b] ??= {})[a] = ((trackTrans[b] ?? {})[a] ?? 0.0) + w * 0.42;
            }
          }
        }
      }
      final aEdges = profile['artist_edges'];
      if (aEdges is List) {
        for (final e in aEdges) {
          if (e is List && e.length >= 3) {
            final a = e[0].toString();
            final b = e[1].toString();
            final w = (e[2] as num?)?.toDouble() ?? 0.0;
            if (w > 0) {
              (artistTrans[a] ??= {})[b] = ((artistTrans[a] ?? {})[b] ?? 0.0) + w;
              (artistTrans[b] ??= {})[a] = ((artistTrans[b] ?? {})[a] ?? 0.0) + w * 0.6;
            }
          }
        }
      }
    } catch (_) {}

    // Normalized Category Affinity
    final rawCat = <String, double>{};
    double maxCat = 0.001;
    for (final c in MSpotCategories.all) {
      final v = log(1.0 + (catPlays[c] ?? 0)) +
          1.45 * log(1.0 + (catFavs[c] ?? 0)) +
          1.85 * log(1.0 + (_cachedQlCatEngage[c] ?? 0.0)) +
          1.35 * log(1.0 + (catWindowPlays[c] ?? 0));
      rawCat[c] = v;
      if (v > maxCat) maxCat = v;
    }
    final catNorm = <String, double>{
      for (final e in rawCat.entries) e.key: e.value / maxCat,
    };
    final sortedCats = catNorm.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final top3Cats = sortedCats.take(3).map((e) => e.key).toSet();

    // Mean-adjusted Artist Affinity (prevents single-artist loops)
    final rawArt = <String, double>{};
    double maxArt = 0.001;
    artistSongCount.forEach((ak, songCnt) {
      final meanPlays = (artistPlaysSum[ak] ?? 0) / max(1, songCnt);
      final favRate = (artistFavs[ak] ?? 0) / max(1, songCnt);
      final qlB = min(4.0, _cachedQlArtistBoost[ak] ?? 0.0);
      final v = log(1.0 + meanPlays * 1.4 + favRate * 3.0 + qlB * 0.9);
      rawArt[ak] = v;
      if (v > maxArt) maxArt = v;
    });
    final artistNorm = <String, double>{
      for (final e in rawArt.entries) e.key: e.value / maxArt,
    };

    // Recent artist cooldown (from recentTracks + live Smart Flow window)
    final recentArtCounts = <String, int>{};
    for (final rt in recentTracks.reversed.take(6)) {
      final ak = _normArtistKey(rt.artist);
      if (ak.isNotEmpty) {
        recentArtCounts[ak] = (recentArtCounts[ak] ?? 0) + 1;
      }
    }
    if (anchor != null) {
      final anchorAk = _normArtistKey(anchor.artist);
      if (anchorAk.isNotEmpty) {
        recentArtCounts[anchorAk] = (recentArtCounts[anchorAk] ?? 0) + 2;
      }
    }
    for (final ak in _liveSmartFlowArtistCooldown) {
      if (ak.isNotEmpty) {
        recentArtCounts[ak] = (recentArtCounts[ak] ?? 0) + 1;
      }
    }

    final topSearchEntries = _cachedSearchTokens.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final topSearch = Map.fromEntries(topSearchEntries.take(16));

    final ranked = <_ScoredPick<T>>[];
    final anchorArt = anchor != null ? _normArtistKey(anchor.artist) : '';
    final anchorCat = anchor != null
        ? (anchor.category.toLowerCase().trim().isEmpty
            ? 'other'
            : anchor.category.toLowerCase().trim())
        : '';
    final anchorTs = anchor != null ? (tsById[anchor.id] ?? _parseEpochSec(anchor.lastPlayedAt)) : 0;
    final anchorVibe = anchor != null ? (vibeById[anchor.id] ?? _extractVibeTags(anchor)) : const <String>{};
    final anchorDur = anchor != null
        ? (anchor.duration > 1000 ? (anchor.duration ~/ 1000) : anchor.duration)
        : 0;

    for (final t in candidates) {
      final cat = catById[t.id] ??
          (t.category.toLowerCase().trim().isEmpty
              ? 'other'
              : t.category.toLowerCase().trim());
      final ak = artKeyById[t.id] ?? _normArtistKey(t.artist);
      final plays = max(0, t.playCount);
      final fav = t.isFavorite == 1;

      final catSig = 1.85 * (catNorm[cat] ?? 0.15);
      final artSig = 1.15 * (ak.isNotEmpty ? (artistNorm[ak] ?? 0.0) : 0.15);
      final winHits = catWindowPlays[cat] ?? 0;
      final timeSig = winHits > 0 ? min(1.35, 0.52 * log(1.0 + winHits)) : 0.0;

      double engageSig = 0.0;
      if (fav) engageSig += 0.95;
      if (plays >= 1 && plays <= 15) {
        engageSig += 0.85 * (log(1.0 + plays) / log(16.0));
      } else if (plays > 15 && plays <= 35) {
        engageSig += 0.52;
      } else if (plays > 35) {
        engageSig += 0.20;
      } else if (top3Cats.contains(cat)) {
        engageSig += 0.65;
      }

      final qlSig = min(1.3, (_cachedQlTrackBoost[t.id] ?? 0.0) * 0.5);

      double searchSig = 0.0;
      if (topSearch.isNotEmpty) {
        final words = '${t.title} ${t.artist} $cat'
            .toLowerCase()
            .split(RegExp(r'[^a-z0-9]+'))
            .toSet();
        topSearch.forEach((tok, tw) {
          if (words.contains(tok)) searchSig += 0.9 * tw;
        });
        searchSig = min(1.8, searchSig);
      }

      // Strong pairwise transition from current anchor song
      double transSig = 0.0;
      String transDriver = '';
      double driverVal = 0.0;
      if (anchor != null) {
        final direct = trackTrans[anchor.id]?[t.id] ?? 0.0;
        if (direct > 0.0) {
          final lift = min(3.4, (direct * 1.55) / pow(max(1, plays) + 2.0, 0.28));
          transSig += lift;
          if (lift > driverVal) {
            driverVal = lift;
            transDriver = 'Played together in past sessions';
          }
        }
        if (anchorArt.isNotEmpty && ak.isNotEmpty && anchorArt != ak) {
          final artCo = artistTrans[anchorArt]?[ak] ?? 0.0;
          if (artCo > 0.0) {
            final artLift = min(1.85, log(1.0 + artCo) * 0.9);
            transSig += artLift;
            if (artLift > driverVal) {
              driverVal = artLift;
              transDriver = 'Artists you frequently pair';
            }
          }
        }
        final tsV = tsById[t.id] ?? _parseEpochSec(t.lastPlayedAt);
        if (anchorTs > 0 && tsV > 0) {
          final diff = (anchorTs - tsV).abs();
          if (diff <= 2700) {
            final prox = 1.15 * exp(-diff / 1200.0);
            transSig += prox;
            if (prox > driverVal) {
              driverVal = prox;
              transDriver = 'Same listening mood cluster';
            }
          }
        }
        if (anchorCat == cat) {
          transSig += 0.95;
          if (0.95 > driverVal) {
            driverVal = 0.95;
            transDriver = 'Continues the ${MSpotCategories.label(cat)} flow';
          }
        } else {
          final cp = catTransProb[anchorCat]?[cat] ?? 0.0;
          if (cp > 0.05) {
            final bridge = min(0.9, cp * 1.5);
            transSig += bridge;
            if (bridge > driverVal) {
              driverVal = bridge;
              transDriver = 'Natural shift into ${MSpotCategories.label(cat)}';
            }
          }
        }
        final dV = t.duration > 1000 ? (t.duration ~/ 1000) : t.duration;
        if (anchorDur > 30 && dV > 30) {
          transSig += 0.36 * exp(-(anchorDur - dV).abs() / 95.0);
        }
        final vV = vibeById[t.id] ?? _extractVibeTags(t);
        if (anchorVibe.isNotEmpty && vV.isNotEmpty) {
          int overlap = 0;
          for (final k in anchorVibe) {
            if (vV.contains(k)) overlap++;
          }
          if (overlap > 0) {
            final vb = min(0.65, overlap * 0.35);
            transSig += vb;
            if (vb > driverVal) {
              driverVal = vb;
              transDriver = 'Matching vibe & pacing';
            }
          }
        }
      }

      double penalty = 0.0;
      final lastTs = tsById[t.id] ?? _parseEpochSec(t.lastPlayedAt);
      if (lastTs > 0) {
        final ageSec = max(0, nowSec - lastTs);
        if (ageSec < 5400) {
          penalty += 3.2;
        } else if (ageSec < 43200) {
          penalty += 0.9;
        }
      }
      final ignored = _cachedQlTrackIgnored[t.id] ?? 0;
      if (ignored >= 2) {
        penalty += min(3.0, 0.85 * (ignored - 1));
      }
      if (ak.isNotEmpty && recentArtCounts.containsKey(ak)) {
        penalty += 2.35 * recentArtCounts[ak]!;
      }

      final score = catSig +
          artSig +
          timeSig +
          engageSig +
          qlSig +
          searchSig +
          transSig -
          penalty +
          _rng.nextDouble() * 0.42;

      String reason;
      if (transDriver.isNotEmpty && transSig >= 1.1) {
        reason = transDriver;
      } else if (searchSig >= 0.8) {
        reason = 'Matches your recent searches';
      } else if (timeSig >= 0.9) {
        reason = '$curWinLabel ${MSpotCategories.label(cat)} favorite';
      } else if (fav) {
        reason = 'Loved ${MSpotCategories.label(cat)} track';
      } else {
        reason = 'Smart Flow • ${MSpotCategories.label(cat)}';
      }

      ranked.add(_ScoredPick(track: t, score: score, artistKey: ak, reason: reason));
    }

    ranked.sort((a, b) => b.score.compareTo(a.score));

    // Artist diversity cap in top-24 Softmax candidate set (max 2 per artist)
    final topPool = <_ScoredPick<T>>[];
    final seenArt = <String, int>{};
    for (final c in ranked) {
      if (c.artistKey.isNotEmpty) {
        final n = seenArt[c.artistKey] ?? 0;
        if (n >= 2) continue;
        seenArt[c.artistKey] = n + 1;
      }
      topPool.add(c);
      if (topPool.length >= 24) break;
    }
    if (topPool.isEmpty) {
      topPool.add(ranked.first);
    }

    final picked = _softmaxSample(topPool, 0.78) ?? topPool.first;
    if (recordArtistCooldown && picked.artistKey.isNotEmpty) {
      _liveSmartFlowArtistCooldown.add(picked.artistKey);
      if (_liveSmartFlowArtistCooldown.length > 10) {
        _liveSmartFlowArtistCooldown.removeAt(0);
      }
    }

    final topScore = max(0.5, topPool.first.score);
    final conf = (80 + 17 * (picked.score / topScore)).round().clamp(76, 98);
    return (track: picked.track, reason: picked.reason, confidence: conf);
  }

  Future<QLinkerTurnResult> processInput({
    required String sessionId,
    required String commandOrText,
    String? displayLabel,
  }) async {
    final raw = commandOrText.trim();
    final now = DateTime.now();
    final userMsg = QLinkerMessage(
      id: newId('msg'),
      sessionId: sessionId,
      role: 'user',
      text: displayLabel ?? raw,
      intent: raw.startsWith('cmd:') ? raw : 'text',
      isOffline: _isOffline,
      createdAt: now,
    );

    bool wishlistChanged = false;
    final botMsg = await _route(
      sessionId: sessionId,
      raw: raw,
      onWishlistMutated: () => wishlistChanged = true,
    );

    await _persistTurn(sessionId, userMsg, botMsg);
    if (wishlistChanged) {
      onSyncRequested?.call();
    }

    return QLinkerTurnResult(
      userMessage: userMsg,
      botMessage: botMsg,
      wishlistChanged: wishlistChanged,
    );
  }

  Future<QLinkerMessage> _route({
    required String sessionId,
    required String raw,
    required void Function() onWishlistMutated,
  }) async {
    final lower = raw.toLowerCase();

    if (lower == 'menu:root' || lower == 'menu' || lower == 'cancel' || lower == 'cmd:cancel') {
      resetFlow();
      return createInitialGreeting(sessionId);
    }

    if (lower == 'cmd:search') {
      resetFlow();
      step = QLinkerFlowStep.awaitSearchQuery;
      return _botReply(
        sessionId,
        'Type any song title, artist, or keyword to search instantly (0ms offline):',
        intent: 'search',
        chips: const [
          QLinkerQuickChip(command: 'cmd:recommend', label: 'Smart Flow', iconKey: 'recommend'),
          QLinkerQuickChip(command: 'cmd:random', label: 'Random Song', iconKey: 'random'),
          QLinkerQuickChip(command: 'menu:root', label: 'Main Menu', iconKey: 'menu'),
        ],
      );
    }

    if (lower == 'cmd:categories') {
      resetFlow();
      return _buildCategoryMenuReply(sessionId);
    }

    if (lower.startsWith('cmd:cat:')) {
      resetFlow();
      final cat = lower.substring('cmd:cat:'.length).trim();
      return await _categoryReply(sessionId, cat);
    }

    if (lower == 'cmd:recommend') {
      resetFlow();
      return await _recommendReply(sessionId);
    }

    if (lower == 'cmd:random') {
      resetFlow();
      return await _randomReply(sessionId);
    }

    if (lower == 'cmd:wishlist_add') {
      resetFlow();
      step = QLinkerFlowStep.awaitWishlistQuery;
      return _botReply(
        sessionId,
        'Type the song & artist you want to record in your Wishlist (e.g. "Jah Prayzah - Chiremerera").\nIt will be saved offline and synced to Mphathisias Agents Wishlist — never auto-fetched.',
        intent: 'wishlist',
        chips: const [
          QLinkerQuickChip(command: 'cmd:wishlist_view', label: 'View Wishlist', iconKey: 'wishlist'),
          QLinkerQuickChip(command: 'menu:root', label: 'Cancel', iconKey: 'menu'),
        ],
      );
    }

    if (lower.startsWith('cmd:wishlist_save:')) {
      resetFlow();
      final songQuery = raw.substring('cmd:wishlist_save:'.length).trim();
      onWishlistMutated();
      return await _saveWishlistReply(sessionId, songQuery);
    }

    if (lower == 'cmd:wishlist_view') {
      resetFlow();
      return await _viewWishlistReply(sessionId);
    }

    if (lower == 'cmd:stats') {
      resetFlow();
      return await _statsReply(sessionId);
    }

    // Guided steps
    if (step == QLinkerFlowStep.awaitWishlistQuery) {
      resetFlow();
      onWishlistMutated();
      return await _saveWishlistReply(sessionId, raw);
    }

    if (step == QLinkerFlowStep.awaitSearchQuery) {
      resetFlow();
      return await _searchReply(sessionId, raw);
    }

    // Natural free-text shortcuts at root
    if (lower.startsWith('wish ') ||
        lower.startsWith('wish:') ||
        lower.startsWith('wishlist ') ||
        lower.startsWith('wishlist:')) {
      final sep = raw.contains(':') ? raw.indexOf(':') : raw.indexOf(' ');
      final song = sep >= 0 ? raw.substring(sep + 1).trim() : '';
      if (song.isNotEmpty) {
        onWishlistMutated();
        return await _saveWishlistReply(sessionId, song);
      }
    }

    if (lower == 'random' || lower == 'random song' || lower == 'surprise' || lower == 'surprise me') {
      return await _randomReply(sessionId);
    }

    if (lower == 'recommend' ||
        lower == 'recommend song' ||
        lower == 'recommend flow' ||
        lower == 'smart flow' ||
        lower == 'suggest' ||
        lower == 'rec' ||
        lower == 'what should i play') {
      return await _recommendReply(sessionId);
    }

    if (lower == 'wishlist' || lower == 'my wishlist') {
      return await _viewWishlistReply(sessionId);
    }

    if (lower == 'categories' || lower == 'genres' || lower == 'category') {
      return _buildCategoryMenuReply(sessionId);
    }

    if (lower == 'stats' || lower == 'telemetry') {
      return await _statsReply(sessionId);
    }

    // Check exact category keywords
    final matchedCat = _matchExactCategoryKeyword(lower);
    if (matchedCat != null) {
      return await _categoryReply(sessionId, matchedCat);
    }

    // Default: Fast offline library search with InstaPlay cards!
    return await _searchReply(sessionId, raw);
  }

  String? _matchExactCategoryKeyword(String lower) {
    switch (lower) {
      case 'pop':
        return 'pop';
      case 'hiphop':
      case 'hip-hop':
      case 'hip hop':
      case 'rap':
        return 'hiphop';
      case 'trap':
        return 'trap';
      case 'gospel':
      case 'worship':
        return 'gospel';
      case 'amapiano':
      case 'piano':
        return 'amapiano';
      case 'country':
        return 'country';
      case 'traditional zimbabwe':
      case 'trad zim':
      case 'zim':
      case 'zimdancehall':
      case 'sungura':
        return 'traditional zimbabwe';
      case 'other':
        return 'other';
      default:
        return null;
    }
  }

  QLinkerMessage _buildCategoryMenuReply(String sessionId) {
    final pool = _playablePool();
    final counts = <String, int>{};
    for (final c in MSpotCategories.all) {
      counts[c] = 0;
    }
    for (final t in pool) {
      final c = t.category.toLowerCase().trim();
      counts[counts.containsKey(c) ? c : 'other'] =
          (counts[counts.containsKey(c) ? c : 'other'] ?? 0) + 1;
    }

    final chips = <QLinkerQuickChip>[
      for (final c in MSpotCategories.all)
        if ((counts[c] ?? 0) > 0)
          QLinkerQuickChip(
            command: 'cmd:cat:$c',
            label: '${MSpotCategories.label(c)} (${counts[c]})',
            iconKey: 'category',
          ),
      const QLinkerQuickChip(command: 'menu:root', label: 'Main Menu', iconKey: 'menu'),
    ];

    return _botReply(
      sessionId,
      _isOffline
          ? 'Pick a category (showing offline-ready counts on phone):'
          : 'Pick any of the 8 music categories for instant playable tracks:',
      intent: 'category',
      chips: chips,
    );
  }

  Future<QLinkerMessage> _categoryReply(String sessionId, String category) async {
    final normCat = category.toLowerCase().trim();
    final allInCat = getTracks()
        .where((t) => t.category.toLowerCase().trim() == normCat)
        .toList();
    final playable = _isOffline
        ? allInCat.where((t) => t.isAvailableOffline).toList()
        : allInCat;

    await _insertTelemetry(
      sessionId: sessionId,
      eventType: 'query',
      intent: 'category',
      category: normCat,
      resultCount: playable.length,
    );

    if (playable.isEmpty) {
      return _botReply(
        sessionId,
        _isOffline
            ? 'No offline-cached tracks in ${MSpotCategories.label(normCat)} yet (${allInCat.length} available on Wi-Fi).'
            : 'No tracks found in ${MSpotCategories.label(normCat)}.',
        intent: 'category',
        chips: const [
          QLinkerQuickChip(command: 'cmd:categories', label: 'Other Categories', iconKey: 'category'),
          QLinkerQuickChip(command: 'cmd:random', label: 'Random Playable', iconKey: 'random'),
          QLinkerQuickChip(command: 'menu:root', label: 'Main Menu', iconKey: 'menu'),
        ],
      );
    }

    // Mix top played + randomized fresh tracks so category browsing feels alive
    final ranked = List<T>.from(playable)
      ..sort((a, b) => b.playCount.compareTo(a.playCount));
    final picks = <T>[];
    final pickedIds = <String>{};
    final topSlice = List<T>.from(ranked.take(min(10, ranked.length)))..shuffle(_rng);
    for (final t in topSlice.take(3)) {
      if (pickedIds.add(t.id)) picks.add(t);
    }
    final rest = playable.where((t) => !pickedIds.contains(t.id)).toList()..shuffle(_rng);
    for (final t in rest) {
      if (picks.length >= 6) break;
      if (pickedIds.add(t.id)) picks.add(t);
    }

    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final cards = <QLinkerCard>[];
    for (final t in picks) {
      final evId = await _insertTelemetry(
        sessionId: sessionId,
        eventType: 'card_shown',
        intent: 'category',
        category: normCat,
        trackId: t.id,
        trackTitle: t.title,
        trackArtist: t.artist,
        resultCount: picks.length,
      );
      cards.add(_trackToCard(
        t,
        sourceIntent: 'category',
        telemetryEventId: evId,
        shownAtMs: nowMs,
        badge: MSpotCategories.label(normCat),
      ));
    }

    return _botReply(
      sessionId,
      '${MSpotCategories.label(normCat)} • ${playable.length} playable tracks. Tap any song for InstaPlay:',
      intent: 'category',
      cards: cards,
      chips: [
        QLinkerQuickChip(
          command: 'cmd:cat:$normCat',
          label: 'More ${MSpotCategories.label(normCat)}',
          iconKey: 'random',
        ),
        const QLinkerQuickChip(command: 'cmd:categories', label: 'All Categories', iconKey: 'category'),
        const QLinkerQuickChip(command: 'menu:root', label: 'Main Menu', iconKey: 'menu'),
      ],
    );
  }

  String _normArtistKey(String artist) {
    var a = artist.toLowerCase().trim();
    if (a.isEmpty ||
        a == 'local music' ||
        a == 'unknown' ||
        a == 'unknown artist' ||
        a == 'various artists') {
      return '';
    }
    a = a.replaceFirst(RegExp(r'\s*-\s*topic$', caseSensitive: false), '');
    a = a.replaceFirst(
      RegExp(r'\s*(?:\bfeat\.?|\bft\.?|\bfeaturing|\bwith|\bx\b|&|,|/|\|).*', caseSensitive: false),
      '',
    );
    a = a.replaceAll(RegExp(r'[^a-z0-9\s]+'), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
    return a;
  }

  String _timeWindow(int hour) {
    if (hour >= 5 && hour < 12) return 'morning';
    if (hour >= 12 && hour < 17) return 'afternoon';
    if (hour >= 17 && hour < 22) return 'evening';
    return 'night';
  }

  String _timeWindowLabel(String win) {
    switch (win) {
      case 'morning':
        return 'Morning';
      case 'afternoon':
        return 'Afternoon';
      case 'evening':
        return 'Evening';
      default:
        return 'Late-Night';
    }
  }

  static const Set<String> _vibeKeywords = {
    'acoustic', 'unplugged', 'live', 'remix', 'sped', 'slowed', 'reverb',
    'chill', 'lofi', 'piano', 'guitar', 'worship', 'praise', 'hallelujah',
    'love', 'heart', 'night', 'midnight', 'sad', 'party', 'dance', 'club',
    'amapiano', 'sungura', 'zim', 'gospel', 'trap', 'freestyle', 'ballad',
    'official', 'instrumental', 'mix', 'sessions', 'cover',
  };

  static const Set<String> _searchStopWords = {
    'the', 'and', 'for', 'you', 'your', 'song', 'songs', 'music', 'official',
    'video', 'audio', 'play', 'random', 'recommend', 'wish', 'wishlist',
    'know', 'way', 'like', 'all', 'one', 'man', 'day', 'not', 'with', 'from',
    'this', 'that', 'what', 'have', 'been', 'will', 'can', 'dont', 'want',
    'need', 'time', 'make', 'come', 'just', 'out', 'now', 'get', 'new', 'how',
  };

  Set<String> _extractVibeTags(T t) {
    final hay = '${t.title} ${t.artist} ${t.album}'.toLowerCase();
    final found = <String>{};
    for (final kw in _vibeKeywords) {
      if (hay.contains(kw)) found.add(kw);
    }
    return found;
  }

  int _parseEpochSec(String? iso) {
    if (iso == null || iso.isEmpty) return 0;
    final dt = DateTime.tryParse(iso);
    return dt == null ? 0 : (dt.millisecondsSinceEpoch ~/ 1000);
  }

  _ScoredPick<T>? _softmaxSample(List<_ScoredPick<T>> cands, double temperature) {
    if (cands.isEmpty) return null;
    if (cands.length == 1) return cands.first;
    final tau = max(0.15, temperature);
    double maxScore = -double.infinity;
    for (final c in cands) {
      if (c.score > maxScore) maxScore = c.score;
    }
    final weights = <double>[];
    double sum = 0.0;
    for (final c in cands) {
      final w = exp((c.score - maxScore) / tau);
      weights.add(w);
      sum += w;
    }
    if (sum <= 0 || !sum.isFinite) {
      return cands[_rng.nextInt(cands.length)];
    }
    final r = _rng.nextDouble() * sum;
    double acc = 0.0;
    for (int i = 0; i < weights.length; i++) {
      acc += weights[i];
      if (acc >= r) return cands[i];
    }
    return cands.last;
  }

  /// Mathematical Dynamic Multi-Signal Flow Recommender (100% offline-capable!).
  /// Predicts a 3-song listening trajectory (#1 Now -> #2 Predicted Next -> #3 Up After That)
  /// using log-compressed mean artist affinity (eliminating discography loops), session Markov
  /// transitions, QLinker telemetry, time-of-day context, temporal mood clusters & Softmax sampling.
  Future<QLinkerMessage> _recommendReply(String sessionId) async {
    final pool = _playablePool();
    if (pool.isEmpty) {
      return _botReply(
        sessionId,
        'No playable tracks available offline yet. Connect to local Wi-Fi or pin songs for offline playback.',
        intent: 'recommend',
        chips: rootChips,
      );
    }

    final now = DateTime.now();
    final nowSec = now.millisecondsSinceEpoch ~/ 1000;
    final curWin = _timeWindow(now.hour);
    final curWinLabel = _timeWindowLabel(curWin);

    final allTracks = getTracks();
    final artKeyById = <String, String>{};
    final catById = <String, String>{};
    final tsById = <String, int>{};
    final vibeById = <String, Set<String>>{};

    final catPlays = <String, int>{};
    final catFavs = <String, int>{};
    final artistPlaysSum = <String, int>{};
    final artistSongCount = <String, int>{};
    final artistFavs = <String, int>{};

    for (final t in allTracks) {
      final cat = t.category.toLowerCase().trim().isEmpty
          ? 'other'
          : t.category.toLowerCase().trim();
      final ak = _normArtistKey(t.artist);
      artKeyById[t.id] = ak;
      catById[t.id] = cat;
      final ts = _parseEpochSec(t.lastPlayedAt);
      if (ts > 0) tsById[t.id] = ts;
      vibeById[t.id] = _extractVibeTags(t);

      catPlays[cat] = (catPlays[cat] ?? 0) + max(0, t.playCount);
      if (t.isFavorite == 1) catFavs[cat] = (catFavs[cat] ?? 0) + 1;

      if (ak.isNotEmpty) {
        artistPlaysSum[ak] = (artistPlaysSum[ak] ?? 0) + max(0, t.playCount);
        artistSongCount[ak] = (artistSongCount[ak] ?? 0) + 1;
        if (t.isFavorite == 1) artistFavs[ak] = (artistFavs[ak] ?? 0) + 1;
      }
    }

    // 1. Load synced cross-device Markov graph & time-window data (if synced from LAN)
    final trackTrans = <String, Map<String, double>>{};
    final artistTrans = <String, Map<String, double>>{};
    final catTransProb = <String, Map<String, double>>{};
    final catWindowPlays = <String, int>{};

    final profile = getSmartProfile?.call() ?? const <String, dynamic>{};
    try {
      final winMap = profile['window_cats'];
      if (winMap is Map && winMap[curWin] is Map) {
        final curMap = winMap[curWin] as Map;
        curMap.forEach((k, v) {
          catWindowPlays[k.toString().toLowerCase()] = (v as num?)?.toInt() ?? 0;
        });
      }
      final ctMap = profile['cat_trans'];
      if (ctMap is Map) {
        ctMap.forEach((fromC, targets) {
          if (targets is Map) {
            final sub = <String, double>{};
            targets.forEach((toC, prob) {
              sub[toC.toString().toLowerCase()] = (prob as num?)?.toDouble() ?? 0.0;
            });
            catTransProb[fromC.toString().toLowerCase()] = sub;
          }
        });
      }
      final tEdges = profile['track_edges'];
      if (tEdges is List) {
        for (final e in tEdges) {
          if (e is List && e.length >= 3) {
            final a = e[0].toString();
            final b = e[1].toString();
            final w = (e[2] as num?)?.toDouble() ?? 0.0;
            if (w > 0) {
              (trackTrans[a] ??= {})[b] = ((trackTrans[a] ?? {})[b] ?? 0.0) + w;
              (trackTrans[b] ??= {})[a] = ((trackTrans[b] ?? {})[a] ?? 0.0) + w * 0.42;
            }
          }
        }
      }
      final aEdges = profile['artist_edges'];
      if (aEdges is List) {
        for (final e in aEdges) {
          if (e is List && e.length >= 3) {
            final a = e[0].toString();
            final b = e[1].toString();
            final w = (e[2] as num?)?.toDouble() ?? 0.0;
            if (w > 0) {
              (artistTrans[a] ??= {})[b] = ((artistTrans[a] ?? {})[b] ?? 0.0) + w;
              (artistTrans[b] ??= {})[a] = ((artistTrans[b] ?? {})[a] ?? 0.0) + w * 0.6;
            }
          }
        }
      }
    } catch (_) {}

    // 2. Mine local SQLite `qlinker_telemetry` for searches, engagements, skip fatigue & time window
    final qlCatEngage = <String, double>{};
    final qlTrackBoost = <String, double>{};
    final qlArtistBoost = <String, double>{};
    final qlTrackIgnored = <String, int>{};
    final searchTokens = <String, double>{};

    final d = db;
    if (d != null) {
      try {
        final telRows = await d.query(
          'qlinker_telemetry',
          columns: [
            'event_type',
            'intent',
            'query_text',
            'category',
            'track_id',
            'track_artist',
            'played',
            'hour_of_day',
            'created_at',
          ],
          orderBy: 'created_at DESC',
          limit: 500,
        );
        for (final tel in telRows) {
          final evType = (tel['event_type'] ?? '').toString();
          final intent = (tel['intent'] ?? '').toString();
          final tid = (tel['track_id'] ?? '').toString();
          final cat = (tel['category'] ?? '').toString().toLowerCase().trim();
          final ak = _normArtistKey((tel['track_artist'] ?? '').toString());
          final ts = _parseEpochSec(tel['created_at']?.toString());
          final ageDays = ts > 0 ? max(0.0, (nowSec - ts) / 86400.0) : 7.0;
          final decay = exp(-ageDays / 21.0);

          if (evType == 'card_played' || evType == 'queue_add') {
            final w = (evType == 'card_played' ? 1.5 : 1.15) * decay;
            if (cat.isNotEmpty) qlCatEngage[cat] = (qlCatEngage[cat] ?? 0.0) + w;
            if (tid.isNotEmpty) qlTrackBoost[tid] = (qlTrackBoost[tid] ?? 0.0) + w;
            if (ak.isNotEmpty) qlArtistBoost[ak] = (qlArtistBoost[ak] ?? 0.0) + w;
            final hr = (tel['hour_of_day'] as num?)?.toInt() ?? -1;
            if (hr >= 0 && _timeWindow(hr) == curWin && cat.isNotEmpty) {
              catWindowPlays[cat] = (catWindowPlays[cat] ?? 0) + 1;
            }
          } else if (evType == 'card_shown' &&
              ((tel['played'] as num?)?.toInt() ?? 0) == 0 &&
              tid.isNotEmpty &&
              ageDays <= 14.0) {
            qlTrackIgnored[tid] = (qlTrackIgnored[tid] ?? 0) + 1;
          } else if (evType == 'query' && intent == 'search' && ageDays <= 30.0) {
            final qText = (tel['query_text'] ?? '').toString().toLowerCase().trim();
            if (qText.isNotEmpty) {
              final sDecay = exp(-ageDays / 14.0);
              for (final tok in qText.split(RegExp(r'[^a-z0-9]+'))) {
                if (tok.length < 3 || _searchStopWords.contains(tok)) continue;
                searchTokens[tok] = min(3.0, (searchTokens[tok] ?? 0.0) + sDecay);
              }
            }
          }
        }
      } catch (_) {}
    }

    // 3. Normalized Category Affinity C^(c) in [0, 1]
    final rawCat = <String, double>{};
    double maxCat = 0.001;
    for (final c in MSpotCategories.all) {
      final v = log(1.0 + (catPlays[c] ?? 0)) +
          1.45 * log(1.0 + (catFavs[c] ?? 0)) +
          1.85 * log(1.0 + (qlCatEngage[c] ?? 0.0)) +
          1.35 * log(1.0 + (catWindowPlays[c] ?? 0));
      rawCat[c] = v;
      if (v > maxCat) maxCat = v;
    }
    final catNorm = <String, double>{
      for (final e in rawCat.entries) e.key: e.value / maxCat,
    };
    final sortedCats = catNorm.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final top3Cats = sortedCats.take(3).map((e) => e.key).toSet();

    // 4. Sub-Linear MEAN-Adjusted Artist Affinity A^(a) in [0, 1]
    // Fixes the Imagine Dragons discography-loop bug mathematically!
    final rawArt = <String, double>{};
    double maxArt = 0.001;
    artistSongCount.forEach((ak, songCnt) {
      final meanPlays = (artistPlaysSum[ak] ?? 0) / max(1, songCnt);
      final favRate = (artistFavs[ak] ?? 0) / max(1, songCnt);
      final qlB = min(4.0, qlArtistBoost[ak] ?? 0.0);
      final v = log(1.0 + meanPlays * 1.4 + favRate * 3.0 + qlB * 0.9);
      rawArt[ak] = v;
      if (v > maxArt) maxArt = v;
    });
    final artistNorm = <String, double>{
      for (final e in rawArt.entries) e.key: e.value / maxArt,
    };

    // Helper: Pairwise transition affinity M(u -> v)
    ({double score, String reason}) pairwiseTransition(T u, T v) {
      final uArt = artKeyById[u.id] ?? '';
      final vArt = artKeyById[v.id] ?? '';
      final uCat = catById[u.id] ?? 'other';
      final vCat = catById[v.id] ?? 'other';

      double s = 0.0;
      String driver = '';
      double driverVal = 0.0;

      // A. Direct cross-device session transition / co-occurrence
      final direct = trackTrans[u.id]?[v.id] ?? 0.0;
      if (direct > 0.0) {
        final lift = min(3.2, (direct * 1.45) / pow(max(1, v.playCount) + 2.0, 0.28));
        s += lift;
        if (lift > driverVal) {
          driverVal = lift;
          driver = 'Played together in your past sessions';
        }
      }

      // B. Cross-artist session bridge (e.g. Vance Joy <-> Tom Odell)
      if (uArt.isNotEmpty && vArt.isNotEmpty && uArt != vArt) {
        final artCo = artistTrans[uArt]?[vArt] ?? 0.0;
        if (artCo > 0.0) {
          final artLift = min(1.75, log(1.0 + artCo) * 0.85);
          s += artLift;
          if (artLift > driverVal) {
            driverVal = artLift;
            driver = 'Artists you frequently pair together';
          }
        }
      }

      // C. Local temporal listening cluster (`lastPlayedAt` within 45 min)
      final tsU = tsById[u.id] ?? 0;
      final tsV = tsById[v.id] ?? 0;
      if (tsU > 0 && tsV > 0) {
        final diff = (tsU - tsV).abs();
        if (diff <= 2700) {
          final prox = 1.15 * exp(-diff / 1200.0);
          s += prox;
          if (prox > driverVal) {
            driverVal = prox;
            driver = 'From the same listening mood session';
          }
        }
      }

      // D. Category transition coherence
      if (uCat == vCat) {
        s += 0.95;
        if (0.95 > driverVal) {
          driverVal = 0.95;
          driver = 'Continues the ${MSpotCategories.label(vCat)} vibe';
        }
      } else {
        final cp = catTransProb[uCat]?[vCat] ?? 0.0;
        if (cp > 0.05) {
          final bridge = min(0.85, cp * 1.45);
          s += bridge;
          if (bridge > driverVal) {
            driverVal = bridge;
            driver = 'Natural shift into ${MSpotCategories.label(vCat)}';
          }
        }
      }

      // E. Duration pacing similarity
      final dU = u.duration > 1000 ? (u.duration ~/ 1000) : u.duration;
      final dV = v.duration > 1000 ? (v.duration ~/ 1000) : v.duration;
      if (dU > 30 && dV > 30) {
        s += 0.38 * exp(-(dU - dV).abs() / 95.0);
      }

      // F. Acoustic/mood vibe keyword overlap
      final vU = vibeById[u.id] ?? const <String>{};
      final vV = vibeById[v.id] ?? const <String>{};
      if (vU.isNotEmpty && vV.isNotEmpty) {
        int overlap = 0;
        for (final k in vU) {
          if (vV.contains(k)) overlap++;
        }
        if (overlap > 0) {
          final vb = min(0.65, overlap * 0.35);
          s += vb;
          if (vb > driverVal) {
            driverVal = vb;
            driver = 'Matching vibe & pacing';
          }
        }
      }

      if (u.isFavorite == 1 && v.isFavorite == 1) s += 0.35;
      if (uArt.isNotEmpty && vArt.isNotEmpty && uArt != vArt) s += 0.18;

      if (driver.isEmpty) {
        driver = 'Smooth ${MSpotCategories.label(vCat)} transition';
      }
      return (score: s, reason: driver);
    }

    // Recent session artist cooldown counts
    final recentArtPenaltyCount = <String, int>{};
    for (final ak in _recentRecommendedArtistKeys) {
      if (ak.isNotEmpty) {
        recentArtPenaltyCount[ak] = (recentArtPenaltyCount[ak] ?? 0) + 1;
      }
    }

    final currentAnchor = getCurrentTrack?.call();
    final topSearchEntries = searchTokens.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final topSearch = Map.fromEntries(topSearchEntries.take(18));

    var activePool = pool
        .where((t) => !_sessionSuggestedIds.contains(t.id) && t.id != currentAnchor?.id)
        .toList();
    if (activePool.length < 3) {
      _sessionSuggestedIds.clear();
      activePool = pool.where((t) => t.id != currentAnchor?.id).toList();
      if (activePool.isEmpty) activePool = pool;
    }

    // 5. Score every playable track for Pick #1 via U1(t)
    final u1Map = <String, double>{};
    final u1Reasons = <String, String>{};
    final ranked1 = <_ScoredPick<T>>[];

    for (final t in activePool) {
      final cat = catById[t.id] ?? 'other';
      final ak = artKeyById[t.id] ?? '';
      final plays = max(0, t.playCount);
      final fav = t.isFavorite == 1;

      final catSig = 2.15 * (catNorm[cat] ?? 0.15);
      final artSig = 1.25 * (ak.isNotEmpty ? (artistNorm[ak] ?? 0.0) : 0.15);

      final winHits = catWindowPlays[cat] ?? 0;
      final timeSig = winHits > 0 ? min(1.5, 0.55 * log(1.0 + winHits)) : 0.0;

      double engageSig = 0.0;
      if (fav) engageSig += 1.05;
      if (plays >= 1 && plays <= 15) {
        engageSig += 0.85 * (log(1.0 + plays) / log(16.0));
      } else if (plays > 15 && plays <= 35) {
        engageSig += 0.55;
      } else if (plays > 35) {
        engageSig += 0.20;
      } else if (top3Cats.contains(cat)) {
        engageSig += 0.68;
      }

      final qlSig = min(1.4, (qlTrackBoost[t.id] ?? 0.0) * 0.55);

      double searchSig = 0.0;
      if (topSearch.isNotEmpty) {
        final words = '${t.title} ${t.artist} $cat'
            .toLowerCase()
            .split(RegExp(r'[^a-z0-9]+'))
            .toSet();
        topSearch.forEach((tok, tw) {
          if (words.contains(tok)) searchSig += 0.95 * tw;
        });
        searchSig = min(2.0, searchSig);
      }

      double anchorSig = 0.0;
      String anchorReason = '';
      if (currentAnchor != null &&
          (ak.isEmpty || ak != (artKeyById[currentAnchor.id] ?? ''))) {
        final tr = pairwiseTransition(currentAnchor, t);
        anchorSig = min(2.6, tr.score * 0.95);
        if (anchorSig >= 1.0) anchorReason = tr.reason;
      }

      double penalty = 0.0;
      final lastTs = tsById[t.id] ?? 0;
      if (lastTs > 0) {
        final ageSec = max(0, nowSec - lastTs);
        if (ageSec < 7200) {
          penalty += 3.8;
        } else if (ageSec < 86400) {
          penalty += 1.1;
        }
      }
      final ignored = qlTrackIgnored[t.id] ?? 0;
      if (ignored >= 2) {
        penalty += min(3.6, 0.95 * (ignored - 1));
      }
      if (ak.isNotEmpty && recentArtPenaltyCount.containsKey(ak)) {
        penalty += 2.6 * recentArtPenaltyCount[ak]!;
      }

      final u1 = catSig +
          artSig +
          timeSig +
          engageSig +
          qlSig +
          searchSig +
          anchorSig -
          penalty +
          _rng.nextDouble() * 0.45;

      String reason;
      if (anchorReason.isNotEmpty && anchorSig >= 1.25) {
        reason = anchorReason;
      } else if (searchSig >= 0.85) {
        reason = 'Matches your recent QLinker searches';
      } else if (timeSig >= 0.95 && catSig >= 1.5) {
        reason = '$curWinLabel ${MSpotCategories.label(cat)} favorite vibe';
      } else if (fav) {
        reason = 'Loved ${MSpotCategories.label(cat)} pick';
      } else if (plays == 0 && top3Cats.contains(cat)) {
        reason = 'Unplayed gem in your top ${MSpotCategories.label(cat)} taste';
      } else {
        reason = 'Fits your ${MSpotCategories.label(cat)} listening profile';
      }

      u1Map[t.id] = u1;
      u1Reasons[t.id] = reason;
      ranked1.add(_ScoredPick(track: t, score: u1, artistKey: ak, reason: reason));
    }

    ranked1.sort((a, b) => b.score.compareTo(a.score));

    // Hard artist cap: MAX 2 tracks per artist in Top-45 candidate pool!
    final pool1 = <_ScoredPick<T>>[];
    final artCap = <String, int>{};
    for (final c in ranked1) {
      if (c.artistKey.isNotEmpty) {
        final cur = artCap[c.artistKey] ?? 0;
        if (cur >= 2) continue;
        artCap[c.artistKey] = cur + 1;
      }
      pool1.add(c);
      if (pool1.length >= 45) break;
    }

    final pick1 = _softmaxSample(pool1, 0.88);
    if (pick1 == null) {
      return _botReply(sessionId, 'No tracks available.', intent: 'recommend', chips: rootChips);
    }

    final flowPicks = <({T track, int step, int conf, String reason})>[];
    final usedIds = <String>{pick1.track.id};
    final usedArtists = <String>{
      if (pick1.artistKey.isNotEmpty) pick1.artistKey,
    };

    final topU1 = max(0.5, pool1.first.score);
    final conf1 = (82 + 15 * (pick1.score / topU1)).round().clamp(79, 98);
    flowPicks.add((track: pick1.track, step: 1, conf: conf1, reason: pick1.reason));

    // 6. Predict Step #2 (follows #1) and Step #3 (follows #2 + #1) with STRICT cross-artist diversity!
    final targetSteps = min(3, activePool.length);
    for (int stepNum = 2; stepNum <= targetSteps; stepNum++) {
      final prevTrack = flowPicks[stepNum - 2].track;
      final firstTrack = flowPicks.first.track;
      final stepCands = <_ScoredPick<T>>[];

      for (final t in activePool) {
        if (usedIds.contains(t.id)) continue;
        final ak = artKeyById[t.id] ?? '';
        if (ak.isNotEmpty && usedArtists.contains(ak)) continue;

        final tPrev = pairwiseTransition(prevTrack, t);
        double combined;
        if (stepNum >= 3) {
          final tFirst = pairwiseTransition(firstTrack, t);
          combined = 2.45 * tPrev.score +
              0.95 * tFirst.score +
              0.42 * (u1Map[t.id] ?? 0.0);
        } else {
          combined = 3.25 * tPrev.score + 0.50 * (u1Map[t.id] ?? 0.0);
        }

        stepCands.add(_ScoredPick(
          track: t,
          score: combined,
          artistKey: ak,
          reason: tPrev.reason,
        ));
      }

      if (stepCands.isEmpty) break;
      stepCands.sort((a, b) => b.score.compareTo(a.score));

      // Max 1 track per artist in top-18 transition pool
      final divPool = <_ScoredPick<T>>[];
      final seenA = <String>{};
      for (final sc in stepCands) {
        if (sc.artistKey.isNotEmpty && !seenA.add(sc.artistKey)) continue;
        divPool.add(sc);
        if (divPool.length >= 18) break;
      }

      final chosen = _softmaxSample(divPool, stepNum == 2 ? 0.65 : 0.72);
      if (chosen == null) break;

      usedIds.add(chosen.track.id);
      if (chosen.artistKey.isNotEmpty) usedArtists.add(chosen.artistKey);
      final bestS = max(0.5, divPool.first.score);
      final conf = (77 + 18 * (chosen.score / bestS)).round().clamp(74, 96);
      flowPicks.add((track: chosen.track, step: stepNum, conf: conf, reason: chosen.reason));
    }

    // Record session history & artist cooldown so consecutive taps NEVER repeat an artist!
    for (final fp in flowPicks) {
      _sessionSuggestedIds.add(fp.track.id);
      final ak = artKeyById[fp.track.id] ?? '';
      if (ak.isNotEmpty) {
        _recentRecommendedArtistKeys.add(ak);
        if (_recentRecommendedArtistKeys.length > 18) {
          _recentRecommendedArtistKeys.removeAt(0);
        }
      }
    }

    await _insertTelemetry(
      sessionId: sessionId,
      eventType: 'query',
      intent: 'recommend',
      category: flowPicks.first.track.category,
      resultCount: flowPicks.length,
    );

    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final cards = <QLinkerCard>[];
    for (final fp in flowPicks) {
      final evId = await _insertTelemetry(
        sessionId: sessionId,
        eventType: 'card_shown',
        intent: 'recommend',
        category: fp.track.category,
        trackId: fp.track.id,
        trackTitle: fp.track.title,
        trackArtist: fp.track.artist,
        resultCount: flowPicks.length,
      );
      final label = fp.step == 1 ? 'PICK #1' : 'NEXT #${fp.step}';
      cards.add(_trackToCard(
        fp.track,
        sourceIntent: 'recommend',
        telemetryEventId: evId,
        shownAtMs: nowMs,
        badge: '$label • ${fp.conf}%',
        flowStep: fp.step,
        confidence: fp.conf,
        flowReason: fp.reason,
      ));
    }

    return _botReply(
      sessionId,
      '$curWinLabel Smart Flow — predicted from your top genres, listening transitions & QLinker behavior:',
      intent: 'recommend',
      cards: cards,
      chips: const [
        QLinkerQuickChip(command: 'cmd:recommend', label: 'Re-predict Flow', iconKey: 'recommend'),
        QLinkerQuickChip(command: 'cmd:random', label: 'Pure Random', iconKey: 'random'),
        QLinkerQuickChip(command: 'cmd:categories', label: 'By Category', iconKey: 'category'),
        QLinkerQuickChip(command: 'menu:root', label: 'Main Menu', iconKey: 'menu'),
      ],
    );
  }

  Future<QLinkerMessage> _randomReply(String sessionId) async {
    final pool = _playablePool();
    if (pool.isEmpty) {
      return _botReply(
        sessionId,
        'No playable tracks available offline yet. Connect to local Wi-Fi or pin songs for offline playback.',
        intent: 'random',
        chips: rootChips,
      );
    }

    var candidates = pool.where((t) => !_sessionSuggestedIds.contains(t.id)).toList();
    if (candidates.isEmpty) {
      _sessionSuggestedIds.clear();
      candidates = pool;
    }
    final picked = candidates[_rng.nextInt(candidates.length)];
    _sessionSuggestedIds.add(picked.id);

    await _insertTelemetry(
      sessionId: sessionId,
      eventType: 'query',
      intent: 'random',
      category: picked.category,
      resultCount: 1,
    );

    final evId = await _insertTelemetry(
      sessionId: sessionId,
      eventType: 'card_shown',
      intent: 'random',
      category: picked.category,
      trackId: picked.id,
      trackTitle: picked.title,
      trackArtist: picked.artist,
      resultCount: 1,
    );

    final card = _trackToCard(
      picked,
      sourceIntent: 'random',
      telemetryEventId: evId,
      shownAtMs: DateTime.now().millisecondsSinceEpoch,
      badge: 'RANDOM',
    );

    return _botReply(
      sessionId,
      'Surprise pick from your ${MSpotCategories.label(picked.category)} vault (${pool.length} playable):',
      intent: 'random',
      cards: [card],
      chips: const [
        QLinkerQuickChip(command: 'cmd:random', label: 'Roll Again', iconKey: 'random'),
        QLinkerQuickChip(command: 'cmd:recommend', label: 'Recommend Song', iconKey: 'recommend'),
        QLinkerQuickChip(command: 'cmd:search', label: 'Quick Search', iconKey: 'search'),
        QLinkerQuickChip(command: 'menu:root', label: 'Main Menu', iconKey: 'menu'),
      ],
    );
  }

  Future<QLinkerMessage> _searchReply(String sessionId, String query) async {
    final q = query.trim();
    final lower = q.toLowerCase();
    final tokens = lower
        .split(RegExp(r'[\s\-_,./]+'))
        .where((s) => s.length >= 2)
        .toList();
    final effectiveTokens = tokens.isEmpty ? [lower] : tokens;

    final all = getTracks();
    final scored = <MapEntry<T, int>>[];

    for (final t in all) {
      final titleL = t.title.toLowerCase();
      final artistL = t.artist.toLowerCase();
      final fileL = t.filename.toLowerCase();
      final catL = t.category.toLowerCase();
      final haystack = '$titleL $artistL $fileL $catL';

      bool allMatch = true;
      for (final tok in effectiveTokens) {
        if (!haystack.contains(tok)) {
          allMatch = false;
          break;
        }
      }
      if (!allMatch) continue;

      int score = 0;
      if (titleL == lower) score += 200;
      if (titleL.startsWith(lower)) score += 110;
      if (titleL.contains(lower)) score += 75;
      if (artistL.contains(lower)) score += 55;
      if (catL == lower) score += 35;
      score += min(30, t.playCount * 2);
      if (t.isFavorite == 1) score += 12;
      // When offline, strongly lift offline-ready tracks so instant-playable hits sit at the top
      if (_isOffline && t.isAvailableOffline) {
        score += 500;
      } else if (t.isAvailableOffline) {
        score += 10;
      }
      scored.add(MapEntry(t, score));
    }

    scored.sort((a, b) => b.value.compareTo(a.value));

    await _insertTelemetry(
      sessionId: sessionId,
      eventType: 'query',
      intent: 'search',
      queryText: q,
      resultCount: scored.length,
    );

    if (scored.isEmpty) {
      return _botReply(
        sessionId,
        'No song matched "$q" in your library.\nWant me to record it in your Wishlist so you can fetch it later in Mphathisias Agents?',
        intent: 'search',
        chips: [
          QLinkerQuickChip(
            command: 'cmd:wishlist_save:$q',
            label: 'Save "$q" to Wishlist',
            iconKey: 'wishlist_add',
          ),
          const QLinkerQuickChip(command: 'cmd:recommend', label: 'Smart Flow', iconKey: 'recommend'),
          const QLinkerQuickChip(command: 'cmd:random', label: 'Random Song', iconKey: 'random'),
          const QLinkerQuickChip(command: 'menu:root', label: 'Main Menu', iconKey: 'menu'),
        ],
      );
    }

    final topMatches = scored.take(8).map((e) => e.key).toList();
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final cards = <QLinkerCard>[];
    int offlineHits = 0;
    for (final t in topMatches) {
      if (t.isAvailableOffline) offlineHits++;
      final evId = await _insertTelemetry(
        sessionId: sessionId,
        eventType: 'card_shown',
        intent: 'search',
        queryText: q,
        category: t.category,
        trackId: t.id,
        trackTitle: t.title,
        trackArtist: t.artist,
        resultCount: scored.length,
      );
      cards.add(_trackToCard(
        t,
        sourceIntent: 'search',
        telemetryEventId: evId,
        shownAtMs: nowMs,
      ));
    }

    final note = _isOffline
        ? (offlineHits > 0
            ? 'Found ${scored.length} matches ($offlineHits offline-ready right now).'
            : 'Found ${scored.length} matches in catalog, but none are cached offline yet.')
        : 'Found ${scored.length} matches for "$q". Tap any song for InstaPlay:';

    return _botReply(
      sessionId,
      note,
      intent: 'search',
      cards: cards,
      chips: [
        QLinkerQuickChip(
          command: 'cmd:wishlist_save:$q',
          label: 'Not this? Save "$q" to Wishlist',
          iconKey: 'wishlist_add',
        ),
        const QLinkerQuickChip(command: 'cmd:search', label: 'New Search', iconKey: 'search'),
        const QLinkerQuickChip(command: 'menu:root', label: 'Main Menu', iconKey: 'menu'),
      ],
    );
  }

  Future<QLinkerMessage> _saveWishlistReply(String sessionId, String query) async {
    final clean = query.trim();
    if (clean.isEmpty) {
      return _botReply(
        sessionId,
        'Enter the song title or artist you want to save to your Wishlist.',
        intent: 'wishlist',
        chips: rootChips,
      );
    }

    final entry = await addWishlistItem(clean);
    await _insertTelemetry(
      sessionId: sessionId,
      eventType: 'wishlist_add',
      intent: 'wishlist',
      queryText: clean,
      resultCount: 1,
    );

    final syncHint = _isOffline
        ? 'Saved offline on phone — will sync automatically to Mphathisias Agents Wishlist once on Wi-Fi.'
        : 'Recorded & syncing to Mphathisias Agents Wishlist (manual fetch only — never auto-downloaded).';

    return _botReply(
      sessionId,
      'Added "${entry.queryText}" to your Wishlist.\n$syncHint',
      intent: 'wishlist',
      cards: [
        QLinkerCard(
          kind: 'wishlist',
          entityId: entry.id,
          title: entry.queryText,
          subtitle: entry.requestedCount > 1
              ? 'Wishlist • Requested ×${entry.requestedCount}'
              : 'Wishlist • Pending manual MSpot Engine fetch',
          badge: _isOffline ? 'OFFLINE' : 'PENDING',
          sourceIntent: 'wishlist',
          wishlistStatus: entry.status,
        ),
      ],
      chips: const [
        QLinkerQuickChip(command: 'cmd:wishlist_view', label: 'View Wishlist', iconKey: 'wishlist'),
        QLinkerQuickChip(command: 'cmd:wishlist_add', label: 'Add Another', iconKey: 'wishlist_add'),
        QLinkerQuickChip(command: 'cmd:random', label: 'Random Song', iconKey: 'random'),
        QLinkerQuickChip(command: 'menu:root', label: 'Main Menu', iconKey: 'menu'),
      ],
    );
  }

  Future<QLinkerMessage> _viewWishlistReply(String sessionId) async {
    final items = await getWishlistItems();
    if (items.isEmpty) {
      return _botReply(
        sessionId,
        'Your Music Wishlist is empty. Search for a missing song or tap Add Wishlist to record tracks for Mphathisias Agents.',
        intent: 'wishlist',
        chips: const [
          QLinkerQuickChip(command: 'cmd:wishlist_add', label: 'Add Wishlist', iconKey: 'wishlist_add'),
          QLinkerQuickChip(command: 'menu:root', label: 'Main Menu', iconKey: 'menu'),
        ],
      );
    }

    final pendingCount = items.where((i) => i.status == 'pending').length;
    final cards = items.take(12).map((w) {
      final syncTag = w.synced ? 'Synced' : 'Pending Wi-Fi sync';
      return QLinkerCard(
        kind: 'wishlist',
        entityId: w.id,
        title: w.queryText,
        subtitle: '${w.status.toUpperCase()} • $syncTag${w.requestedCount > 1 ? " • ×${w.requestedCount}" : ""}',
        badge: w.status == 'fetched' ? 'FETCHED' : 'WISHLIST',
        sourceIntent: 'wishlist',
        wishlistStatus: w.status,
      );
    }).toList();

    return _botReply(
      sessionId,
      'Your Music Wishlist: $pendingCount pending (${items.length} total). View & acquire manually anytime on Mphathisias Agents -> Music Wishlist:',
      intent: 'wishlist',
      cards: cards,
      chips: const [
        QLinkerQuickChip(command: 'cmd:wishlist_add', label: 'Add Another', iconKey: 'wishlist_add'),
        QLinkerQuickChip(command: 'cmd:stats', label: 'QLinker Stats', iconKey: 'stats'),
        QLinkerQuickChip(command: 'menu:root', label: 'Main Menu', iconKey: 'menu'),
      ],
    );
  }

  Future<QLinkerMessage> _statsReply(String sessionId) async {
    final d = db;
    if (d == null) {
      return _botReply(sessionId, 'Telemetry DB initializing...', intent: 'stats', chips: rootChips);
    }
    final opens = Sqflite.firstIntValue(
          await d.rawQuery("SELECT COUNT(*) FROM qlinker_telemetry WHERE event_type = 'open'"),
        ) ??
        0;
    final plays = Sqflite.firstIntValue(
          await d.rawQuery("SELECT COUNT(*) FROM qlinker_telemetry WHERE event_type = 'card_played'"),
        ) ??
        0;
    final rndShown = Sqflite.firstIntValue(
          await d.rawQuery("SELECT COUNT(*) FROM qlinker_telemetry WHERE event_type = 'card_shown' AND intent = 'random'"),
        ) ??
        0;
    final rndPlayed = Sqflite.firstIntValue(
          await d.rawQuery("SELECT COUNT(*) FROM qlinker_telemetry WHERE event_type = 'card_shown' AND intent = 'random' AND played = 1"),
        ) ??
        0;
    final recShown = Sqflite.firstIntValue(
          await d.rawQuery("SELECT COUNT(*) FROM qlinker_telemetry WHERE event_type = 'card_shown' AND intent = 'recommend'"),
        ) ??
        0;
    final recPlayed = Sqflite.firstIntValue(
          await d.rawQuery("SELECT COUNT(*) FROM qlinker_telemetry WHERE event_type = 'card_shown' AND intent = 'recommend' AND played = 1"),
        ) ??
        0;
    final wlPending = Sqflite.firstIntValue(
          await d.rawQuery("SELECT COUNT(*) FROM music_wishlist WHERE deleted = 0 AND status = 'pending'"),
        ) ??
        0;

    final rndPct = rndShown > 0 ? ((rndPlayed / rndShown) * 100).toStringAsFixed(1) : '0.0';
    final recPct = recShown > 0 ? ((recPlayed / recShown) * 100).toStringAsFixed(1) : '0.0';

    return _botReply(
      sessionId,
      'QLinker Telemetry Snapshot (synced to mspot_qlinker.db):\n'
      '• Opens: $opens  |  InstaPlays: $plays\n'
      '• Random Song Play Likelihood: $rndPct% ($rndPlayed/$rndShown)\n'
      '• Recommendation Hit Rate: $recPct% ($recPlayed/$recShown)\n'
      '• Wishlist Pending: $wlPending tracks',
      intent: 'stats',
      chips: rootChips,
    );
  }

  QLinkerCard _trackToCard(
    T t, {
    required String sourceIntent,
    String? telemetryEventId,
    int shownAtMs = 0,
    String? badge,
    int? flowStep,
    int? confidence,
    String? flowReason,
  }) {
    final availTag = t.isPinnedDownload
        ? 'Pinned'
        : (t.isSmartCached ? 'Cached' : 'Wi-Fi');
    final playsTag = t.playCount > 0 ? ' • ${t.playCount}p' : '';
    return QLinkerCard(
      kind: 'track',
      entityId: t.id,
      title: t.title,
      subtitle: '${t.artist} • ${MSpotCategories.label(t.category)} • $availTag$playsTag',
      category: t.category,
      badge: badge ?? (t.isAvailableOffline ? 'OFFLINE' : 'STREAM'),
      sourceIntent: sourceIntent,
      telemetryEventId: telemetryEventId,
      shownAtMs: shownAtMs,
      isOfflineReady: t.isAvailableOffline,
      isPinned: t.isPinnedDownload,
      flowStep: flowStep,
      confidence: confidence,
      flowReason: flowReason,
    );
  }

  QLinkerMessage _botReply(
    String sessionId,
    String text, {
    String intent = '',
    List<QLinkerCard> cards = const [],
    List<QLinkerQuickChip> chips = const [],
  }) {
    return QLinkerMessage(
      id: newId('msg'),
      sessionId: sessionId,
      role: 'bot',
      text: text,
      intent: intent,
      cards: cards,
      chips: chips,
      isOffline: _isOffline,
      createdAt: DateTime.now(),
    );
  }

  // ── TELEMETRY & WISHLIST LOCAL SQLITE PERSISTENCE ──

  Future<String> _insertTelemetry({
    required String sessionId,
    required String eventType,
    required String intent,
    String queryText = '',
    String category = '',
    String trackId = '',
    String trackTitle = '',
    String trackArtist = '',
    int resultCount = 0,
    int played = 0,
    int playLatencyMs = 0,
  }) async {
    final id = newId('tel');
    final d = db;
    if (d == null) return id;
    final now = DateTime.now();
    try {
      await d.insert('qlinker_telemetry', {
        'id': id,
        'session_id': sessionId,
        'event_type': eventType,
        'intent': intent,
        'query_text': queryText,
        'category': category,
        'track_id': trackId,
        'track_title': trackTitle,
        'track_artist': trackArtist,
        'result_count': resultCount,
        'played': played,
        'play_latency_ms': playLatencyMs,
        'is_offline': _isOffline ? 1 : 0,
        'hour_of_day': now.hour,
        'weekday': now.weekday,
        'created_at': now.toIso8601String(),
        'synced': 0,
      });
    } catch (_) {}
    return id;
  }

  Future<void> recordCardPlayed({
    required String sessionId,
    required QLinkerCard card,
  }) async {
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final latency = card.shownAtMs > 0
        ? max(0, min(600000, nowMs - card.shownAtMs))
        : 0;

    final d = db;
    if (d != null && card.telemetryEventId != null && card.telemetryEventId!.isNotEmpty) {
      try {
        await d.update(
          'qlinker_telemetry',
          {'played': 1, 'play_latency_ms': latency, 'synced': 0},
          where: 'id = ?',
          whereArgs: [card.telemetryEventId],
        );
      } catch (_) {}
    }

    await _insertTelemetry(
      sessionId: sessionId,
      eventType: 'card_played',
      intent: card.sourceIntent,
      category: card.category,
      trackId: card.entityId,
      trackTitle: card.title,
      trackArtist: card.subtitle.split(' • ').first,
      played: 1,
      playLatencyMs: latency,
    );
    onSyncRequested?.call();
  }

  Future<void> recordQueueAdded({
    required String sessionId,
    required QLinkerCard card,
  }) async {
    await _insertTelemetry(
      sessionId: sessionId,
      eventType: 'queue_add',
      intent: card.sourceIntent,
      category: card.category,
      trackId: card.entityId,
      trackTitle: card.title,
    );
  }

  Future<WishlistEntry> addWishlistItem(String queryText) async {
    final clean = queryText.trim();
    final norm = clean.toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
    final now = DateTime.now();
    final nowIso = now.toIso8601String();
    final d = db;

    if (d != null) {
      final existing = await d.query(
        'music_wishlist',
        where: 'normalized_query = ? AND deleted = 0',
        whereArgs: [norm],
        limit: 1,
      );
      if (existing.isNotEmpty) {
        final row = existing.first;
        final id = row['id'].toString();
        final nextCount = ((row['requested_count'] as num?)?.toInt() ?? 1) + 1;
        await d.update(
          'music_wishlist',
          {
            'query_text': clean,
            'status': row['status'] == 'dismissed' ? 'pending' : row['status'],
            'requested_count': nextCount,
            'updated_at': nowIso,
            'synced': 0,
          },
          where: 'id = ?',
          whereArgs: [id],
        );
        final updated = await d.query('music_wishlist', where: 'id = ?', whereArgs: [id], limit: 1);
        return WishlistEntry.fromSqlite(updated.first);
      }

      final id = newId('wl');
      await d.insert('music_wishlist', {
        'id': id,
        'query_text': clean,
        'normalized_query': norm,
        'artist_hint': '',
        'title_hint': '',
        'notes': '',
        'status': 'pending',
        'source_device': deviceName,
        'requested_count': 1,
        'created_at': nowIso,
        'updated_at': nowIso,
        'synced': 0,
        'deleted': 0,
      });
      return WishlistEntry(
        id: id,
        queryText: clean,
        status: 'pending',
        sourceDevice: deviceName,
        requestedCount: 1,
        createdAt: now,
        updatedAt: now,
        synced: false,
      );
    }

    return WishlistEntry(
      id: newId('wl'),
      queryText: clean,
      status: 'pending',
      sourceDevice: deviceName,
      createdAt: now,
      updatedAt: now,
    );
  }

  Future<List<WishlistEntry>> getWishlistItems() async {
    final d = db;
    if (d == null) return const [];
    final rows = await d.query(
      'music_wishlist',
      where: 'deleted = 0',
      orderBy: "CASE status WHEN 'pending' THEN 0 WHEN 'fetched' THEN 1 ELSE 2 END, updated_at DESC",
    );
    return rows.map(WishlistEntry.fromSqlite).toList();
  }

  Future<void> deleteWishlistItem(String id) async {
    final d = db;
    if (d == null) return;
    await d.update(
      'music_wishlist',
      {'deleted': 1, 'synced': 0, 'updated_at': DateTime.now().toIso8601String()},
      where: 'id = ?',
      whereArgs: [id],
    );
    onSyncRequested?.call();
  }

  Future<void> _persistTurn(
    String sessionId,
    QLinkerMessage userMsg,
    QLinkerMessage botMsg,
  ) async {
    final d = db;
    if (d == null) return;
    final nowIso = DateTime.now().toIso8601String();
    try {
      final existing = await d.query(
        'qlinker_sessions',
        where: 'id = ?',
        whereArgs: [sessionId],
        limit: 1,
      );
      final snippet = botMsg.text.replaceAll('\n', ' ').trim();
      final shortSnippet = snippet.length > 90 ? '${snippet.substring(0, 90)}…' : snippet;
      if (existing.isEmpty) {
        final rawTitle = userMsg.text.trim();
        final title = rawTitle.length > 44 ? '${rawTitle.substring(0, 44)}…' : rawTitle;
        await d.insert('qlinker_sessions', {
          'id': sessionId,
          'title': title.isEmpty ? 'QLinker Chat' : title,
          'message_count': 2,
          'last_snippet': shortSnippet,
          'created_at': nowIso,
          'updated_at': nowIso,
          'synced': 0,
        });
      } else {
        final prevCnt = (existing.first['message_count'] as num?)?.toInt() ?? 0;
        await d.update(
          'qlinker_sessions',
          {
            'message_count': prevCnt + 2,
            'last_snippet': shortSnippet,
            'updated_at': nowIso,
            'synced': 0,
          },
          where: 'id = ?',
          whereArgs: [sessionId],
        );
      }
      await d.insert('qlinker_messages', userMsg.toSqliteMap(synced: 0),
          conflictAlgorithm: ConflictAlgorithm.replace);
      await d.insert('qlinker_messages', botMsg.toSqliteMap(synced: 0),
          conflictAlgorithm: ConflictAlgorithm.replace);
    } catch (_) {}
  }

  Future<List<QLinkerSession>> getAllSessions() async {
    final d = db;
    if (d == null) return const [];
    final rows = await d.query('qlinker_sessions', orderBy: 'updated_at DESC', limit: 60);
    return rows.map(QLinkerSession.fromSqlite).toList();
  }

  Future<List<QLinkerMessage>> getSessionMessages(String sessionId) async {
    final d = db;
    if (d == null) return const [];
    final rows = await d.query(
      'qlinker_messages',
      where: 'session_id = ?',
      whereArgs: [sessionId],
      orderBy: 'created_at ASC',
    );
    return rows.map(QLinkerMessage.fromSqlite).toList();
  }

  Future<void> deleteSession(String sessionId) async {
    final d = db;
    if (d == null) return;
    await d.delete('qlinker_messages', where: 'session_id = ?', whereArgs: [sessionId]);
    await d.delete('qlinker_sessions', where: 'id = ?', whereArgs: [sessionId]);
  }
}

class _ScoredPick<T> {
  final T track;
  final double score;
  final String artistKey;
  final String reason;

  const _ScoredPick({
    required this.track,
    required this.score,
    required this.artistKey,
    required this.reason,
  });
}

/// Sync helper called from main.dart whenever LAN Gateway is online & paired.
Future<void> syncQLinkerWithGateway({
  required Database db,
  required String origin,
  required String deviceToken,
  required Future<Map<String, dynamic>?> Function(String url, Map<String, dynamic> body) postJson,
  Future<void> Function(Map<String, dynamic> profile)? onSmartProfileReceived,
}) async {
  try {
    final pendingWishlist = await db.query('music_wishlist', where: 'synced = 0', limit: 100);
    final pendingSessions = await db.query('qlinker_sessions', where: 'synced = 0', limit: 40);
    final pendingMessages = await db.query('qlinker_messages', where: 'synced = 0', limit: 120);
    final pendingTelemetry = await db.query('qlinker_telemetry', where: 'synced = 0', limit: 200);

    final body = <String, dynamic>{
      'wishlist': pendingWishlist
          .map((r) => {
                'id': r['id'],
                'query_text': r['query_text'],
                'artist_hint': r['artist_hint'],
                'title_hint': r['title_hint'],
                'notes': r['notes'],
                'status': r['status'],
                'source_device': r['source_device'],
                'created_at': r['created_at'],
                'updated_at': r['updated_at'],
                'deleted': ((r['deleted'] as num?)?.toInt() ?? 0) == 1,
              })
          .toList(),
      'sessions': pendingSessions,
      'messages': pendingMessages,
      'telemetry': pendingTelemetry,
    };

    final res = await postJson('$origin/mspot/mobile_api.php?action=qlinker_sync', body);
    if (res == null || res['ok'] != true) return;

    final batch = db.batch();
    for (final r in pendingWishlist) {
      if (((r['deleted'] as num?)?.toInt() ?? 0) == 1) {
        batch.delete('music_wishlist', where: 'id = ?', whereArgs: [r['id']]);
      } else {
        batch.update('music_wishlist', {'synced': 1}, where: 'id = ?', whereArgs: [r['id']]);
      }
    }
    for (final r in pendingSessions) {
      batch.update('qlinker_sessions', {'synced': 1}, where: 'id = ?', whereArgs: [r['id']]);
    }
    for (final r in pendingMessages) {
      batch.update('qlinker_messages', {'synced': 1}, where: 'id = ?', whereArgs: [r['id']]);
    }
    for (final r in pendingTelemetry) {
      batch.update('qlinker_telemetry', {'synced': 1}, where: 'id = ?', whereArgs: [r['id']]);
    }

    // Merge server wishlist back down (picks up 'fetched' status toggled on Mphathisias Agents!)
    final serverWishlist = res['server_wishlist'];
    if (serverWishlist is List) {
      for (final item in serverWishlist.whereType<Map>()) {
        final id = (item['id'] ?? '').toString();
        final q = (item['query_text'] ?? '').toString();
        if (id.isEmpty || q.isEmpty) continue;
        final norm = q.toLowerCase().replaceAll(RegExp(r'\s+'), ' ').trim();
        batch.insert(
          'music_wishlist',
          {
            'id': id,
            'query_text': q,
            'normalized_query': norm,
            'artist_hint': (item['artist_hint'] ?? '').toString(),
            'title_hint': (item['title_hint'] ?? '').toString(),
            'notes': (item['notes'] ?? '').toString(),
            'status': (item['status'] ?? 'pending').toString(),
            'source_device': (item['source_device'] ?? 'MSpot Mobile').toString(),
            'requested_count': (item['requested_count'] as num?)?.toInt() ?? 1,
            'created_at': (item['created_at'] ?? DateTime.now().toIso8601String()).toString(),
            'updated_at': (item['updated_at'] ?? DateTime.now().toIso8601String()).toString(),
            'synced': 1,
            'deleted': 0,
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
    }
    await batch.commit(noResult: true);

    final smartProfile = res['smart_profile'];
    if (smartProfile is Map && onSmartProfileReceived != null) {
      await onSmartProfileReceived(smartProfile.cast<String, dynamic>());
    }
  } catch (_) {}
}

