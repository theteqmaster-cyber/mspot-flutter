import 'dart:math';

/// Canonical 8 baseline categories enforced across MSpot DB & Mobile UI.
class MSpotCategories {
  static const List<String> all = [
    'pop',
    'hiphop',
    'trap',
    'gospel',
    'amapiano',
    'country',
    'traditional zimbabwe',
    'other',
  ];

  static String label(String cat) {
    switch (cat.toLowerCase().trim()) {
      case 'pop':
        return 'Pop';
      case 'hiphop':
        return 'Hip-Hop';
      case 'trap':
        return 'Trap';
      case 'gospel':
        return 'Gospel';
      case 'amapiano':
        return 'Amapiano';
      case 'country':
        return 'Country';
      case 'traditional zimbabwe':
        return 'Trad. Zim';
      default:
        return 'Other';
    }
  }
}

/// Lightweight contract implemented by TrackItem so Top 10 engine stays cleanly testable & decoupled.
abstract class Top10TrackData {
  String get id;
  int get playCount;
  int get isFavorite;
  String get category;
  String? get lastPlayedAt;
}

class Top10Shelf<T extends Top10TrackData> {
  final String id;
  final String title;
  final String subtitle;
  final String? categoryFilter;
  final List<T> tracks;
  final int totalMatching;

  const Top10Shelf({
    required this.id,
    required this.title,
    required this.subtitle,
    this.categoryFilter,
    required this.tracks,
    required this.totalMatching,
  });
}

/// Maximum songs surfaced per algorithmic discovery shelf (expanded from 10 -> 60).
const int kTopShelfLimit = 60;

/// Builds the 8 dynamic Top 60 algorithmic shelves from an ALREADY-FILTERED pool
/// (strictly obeying All / Offline / Cached / Pinned so unplayable songs never leak into Offline mode).
List<Top10Shelf<T>> buildTop10Shelves<T extends Top10TrackData>({
  required List<T> pool,
  required int rotationSeed,
  int limit = kTopShelfLimit,
}) {
  if (pool.isEmpty) return const [];

  final int shelfCap = limit < 10 ? 10 : limit;
  final rng = Random(rotationSeed);

  List<T> shuffledCopy(List<T> src, int salt) {
    final copy = List<T>.from(src);
    copy.shuffle(Random(rotationSeed ^ salt));
    return copy;
  }

  // Weighted genre Top-60: mixes top played/favorited anchors (35%) with fresh randomized rotation (65%)
  // so shelves never feel static while still surfacing both genre leaders and buried gems.
  List<T> buildGenreTopShelf(List<T> genrePool, int salt) {
    if (genrePool.length <= shelfCap) {
      return shuffledCopy(genrePool, salt);
    }
    final ranked = List<T>.from(genrePool)
      ..sort((a, b) {
        final pCmp = b.playCount.compareTo(a.playCount);
        if (pCmp != 0) return pCmp;
        return b.isFavorite.compareTo(a.isFavorite);
      });

    final int anchorCount = max(5, (shelfCap * 0.35).round());
    final int anchorWindow = min(ranked.length, anchorCount * 2);
    final anchorPool = shuffledCopy(ranked.take(anchorWindow).toList(), salt + 1);
    final chosen = <T>[];
    final chosenIds = <String>{};
    for (final t in anchorPool.take(anchorCount)) {
      if (chosenIds.add(t.id)) chosen.add(t);
    }

    // Fill remaining slots with fresh underplayed/random tracks from the same genre
    final rest = shuffledCopy(
      ranked.where((t) => !chosenIds.contains(t.id)).toList(),
      salt + 2,
    );
    for (final t in rest) {
      if (chosen.length >= shelfCap) break;
      if (chosenIds.add(t.id)) chosen.add(t);
    }
    chosen.shuffle(Random(rotationSeed ^ (salt + 3)));
    return chosen;
  }

  // 1. Top Played — top 60 by playback record (ties broken with seeded shuffle)
  final byPlays = shuffledCopy(pool, 101)
    ..sort((a, b) {
      final p = b.playCount.compareTo(a.playCount);
      if (p != 0) return p;
      final f = b.isFavorite.compareTo(a.isFavorite);
      if (f != 0) return f;
      return (b.lastPlayedAt ?? '').compareTo(a.lastPlayedAt ?? '');
    });
  final playedTracks = byPlays.where((t) => t.playCount > 0).toList();
  final topPlayedList = (playedTracks.length >= 12 ? playedTracks : byPlays).take(shelfCap).toList();

  // 2. Least Played — 60 songs from the bottom of playback records (randomized so buried gems surface!)
  final sortedAsc = shuffledCopy(pool, 202)
    ..sort((a, b) => a.playCount.compareTo(b.playCount));
  final minPlays = sortedAsc.first.playCount;
  final bottomTier = sortedAsc.where((t) => t.playCount <= minPlays + 1).toList();
  final leastPlayedPool = bottomTier.length >= shelfCap
      ? shuffledCopy(bottomTier, 203)
      : sortedAsc;
  final leastPlayedList = leastPlayedPool.take(shelfCap).toList();

  // 3. Top Category — flagship + buried picks round-robined evenly across all 8 baseline categories (up to 60)
  final byCat = <String, List<T>>{};
  for (final c in MSpotCategories.all) {
    byCat[c] = [];
  }
  for (final t in pool) {
    final c = t.category.toLowerCase().trim();
    if (byCat.containsKey(c)) {
      byCat[c]!.add(t);
    } else {
      byCat['other']!.add(t);
    }
  }
  final catOrder = List<String>.from(MSpotCategories.all)..shuffle(Random(rotationSeed ^ 303));
  final rankedByCat = <String, List<T>>{};
  for (final c in catOrder) {
    final cList = byCat[c]!;
    if (cList.isEmpty) {
      rankedByCat[c] = const [];
      continue;
    }
    final ranked = shuffledCopy(cList, 310 + c.hashCode)
      ..sort((a, b) {
        final p = b.playCount.compareTo(a.playCount);
        if (p != 0) return p;
        return b.isFavorite.compareTo(a.isFavorite);
      });
    // Slightly shuffle top tier + rest so repeated refreshes reveal fresh songs per genre
    final headLen = min(12, ranked.length);
    final head = shuffledCopy(ranked.take(headLen).toList(), 320 + c.hashCode);
    final tail = shuffledCopy(ranked.skip(headLen).toList(), 330 + c.hashCode);
    rankedByCat[c] = [...head, ...tail];
  }
  final topCategoryList = <T>[];
  final topCatIds = <String>{};
  final catCursors = <String, int>{for (final c in catOrder) c: 0};
  bool addedAny = true;
  while (topCategoryList.length < shelfCap && addedAny) {
    addedAny = false;
    for (final c in catOrder) {
      if (topCategoryList.length >= shelfCap) break;
      final list = rankedByCat[c]!;
      var idx = catCursors[c]!;
      while (idx < list.length) {
        final pick = list[idx++];
        if (topCatIds.add(pick.id)) {
          topCategoryList.add(pick);
          addedAny = true;
          break;
        }
      }
      catCursors[c] = idx;
    }
  }

  // 4..7 Genre-specific Top 60s
  final popPool = byCat['pop']!;
  final hiphopPool = byCat['hiphop']!;
  final gospelPool = byCat['gospel']!;
  final amapianoPool = byCat['amapiano']!;

  final topPop = buildGenreTopShelf(popPool, 404);
  final topHiphop = buildGenreTopShelf(hiphopPool, 505);
  final topGospel = buildGenreTopShelf(gospelPool, 606);
  final topAmapiano = buildGenreTopShelf(amapianoPool, 707);

  // 8. Top Random — unpredictable 60 tracks skewed toward fresh variety (avoiding top 20 most played)
  final top20PlayedIds = topPlayedList.take(20).map((t) => t.id).toSet();
  final freshCandidates = pool.where((t) => !top20PlayedIds.contains(t.id)).toList();
  final randomSource = freshCandidates.length >= shelfCap ? freshCandidates : pool;
  final topRandom = shuffledCopy(randomSource, 808).take(shelfCap).toList();

  final shelves = <Top10Shelf<T>>[
    Top10Shelf<T>(
      id: 'top_played',
      title: 'Top Played',
      subtitle: 'Most played on record',
      tracks: topPlayedList,
      totalMatching: playedTracks.isNotEmpty ? playedTracks.length : pool.length,
    ),
    Top10Shelf<T>(
      id: 'least_played',
      title: 'Least Played',
      subtitle: 'Buried gems to rediscover',
      tracks: leastPlayedList,
      totalMatching: bottomTier.length,
    ),
    Top10Shelf<T>(
      id: 'top_category',
      title: 'Top Category',
      subtitle: 'Best picks across all 8 genres',
      tracks: topCategoryList,
      totalMatching: pool.length,
    ),
    Top10Shelf<T>(
      id: 'top_pop',
      title: 'Top Pop',
      subtitle: 'Pop anthems & fresh picks',
      categoryFilter: 'pop',
      tracks: topPop,
      totalMatching: popPool.length,
    ),
    Top10Shelf<T>(
      id: 'top_hiphop',
      title: 'Top Hip-Hop',
      subtitle: 'Bars, classics & rotation',
      categoryFilter: 'hiphop',
      tracks: topHiphop,
      totalMatching: hiphopPool.length,
    ),
    Top10Shelf<T>(
      id: 'top_gospel',
      title: 'Top Gospel',
      subtitle: 'Praise, worship & inspiration',
      categoryFilter: 'gospel',
      tracks: topGospel,
      totalMatching: gospelPool.length,
    ),
    Top10Shelf<T>(
      id: 'top_amapiano',
      title: 'Top Amapiano',
      subtitle: 'Log drums & grooves',
      categoryFilter: 'amapiano',
      tracks: topAmapiano,
      totalMatching: amapianoPool.length,
    ),
    Top10Shelf<T>(
      id: 'top_random',
      title: 'Top Random',
      subtitle: 'Unpredictable discovery mix',
      tracks: topRandom,
      totalMatching: pool.length,
    ),
  ].where((s) => s.tracks.isNotEmpty).toList();

  // Randomize display order of shelves on every session / refresh so it never feels static or obvious!
  shelves.shuffle(rng);
  return shelves;
}

