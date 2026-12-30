import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';

import 'playback_queue_controller.dart';
import 'qlinker_engine.dart';
import 'qlinker_screen.dart';
import 'qr_scan_screen.dart';
import 'review_screen.dart';
import 'review_service.dart';
import 'top10_engine.dart';

const String kMSpotAppVersion = '1.5.0';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.light,
      systemNavigationBarColor: Color(0xFF07090F),
      systemNavigationBarIconBrightness: Brightness.light,
    ),
  );
  runApp(const MSpotNativeApp());
}

class MSpotNativeApp extends StatelessWidget {
  const MSpotNativeApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'MSpot',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: Brightness.dark,
        scaffoldBackgroundColor: const Color(0xFF07090F),
        primaryColor: const Color(0xFFA855F7),
        colorScheme: const ColorScheme.dark(
          primary: Color(0xFFA855F7),
          secondary: Color(0xFFEC4899),
          surface: Color(0xFF111522),
        ),
        useMaterial3: true,
      ),
      home: const MSpotHomeScreen(),
    );
  }
}

/// Model representing a single track in local SQLite & memory
class TrackItem implements Top10TrackData, QLinkerTrackData, PlaybackTrackData {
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
  int duration;
  final String ext;
  final String source;
  @override
  final String category;
  @override
  int isFavorite;
  @override
  int playCount;
  @override
  String? lastPlayedAt;
  String updatedAt;

  /// 0 = not cached, 1 = smart rolling cache, 2 = permanent pinned download
  int localStatus;
  String? localPath;
  String? artPath;
  int fileSize;

  TrackItem({
    required this.id,
    required this.filename,
    required this.title,
    required this.artist,
    required this.album,
    required this.duration,
    required this.ext,
    required this.source,
    this.category = 'other',
    required this.isFavorite,
    required this.playCount,
    this.lastPlayedAt,
    required this.updatedAt,
    this.localStatus = 0,
    this.localPath,
    this.artPath,
    this.fileSize = 0,
  });

  @override
  bool get isAvailableOffline =>
      localStatus > 0 && localPath != null && localPath!.isNotEmpty;

  @override
  bool get isPinnedDownload => localStatus == 2;
  @override
  bool get isSmartCached => localStatus == 1;

  factory TrackItem.fromServerJson(Map<String, dynamic> j) {
    final cleanExt = (j['ext'] ?? 'mp3')
        .toString()
        .replaceAll('.', '')
        .trim()
        .toLowerCase();
    final rawCat = (j['category'] ?? 'other').toString().trim().toLowerCase();
    return TrackItem(
      id: (j['id'] ?? '').toString(),
      filename: (j['filename'] ?? '').toString(),
      title: (j['title'] ?? 'Unknown Title').toString(),
      artist: (j['artist'] ?? 'Local Music').toString(),
      album: (j['album'] ?? '').toString(),
      duration: int.tryParse((j['duration'] ?? 0).toString()) ?? 0,
      ext: cleanExt.isNotEmpty ? cleanExt : 'mp3',
      source: (j['source'] ?? 'music').toString(),
      category: rawCat.isNotEmpty ? rawCat : 'other',
      isFavorite: int.tryParse((j['is_favorite'] ?? 0).toString()) ?? 0,
      playCount: int.tryParse((j['play_count'] ?? 0).toString()) ?? 0,
      lastPlayedAt: j['last_played_at']?.toString(),
      updatedAt: (j['updated_at'] ?? '').toString(),
    );
  }

  factory TrackItem.fromSqlite(Map<String, dynamic> row) {
    final cleanExt = (row['ext'] ?? 'mp3')
        .toString()
        .replaceAll('.', '')
        .trim()
        .toLowerCase();
    final rawCat = (row['category'] ?? 'other').toString().trim().toLowerCase();
    return TrackItem(
      id: (row['id'] ?? '').toString(),
      filename: (row['filename'] ?? '').toString(),
      title: (row['title'] ?? 'Unknown Title').toString(),
      artist: (row['artist'] ?? 'Local Music').toString(),
      album: (row['album'] ?? '').toString(),
      duration: (row['duration'] as int?) ?? 0,
      ext: cleanExt.isNotEmpty ? cleanExt : 'mp3',
      source: (row['source'] ?? 'music').toString(),
      category: rawCat.isNotEmpty ? rawCat : 'other',
      isFavorite: (row['is_favorite'] as int?) ?? 0,
      playCount: (row['play_count'] as int?) ?? 0,
      lastPlayedAt: row['last_played_at'] as String?,
      updatedAt: (row['updated_at'] ?? '').toString(),
      localStatus: (row['local_status'] as int?) ?? 0,
      localPath: row['local_path'] as String?,
      artPath: row['art_path'] as String?,
      fileSize: (row['file_size'] as int?) ?? 0,
    );
  }

  Map<String, dynamic> toSqliteMap() {
    return {
      'id': id,
      'filename': filename,
      'title': title,
      'artist': artist,
      'album': album,
      'duration': duration,
      'ext': ext,
      'source': source,
      'category': category,
      'is_favorite': isFavorite,
      'play_count': playCount,
      'last_played_at': lastPlayedAt,
      'updated_at': updatedAt,
      'local_status': localStatus,
      'local_path': localPath,
      'art_path': artPath,
      'file_size': fileSize,
    };
  }
}

class MSpotHomeScreen extends StatefulWidget {
  const MSpotHomeScreen({super.key});

  @override
  State<MSpotHomeScreen> createState() => _MSpotHomeScreenState();
}

class _MSpotHomeScreenState extends State<MSpotHomeScreen>
    with WidgetsBindingObserver {
  static const MethodChannel _audioChannel =
      MethodChannel('com.mphatic.mspot/audio');

  Database? _db;
  late String _audioCacheDir;
  late String _pinnedDir;
  late String _artCacheDir;

  // Gateway & Pairing State (Offline/LAN-First + Visible Cloud Fallback)
  static const String _cloudTunnelOrigin = 'https://notak.mphathisi.com';
  static const int _localSanitizerVersion = 3;
  String _gatewayIp = '192.168.0.10';
  String _wifiSsid = '';
  String _deviceToken = '';
  String _deviceId = '';
  bool _gatewayOnline = false;
  bool _isCloudFallback = false;
  bool _isPaired = false;
  bool _isDiscovering = false;
  bool _isSyncing = false;
  String _statusMessage = 'Scanning local Wi-Fi...';
  int _consecutivePlayErrors = 0;
  List<String> _recentHosts = [];

  String _originFor(String hostOrOrigin) {
    final h = hostOrOrigin.trim().replaceAll(RegExp(r'/+$'), '');
    if (h.startsWith('http://') || h.startsWith('https://')) {
      return h;
    }
    return 'http://$h';
  }

  // Library & Top 10 Discovery State
  List<TrackItem> _allTracks = [];
  List<TrackItem> _scopedTracks = [];
  List<TrackItem> _filteredTracks = [];
  List<Top10Shelf<TrackItem>> _top10Shelves = [];
  int _shelfRotationSeed = DateTime.now().millisecondsSinceEpoch;
  final Map<String, TrackItem> _trackMap = {};
  String _activeFilter = 'all'; // all, offline, cached, pinned
  String _searchQuery = '';
  final TextEditingController _searchCtrl = TextEditingController();

  // Playback & Okum Engine Queue State ("The Music Never Stops")
  final PlaybackQueueController<TrackItem> _playback =
      PlaybackQueueController<TrackItem>(shuffleMode: true);
  TrackItem? _currentTrack;
  bool _isPlaying = false;
  int _positionMs = 0;
  int _durationMs = 0;
  int _swipeTransitionDir = 0; // -1 = slide next, +1 = slide prev, 0 = neutral

  List<TrackItem> get _upNextQueue => _playback.manualQueue;
  bool get _shuffleMode => _playback.shuffleMode;
  bool get _smartFlowMode => _playback.smartFlowMode;
  int get _repeatMode => _playback.repeatMode;

  // Offline QLinker Bot & Live Now-Playing Bridge
  MSpotQLinkerEngine<TrackItem>? _qlinkerEngine;
  bool _isSyncingQLinker = false;
  bool _isSyncingReviews = false;
  final ValueNotifier<QLinkerNowPlayingSnapshot> _nowPlayingNotifier =
      ValueNotifier(const QLinkerNowPlayingSnapshot());
  final ValueNotifier<int> _nowPlayingUiTick = ValueNotifier<int>(0);
  final Set<String> _artPrefetchInFlight = {};
  Map<String, dynamic> _smartRecommenderProfile = {};

  final Random _rng = Random();

  // Smart Rolling Cache & Download Queue State
  int _maxSmartCacheTracks = 500;
  final Set<String> _activeDownloads = {};
  int _cachedCount = 0;
  int _pinnedCount = 0;
  int _totalOfflineBytes = 0;

  Timer? _radarTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _setupMethodChannelListener();
    _initializeEngine();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _radarTimer?.cancel();
    _searchCtrl.dispose();
    _nowPlayingNotifier.dispose();
    _nowPlayingUiTick.dispose();
    super.dispose();
  }

  void _bumpNowPlayingUi() {
    _nowPlayingUiTick.value++;
  }

  String _livePlaybackModeLabel() {
    final cat = _playback.activeCategoryScope;
    final catLabel = cat != null ? MSpotCategories.label(cat) : null;
    if (_smartFlowMode) {
      return catLabel != null ? '$catLabel • Smart Flow' : 'Smart Flow ON';
    }
    if (_shuffleMode) {
      return catLabel != null ? '$catLabel Shuffle' : 'Shuffle ON';
    }
    return catLabel != null ? '$catLabel Queue' : 'Sequential';
  }

  void _publishNowPlayingSnapshot() {
    final t = _currentTrack;
    _nowPlayingNotifier.value = QLinkerNowPlayingSnapshot(
      trackId: t?.id,
      title: t?.title ?? '',
      artist: t?.artist ?? '',
      isPlaying: _isPlaying,
      isOfflineReady: t?.isAvailableOffline ?? false,
      modeLabel: _livePlaybackModeLabel(),
    );
    _bumpNowPlayingUi();
  }

  Future<void> _persistPlaybackState() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        'mspot_playback_state_v1',
        jsonEncode(_playback.exportState()),
      );
      await prefs.setBool('mspot_shuffle', _playback.shuffleMode);
      await prefs.setBool('mspot_smart_flow', _playback.smartFlowMode);
      await prefs.setInt('mspot_repeat', _playback.repeatMode);
      if (_currentTrack != null) {
        await prefs.setString('mspot_last_track_id', _currentTrack!.id);
      }
    } catch (_) {}
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      unawaited(_persistPlaybackState());
    } else if (state == AppLifecycleState.resumed) {
      _discoverGatewayAndSync(silent: true);
    }
  }

  void _setupMethodChannelListener() {
    _audioChannel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'onStateChanged':
          final map = Map<String, dynamic>.from(call.arguments as Map);
          final playing = map['isPlaying'] == true;
          final pos = (map['positionMs'] as num?)?.toInt() ?? 0;
          final dur = (map['durationMs'] as num?)?.toInt() ?? 0;
          if (playing) {
            _consecutivePlayErrors = 0;
          }
          if (mounted) {
            setState(() {
              _isPlaying = playing;
              _positionMs = pos;
              if (dur > 0) {
                _durationMs = dur;
                if (_currentTrack != null && _currentTrack!.duration == 0) {
                  _currentTrack!.duration = (dur / 1000).round();
                }
              }
            });
            _publishNowPlayingSnapshot();
          }
          break;
        case 'onTrackCompleted':
          _consecutivePlayErrors = 0;
          _handleTrackEnded();
          break;
        case 'onRemoteCommand':
          final map = Map<String, dynamic>.from(call.arguments as Map);
          final cmd = (map['command'] ?? '').toString();
          if (cmd == 'next') {
            _playNextTrack(fromUser: true);
          } else if (cmd == 'prev') {
            _playPreviousTrack();
          } else if (cmd == 'toggle') {
            _togglePlayPause();
          }
          break;
        case 'onError':
          final errMap = call.arguments is Map
              ? Map<String, dynamic>.from(call.arguments as Map)
              : const <String, dynamic>{};
          _handlePlaybackFailure(errMap['message']?.toString());
          break;
      }
    });
  }

  Future<void> _initializeEngine() async {
    final prefs = await SharedPreferences.getInstance();
    _gatewayIp = prefs.getString('mspot_last_ip') ?? '192.168.0.10';
    _deviceToken = prefs.getString('mspot_device_token') ?? '';
    _deviceId = prefs.getString('mspot_device_id') ?? '';
    final savedLimit = prefs.getInt('mspot_max_smart_cache');
    final bumped500 = prefs.getBool('mspot_cache_500_migrated') ?? false;
    if (savedLimit == null || (!bumped500 && savedLimit == 250)) {
      _maxSmartCacheTracks = 500;
      await prefs.setInt('mspot_max_smart_cache', 500);
      await prefs.setBool('mspot_cache_500_migrated', true);
    } else {
      _maxSmartCacheTracks = savedLimit;
    }
    final savedShuffle = prefs.getBool('mspot_shuffle') ?? true;
    final savedSmartFlow = prefs.getBool('mspot_smart_flow') ?? false;
    final savedRepeat = prefs.getInt('mspot_repeat') ?? 0;
    if (savedSmartFlow) {
      _playback.setSmartFlowMode(true);
    } else {
      _playback.setShuffleMode(savedShuffle);
    }
    _playback.repeatMode = savedRepeat.clamp(0, 2);
    _recentHosts = List<String>.from(prefs.getStringList('mspot_recent_hosts') ?? const []);
    final savedSmartProfile = prefs.getString('mspot_smart_profile_json');
    if (savedSmartProfile != null && savedSmartProfile.isNotEmpty) {
      try {
        final decoded = jsonDecode(savedSmartProfile);
        if (decoded is Map) {
          _smartRecommenderProfile = decoded.cast<String, dynamic>();
        }
      } catch (_) {}
    }

    if (_deviceId.isEmpty) {
      _deviceId =
          'a17_${DateTime.now().millisecondsSinceEpoch.toRadixString(16)}_${_rng.nextInt(99999)}';
      await prefs.setString('mspot_device_id', _deviceId);
    }
    _isPaired = _deviceToken.length >= 32;

    final appDir = await getApplicationDocumentsDirectory();
    _audioCacheDir = p.join(appDir.path, 'smart_cache');
    _pinnedDir = p.join(appDir.path, 'pinned_downloads');
    _artCacheDir = p.join(appDir.path, 'art_cache');
    await Directory(_audioCacheDir).create(recursive: true);
    await Directory(_pinnedDir).create(recursive: true);
    await Directory(_artCacheDir).create(recursive: true);

    await _initLocalSqlite(appDir.path);
    _qlinkerEngine = MSpotQLinkerEngine<TrackItem>(
      db: _db,
      getTracks: () => _allTracks,
      isGatewayOnline: () => _gatewayOnline && _isPaired,
      deviceName: 'Galaxy A17',
      onSyncRequested: () => unawaited(_syncQLinkerData()),
      getCurrentTrack: () => _currentTrack,
      getSmartProfile: () => _smartRecommenderProfile,
    );
    await _loadTracksFromSqlite();
    unawaited(_qlinkerEngine!.refreshSmartFlowTelemetry(force: true));

    // Restore persistent Up Next queue, play history, Smart Flow, Shuffle & Category scope
    final savedPlaybackJson = prefs.getString('mspot_playback_state_v1');
    if (savedPlaybackJson != null && savedPlaybackJson.isNotEmpty) {
      try {
        final decoded = jsonDecode(savedPlaybackJson);
        if (decoded is Map) {
          _playback.restoreState(decoded.cast<String, dynamic>(), _trackMap);
        }
      } catch (_) {}
    }

    // Restore last played track into mini-player & warm upcoming cover art
    final lastTrackId = prefs.getString('mspot_last_track_id');
    if (lastTrackId != null && _trackMap.containsKey(lastTrackId)) {
      setState(() {
        _currentTrack = _trackMap[lastTrackId];
      });
      _publishNowPlayingSnapshot();
      unawaited(_ensureTrackArtCached(_currentTrack!));
      _warmUpcomingArtAndAudio();
    }

    // Start local Wi-Fi discovery radar immediately
    await _discoverGatewayAndSync(silent: false);

    // Background radar pulse every 12 seconds to detect IP changes or Wi-Fi reconnection
    _radarTimer = Timer.periodic(const Duration(seconds: 12), (_) {
      _discoverGatewayAndSync(silent: true);
    });
  }

  Future<void> _initLocalSqlite(String baseDir) async {
    final dbPath = p.join(baseDir, 'mspot_offline_v1.db');
    _db = await openDatabase(
      dbPath,
      version: 4,
      onCreate: (db, version) async {
        await db.execute('''
          CREATE TABLE tracks (
            id TEXT PRIMARY KEY,
            filename TEXT NOT NULL,
            title TEXT NOT NULL,
            artist TEXT NOT NULL,
            album TEXT DEFAULT '',
            duration INTEGER DEFAULT 0,
            ext TEXT DEFAULT 'mp3',
            source TEXT DEFAULT 'music',
            category TEXT DEFAULT 'other',
            is_favorite INTEGER DEFAULT 0,
            play_count INTEGER DEFAULT 0,
            last_played_at TEXT,
            updated_at TEXT NOT NULL,
            local_status INTEGER DEFAULT 0,
            local_path TEXT,
            art_path TEXT,
            file_size INTEGER DEFAULT 0,
            cached_at INTEGER DEFAULT 0
          )
        ''');
        await db.execute('''
          CREATE TABLE pending_events (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            type TEXT NOT NULL,
            track_id TEXT NOT NULL,
            val INTEGER DEFAULT 0,
            created_at TEXT NOT NULL
          )
        ''');
        await ensureQLinkerSqliteTables(db);
        await ensureReviewSqliteTable(db);
      },
      onUpgrade: (db, oldVersion, newVersion) async {
        if (oldVersion < 2) {
          try {
            await db.execute("ALTER TABLE tracks ADD COLUMN category TEXT DEFAULT 'other'");
          } catch (_) {}
        }
        if (oldVersion < 3) {
          await ensureQLinkerSqliteTables(db);
        }
        if (oldVersion < 4) {
          await ensureReviewSqliteTable(db);
        }
      },
    );
    if (_db != null) {
      await ensureQLinkerSqliteTables(_db!);
      await ensureReviewSqliteTable(_db!);
    }
  }

  Future<void> _handlePlaybackFailure([String? errorMessage]) async {
    final failed = _currentTrack;
    final failedWasOnline = failed != null && !failed.isAvailableOffline;
    if (failed != null &&
        failed.localPath != null &&
        failed.localPath!.isNotEmpty) {
      try {
        final f = File(failed.localPath!);
        if (!f.existsSync() || f.lengthSync() < 4096) {
          await _removeOfflineCopy(failed);
        }
      } catch (_) {}
    }

    _consecutivePlayErrors += 1;
    if (_consecutivePlayErrors == 1 && failedWasOnline) {
      // Re-check gateway LAN routing in case laptop IP/network switched
      unawaited(_discoverGatewayAndSync(silent: true));
    }

    final hasOfflineTracks = _allTracks.any((t) => t.isAvailableOffline);
    // "The Music Never Stops": if online streaming fails twice, seamlessly switch to offline cached tracks
    // instead of letting playback die in silence.
    final fallbackToOffline =
        !_gatewayOnline || (failedWasOnline && _consecutivePlayErrors >= 2 && hasOfflineTracks);

    if (_consecutivePlayErrors <= 4) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              fallbackToOffline && failedWasOnline
                  ? 'Wi-Fi stream busy — switching seamlessly to Offline Ready music'
                  : (failed != null
                      ? 'Skipped unavailable track: ${failed.title}'
                      : 'Skipped unavailable track'),
            ),
            duration: const Duration(seconds: 2),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
      _playNextTrack(fromUser: false, preferOfflineOnly: fallbackToOffline);
    } else if (hasOfflineTracks && !fallbackToOffline) {
      _consecutivePlayErrors = 0;
      _playNextTrack(fromUser: false, preferOfflineOnly: true);
    } else {
      _consecutivePlayErrors = 0;
      if (mounted) {
        setState(() {
          _isPlaying = false;
        });
        _publishNowPlayingSnapshot();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              errorMessage != null && errorMessage.isNotEmpty
                  ? 'Playback paused ($errorMessage). Re-scan Wi-Fi or pick an Offline Ready song.'
                  : 'Multiple tracks could not play. Re-scan Wi-Fi or pick an Offline Ready song.',
            ),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    }
  }

  Future<void> _loadTracksFromSqlite() async {
    final db = _db;
    if (db == null) return;
    final rows = await db.query(
      'tracks',
      orderBy: 'play_count DESC, title COLLATE NOCASE ASC',
    );
    final loaded = <TrackItem>[];
    _trackMap.clear();
    int cached = 0;
    int pinned = 0;
    int bytes = 0;

    for (final r in rows) {
      final item = TrackItem.fromSqlite(r);
      if (item.localPath != null && item.localPath!.isNotEmpty) {
        final f = File(item.localPath!);
        if (!f.existsSync() || f.lengthSync() < 4096) {
          item.localStatus = 0;
          item.localPath = null;
          item.fileSize = 0;
        } else {
          if (item.fileSize <= 0) {
            item.fileSize = f.lengthSync();
          }
          bytes += item.fileSize;
          if (item.localStatus == 2) {
            pinned++;
          } else if (item.localStatus == 1) {
            cached++;
          }
        }
      }
      loaded.add(item);
      _trackMap[item.id] = item;
    }

    if (mounted) {
      setState(() {
        _allTracks = loaded;
        _cachedCount = cached;
        _pinnedCount = pinned;
        _totalOfflineBytes = bytes;
        if (_currentTrack != null && _trackMap.containsKey(_currentTrack!.id)) {
          _currentTrack = _trackMap[_currentTrack!.id];
        }
        _playback.rebindTracks(_trackMap);
        _applyFilters();
      });
      _publishNowPlayingSnapshot();
    }
  }

  void _applyFilters({bool rebuildShelves = true}) {
    final q = _searchQuery.trim().toLowerCase();
    Iterable<TrackItem> scoped = _allTracks;

    // Strict top-bar availability scoping:
    // Every Top 10 shelf, search result, and Full Library obeys this strictly so
    // uncached songs NEVER show up when Offline / Cached / Pinned is selected.
    switch (_activeFilter) {
      case 'offline':
        scoped = scoped.where((t) => t.isAvailableOffline);
        break;
      case 'cached':
        scoped = scoped.where((t) => t.isSmartCached && t.isAvailableOffline);
        break;
      case 'pinned':
        scoped = scoped.where((t) => t.isPinnedDownload && t.isAvailableOffline);
        break;
      case 'all':
      default:
        break;
    }

    _scopedTracks = scoped.toList();

    if (rebuildShelves) {
      _top10Shelves = buildTop10Shelves<TrackItem>(
        pool: _scopedTracks,
        rotationSeed: _shelfRotationSeed,
      );
    }

    if (q.isNotEmpty) {
      _filteredTracks = _scopedTracks
          .where((t) =>
              t.title.toLowerCase().contains(q) ||
              t.artist.toLowerCase().contains(q) ||
              t.category.toLowerCase().contains(q) ||
              t.filename.toLowerCase().contains(q))
          .toList();
    } else {
      _filteredTracks = _scopedTracks;
    }
  }

  void _reshuffleShelves() {
    setState(() {
      _shelfRotationSeed = DateTime.now().microsecondsSinceEpoch ^ _rng.nextInt(1 << 20);
      _applyFilters(rebuildShelves: true);
    });
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // 3-LAYER LOCAL WI-FI GATEWAY RADAR (ZERO CLOUD, AUTO IP-CHANGE DISCOVERY)
  // ═══════════════════════════════════════════════════════════════════════════

  Future<Map<String, dynamic>?> _probeBeaconAtHost(
    String hostOrOrigin, {
    Duration timeout = const Duration(milliseconds: 1800),
  }) async {
    try {
      final origin = _originFor(hostOrOrigin);
      final uri = Uri.parse(
        '$origin/mspot/mobile_api.php?action=beacon&token=${Uri.encodeComponent(_deviceToken)}',
      );
      final res = await http.get(uri).timeout(timeout);
      if (res.statusCode == 200) {
        final data = jsonDecode(res.body);
        if (data is Map<String, dynamic> &&
            data['ok'] == true &&
            data['service'] == 'MSPOT_GATEWAY_V1') {
          final cleanHost = hostOrOrigin
              .trim()
              .replaceAll(RegExp(r'^https?://'), '')
              .replaceAll(RegExp(r'/.*$'), '');
          final isDirectIpv4 =
              RegExp(r'^\d{1,3}(\.\d{1,3}){3}(:\d+)?$').hasMatch(cleanHost);
          // CRITICAL: If a direct LAN IP answered our HTTP request, ALWAYS keep THAT exact IP!
          // Never blindly overwrite it with data['lan_ip'] which on dual-NIC laptops
          // (Ethernet + Wi-Fi) may belong to a different unreachable subnet.
          data['_matched_host'] = hostOrOrigin.contains('notak.mphathisi.com')
              ? origin
              : (isDirectIpv4
                  ? cleanHost
                  : ((data['lan_ip'] != null &&
                          data['lan_ip'].toString().isNotEmpty)
                      ? data['lan_ip'].toString()
                      : cleanHost));
          return data;
        }
      }
    } catch (_) {}
    return null;
  }

  Future<String?> _discoverViaUdpBroadcast() async {
    RawDatagramSocket? socket;
    try {
      socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      socket.broadcastEnabled = true;
      final completer = Completer<String?>();

      socket.listen((RawSocketEvent event) {
        if (event == RawSocketEvent.read) {
          final dg = socket?.receive();
          if (dg != null) {
            try {
              final txt = utf8.decode(dg.data);
              final map = jsonDecode(txt);
              if (map is Map && map['service'] == 'MSPOT_GATEWAY_V1') {
                final ip = (map['lan_ip'] ?? dg.address.address).toString();
                if (!completer.isCompleted) {
                  completer.complete(ip);
                }
              }
            } catch (_) {}
          }
        }
      });

      final payload = utf8.encode('MSPOT_DISCOVER_V1');
      try {
        socket.send(payload, InternetAddress('255.255.255.255'), 45454);
      } catch (_) {}

      final localIps = await _getPhoneLocalWifiIps();
      for (final myIp in localIps) {
        final parts = myIp.split('.');
        if (parts.length == 4) {
          final bcast = '${parts[0]}.${parts[1]}.${parts[2]}.255';
          try {
            socket.send(payload, InternetAddress(bcast), 45454);
          } catch (_) {}
        }
      }

      // Also send direct to 192.168.0.255 just in case
      try {
        socket.send(payload, InternetAddress('192.168.0.255'), 45454);
      } catch (_) {}

      return await completer.future.timeout(
        const Duration(milliseconds: 1800),
        onTimeout: () => null,
      );
    } catch (_) {
      return null;
    } finally {
      socket?.close();
    }
  }

  Future<List<String>> _getPhoneLocalWifiIps() async {
    try {
      final res = await _audioChannel.invokeMethod<List<dynamic>>('getLocalLanIps');
      if (res != null && res.isNotEmpty) {
        return res.map((e) => e.toString()).toList();
      }
    } catch (_) {}
    return [];
  }

  Future<void> _discoverGatewayAndSync({
    bool silent = false,
    bool forceRescan = false,
  }) async {
    if (_isDiscovering) return;
    _isDiscovering = true;
    if (!silent && mounted) {
      setState(() {
        _statusMessage = 'Scanning local Wi-Fi for Gateway...';
      });
    }

    try {
      // Check if phone has any local Wi-Fi / Hotspot IPv4 interface active
      final phoneIps = await _getPhoneLocalWifiIps();

      Map<String, dynamic>? foundBeacon;

      // Stage 1: Fast probe of last-known IP, Direct AP, USB Tether, Default & mDNS in parallel
      final savedLocal = (!_gatewayIp.contains('notak.mphathisi.com') && _gatewayIp.isNotEmpty)
          ? _gatewayIp
          : null;
      final stage1Candidates = <String>{
        ?savedLocal,
        ..._recentHosts.where((h) => h.isNotEmpty && !h.contains('notak.mphathisi.com')),
        '10.42.0.1',
        '192.168.42.129',
        '192.168.0.10',
        'mphatic.local',
      }.where((s) => s.isNotEmpty).toList();

      final stage1Results = await Future.wait(
        stage1Candidates.map((h) => _probeBeaconAtHost(h,
            timeout: const Duration(milliseconds: 1800))),
      );
      for (final r in stage1Results) {
        if (r != null) {
          foundBeacon = r;
          break;
        }
      }

      // Stage 2: UDP Broadcast Discovery on port 45454
      if (foundBeacon == null) {
        final udpIp = await _discoverViaUdpBroadcast();
        if (udpIp != null && udpIp.isNotEmpty) {
          foundBeacon = await _probeBeaconAtHost(udpIp,
              timeout: const Duration(milliseconds: 1800));
        }
      }

      // Stage 3: Parallel /24 Subnet Radar Sweep (catches DHCP IP changes even when multicast is blocked)
      if (foundBeacon == null) {
        final prefixes = <String>{};
        for (final myIp in phoneIps) {
          final p = myIp.split('.');
          if (p.length == 4) {
            prefixes.add('${p[0]}.${p[1]}.${p[2]}');
          }
        }
        // Always include default 192.168.0 subnet as guaranteed fallback
        prefixes.add('192.168.0');

        for (final prefix in prefixes) {
          if (foundBeacon != null) break;
          // Prioritize low DHCP range (.2-.45) where routers assign laptops first, then rest of /24
          final priorityHosts = <String>[];
          for (int i = 2; i <= 45; i++) {
            priorityHosts.add('$prefix.$i');
          }
          for (int i = 46; i <= 254; i++) {
            priorityHosts.add('$prefix.$i');
          }

          const batchSize = 24;
          for (int offset = 0;
              offset < priorityHosts.length;
              offset += batchSize) {
            final batch = priorityHosts.skip(offset).take(batchSize).toList();
            final results = await Future.wait(
              batch.map((ip) => _probeBeaconAtHost(
                    ip,
                    timeout: const Duration(milliseconds: 1200),
                  )),
            );
            for (final res in results) {
              if (res != null) {
                foundBeacon = res;
                break;
              }
            }
            if (foundBeacon != null) break;
          }
        }
      }

      // Stage 4 & 5: Authenticated 1 KB LAN Rendezvous -> Visible Cloud Fallback (Pre-paired Only)
      bool usingCloud = false;
      if (foundBeacon == null && _deviceToken.length >= 32) {
        final cloudBeacon = await _probeBeaconAtHost(
          _cloudTunnelOrigin,
          timeout: const Duration(milliseconds: 2600),
        );
        if (cloudBeacon != null) {
          final candidateIps = <String>{};
          final rawLanIps = cloudBeacon['lan_ips'];
          if (rawLanIps is List) {
            for (final ip in rawLanIps) {
              final s = ip.toString().trim();
              if (s.isNotEmpty && !s.startsWith('127.')) candidateIps.add(s);
            }
          }
          final rendezvousIp = (cloudBeacon['lan_ip'] ?? '').toString().trim();
          if (rendezvousIp.isNotEmpty && !rendezvousIp.startsWith('127.')) {
            candidateIps.add(rendezvousIp);
          }

          Map<String, dynamic>? directLocal;
          if (candidateIps.isNotEmpty) {
            final probes = await Future.wait(
              candidateIps.map((ip) => _probeBeaconAtHost(
                    ip,
                    timeout: const Duration(milliseconds: 1600),
                  )),
            );
            for (final p in probes) {
              if (p != null) {
                directLocal = p;
                break;
              }
            }
          }
          if (directLocal != null) {
            foundBeacon = directLocal;
          } else {
            foundBeacon = cloudBeacon;
            usingCloud = true;
          }
        }
      }

      if (foundBeacon != null) {
        final newIp = usingCloud
            ? _cloudTunnelOrigin
            : (foundBeacon['_matched_host'] ??
                    foundBeacon['lan_ip'] ??
                    _gatewayIp)
                .toString();
        final ssid = (foundBeacon['wifi_ssid'] ?? '').toString();
        final tokenValid = foundBeacon['token_valid'] == true;

        if (!usingCloud) {
          final prefs = await SharedPreferences.getInstance();
          await prefs.setString('mspot_last_ip', newIp);
          await _rememberHost(newIp);
        }

        if (mounted) {
          setState(() {
            _gatewayIp = newIp;
            _wifiSsid = ssid;
            _gatewayOnline = true;
            _isCloudFallback = usingCloud;
            _isPaired = tokenValid;
            _statusMessage = usingCloud
                ? 'CLOUD FALLBACK • notak.mphathisi.com (Auto-cache paused)'
                : (ssid.isNotEmpty
                    ? 'Connected • $ssid ($newIp)'
                    : 'Connected • $newIp');
          });
        }

        if (!tokenValid) {
          if (!silent && mounted && !usingCloud) {
            _showOneTimePairingModal();
          }
        } else {
          await _flushPendingOfflineEvents();
          unawaited(_syncQLinkerData());
          final serverCount = (foundBeacon['track_count'] as num?)?.toInt();
          final serverSanitizer =
              (foundBeacon['sanitizer_version'] as num?)?.toInt() ?? 0;
          final needsReconcile = forceRescan ||
              (serverCount != null && _allTracks.length != serverCount) ||
              (serverSanitizer >= _localSanitizerVersion &&
                  _allTracks.length > (serverCount ?? _allTracks.length));
          await _syncCatalogFromGateway(
            forceRescan: forceRescan,
            forceFullReconcile: needsReconcile,
          );
        }
      } else {
        if (mounted) {
          setState(() {
            _gatewayOnline = false;
            _isCloudFallback = false;
            _statusMessage =
                'Offline Mode • ${_cachedCount + _pinnedCount} songs ready on phone';
          });
        }
      }
    } finally {
      _isDiscovering = false;
    }
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // ONE-TIME PASSWORD PAIRING & BI-DIRECTIONAL CATALOG SYNC
  // ═══════════════════════════════════════════════════════════════════════════

  Future<void> _rememberHost(String host) async {
    final clean = host
        .trim()
        .replaceAll(RegExp(r'^https?://'), '')
        .replaceAll(RegExp(r'/.*$'), '');
    if (clean.isEmpty ||
        clean.contains('notak.mphathisi.com') ||
        clean.startsWith('127.')) {
      return;
    }
    _recentHosts = [clean, ..._recentHosts.where((h) => h != clean)].take(6).toList();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList('mspot_recent_hosts', _recentHosts);
    } catch (_) {}
  }

  static Map<String, String>? _parsePairInput(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;

    if (trimmed.contains('://')) {
      final uri = Uri.tryParse(trimmed);
      if (uri != null) {
        final scheme = uri.scheme.toLowerCase();
        if (scheme == 'mspot' ||
            scheme == 'gateway' ||
            scheme == 'mflix' ||
            scheme == 'mshare' ||
            scheme == 'mread' ||
            scheme == 'mboard') {
          final host = (uri.queryParameters['h'] ?? uri.queryParameters['host'] ?? '').trim();
          if (host.isEmpty) return null;
          final hp = (uri.queryParameters['hp'] ?? '').trim();
          final ticket = (uri.queryParameters['q'] ?? uri.queryParameters['ticket'] ?? '').trim();
          final hostWithPort =
              (hp.isNotEmpty && hp != '80' && !host.contains(':')) ? '$host:$hp' : host;
          return {'host': hostWithPort, 'ticket': ticket};
        }
        if ((scheme == 'http' || scheme == 'https') && uri.host.isNotEmpty) {
          final hostWithPort = (uri.hasPort && uri.port != 80 && uri.port != 443)
              ? '${uri.host}:${uri.port}'
              : uri.host;
          return {
            'host': scheme == 'https' ? 'https://$hostWithPort' : hostWithPort,
            'ticket': (uri.queryParameters['q'] ?? uri.queryParameters['ticket'] ?? '').trim(),
          };
        }
      }
    }

    final bare = trimmed.split('/').first.trim();
    final validHost = RegExp(r'^[a-zA-Z0-9._-]+(:\d{1,5})?$');
    if (validHost.hasMatch(bare) && bare.contains('.')) {
      return {'host': bare, 'ticket': ''};
    }
    return null;
  }

  Future<Map<String, dynamic>> _pairFromQr(String raw) async {
    final parsed = _parsePairInput(raw);
    if (parsed == null) {
      return {'ok': false, 'error': 'Unrecognized QR code or Gateway IP'};
    }
    final host = parsed['host']!;
    final ticket = parsed['ticket'] ?? '';
    final origin = _originFor(host);

    if (ticket.isNotEmpty) {
      try {
        final uri = Uri.parse('$origin/mspot/mobile_api.php?action=qr_pair');
        final res = await http
            .post(
              uri,
              headers: {'Content-Type': 'application/json'},
              body: jsonEncode({
                'ticket': ticket,
                'device_id': _deviceId,
                'device_name': 'Galaxy A17',
                'device_model': 'SM-A17',
              }),
            )
            .timeout(const Duration(seconds: 6));

        final data = jsonDecode(res.body);
        if (res.statusCode == 200 &&
            data is Map<String, dynamic> &&
            data['ok'] == true) {
          final token = (data['device_token'] ?? '').toString();
          final lanIp = (data['lan_ip'] ?? '').toString().trim();
          final resolvedIp =
              (lanIp.isNotEmpty && !lanIp.startsWith('127.')) ? lanIp : host;
          final ssid = (data['wifi_ssid'] ?? '').toString();

          final prefs = await SharedPreferences.getInstance();
          if (token.isNotEmpty) {
            await prefs.setString('mspot_device_token', token);
          }
          await prefs.setString('mspot_last_ip', resolvedIp);
          await _rememberHost(resolvedIp);

          if (mounted) {
            setState(() {
              if (token.isNotEmpty) _deviceToken = token;
              _gatewayIp = resolvedIp;
              _wifiSsid = ssid;
              _isPaired = _deviceToken.length >= 32;
              _gatewayOnline = true;
              _isCloudFallback = false;
              _statusMessage = ssid.isNotEmpty
                  ? 'Connected • $ssid ($resolvedIp)'
                  : 'Connected • $resolvedIp';
            });
          }

          await _flushPendingOfflineEvents();
          unawaited(_syncQLinkerData());
          await _syncCatalogFromGateway();
          return {'ok': true, 'paired': true, 'host': resolvedIp};
        }
        return {
          'ok': false,
          'error': (data is Map ? data['error']?.toString() : null) ??
              'QR pair rejected (HTTP ${res.statusCode})',
        };
      } catch (_) {
        return {
          'ok': false,
          'error': 'Cannot reach $host over Wi-Fi. Check same network.',
        };
      }
    }

    // No signed ticket: direct LAN probe & update host (preserves cached songs & existing token)
    final beacon = await _probeBeaconAtHost(
      host,
      timeout: const Duration(milliseconds: 2200),
    );
    if (beacon == null) {
      return {'ok': false, 'error': 'MSpot Gateway unreachable at $host'};
    }
    final resolvedIp =
        (beacon['_matched_host'] ?? beacon['lan_ip'] ?? host).toString();
    final ssid = (beacon['wifi_ssid'] ?? '').toString();
    final tokenValid = beacon['token_valid'] == true;

    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('mspot_last_ip', resolvedIp);
    await _rememberHost(resolvedIp);

    if (mounted) {
      setState(() {
        _gatewayIp = resolvedIp;
        _wifiSsid = ssid;
        _gatewayOnline = true;
        _isCloudFallback = false;
        _isPaired = tokenValid;
        _statusMessage = ssid.isNotEmpty
            ? 'Connected • $ssid ($resolvedIp)'
            : 'Connected • $resolvedIp';
      });
    }

    if (tokenValid) {
      await _flushPendingOfflineEvents();
      await _syncCatalogFromGateway();
    }
    return {'ok': true, 'paired': tokenValid, 'host': resolvedIp};
  }

  Future<void> _openQrScanner() async {
    final res = await Navigator.of(context).push<Map<String, dynamic>>(
      MaterialPageRoute(
        builder: (_) => MSpotQrScanScreen(
          onPairRaw: _pairFromQr,
          onAutoDiscover: () async {
            await _discoverGatewayAndSync(silent: false);
            return _gatewayOnline;
          },
          recentHosts: _recentHosts,
          currentHost: _gatewayIp,
        ),
      ),
    );
    if (!mounted || res == null) return;
    if (res['ok'] == true) {
      if (res['paired'] == false && !_isPaired) {
        _showOneTimePairingModal();
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('MSpot linked to Gateway ($_gatewayIp)'),
            backgroundColor: const Color(0xFF059669),
          ),
        );
      }
    }
  }

  void _showGatewayConnectSheet() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF111522),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 38,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.white24,
                    borderRadius: BorderRadius.circular(4),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Text(
                _gatewayOnline
                    ? (_isCloudFallback
                        ? 'Cloud Fallback Active'
                        : 'LAN Gateway: $_gatewayIp')
                    : 'Offline Cache Mode',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                '${_cachedCount + _pinnedCount} offline songs safely stored${_wifiSsid.isNotEmpty ? " • Wi-Fi: $_wifiSsid" : ""}',
                style: const TextStyle(color: Colors.white54, fontSize: 12),
              ),
              const SizedBox(height: 18),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: const Color(0xFFA855F7),
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(13),
                    ),
                  ),
                  onPressed: () {
                    Navigator.pop(ctx);
                    _openQrScanner();
                  },
                  icon: const Icon(Icons.qr_code_scanner_rounded),
                  label: const Text(
                    'Scan PC QR (Instant Pair / Reconnect)',
                    style: TextStyle(fontWeight: FontWeight.w700),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.white,
                        side: const BorderSide(color: Colors.white24),
                        padding: const EdgeInsets.symmetric(vertical: 13),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(13),
                        ),
                      ),
                      onPressed: () {
                        Navigator.pop(ctx);
                        _discoverGatewayAndSync(silent: false);
                      },
                      icon: const Icon(Icons.radar_rounded, size: 18),
                      label: const Text('Auto-Scan Wi-Fi'),
                    ),
                  ),
                  if (!_isPaired && _gatewayOnline && !_isCloudFallback) ...[
                    const SizedBox(width: 10),
                    Expanded(
                      child: OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: const Color(0xFFC084FC),
                          side: BorderSide(
                            color: const Color(0xFFA855F7).withValues(alpha: 0.5),
                          ),
                          padding: const EdgeInsets.symmetric(vertical: 13),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(13),
                          ),
                        ),
                        onPressed: () {
                          Navigator.pop(ctx);
                          _showOneTimePairingModal();
                        },
                        icon: const Icon(Icons.vpn_key_rounded, size: 18),
                        label: const Text('Password'),
                      ),
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showOneTimePairingModal() {
    final passCtrl = TextEditingController();
    String? errorText;
    bool submitting = false;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      isDismissible: true,
      backgroundColor: const Color(0xFF111522),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setModalState) {
            return Padding(
              padding: EdgeInsets.only(
                left: 22,
                right: 22,
                top: 22,
                bottom: MediaQuery.of(ctx).viewInsets.bottom + 26,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: const Color(0xFFA855F7).withValues(alpha: 0.18),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: const Icon(
                          Icons.wifi_protected_setup_rounded,
                          color: Color(0xFFA855F7),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'One-Time Gateway Pairing',
                              style: TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.w800,
                                color: Colors.white,
                              ),
                            ),
                            Text(
                              'Discovered Gateway at $_gatewayIp${_wifiSsid.isNotEmpty ? " ($_wifiSsid)" : ""}',
                              style: const TextStyle(
                                fontSize: 12,
                                color: Color(0xFF34D399),
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  const Text(
                    'Scan the Pair QR on MSpot PC for 1-tap pairing, or enter your Gateway password once below.',
                    style: TextStyle(fontSize: 13, color: Colors.white70),
                  ),
                  const SizedBox(height: 14),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: const Color(0xFF10B981),
                        foregroundColor: const Color(0xFF042F2E),
                        padding: const EdgeInsets.symmetric(vertical: 13),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      onPressed: () {
                        Navigator.pop(ctx);
                        _openQrScanner();
                      },
                      icon: const Icon(Icons.qr_code_scanner_rounded, size: 20),
                      label: const Text(
                        'Scan PC QR (Instant Pair)',
                        style: TextStyle(fontWeight: FontWeight.w800),
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  TextField(
                    controller: passCtrl,
                    obscureText: true,
                    autofocus: true,
                    style: const TextStyle(color: Colors.white),
                    decoration: InputDecoration(
                      labelText: 'Gateway Password',
                      errorText: errorText,
                      filled: true,
                      fillColor: const Color(0xFF07090F),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    onSubmitted: (_) async {
                      if (submitting) return;
                      setModalState(() {
                        submitting = true;
                        errorText = null;
                      });
                      final err = await _performPairing(passCtrl.text.trim());
                      if (err == null) {
                        if (ctx.mounted) Navigator.pop(ctx);
                      } else {
                        setModalState(() {
                          submitting = false;
                          errorText = err;
                        });
                      }
                    },
                  ),
                  const SizedBox(height: 16),
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFFA855F7),
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      onPressed: submitting
                          ? null
                          : () async {
                              setModalState(() {
                                submitting = true;
                                errorText = null;
                              });
                              final err =
                                  await _performPairing(passCtrl.text.trim());
                              if (err == null) {
                                if (ctx.mounted) Navigator.pop(ctx);
                              } else {
                                setModalState(() {
                                  submitting = false;
                                  errorText = err;
                                });
                              }
                            },
                      icon: submitting
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Icon(Icons.lock_open_rounded),
                      label: Text(
                        submitting
                            ? 'Pairing & Syncing Library...'
                            : 'Pair Device Forever',
                        style: const TextStyle(fontWeight: FontWeight.w800),
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  Future<String?> _performPairing(String password) async {
    if (password.isEmpty) return 'Please enter your Gateway password';
    if (_isCloudFallback || _gatewayIp.contains('notak.mphathisi.com')) {
      return 'Pairing is strictly Local Wi-Fi / LAN only. Connect to the same Wi-Fi once to pair.';
    }
    try {
      final origin = _originFor(_gatewayIp);
      final uri =
          Uri.parse('$origin/mspot/mobile_api.php?action=pair');
      final res = await http
          .post(
            uri,
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              'password': password,
              'device_id': _deviceId,
              'device_name': 'Galaxy A17',
              'device_model': 'SM-A17',
            }),
          )
          .timeout(const Duration(seconds: 5));

      final data = jsonDecode(res.body);
      if (res.statusCode == 200 &&
          data is Map<String, dynamic> &&
          data['ok'] == true) {
        final token = (data['device_token'] ?? '').toString();
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString('mspot_device_token', token);
        await prefs.setString('mspot_last_ip', _gatewayIp);
        await _rememberHost(_gatewayIp);

        setState(() {
          _deviceToken = token;
          _isPaired = true;
          _gatewayOnline = true;
        });

        await _syncCatalogFromGateway();
        return null;
      }
      return (data['error'] ?? 'Pairing failed').toString();
    } catch (e) {
      return 'Could not reach Gateway at $_gatewayIp';
    }
  }

  Future<void> _purgeStaleLocalTracks(
    Database db,
    Set<String> validIds,
  ) async {
    if (validIds.isEmpty) return;
    final existingRows = await db.query(
      'tracks',
      columns: ['id', 'local_path', 'art_path'],
    );
    final staleIds = <String>[];
    for (final row in existingRows) {
      final id = (row['id'] ?? '').toString();
      if (id.isNotEmpty && !validIds.contains(id)) {
        staleIds.add(id);
        final lp = (row['local_path'] ?? '').toString();
        final ap = (row['art_path'] ?? '').toString();
        for (final pathStr in [lp, ap]) {
          if (pathStr.isNotEmpty) {
            try {
              final f = File(pathStr);
              if (f.existsSync()) await f.delete();
            } catch (_) {}
          }
        }
      }
    }
    if (staleIds.isNotEmpty) {
      final batch = db.batch();
      for (final staleId in staleIds) {
        batch.delete('tracks', where: 'id = ?', whereArgs: [staleId]);
        batch.delete(
          'pending_events',
          where: 'track_id = ?',
          whereArgs: [staleId],
        );
      }
      await batch.commit(noResult: true);
    }
  }

  Future<void> _syncCatalogFromGateway({
    bool forceRescan = false,
    bool forceFullReconcile = false,
  }) async {
    if (!_gatewayOnline || !_isPaired || _isSyncing) return;
    final db = _db;
    if (db == null) return;

    setState(() {
      _isSyncing = true;
    });

    try {
      final prefs = await SharedPreferences.getInstance();
      final storedSanitizer = prefs.getInt('mspot_sanitizer_version') ?? 0;
      final mustReconcile = forceRescan ||
          forceFullReconcile ||
          _allTracks.isEmpty ||
          storedSanitizer < _localSanitizerVersion;

      final lastSync = mustReconcile
          ? ''
          : (prefs.getString('mspot_last_catalog_sync') ?? '');
      final sinceQuery = (mustReconcile || lastSync.isEmpty)
          ? ''
          : '&since=${Uri.encodeComponent(lastSync)}';
      final rescanQuery = forceRescan ? '&rescan=1' : '';

      final origin = _originFor(_gatewayIp);
      final uri = Uri.parse(
        '$origin/mspot/mobile_api.php?action=catalog$sinceQuery$rescanQuery',
      );
      final res = await http.get(
        uri,
        headers: {'X-MSpot-Token': _deviceToken},
      ).timeout(const Duration(seconds: 25));

      if (res.statusCode == 200) {
        final data = jsonDecode(res.body);
        if (data is Map<String, dynamic> && data['ok'] == true) {
          final rawTracks = (data['tracks'] as List?) ?? [];
          if (rawTracks.isNotEmpty) {
            final batch = db.batch();
            for (final item in rawTracks) {
              if (item is! Map<String, dynamic>) continue;
              final serverTrack = TrackItem.fromServerJson(item);
              final existing = _trackMap[serverTrack.id];
              if (existing != null) {
                serverTrack.localStatus = existing.localStatus;
                serverTrack.localPath = existing.localPath;
                serverTrack.artPath = existing.artPath;
                serverTrack.fileSize = existing.fileSize;
              }
              batch.insert(
                'tracks',
                serverTrack.toSqliteMap(),
                conflictAlgorithm: ConflictAlgorithm.replace,
              );
            }
            await batch.commit(noResult: true);
          }

          // Reconcile against active server IDs so deleted, broken, or
          // deduplicated entries NEVER stay behind as ghost 8,000-track duplicates.
          Set<String>? validIds;
          final rawActiveIds = data['active_ids'];
          if (rawActiveIds is List && rawActiveIds.isNotEmpty) {
            validIds = rawActiveIds
                .map((e) => e.toString())
                .where((s) => s.isNotEmpty)
                .toSet();
          } else if (data['is_delta'] != true && rawTracks.isNotEmpty) {
            validIds = rawTracks
                .whereType<Map>()
                .map((e) => (e['id'] ?? '').toString())
                .where((s) => s.isNotEmpty)
                .toSet();
          }
          if (validIds != null && validIds.isNotEmpty) {
            await _purgeStaleLocalTracks(db, validIds);
          }

          final serverSanitizer =
              (data['sanitizer_version'] as num?)?.toInt() ??
                  _localSanitizerVersion;
          await prefs.setInt('mspot_sanitizer_version', serverSanitizer);

          final latestUpdate = (data['latest_update'] ?? '').toString();
          if (latestUpdate.isNotEmpty) {
            await prefs.setString('mspot_last_catalog_sync', latestUpdate);
          }
          await _loadTracksFromSqlite();
          if (_currentTrack != null && !_trackMap.containsKey(_currentTrack!.id)) {
            if (mounted) {
              setState(() {
                _currentTrack = null;
              });
            }
          }
        }
      }
    } catch (_) {
    } finally {
      if (mounted) {
        setState(() {
          _isSyncing = false;
        });
      }
    }
  }

  Future<void> _recordOfflineOrOnlineEvent(
    String type,
    String trackId, {
    int val = 0,
  }) async {
    final db = _db;
    if (db == null) return;
    await db.insert('pending_events', {
      'type': type,
      'track_id': trackId,
      'val': val,
      'created_at': DateTime.now().toIso8601String(),
    });
    if (_gatewayOnline && _isPaired) {
      unawaited(_flushPendingOfflineEvents());
    }
  }

  Future<void> _flushPendingOfflineEvents() async {
    final db = _db;
    if (db == null || !_gatewayOnline || !_isPaired) return;
    final rows = await db.query('pending_events', orderBy: 'id ASC', limit: 100);
    if (rows.isEmpty) return;

    final events = rows
        .map((r) => {
              'type': r['type'],
              'track_id': r['track_id'],
              'is_favorite': r['val'],
              'duration': r['val'],
            })
        .toList();

    try {
      final origin = _originFor(_gatewayIp);
      final uri = Uri.parse(
          '$origin/mspot/mobile_api.php?action=sync_events');
      final res = await http
          .post(
            uri,
            headers: {
              'Content-Type': 'application/json',
              'X-MSpot-Token': _deviceToken,
            },
            body: jsonEncode({'events': events}),
          )
          .timeout(const Duration(seconds: 6));

      if (res.statusCode == 200) {
        final ids = rows.map((r) => r['id'] as int).toList();
        await db.delete(
          'pending_events',
          where: 'id IN (${List.filled(ids.length, '?').join(',')})',
          whereArgs: ids,
        );
      }
    } catch (_) {}
  }

  Future<void> _syncQLinkerData() async {
    final db = _db;
    if (db == null || !_gatewayOnline || !_isPaired || _isSyncingQLinker) return;
    _isSyncingQLinker = true;
    try {
      final origin = _originFor(_gatewayIp);
      await syncQLinkerWithGateway(
        db: db,
        origin: origin,
        deviceToken: _deviceToken,
        postJson: (url, body) async {
          final res = await http
              .post(
                Uri.parse(url),
                headers: {
                  'Content-Type': 'application/json',
                  'X-MSpot-Token': _deviceToken,
                },
                body: jsonEncode(body),
              )
              .timeout(const Duration(seconds: 8));
          if (res.statusCode == 200) {
            final decoded = jsonDecode(res.body);
            if (decoded is Map<String, dynamic>) return decoded;
          }
          return null;
        },
        onSmartProfileReceived: (profile) async {
          _smartRecommenderProfile = profile;
          try {
            final prefs = await SharedPreferences.getInstance();
            await prefs.setString('mspot_smart_profile_json', jsonEncode(profile));
          } catch (_) {}
          _playback.invalidateLookahead();
          unawaited(_qlinkerEngine?.refreshSmartFlowTelemetry(force: true));
        },
      );
      unawaited(_syncPendingReviews());
    } catch (_) {
    } finally {
      _isSyncingQLinker = false;
    }
  }

  Future<int> _syncPendingReviews() async {
    final db = _db;
    if (db == null || !_gatewayOnline || !_isPaired || _isSyncingReviews) {
      return 0;
    }
    final pending = await ReviewLocalStore.getUnsyncedReviews(db);
    if (pending.isEmpty) return 0;

    _isSyncingReviews = true;
    try {
      final origin = _originFor(_gatewayIp);
      final uri = Uri.parse('$origin/mspot/mobile_api.php?action=review_sync');
      final res = await http
          .post(
            uri,
            headers: {
              'Content-Type': 'application/json',
              'X-MSpot-Token': _deviceToken,
            },
            body: jsonEncode({
              'reviews': pending.map((r) => r.toSyncJson()).toList(),
            }),
          )
          .timeout(const Duration(seconds: 8));
      if (res.statusCode == 200) {
        final decoded = jsonDecode(res.body);
        if (decoded is Map && decoded['ok'] == true) {
          final rawIds = decoded['accepted_ids'];
          if (rawIds is List) {
            final ids = rawIds.map((e) => e.toString()).toList();
            await ReviewLocalStore.markSynced(db, ids);
            return ids.length;
          }
        }
      }
    } catch (_) {
    } finally {
      _isSyncingReviews = false;
    }
    return 0;
  }

  void _openReviewScreen() {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => MSpotReviewScreen(
          db: _db,
          appVersion: kMSpotAppVersion,
          deviceName: 'Galaxy A17',
          isGatewayOnline: () => _gatewayOnline && _isPaired,
          onSyncReviews: _syncPendingReviews,
        ),
      ),
    );
  }

  Future<void> _playPredictedFlow(List<TrackItem> flowTracks) async {
    if (flowTracks.isEmpty) return;
    final lead = flowTracks.first;
    final followers = flowTracks.skip(1).toList();

    if (followers.isNotEmpty) {
      setState(() {
        _playback.setPredictedFlowTail(followers);
      });
      unawaited(_persistPlaybackState());
      if (_gatewayOnline && _isPaired && !_isCloudFallback) {
        for (final f in followers) {
          unawaited(_ensureTrackArtCached(f));
          if (!f.isAvailableOffline) {
            unawaited(_cacheOrDownloadTrack(f, pinPermanently: false));
          }
        }
      }
    }

    await _playTrack(
      lead,
      recordHistory: true,
      clearCategoryScope: true,
    );

    if (mounted && followers.isNotEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Playing "${lead.title}" + ${followers.length} predicted Up Next',
          ),
          duration: const Duration(seconds: 2),
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  void _openQLinkerScreen() {
    final engine = _qlinkerEngine;
    if (engine == null) return;
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => MSpotQLinkerScreen<TrackItem>(
          engine: engine,
          findTrackById: (id) => _trackMap[id],
          onInstaPlay: (track, {String? categoryScope}) async {
            await _playTrack(
              track,
              recordHistory: true,
              categoryScope: categoryScope,
              clearCategoryScope: categoryScope == null,
            );
          },
          onPlayFlow: _playPredictedFlow,
          onQueueNext: (t) => _addToQueue(t),
          onTogglePlayPause: _togglePlayPause,
          onSkipNext: () => _playNextTrack(fromUser: true),
          onOpenNowPlaying: _openNowPlayingFullSheet,
          nowPlayingListenable: _nowPlayingNotifier,
          isGatewayOnline: () => _gatewayOnline && _isPaired,
        ),
      ),
    );
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // TWO-TIER OFFLINE AUDIO ENGINE (SMART ROLLING CACHE + PINNED DOWNLOADS)
  // ═══════════════════════════════════════════════════════════════════════════

  String _streamUrlForTrack(TrackItem t) {
    final origin = _originFor(_gatewayIp);
    return '$origin/mspot/mobile_api.php?action=stream&id=${Uri.encodeComponent(t.id)}&token=${Uri.encodeComponent(_deviceToken)}';
  }

  String _artUrlForTrack(TrackItem t) {
    final origin = _originFor(_gatewayIp);
    return '$origin/mspot/art.php?id=${Uri.encodeComponent(t.id)}';
  }

  /// Fast cover-art disk cache & Flutter image cache pre-warmer so skipping tracks
  /// updates Now Playing artwork instantaneously with zero stale-image delay.
  Future<void> _ensureTrackArtCached(TrackItem track) async {
    if (_artCacheDir.isEmpty) return;
    final artDest = p.join(_artCacheDir, '${track.id}.img');
    final artFile = File(artDest);
    if (artFile.existsSync() && artFile.lengthSync() > 200) {
      if (track.artPath != artDest) {
        track.artPath = artDest;
        await _db?.update(
          'tracks',
          {'art_path': artDest},
          where: 'id = ?',
          whereArgs: [track.id],
        );
        if (mounted && _currentTrack?.id == track.id) {
          setState(() {});
          _bumpNowPlayingUi();
        }
      }
      if (mounted) {
        unawaited(precacheImage(FileImage(artFile), context).catchError((_) {}));
      }
      return;
    }

    if (!_gatewayOnline || _artPrefetchInFlight.contains(track.id)) return;
    _artPrefetchInFlight.add(track.id);
    try {
      final res = await http
          .get(Uri.parse(_artUrlForTrack(track)))
          .timeout(const Duration(seconds: 6));
      if (res.statusCode == 200 && res.bodyBytes.length > 200) {
        final tmp = '$artDest.tmp';
        await File(tmp).writeAsBytes(res.bodyBytes, flush: true);
        await File(tmp).rename(artDest);
        track.artPath = artDest;
        final live = _trackMap[track.id];
        if (live != null) live.artPath = artDest;
        await _db?.update(
          'tracks',
          {'art_path': artDest},
          where: 'id = ?',
          whereArgs: [track.id],
        );
        if (mounted) {
          unawaited(precacheImage(FileImage(File(artDest)), context).catchError((_) {}));
          if (_currentTrack?.id == track.id) {
            setState(() {});
            _bumpNowPlayingUi();
          }
        }
      }
    } catch (_) {
    } finally {
      _artPrefetchInFlight.remove(track.id);
    }
  }

  Future<void> _cacheOrDownloadTrack(
    TrackItem track, {
    required bool pinPermanently,
  }) async {
    if (_activeDownloads.contains(track.id)) return;
    if (!_gatewayOnline || !_isPaired) return;
    if (_isCloudFallback && !pinPermanently) return;

    // If already pinned, nothing to do
    if (track.isPinnedDownload && track.isAvailableOffline) return;

    // If upgrading a smart-cached file to a pinned download, just move the file
    if (pinPermanently && track.isSmartCached && track.isAvailableOffline) {
      try {
        final ext = track.ext.isNotEmpty ? track.ext : 'mp3';
        final destPath = p.join(_pinnedDir, '${track.id}.$ext');
        await File(track.localPath!).copy(destPath);
        try {
          await File(track.localPath!).delete();
        } catch (_) {}
        track.localPath = destPath;
        track.localStatus = 2;
        await _db?.update(
          'tracks',
          {
            'local_status': 2,
            'local_path': destPath,
            'cached_at': DateTime.now().millisecondsSinceEpoch,
          },
          where: 'id = ?',
          whereArgs: [track.id],
        );
        await _loadTracksFromSqlite();
        return;
      } catch (_) {}
    }

    setState(() {
      _activeDownloads.add(track.id);
    });

    try {
      final ext = track.ext.isNotEmpty ? track.ext : 'mp3';
      final targetDir = pinPermanently ? _pinnedDir : _audioCacheDir;
      final destPath = p.join(targetDir, '${track.id}.$ext');

      final res = await http
          .get(
            Uri.parse(_streamUrlForTrack(track)),
            headers: {'X-MSpot-Token': _deviceToken},
          )
          .timeout(const Duration(seconds: 60));

      final bytes = res.bodyBytes;
      final isHtml = bytes.length >= 6 &&
          bytes[0] == 0x3C &&
          (bytes[1] == 0x68 || bytes[1] == 0x21 || bytes[1] == 0x48);
      if (res.statusCode == 200 && bytes.length >= 4096 && !isHtml) {
        final isWebm = bytes[0] == 0x1A &&
            bytes[1] == 0x45 &&
            bytes[2] == 0xDF &&
            bytes[3] == 0xA3;
        final finalPath = isWebm
            ? p.join(targetDir, '${track.id}.webm')
            : destPath;
        final finalTmp = '$finalPath.part';
        final f = File(finalTmp);
        await f.writeAsBytes(bytes, flush: true);
        await f.rename(finalPath);

        // Also cache cover art bitmap on disk for offline lock-screen & UI
        String? artLocalPath = track.artPath;
        try {
          final artDest = p.join(_artCacheDir, '${track.id}.img');
          if (!File(artDest).existsSync()) {
            final artRes = await http
                .get(Uri.parse(_artUrlForTrack(track)))
                .timeout(const Duration(seconds: 6));
            if (artRes.statusCode == 200 && artRes.bodyBytes.length > 200) {
              await File(artDest).writeAsBytes(artRes.bodyBytes, flush: true);
              artLocalPath = artDest;
            }
          } else {
            artLocalPath = artDest;
          }
        } catch (_) {}

        final newStatus = pinPermanently ? 2 : 1;
        final size = bytes.length;

        track.localStatus = newStatus;
        track.localPath = finalPath;
        track.artPath = artLocalPath;
        track.fileSize = size;

        await _db?.update(
          'tracks',
          {
            'local_status': newStatus,
            'local_path': finalPath,
            'art_path': artLocalPath,
            'file_size': size,
            'cached_at': DateTime.now().millisecondsSinceEpoch,
          },
          where: 'id = ?',
          whereArgs: [track.id],
        );

        if (!pinPermanently) {
          await _enforceSmartCacheLimit();
        }
        await _loadTracksFromSqlite();
      }
    } catch (_) {
    } finally {
      if (mounted) {
        setState(() {
          _activeDownloads.remove(track.id);
        });
      }
    }
  }

  Future<void> _removeOfflineCopy(TrackItem track) async {
    try {
      if (track.localPath != null && track.localPath!.isNotEmpty) {
        final f = File(track.localPath!);
        if (f.existsSync()) await f.delete();
      }
    } catch (_) {}
    track.localStatus = 0;
    track.localPath = null;
    track.fileSize = 0;
    await _db?.update(
      'tracks',
      {'local_status': 0, 'local_path': null, 'file_size': 0},
      where: 'id = ?',
      whereArgs: [track.id],
    );
    await _loadTracksFromSqlite();
  }

  Future<void> _enforceSmartCacheLimit() async {
    final db = _db;
    if (db == null) return;
    final rows = await db.query(
      'tracks',
      where: 'local_status = 1',
      orderBy: 'cached_at DESC',
    );
    if (rows.length <= _maxSmartCacheTracks) return;

    final toEvict = rows.skip(_maxSmartCacheTracks);
    for (final r in toEvict) {
      final id = (r['id'] ?? '').toString();
      if (_currentTrack?.id == id) continue;
      final path = (r['local_path'] ?? '').toString();
      if (path.isNotEmpty) {
        try {
          final f = File(path);
          if (f.existsSync()) await f.delete();
        } catch (_) {}
      }
      await db.update(
        'tracks',
        {'local_status': 0, 'local_path': null, 'file_size': 0},
        where: 'id = ?',
        whereArgs: [id],
      );
    }
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // PLAYBACK ENGINE (PERSISTENT QUEUE + CATEGORY-FIRST + SMART FLOW + PRE-CACHE)
  // ═══════════════════════════════════════════════════════════════════════════

  SmartFlowPick<TrackItem>? _smartFlowPicker(
    List<TrackItem> candidates,
    TrackItem? anchor, {
    bool recordCooldown = false,
  }) {
    final engine = _qlinkerEngine;
    if (engine == null || candidates.isEmpty) return null;
    final res = engine.predictSmartFlowNext(
      candidates: candidates,
      anchor: anchor,
      recentTracks: _playback.playHistory,
      recordArtistCooldown: recordCooldown,
    );
    if (res == null) return null;
    return SmartFlowPick<TrackItem>(
      track: res.track,
      reason: res.reason,
      confidence: res.confidence,
    );
  }

  NextTrackResolution<TrackItem>? _peekUpcomingTrack({
    bool preferOfflineOnly = false,
  }) {
    final offlineOnly = !_gatewayOnline || !_isPaired || preferOfflineOnly;
    final pool = _getPlaybackPool(preferOfflineOnly: preferOfflineOnly);
    return _playback.peekNext(
      currentTrack: _currentTrack,
      libraryPool: pool,
      offlineOnly: offlineOnly,
      smartFlowPicker: (cands, anchor) =>
          _smartFlowPicker(cands, anchor, recordCooldown: false),
    );
  }

  Future<void> _playTrack(
    TrackItem track, {
    bool recordHistory = true,
    bool fromSearch = false,
    bool continueFullShuffle = false,
    String? categoryScope,
    bool clearCategoryScope = false,
    int transitionDir = 0,
  }) async {
    // Check if playable either locally or via local Wi-Fi Gateway
    if (!track.isAvailableOffline && (!_gatewayOnline || !_isPaired)) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Track not cached yet. Connect to local Wi-Fi or pick an Offline Ready song.',
            ),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
      return;
    }

    if (categoryScope != null && categoryScope.trim().isNotEmpty) {
      _playback.enterCategoryScope(categoryScope, initialTrackId: track.id);
    } else if (clearCategoryScope || fromSearch || continueFullShuffle) {
      _playback.clearCategoryScope();
    }

    _playback.recordTrackStarted(
      track,
      previousTrack: _currentTrack,
      recordHistory: recordHistory,
    );

    final playSource =
        track.isAvailableOffline ? track.localPath! : _streamUrlForTrack(track);
    final artSource = (track.artPath != null &&
            track.artPath!.isNotEmpty &&
            File(track.artPath!).existsSync())
        ? track.artPath!
        : (_gatewayOnline ? _artUrlForTrack(track) : null);

    setState(() {
      _swipeTransitionDir = transitionDir;
      _currentTrack = track;
      _isPlaying = true;
      _positionMs = 0;
      _durationMs = track.duration * 1000;
    });
    _publishNowPlayingSnapshot();

    await _audioChannel.invokeMethod('play', {
      'trackId': track.id,
      'source': playSource,
      'title': track.title,
      'artist': track.artist,
      'art': artSource,
    });

    // Persist queue, category progress, history & last played track immediately
    unawaited(_persistPlaybackState());

    track.playCount += 1;
    track.lastPlayedAt = DateTime.now().toUtc().toIso8601String();
    await _db?.update(
      'tracks',
      {
        'play_count': track.playCount,
        'last_played_at': track.lastPlayedAt,
      },
      where: 'id = ?',
      whereArgs: [track.id],
    );
    unawaited(_recordOfflineOrOnlineEvent('play', track.id));
    unawaited(_qlinkerEngine?.refreshSmartFlowTelemetry());

    // Proactively warm cover art & audio for current, exact upcoming next, and previous tracks
    unawaited(_ensureTrackArtCached(track));
    if (_gatewayOnline && _isPaired && !_isCloudFallback) {
      if (!track.isAvailableOffline) {
        unawaited(_cacheOrDownloadTrack(track, pinPermanently: false));
      }
    }
    _warmUpcomingArtAndAudio();
  }

  void _warmUpcomingArtAndAudio() {
    final toWarmArt = <TrackItem>[];
    final toWarmAudio = <TrackItem>[];

    // 1. Exact deterministic Next track (matches swipe-left 100%!)
    final peeked = _peekUpcomingTrack();
    if (peeked != null) {
      toWarmArt.add(peeked.track);
      toWarmAudio.add(peeked.track);
    }

    // 2. Previous track in history (matches swipe-right 100%!)
    final prev = _playback.peekPreviousTrack();
    if (prev != null) {
      toWarmArt.add(prev);
    }

    // 3. First 3 tracks in manual Up Next queue
    for (final q in _upNextQueue.take(3)) {
      if (!toWarmArt.any((x) => x.id == q.id)) toWarmArt.add(q);
      if (!toWarmAudio.any((x) => x.id == q.id)) toWarmAudio.add(q);
    }

    for (final t in toWarmArt) {
      unawaited(_ensureTrackArtCached(t));
    }
    if (_gatewayOnline && _isPaired && !_isCloudFallback) {
      for (final c in toWarmAudio.take(3)) {
        if (!c.isAvailableOffline) {
          unawaited(_cacheOrDownloadTrack(c, pinPermanently: false));
        }
      }
    }
  }

  List<TrackItem> _getPlaybackPool({bool preferOfflineOnly = false}) {
    // Always evaluate against the active filter scope (All / Offline / Cached / Pinned)
    // falling back cleanly to _allTracks if a narrow search left <= 1 track.
    List<TrackItem> pool =
        _scopedTracks.isNotEmpty ? _scopedTracks : _allTracks;
    if (!_gatewayOnline || !_isPaired || preferOfflineOnly) {
      final offlinePool = pool.where((t) => t.isAvailableOffline).toList();
      if (offlinePool.isNotEmpty) {
        pool = offlinePool;
      } else {
        pool = _allTracks.where((t) => t.isAvailableOffline).toList();
      }
    }
    return pool;
  }

  void _handleTrackEnded() {
    if (_repeatMode == 2 && _currentTrack != null) {
      _playTrack(
        _currentTrack!,
        recordHistory: false,
        transitionDir: 0,
      );
      return;
    }
    _playNextTrack(fromUser: false);
  }

  void _playNextTrack({
    bool fromUser = true,
    bool preferOfflineOnly = false,
    int transitionDir = -1,
  }) {
    final offlineOnly = !_gatewayOnline || !_isPaired || preferOfflineOnly;
    final pool = _getPlaybackPool(preferOfflineOnly: preferOfflineOnly);
    final res = _playback.consumeNext(
      currentTrack: _currentTrack,
      libraryPool: pool,
      offlineOnly: offlineOnly,
      smartFlowPicker: (cands, anchor) =>
          _smartFlowPicker(cands, anchor, recordCooldown: true),
    );
    if (res == null) return;

    if (res.justExhaustedCategory != null && mounted) {
      final catName = MSpotCategories.label(res.justExhaustedCategory!);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Finished all $catName tracks — continuing into main library',
          ),
          duration: const Duration(seconds: 2),
          behavior: SnackBarBehavior.floating,
        ),
      );
    }

    _playTrack(
      res.track,
      recordHistory: true,
      transitionDir: fromUser ? transitionDir : -1,
    );
  }

  void _playPreviousTrack({int transitionDir = 1}) {
    if (_positionMs > 4000) {
      _audioChannel.invokeMethod('seek', {'positionMs': 0});
      return;
    }
    final prev = _playback.popPreviousTrack();
    if (prev != null) {
      _playTrack(prev, recordHistory: false, transitionDir: transitionDir);
      return;
    }
    final pool = _getPlaybackPool();
    if (pool.isEmpty) return;
    final idx = _currentTrack == null
        ? 0
        : pool.indexWhere((t) => t.id == _currentTrack!.id);
    final prevIdx = (idx - 1) >= 0 ? (idx - 1) : (pool.length - 1);
    _playTrack(pool[prevIdx], recordHistory: false, transitionDir: transitionDir);
  }

  void _togglePlayPause() {
    if (_currentTrack == null) {
      final pool = _getPlaybackPool();
      if (pool.isNotEmpty) {
        _playTrack(pool.first);
      }
      return;
    }
    _audioChannel.invokeMethod('toggle');
  }

  Future<void> _toggleFavorite(TrackItem track) async {
    final newFav = track.isFavorite == 1 ? 0 : 1;
    setState(() {
      track.isFavorite = newFav;
      if (_activeFilter == 'favs') _applyFilters();
    });
    _bumpNowPlayingUi();
    await _db?.update(
      'tracks',
      {'is_favorite': newFav},
      where: 'id = ?',
      whereArgs: [track.id],
    );
    await _recordOfflineOrOnlineEvent('favorite', track.id, val: newFav);
  }

  void _addToQueue(TrackItem track, {bool playNext = false}) {
    late QueueEnqueueResult result;
    setState(() {
      result = _playback.enqueue(track, playNext: playNext);
    });
    _bumpNowPlayingUi();
    unawaited(_persistPlaybackState());
    _warmUpcomingArtAndAudio();

    if (_gatewayOnline && _isPaired && !_isCloudFallback && !track.isAvailableOffline) {
      unawaited(_cacheOrDownloadTrack(track, pinPermanently: false));
    }
    if (!mounted) return;
    final msg = switch (result) {
      QueueEnqueueResult.movedToFront => 'Moved to Play Next: ${track.title}',
      QueueEnqueueResult.alreadyQueued =>
        'Already in Up Next (#${_upNextQueue.indexWhere((q) => q.id == track.id) + 1}): ${track.title}',
      QueueEnqueueResult.added => playNext
          ? 'Playing Next: ${track.title}'
          : 'Queued Up Next (#${_upNextQueue.length}): ${track.title}',
    };
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg),
        duration: const Duration(seconds: 2),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // UI HELPERS & SHEETS
  // ═══════════════════════════════════════════════════════════════════════════

  String _formatDuration(int seconds) {
    if (seconds <= 0) return '--:--';
    final m = seconds ~/ 60;
    final s = seconds % 60;
    return '$m:${s.toString().padLeft(2, '0')}';
  }

  String _formatBytes(int bytes) {
    if (bytes <= 0) return '0 MB';
    final mb = bytes / (1024 * 1024);
    if (mb >= 1024) {
      return '${(mb / 1024).toStringAsFixed(2)} GB';
    }
    return '${mb.toStringAsFixed(1)} MB';
  }

  /// Calm dark ambient placeholder used while an uncached cover decodes —
  /// NEVER flashes a bright music-note icon on swipe!
  Widget _silentArtSurface(double size, double radius) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF15192B), Color(0xFF0C101D)],
        ),
      ),
    );
  }

  Widget _buildTrackArtwork(TrackItem track, {double size = 48, double radius = 10}) {
    final localArt = track.artPath;
    if (localArt != null && localArt.isNotEmpty && File(localArt).existsSync()) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: Container(
          width: size,
          height: size,
          color: const Color(0xFF111522),
          child: Image.file(
            File(localArt),
            width: size,
            height: size,
            fit: BoxFit.cover,
            gaplessPlayback: true,
            frameBuilder: (ctx, child, frame, wasSync) {
              if (wasSync || frame != null) return child;
              return _silentArtSurface(size, radius);
            },
            errorBuilder: (_, _, _) => _fallbackArtworkBox(track, size, radius),
          ),
        ),
      );
    }
    if (_gatewayOnline) {
      final artUrl = _artUrlForTrack(track);
      return ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: Container(
          width: size,
          height: size,
          color: const Color(0xFF111522),
          child: Image.network(
            artUrl,
            width: size,
            height: size,
            fit: BoxFit.cover,
            gaplessPlayback: true,
            frameBuilder: (ctx, child, frame, wasSync) {
              if (wasSync) return child;
              return AnimatedOpacity(
                opacity: frame == null ? 0.0 : 1.0,
                duration: const Duration(milliseconds: 140),
                curve: Curves.easeOut,
                child: child,
              );
            },
            errorBuilder: (_, _, _) => _fallbackArtworkBox(track, size, radius),
          ),
        ),
      );
    }
    return _fallbackArtworkBox(track, size, radius);
  }

  Widget _fallbackArtworkBox(TrackItem track, double size, double radius) {
    final hash = track.id.hashCode.abs();
    final colors = [
      const Color(0xFFA855F7),
      const Color(0xFFEC4899),
      const Color(0xFF3B82F6),
      const Color(0xFF10B981),
      const Color(0xFFF59E0B),
    ];
    final c = colors[hash % colors.length];
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        gradient: LinearGradient(
          colors: [c.withValues(alpha: 0.85), const Color(0xFF1E1B4B)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
      ),
      child: Icon(Icons.music_note_rounded, color: Colors.white, size: size * 0.5),
    );
  }

  void _openCacheAndDownloadsSheet() {
    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF111522),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setSheetState) {
            return Padding(
              padding: const EdgeInsets.all(22),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text(
                        'Offline Cache & Downloads',
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w800,
                          color: Colors.white,
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 4),
                        decoration: BoxDecoration(
                          color: const Color(0xFF10B981).withValues(alpha: 0.16),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          _formatBytes(_totalOfflineBytes),
                          style: const TextStyle(
                            color: Color(0xFF34D399),
                            fontWeight: FontWeight.w800,
                            fontSize: 12,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Pinned Downloads: $_pinnedCount tracks • Smart Rolling Cache: $_cachedCount/$_maxSmartCacheTracks tracks',
                    style: const TextStyle(fontSize: 12.5, color: Colors.white70),
                  ),
                  const SizedBox(height: 16),
                  const Text(
                    'Smart Rolling Cache Limit (Auto-Cached While Streaming):',
                    style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: Colors.white70),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [100, 250, 500].map((limit) {
                      final selected = _maxSmartCacheTracks == limit;
                      return Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: ChoiceChip(
                          label: Text('$limit Songs'),
                          selected: selected,
                          selectedColor: const Color(0xFFA855F7),
                          onSelected: (_) async {
                            final prefs = await SharedPreferences.getInstance();
                            await prefs.setInt('mspot_max_smart_cache', limit);
                            setState(() {
                              _maxSmartCacheTracks = limit;
                            });
                            setSheetState(() {});
                            await _enforceSmartCacheLimit();
                            await _loadTracksFromSqlite();
                          },
                        ),
                      );
                    }).toList(),
                  ),
                  const SizedBox(height: 16),
                  const Text(
                    '1-Tap Batch Offline Pinning (Over Local Wi-Fi):',
                    style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: Colors.white70),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 10,
                    runSpacing: 10,
                    children: [
                      ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: const Color(0xFF1F2937),
                          foregroundColor: Colors.white,
                        ),
                        onPressed: !_gatewayOnline
                            ? null
                            : () {
                                Navigator.pop(ctx);
                                final topTracks = _allTracks
                                    .where((t) => t.playCount > 0)
                                    .take(25)
                                    .toList();
                                for (final t in topTracks) {
                                  unawaited(_cacheOrDownloadTrack(t,
                                      pinPermanently: true));
                                }
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text(
                                        'Downloading Top ${topTracks.length} tracks for permanent offline playback...'),
                                  ),
                                );
                              },
                        icon: const Icon(Icons.local_fire_department_rounded,
                            color: Color(0xFFF59E0B), size: 18),
                        label: const Text('Pin Top 25 Played'),
                      ),
                      ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: const Color(0xFF1F2937),
                          foregroundColor: Colors.white,
                        ),
                        onPressed: !_gatewayOnline
                            ? null
                            : () {
                                Navigator.pop(ctx);
                                final favs = _allTracks
                                    .where((t) => t.isFavorite == 1)
                                    .toList();
                                for (final t in favs) {
                                  unawaited(_cacheOrDownloadTrack(t,
                                      pinPermanently: true));
                                }
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text(
                                        'Downloading ${favs.length} Favorite tracks for offline playback...'),
                                  ),
                                );
                              },
                        icon: const Icon(Icons.favorite_rounded,
                            color: Color(0xFFEC4899), size: 18),
                        label: const Text('Pin All Favorites'),
                      ),
                    ],
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  void _openNowPlayingFullSheet() {
    if (_currentTrack == null) return;
    _warmUpcomingArtAndAudio();
    double swipeDx = 0.0;
    bool isDraggingArt = false;

    showModalBottomSheet(
      context: context,
      useRootNavigator: true,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF0A0D18),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (ctx) {
        return ValueListenableBuilder<int>(
          valueListenable: _nowPlayingUiTick,
          builder: (ctx, _, _) {
            return StatefulBuilder(
              builder: (ctx, setSheetState) {
                final t = _currentTrack;
                if (t == null) {
                  return const SizedBox.shrink();
                }
                final maxDur = (_durationMs > 0 ? _durationMs : (t.duration * 1000))
                    .toDouble()
                    .clamp(1.0, 36000000.0);
                final curPos = _positionMs.toDouble().clamp(0.0, maxDur);
                final swipeDirOpacity =
                    (swipeDx.abs() / 68.0).clamp(0.0, 1.0);
                final isSwipeNext = swipeDx < -16;
                final isSwipePrev = swipeDx > 16;

                final activeCat = _playback.activeCategoryScope;
                final playablePool = _getPlaybackPool();
                final catRemaining = activeCat != null
                    ? _playback.remainingUnplayedInActiveCategory(
                        playablePool,
                        currentTrackId: t.id,
                      )
                    : 0;
                final nextPeek = _peekUpcomingTrack();

                return Container(
                  height: MediaQuery.of(ctx).size.height * 0.90,
                  padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 16),
                  child: Column(
                    children: [
                      Container(
                        width: 44,
                        height: 5,
                        decoration: BoxDecoration(
                          color: Colors.white24,
                          borderRadius: BorderRadius.circular(99),
                        ),
                      ),
                      const SizedBox(height: 12),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          IconButton(
                            onPressed: () => Navigator.pop(ctx),
                            icon: const Icon(Icons.keyboard_arrow_down_rounded,
                                size: 30, color: Colors.white),
                          ),
                          Expanded(
                            child: Column(
                              children: [
                                Text(
                                  t.isPinnedDownload
                                      ? 'PINNED OFFLINE AUDIO'
                                      : (t.isSmartCached
                                          ? 'SMART CACHED ON PHONE'
                                          : 'DIRECT LOCAL WI-FI STREAM'),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w800,
                                    letterSpacing: 1.2,
                                    color: Color(0xFFA855F7),
                                  ),
                                ),
                                Text(
                                  '${t.source.toUpperCase()} • ${MSpotCategories.label(t.category).toUpperCase()}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 11,
                                    color: Colors.white54,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            onPressed: () => _openQueueSheet(),
                            icon: Badge(
                              isLabelVisible: _upNextQueue.isNotEmpty,
                              label: Text('${_upNextQueue.length}'),
                              child: const Icon(Icons.queue_music_rounded,
                                  color: Colors.white),
                            ),
                          ),
                        ],
                      ),

                      // Active Category-First Lock Pill (shows remaining tracks in category before main library)
                      if (activeCat != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 10, vertical: 4),
                            decoration: BoxDecoration(
                              color: const Color(0xFFA855F7)
                                  .withValues(alpha: 0.16),
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(
                                color: const Color(0xFFA855F7)
                                    .withValues(alpha: 0.45),
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  _smartFlowMode
                                      ? Icons.auto_awesome_rounded
                                      : (_shuffleMode
                                          ? Icons.shuffle_rounded
                                          : Icons.category_rounded),
                                  size: 13,
                                  color: const Color(0xFFC084FC),
                                ),
                                const SizedBox(width: 5),
                                Text(
                                  '${MSpotCategories.label(activeCat)} First • $catRemaining left',
                                  style: const TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                    color: Color(0xFFE9D5FF),
                                  ),
                                ),
                                const SizedBox(width: 6),
                                GestureDetector(
                                  onTap: () {
                                    setState(() {
                                      _playback.clearCategoryScope();
                                    });
                                    unawaited(_persistPlaybackState());
                                    _publishNowPlayingSnapshot();
                                    _warmUpcomingArtAndAudio();
                                  },
                                  child: const Icon(
                                    Icons.close_rounded,
                                    size: 14,
                                    color: Colors.white70,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),

                      const Spacer(),
                      // Silky Swipe Left (Next) / Swipe Right (Previous) Artwork Stage
                      // Pre-cached artwork + directional slide/fade switcher = ZERO music-icon flash!
                      GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onHorizontalDragStart: (_) {
                          setSheetState(() {
                            isDraggingArt = true;
                          });
                        },
                        onHorizontalDragUpdate: (details) {
                          setSheetState(() {
                            swipeDx = (swipeDx + details.delta.dx)
                                .clamp(-165.0, 165.0);
                          });
                        },
                        onHorizontalDragCancel: () {
                          setSheetState(() {
                            isDraggingArt = false;
                            swipeDx = 0.0;
                          });
                        },
                        onHorizontalDragEnd: (details) {
                          final vx = details.primaryVelocity ?? 0.0;
                          final triggerNext = swipeDx < -52 || vx < -240;
                          final triggerPrev = swipeDx > 52 || vx > 240;
                          setSheetState(() {
                            isDraggingArt = false;
                            swipeDx = 0.0;
                          });
                          if (triggerNext) {
                            HapticFeedback.lightImpact();
                            _playNextTrack(fromUser: true, transitionDir: -1);
                          } else if (triggerPrev) {
                            HapticFeedback.lightImpact();
                            _playPreviousTrack(transitionDir: 1);
                          }
                        },
                        child: SizedBox(
                          width: double.infinity,
                          height: 286,
                          child: ClipRect(
                            child: Stack(
                              alignment: Alignment.center,
                              children: [
                                AnimatedContainer(
                                  duration: isDraggingArt
                                      ? Duration.zero
                                      : const Duration(milliseconds: 180),
                                  curve: Curves.easeOutCubic,
                                  transform: Matrix4.identity()
                                    ..translateByDouble(
                                        swipeDx * 0.44, 0.0, 0.0, 1.0)
                                    ..rotateZ(
                                        (swipeDx / 1100.0).clamp(-0.06, 0.06)),
                                  transformAlignment: Alignment.center,
                                  child: AnimatedSwitcher(
                                    duration: const Duration(milliseconds: 230),
                                    switchInCurve: Curves.easeOutCubic,
                                    switchOutCurve: Curves.easeInCubic,
                                    transitionBuilder: (child, animation) {
                                      final isIncoming =
                                          child.key == ValueKey('hero_${t.id}');
                                      final dir = _swipeTransitionDir;
                                      if (dir == 0) {
                                        return FadeTransition(
                                          opacity: animation,
                                          child: child,
                                        );
                                      }
                                      // Incoming glides in from opposite side; outgoing glides off in swipe direction
                                      final beginX = isIncoming
                                          ? (dir < 0 ? 0.38 : -0.38)
                                          : (dir < 0 ? -0.38 : 0.38);
                                      final slide = Tween<Offset>(
                                        begin: Offset(beginX, 0.0),
                                        end: Offset.zero,
                                      ).animate(animation);
                                      return FadeTransition(
                                        opacity: animation,
                                        child: SlideTransition(
                                          position: slide,
                                          child: child,
                                        ),
                                      );
                                    },
                                    child: Container(
                                      key: ValueKey('hero_${t.id}'),
                                      decoration: BoxDecoration(
                                        borderRadius: BorderRadius.circular(24),
                                        boxShadow: [
                                          BoxShadow(
                                            color: const Color(0xFFA855F7)
                                                .withValues(alpha: 0.26),
                                            blurRadius: 34,
                                            spreadRadius: 2,
                                          ),
                                        ],
                                      ),
                                      child: _buildTrackArtwork(
                                        t,
                                        size: 272,
                                        radius: 24,
                                      ),
                                    ),
                                  ),
                                ),
                                if (isSwipeNext)
                                  Positioned(
                                    right: 10,
                                    child: Opacity(
                                      opacity: swipeDirOpacity,
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 11, vertical: 7),
                                        decoration: BoxDecoration(
                                          color: const Color(0xFF111522)
                                              .withValues(alpha: 0.94),
                                          borderRadius:
                                              BorderRadius.circular(18),
                                          border: Border.all(
                                            color: const Color(0xFFA855F7),
                                          ),
                                        ),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            ConstrainedBox(
                                              constraints: const BoxConstraints(
                                                  maxWidth: 115),
                                              child: Text(
                                                nextPeek != null
                                                    ? nextPeek.track.title
                                                    : 'Next',
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: const TextStyle(
                                                  fontSize: 11.5,
                                                  fontWeight: FontWeight.w800,
                                                  color: Colors.white,
                                                ),
                                              ),
                                            ),
                                            const SizedBox(width: 4),
                                            const Icon(Icons.skip_next_rounded,
                                                size: 18,
                                                color: Color(0xFFC084FC)),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                if (isSwipePrev)
                                  Positioned(
                                    left: 10,
                                    child: Opacity(
                                      opacity: swipeDirOpacity,
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 11, vertical: 7),
                                        decoration: BoxDecoration(
                                          color: const Color(0xFF111522)
                                              .withValues(alpha: 0.94),
                                          borderRadius:
                                              BorderRadius.circular(18),
                                          border: Border.all(
                                            color: const Color(0xFFEC4899),
                                          ),
                                        ),
                                        child: const Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Icon(Icons.skip_previous_rounded,
                                                size: 18,
                                                color: Color(0xFFF472B6)),
                                            SizedBox(width: 4),
                                            Text(
                                              'Previous',
                                              style: TextStyle(
                                                fontSize: 11.5,
                                                fontWeight: FontWeight.w800,
                                                color: Colors.white,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        nextPeek != null
                            ? '${_smartFlowMode ? "✨ Smart Flow" : (_upNextQueue.isNotEmpty ? "Up Next" : "Next")}: ${nextPeek.track.title}'
                            : '← Swipe cover for Next / Previous →',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11,
                          color: _smartFlowMode
                              ? const Color(0xFFC084FC)
                              : Colors.white38,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const Spacer(),
                      Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  t.title,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 20.5,
                                    fontWeight: FontWeight.w800,
                                    color: Colors.white,
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  '${t.artist} • 🔥 ${t.playCount} plays',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 14,
                                    color: Colors.white70,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            onPressed: () async {
                              await _toggleFavorite(t);
                            },
                            icon: Icon(
                              t.isFavorite == 1
                                  ? Icons.favorite_rounded
                                  : Icons.favorite_border_rounded,
                              color: t.isFavorite == 1
                                  ? const Color(0xFFEC4899)
                                  : Colors.white70,
                              size: 27,
                            ),
                          ),
                          IconButton(
                            onPressed: () async {
                              if (t.isPinnedDownload) {
                                await _removeOfflineCopy(t);
                              } else {
                                await _cacheOrDownloadTrack(t,
                                    pinPermanently: true);
                              }
                            },
                            icon: Icon(
                              t.isPinnedDownload
                                  ? Icons.download_done_rounded
                                  : (t.isSmartCached
                                      ? Icons.cloud_done_rounded
                                      : Icons.download_for_offline_outlined),
                              color: t.isPinnedDownload
                                  ? const Color(0xFF34D399)
                                  : (t.isSmartCached
                                      ? const Color(0xFF38BDF8)
                                      : Colors.white70),
                              size: 27,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),
                      SliderTheme(
                        data: SliderTheme.of(ctx).copyWith(
                          trackHeight: 4,
                          thumbShape:
                              const RoundSliderThumbShape(enabledThumbRadius: 6),
                        ),
                        child: Slider(
                          value: curPos,
                          min: 0.0,
                          max: maxDur,
                          activeColor: const Color(0xFFA855F7),
                          inactiveColor: Colors.white12,
                          onChanged: (val) {
                            _audioChannel.invokeMethod(
                                'seek', {'positionMs': val.round()});
                            setState(() {
                              _positionMs = val.round();
                            });
                            _bumpNowPlayingUi();
                          },
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              _formatDuration((_positionMs / 1000).round()),
                              style: const TextStyle(
                                  fontSize: 12, color: Colors.white54),
                            ),
                            Text(
                              _formatDuration((maxDur / 1000).round()),
                              style: const TextStyle(
                                  fontSize: 12, color: Colors.white54),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 10),
                      // Transport Bar: [Shuffle] [Smart Flow] [Prev] [Play/Pause] [Next] [Repeat]
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            tooltip: 'Shuffle',
                            onPressed: () {
                              HapticFeedback.selectionClick();
                              setState(() {
                                _playback.setShuffleMode(!_shuffleMode);
                              });
                              unawaited(_persistPlaybackState());
                              _publishNowPlayingSnapshot();
                              _warmUpcomingArtAndAudio();
                            },
                            icon: Icon(
                              Icons.shuffle_rounded,
                              color: _shuffleMode
                                  ? const Color(0xFFA855F7)
                                  : Colors.white38,
                              size: 24,
                            ),
                          ),
                          // Smart Flow Toggle right next to Shuffle!
                          Tooltip(
                            message:
                                'Smart Flow — uses mathematical predictions for next song',
                            child: InkWell(
                              borderRadius: BorderRadius.circular(12),
                              onTap: () {
                                HapticFeedback.selectionClick();
                                final enabling = !_smartFlowMode;
                                setState(() {
                                  _playback.setSmartFlowMode(enabling);
                                });
                                unawaited(_persistPlaybackState());
                                unawaited(_qlinkerEngine
                                    ?.refreshSmartFlowTelemetry());
                                _publishNowPlayingSnapshot();
                                _warmUpcomingArtAndAudio();
                              },
                              child: AnimatedContainer(
                                duration: const Duration(milliseconds: 180),
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 8, vertical: 6),
                                decoration: BoxDecoration(
                                  gradient: _smartFlowMode
                                      ? const LinearGradient(
                                          colors: [
                                            Color(0xFFA855F7),
                                            Color(0xFFEC4899),
                                          ],
                                        )
                                      : null,
                                  color: _smartFlowMode
                                      ? null
                                      : Colors.white.withValues(alpha: 0.06),
                                  borderRadius: BorderRadius.circular(12),
                                  border: Border.all(
                                    color: _smartFlowMode
                                        ? Colors.transparent
                                        : Colors.white12,
                                  ),
                                ),
                                child: Icon(
                                  Icons.auto_awesome_rounded,
                                  color: _smartFlowMode
                                      ? Colors.white
                                      : Colors.white54,
                                  size: 20,
                                ),
                              ),
                            ),
                          ),
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            onPressed: () {
                              HapticFeedback.selectionClick();
                              _playPreviousTrack(transitionDir: 1);
                            },
                            icon: const Icon(Icons.skip_previous_rounded,
                                color: Colors.white, size: 36),
                          ),
                          GestureDetector(
                            onTap: () {
                              _togglePlayPause();
                              setState(() {
                                _isPlaying = !_isPlaying;
                              });
                              _publishNowPlayingSnapshot();
                            },
                            child: Container(
                              width: 64,
                              height: 64,
                              decoration: const BoxDecoration(
                                shape: BoxShape.circle,
                                gradient: LinearGradient(
                                  colors: [Color(0xFFA855F7), Color(0xFFEC4899)],
                                ),
                              ),
                              child: Icon(
                                _isPlaying
                                    ? Icons.pause_rounded
                                    : Icons.play_arrow_rounded,
                                color: Colors.white,
                                size: 36,
                              ),
                            ),
                          ),
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            onPressed: () {
                              HapticFeedback.selectionClick();
                              _playNextTrack(fromUser: true, transitionDir: -1);
                            },
                            icon: const Icon(Icons.skip_next_rounded,
                                color: Colors.white, size: 36),
                          ),
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            tooltip: 'Repeat',
                            onPressed: () {
                              HapticFeedback.selectionClick();
                              setState(() {
                                _playback.cycleRepeatMode();
                              });
                              unawaited(_persistPlaybackState());
                              _publishNowPlayingSnapshot();
                            },
                            icon: Icon(
                              _repeatMode == 2
                                  ? Icons.repeat_one_rounded
                                  : Icons.repeat_rounded,
                              color: _repeatMode > 0
                                  ? const Color(0xFFA855F7)
                                  : Colors.white38,
                              size: 24,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                    ],
                  ),
                );
              },
            );
          },
        );
      },
    );
  }

  void _openQueueSheet() {
    showModalBottomSheet(
      context: context,
      useRootNavigator: true,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF111522),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) {
        return DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.72,
          minChildSize: 0.45,
          maxChildSize: 0.92,
          builder: (ctx, scrollCtrl) {
            return StatefulBuilder(
              builder: (ctx, setQueueState) {
                final nextPeek = _peekUpcomingTrack();
                final autoPreview = (nextPeek != null &&
                        nextPeek.source != NextTrackSource.manualQueue)
                    ? nextPeek
                    : null;

                return Padding(
                  padding: const EdgeInsets.fromLTRB(18, 12, 18, 20),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Center(
                        child: Container(
                          width: 40,
                          height: 4,
                          margin: const EdgeInsets.only(bottom: 12),
                          decoration: BoxDecoration(
                            color: Colors.white24,
                            borderRadius: BorderRadius.circular(99),
                          ),
                        ),
                      ),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Up Next Queue (${_upNextQueue.length})',
                                style: const TextStyle(
                                  fontSize: 17.5,
                                  fontWeight: FontWeight.w800,
                                  color: Colors.white,
                                ),
                              ),
                              Text(
                                'Saved automatically • ${_livePlaybackModeLabel()}',
                                style: const TextStyle(
                                  fontSize: 11,
                                  color: Colors.white54,
                                ),
                              ),
                            ],
                          ),
                          if (_upNextQueue.isNotEmpty)
                            TextButton(
                              onPressed: () {
                                setState(() {
                                  _playback.clearQueue();
                                });
                                unawaited(_persistPlaybackState());
                                _bumpNowPlayingUi();
                                setQueueState(() {});
                              },
                              child: const Text('Clear All'),
                            ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      if (_upNextQueue.isEmpty)
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(16),
                          decoration: BoxDecoration(
                            color: const Color(0xFF0A0D18),
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(color: Colors.white10),
                          ),
                          child: Text(
                            'Your manual queue is empty.\nTap + on any song to queue it — it stays saved even if you close the app.',
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              fontSize: 12.5,
                              color: Colors.white54,
                              height: 1.4,
                            ),
                          ),
                        )
                      else
                        Expanded(
                          child: ReorderableListView.builder(
                            scrollController: scrollCtrl,
                            itemCount: _upNextQueue.length,
                            onReorderItem: (oldIndex, newIndex) {
                              setState(() {
                                _playback.moveQueueItem(oldIndex, newIndex);
                              });
                              unawaited(_persistPlaybackState());
                              _bumpNowPlayingUi();
                              _warmUpcomingArtAndAudio();
                              setQueueState(() {});
                            },
                            itemBuilder: (ctx, i) {
                              final t = _upNextQueue[i];
                              return ListTile(
                                key: ValueKey('queue_${t.id}_$i'),
                                contentPadding: const EdgeInsets.symmetric(
                                    horizontal: 4, vertical: 1),
                                leading: _buildTrackArtwork(t, size: 42),
                                title: Text(
                                  t.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                subtitle: Text(
                                  '${t.artist} • ${MSpotCategories.label(t.category)}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                      fontSize: 11.5, color: Colors.white54),
                                ),
                                trailing: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    IconButton(
                                      visualDensity: VisualDensity.compact,
                                      icon: const Icon(Icons.close_rounded,
                                          size: 19, color: Colors.white54),
                                      onPressed: () {
                                        setState(() {
                                          _playback.removeQueueAt(i);
                                        });
                                        unawaited(_persistPlaybackState());
                                        _bumpNowPlayingUi();
                                        _warmUpcomingArtAndAudio();
                                        setQueueState(() {});
                                      },
                                    ),
                                    ReorderableDragStartListener(
                                      index: i,
                                      child: const Icon(
                                        Icons.drag_handle_rounded,
                                        color: Colors.white38,
                                      ),
                                    ),
                                  ],
                                ),
                                onTap: () {
                                  Navigator.pop(ctx);
                                  setState(() {
                                    _playback.removeQueueAt(i);
                                  });
                                  unawaited(_persistPlaybackState());
                                  _playTrack(t);
                                },
                              );
                            },
                          ),
                        ),
                      if (autoPreview != null) ...[
                        const SizedBox(height: 12),
                        const Divider(height: 1, color: Colors.white10),
                        const SizedBox(height: 10),
                        Text(
                          _smartFlowMode
                              ? '✨ Smart Flow Predicted Next'
                              : (_playback.activeCategoryScope != null
                                  ? 'Next in ${MSpotCategories.label(_playback.activeCategoryScope!)}'
                                  : 'Auto Up Next'),
                          style: const TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w800,
                            color: Color(0xFFC084FC),
                          ),
                        ),
                        const SizedBox(height: 6),
                        Container(
                          decoration: BoxDecoration(
                            color: const Color(0xFF0A0D18),
                            borderRadius: BorderRadius.circular(13),
                            border: Border.all(
                              color: const Color(0xFFA855F7)
                                  .withValues(alpha: 0.25),
                            ),
                          ),
                          child: ListTile(
                            dense: true,
                            leading: _buildTrackArtwork(
                                autoPreview.track,
                                size: 40),
                            title: Text(
                              autoPreview.track.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            subtitle: Text(
                              '${autoPreview.track.artist}${autoPreview.reason != null ? " • ${autoPreview.reason}" : ""}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                  fontSize: 11, color: Colors.white54),
                            ),
                            trailing: IconButton(
                              tooltip: 'Play Now',
                              icon: const Icon(Icons.play_arrow_rounded,
                                  color: Color(0xFFC084FC)),
                              onPressed: () {
                                Navigator.pop(ctx);
                                _playNextTrack(fromUser: true);
                              },
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                );
              },
            );
          },
        );
      },
    );
  }

  Widget _buildTrackRow(
    TrackItem t, {
    bool fromSearch = false,
    String? categoryScope,
  }) {
    final isCurrent = _currentTrack?.id == t.id;
    final isDownloading = _activeDownloads.contains(t.id);

    return ListTile(
      dense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 1),
      leading: Stack(
        alignment: Alignment.bottomRight,
        children: [
          _buildTrackArtwork(t, size: 46, radius: 10),
          if (t.isAvailableOffline)
            Container(
              padding: const EdgeInsets.all(2),
              decoration: const BoxDecoration(
                color: Color(0xFF07090F),
                shape: BoxShape.circle,
              ),
              child: Icon(
                t.isPinnedDownload
                    ? Icons.download_done_rounded
                    : Icons.bolt_rounded,
                size: 12,
                color: t.isPinnedDownload
                    ? const Color(0xFF34D399)
                    : const Color(0xFF38BDF8),
              ),
            ),
        ],
      ),
      title: Text(
        t.title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: 13.5,
          fontWeight: isCurrent ? FontWeight.w800 : FontWeight.w600,
          color: isCurrent
              ? const Color(0xFFC084FC)
              : (t.isAvailableOffline || _gatewayOnline
                  ? Colors.white
                  : Colors.white38),
        ),
      ),
      subtitle: Text(
        '${t.artist} • ${MSpotCategories.label(t.category)}${t.playCount > 0 ? " • ${t.playCount}p" : ""}${t.isPinnedDownload ? " • Pinned" : (t.isSmartCached ? " • Cached" : "")}',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontSize: 11.5, color: Colors.white54),
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (isDownloading)
            const Padding(
              padding: EdgeInsets.all(8.0),
              child: SizedBox(
                width: 15,
                height: 15,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            )
          else
            IconButton(
              visualDensity: VisualDensity.compact,
              tooltip: t.isPinnedDownload
                  ? 'Pinned Offline'
                  : 'Download for Offline',
              onPressed: () {
                if (t.isPinnedDownload) {
                  _removeOfflineCopy(t);
                } else {
                  _cacheOrDownloadTrack(t, pinPermanently: true);
                }
              },
              icon: Icon(
                t.isPinnedDownload
                    ? Icons.download_done_rounded
                    : (t.isSmartCached
                        ? Icons.cloud_done_outlined
                        : Icons.download_outlined),
                size: 19,
                color: t.isPinnedDownload
                    ? const Color(0xFF34D399)
                    : (t.isSmartCached
                        ? const Color(0xFF38BDF8)
                        : Colors.white38),
              ),
            ),
          GestureDetector(
            onLongPress: () {
              HapticFeedback.mediumImpact();
              _addToQueue(t, playNext: true);
            },
            child: IconButton(
              visualDensity: VisualDensity.compact,
              tooltip: 'Queue Up Next (Long-press: Play Next)',
              onPressed: () => _addToQueue(t),
              icon: const Icon(Icons.playlist_add_rounded,
                  size: 20, color: Colors.white54),
            ),
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            onPressed: () => _toggleFavorite(t),
            icon: Icon(
              t.isFavorite == 1
                  ? Icons.favorite_rounded
                  : Icons.favorite_border_rounded,
              size: 18,
              color: t.isFavorite == 1
                  ? const Color(0xFFEC4899)
                  : Colors.white38,
            ),
          ),
        ],
      ),
      onTap: () => _playTrack(
        t,
        recordHistory: true,
        fromSearch: fromSearch,
        categoryScope: categoryScope,
        clearCategoryScope: categoryScope == null,
      ),
    );
  }

  Widget _buildTop10Card(TrackItem t, int rank, {String? categoryScope}) {
    final isCurrent = _currentTrack?.id == t.id;
    final playingThis = isCurrent && _isPlaying;

    return GestureDetector(
      onTap: () => _playTrack(
        t,
        recordHistory: true,
        fromSearch: false,
        categoryScope: categoryScope,
        clearCategoryScope: categoryScope == null,
      ),
      child: Container(
        width: 126,
        decoration: BoxDecoration(
          color: const Color(0xFF111522),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: isCurrent
                ? const Color(0xFFA855F7)
                : Colors.white.withValues(alpha: 0.08),
            width: isCurrent ? 1.4 : 1,
          ),
        ),
        padding: const EdgeInsets.all(7),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 110,
              height: 108,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  _buildTrackArtwork(t, size: 110, radius: 10),
                  // Top-left subtle rank pill
                  Positioned(
                    left: 5,
                    top: 5,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: const Color(0xCC07090F),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        '#$rank',
                        style: const TextStyle(
                          fontSize: 9.5,
                          fontWeight: FontWeight.w800,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ),
                  // Top-right quick heart toggle
                  Positioned(
                    right: 4,
                    top: 4,
                    child: GestureDetector(
                      onTap: () => _toggleFavorite(t),
                      child: Container(
                        width: 24,
                        height: 24,
                        decoration: const BoxDecoration(
                          color: Color(0xAA07090F),
                          shape: BoxShape.circle,
                        ),
                        child: Icon(
                          t.isFavorite == 1
                              ? Icons.favorite_rounded
                              : Icons.favorite_border_rounded,
                          size: 13,
                          color: t.isFavorite == 1
                              ? const Color(0xFFEC4899)
                              : Colors.white70,
                        ),
                      ),
                    ),
                  ),
                  // Bottom-left offline badge
                  if (t.isAvailableOffline)
                    Positioned(
                      left: 5,
                      bottom: 5,
                      child: Container(
                        padding: const EdgeInsets.all(3),
                        decoration: const BoxDecoration(
                          color: Color(0xCC07090F),
                          shape: BoxShape.circle,
                        ),
                        child: Icon(
                          t.isPinnedDownload
                              ? Icons.download_done_rounded
                              : Icons.bolt_rounded,
                          size: 12,
                          color: t.isPinnedDownload
                              ? const Color(0xFF34D399)
                              : const Color(0xFF38BDF8),
                        ),
                      ),
                    ),
                  // Bottom-right play/pause button right on card
                  Positioned(
                    right: 5,
                    bottom: 5,
                    child: GestureDetector(
                      onTap: () {
                        if (isCurrent) {
                          _togglePlayPause();
                        } else {
                          _playTrack(
                            t,
                            recordHistory: true,
                            fromSearch: false,
                            categoryScope: categoryScope,
                            clearCategoryScope: categoryScope == null,
                          );
                        }
                      },
                      child: Container(
                        width: 30,
                        height: 30,
                        decoration: BoxDecoration(
                          color: const Color(0xFFA855F7).withValues(alpha: 0.94),
                          shape: BoxShape.circle,
                          boxShadow: const [
                            BoxShadow(
                              color: Colors.black54,
                              blurRadius: 8,
                              offset: Offset(0, 3),
                            ),
                          ],
                        ),
                        child: Icon(
                          playingThis
                              ? Icons.pause_rounded
                              : Icons.play_arrow_rounded,
                          size: 18,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 6),
            Text(
              t.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: isCurrent ? const Color(0xFFC084FC) : Colors.white,
              ),
            ),
            const SizedBox(height: 1),
            Text(
              t.playCount > 0 ? '${t.artist} • ${t.playCount}p' : t.artist,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 10.5, color: Colors.white54),
            ),
          ],
        ),
      ),
    );
  }

  void _openShelfDetailSheet(Top10Shelf<TrackItem> shelf) {
    final fullList = shelf.categoryFilter != null
        ? _scopedTracks
            .where((t) => t.category == shelf.categoryFilter)
            .toList()
        : shelf.tracks;

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF0A0D18),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.78,
        maxChildSize: 0.94,
        builder: (ctx, scrollCtrl) => Column(
          children: [
            const SizedBox(height: 10),
            Container(
              width: 38,
              height: 4,
              decoration: BoxDecoration(
                color: Colors.white24,
                borderRadius: BorderRadius.circular(99),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 12, 12, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          shelf.title,
                          style: const TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w800,
                            color: Colors.white,
                          ),
                        ),
                        Text(
                          '${shelf.subtitle} • ${fullList.length} playable',
                          style: const TextStyle(
                              fontSize: 11.5, color: Colors.white54),
                        ),
                      ],
                    ),
                  ),
                  FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: const Color(0xFFA855F7),
                      foregroundColor: Colors.white,
                      visualDensity: VisualDensity.compact,
                    ),
                    onPressed: fullList.isEmpty
                        ? null
                        : () {
                            Navigator.pop(ctx);
                            _playTrack(
                              fullList.first,
                              recordHistory: true,
                              categoryScope: shelf.categoryFilter,
                              clearCategoryScope: shelf.categoryFilter == null,
                            );
                          },
                    icon: const Icon(Icons.play_arrow_rounded, size: 17),
                    label: const Text('Play', style: TextStyle(fontSize: 12)),
                  ),
                ],
              ),
            ),
            const Divider(height: 1, color: Colors.white10),
            Expanded(
              child: ListView.builder(
                controller: scrollCtrl,
                itemCount: fullList.length,
                itemBuilder: (_, i) => _buildTrackRow(
                  fullList[i],
                  categoryScope: shelf.categoryFilter,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _openFullLibrarySheet() {
    String selectedSubCat = 'all'; // 'all' | 'favs' | category
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF0A0D18),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final List<TrackItem> list;
          if (selectedSubCat == 'favs') {
            list = _scopedTracks.where((t) => t.isFavorite == 1).toList();
          } else if (selectedSubCat == 'all') {
            list = _scopedTracks;
          } else {
            list = _scopedTracks
                .where((t) => t.category == selectedSubCat)
                .toList();
          }

          final scopeLabel = _activeFilter == 'offline'
              ? 'Offline Library'
              : (_activeFilter == 'cached'
                  ? 'Cached Library'
                  : (_activeFilter == 'pinned'
                      ? 'Pinned Library'
                      : 'Full Library'));

          final subChips = <Map<String, String>>[
            {'id': 'all', 'label': 'All'},
            {'id': 'favs', 'label': '❤️ Favs'},
            for (final c in MSpotCategories.all)
              {'id': c, 'label': MSpotCategories.label(c)},
          ];

          return DraggableScrollableSheet(
            expand: false,
            initialChildSize: 0.85,
            minChildSize: 0.45,
            maxChildSize: 0.96,
            builder: (ctx, scrollCtrl) => Column(
              children: [
                const SizedBox(height: 10),
                Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.white24,
                    borderRadius: BorderRadius.circular(99),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 12, 6),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          '$scopeLabel (${list.length})',
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w800,
                            color: Colors.white,
                          ),
                        ),
                      ),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        onPressed: () => Navigator.pop(ctx),
                        icon: const Icon(Icons.close_rounded,
                            color: Colors.white60, size: 20),
                      ),
                    ],
                  ),
                ),
                // Slim Category Filter Bar inside Full Library Sheet
                SizedBox(
                  height: 34,
                  child: ListView.separated(
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    scrollDirection: Axis.horizontal,
                    itemCount: subChips.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 6),
                    itemBuilder: (_, idx) {
                      final chip = subChips[idx];
                      final active = selectedSubCat == chip['id'];
                      return GestureDetector(
                        onTap: () =>
                            setSheetState(() => selectedSubCat = chip['id']!),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 5),
                          decoration: BoxDecoration(
                            color: active
                                ? const Color(0xFFA855F7)
                                : const Color(0xFF141828),
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(
                              color: active
                                  ? const Color(0xFFA855F7)
                                  : Colors.white10,
                            ),
                          ),
                          child: Center(
                            child: Text(
                              chip['label']!,
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: active ? Colors.white : Colors.white70,
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
                const SizedBox(height: 8),
                const Divider(height: 1, color: Colors.white10),
                Expanded(
                  child: list.isEmpty
                      ? const Center(
                          child: Text(
                            'No playable tracks in this filter.',
                            style: TextStyle(color: Colors.white54),
                          ),
                        )
                      : ListView.builder(
                          controller: scrollCtrl,
                          padding: const EdgeInsets.only(bottom: 24),
                          itemCount: list.length,
                          itemBuilder: (_, i) => _buildTrackRow(
                            list[i],
                            categoryScope: (selectedSubCat != 'all' &&
                                    selectedSubCat != 'favs')
                                ? selectedSubCat
                                : null,
                          ),
                        ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final offlineTotal = _cachedCount + _pinnedCount;
    final filters = <Map<String, String>>[
      {'id': 'all', 'label': 'All ${_allTracks.length}'},
      {'id': 'offline', 'label': '⚡ Offline $offlineTotal'},
      {'id': 'cached', 'label': 'Cached $_cachedCount'},
      {'id': 'pinned', 'label': 'Pinned $_pinnedCount'},
    ];
    final isSearching = _searchQuery.trim().isNotEmpty;
    final scopeBarTitle = _activeFilter == 'offline'
        ? 'Offline Library (${_scopedTracks.length})'
        : (_activeFilter == 'cached'
            ? 'Cached Library (${_scopedTracks.length})'
            : (_activeFilter == 'pinned'
                ? 'Pinned Library (${_scopedTracks.length})'
                : 'Full Library (${_scopedTracks.length})'));

    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            // ── TOP BAR & LIVE LOCAL WI-FI RADAR PILL ──
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 8, 10, 6),
              child: Row(
                children: [
                  Container(
                    width: 34,
                    height: 34,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(10),
                      gradient: const LinearGradient(
                        colors: [Color(0xFFA855F7), Color(0xFFEC4899)],
                      ),
                    ),
                    child: const Icon(Icons.graphic_eq_rounded,
                        color: Colors.white, size: 20),
                  ),
                  const SizedBox(width: 9),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            const Text(
                              'MSpot',
                              style: TextStyle(
                                fontSize: 17.5,
                                fontWeight: FontWeight.w900,
                                color: Colors.white,
                                letterSpacing: -0.4,
                              ),
                            ),
                            const SizedBox(width: 7),
                            GestureDetector(
                              onTap: _showGatewayConnectSheet,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 7, vertical: 2.5),
                                decoration: BoxDecoration(
                                  color: (_gatewayOnline && !_isCloudFallback
                                          ? const Color(0xFF10B981)
                                          : const Color(0xFFF59E0B))
                                      .withValues(alpha: 0.16),
                                  borderRadius: BorderRadius.circular(999),
                                  border: Border.all(
                                    color: (_gatewayOnline && !_isCloudFallback
                                            ? const Color(0xFF10B981)
                                            : const Color(0xFFF59E0B))
                                        .withValues(alpha: 0.45),
                                  ),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Container(
                                      width: 5.5,
                                      height: 5.5,
                                      decoration: BoxDecoration(
                                        shape: BoxShape.circle,
                                        color: _gatewayOnline && !_isCloudFallback
                                            ? const Color(0xFF10B981)
                                            : const Color(0xFFF59E0B),
                                      ),
                                    ),
                                    const SizedBox(width: 4),
                                    Text(
                                      _gatewayOnline
                                          ? (!_isPaired
                                              ? 'TAP TO PAIR'
                                              : (_isCloudFallback
                                                  ? 'CLOUD • notak'
                                                  : 'LAN $_gatewayIp'))
                                          : 'OFFLINE CACHE',
                                      style: TextStyle(
                                        fontSize: 9.5,
                                        fontWeight: FontWeight.w800,
                                        color: _gatewayOnline && !_isCloudFallback
                                            ? const Color(0xFF34D399)
                                            : const Color(0xFFFBBF24),
                                      ),
                                    ),
                                    const SizedBox(width: 3),
                                    Icon(
                                      Icons.qr_code_scanner_rounded,
                                      size: 10.5,
                                      color: _gatewayOnline && !_isCloudFallback
                                          ? const Color(0xFF34D399)
                                          : const Color(0xFFFBBF24),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ),
                        Text(
                          _statusMessage,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              fontSize: 10.5, color: Colors.white54),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    tooltip: 'Review & Feedback',
                    onPressed: _openReviewScreen,
                    icon: const Icon(Icons.rate_review_outlined,
                        color: Color(0xFFFBBF24), size: 20),
                  ),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    tooltip: 'Offline Cache & Downloads (Up to 500)',
                    onPressed: _openCacheAndDownloadsSheet,
                    icon: Badge(
                      isLabelVisible: _activeDownloads.isNotEmpty,
                      label: Text('${_activeDownloads.length}'),
                      child: const Icon(Icons.offline_pin_rounded,
                          color: Color(0xFF34D399), size: 21),
                    ),
                  ),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    tooltip: 'Re-Scan Wi-Fi / Sync Library',
                    onPressed: () =>
                        _discoverGatewayAndSync(silent: false, forceRescan: true),
                    icon: _isSyncing || _isDiscovering
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.radar_rounded,
                            color: Colors.white70, size: 21),
                  ),
                ],
              ),
            ),

            // ── COMPACT SEARCH FIELD + 1-TAP OFFLINE QLINKER BOT PILL ──
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 0, 14, 6),
              child: SizedBox(
                height: 36,
                child: Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _searchCtrl,
                        style:
                            const TextStyle(color: Colors.white, fontSize: 13),
                        onChanged: (v) {
                          setState(() {
                            _searchQuery = v;
                            _applyFilters(rebuildShelves: false);
                          });
                        },
                        decoration: InputDecoration(
                          hintText: _activeFilter == 'all'
                              ? 'Search ${_allTracks.length} songs, artists, genres...'
                              : 'Search ${_scopedTracks.length} $_activeFilter tracks...',
                          hintStyle: const TextStyle(
                              color: Colors.white38, fontSize: 12.5),
                          prefixIcon: const Icon(Icons.search_rounded,
                              color: Colors.white54, size: 18),
                          prefixIconConstraints:
                              const BoxConstraints(minWidth: 34),
                          suffixIcon: _searchQuery.isNotEmpty
                              ? IconButton(
                                  padding: EdgeInsets.zero,
                                  icon: const Icon(Icons.clear_rounded,
                                      size: 16),
                                  onPressed: () {
                                    _searchCtrl.clear();
                                    setState(() {
                                      _searchQuery = '';
                                      _applyFilters(rebuildShelves: false);
                                    });
                                  },
                                )
                              : null,
                          filled: true,
                          fillColor: const Color(0xFF111522),
                          contentPadding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 0),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(11),
                            borderSide: BorderSide.none,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 7),
                    Material(
                      color: Colors.transparent,
                      child: InkWell(
                        onTap: _openQLinkerScreen,
                        borderRadius: BorderRadius.circular(11),
                        child: Container(
                          height: 36,
                          padding: const EdgeInsets.symmetric(horizontal: 11),
                          decoration: BoxDecoration(
                            gradient: const LinearGradient(
                              colors: [Color(0xFFA855F7), Color(0xFFEC4899)],
                            ),
                            borderRadius: BorderRadius.circular(11),
                            boxShadow: [
                              BoxShadow(
                                color: const Color(0xFFA855F7)
                                    .withValues(alpha: 0.28),
                                blurRadius: 10,
                                offset: const Offset(0, 2),
                              ),
                            ],
                          ),
                          child: const Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.smart_toy_outlined,
                                  size: 15, color: Colors.white),
                              SizedBox(width: 5),
                              Text(
                                'QLinker',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w800,
                                  color: Colors.white,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),

            // ── SEPARATED ULTRA-SLIM FILTER BAR (All · Offline · Cached · Pinned) ──
            const Divider(height: 1, color: Colors.white10),
            Container(
              height: 36,
              padding: const EdgeInsets.symmetric(horizontal: 14),
              child: Row(
                children: [
                  Expanded(
                    child: ListView.separated(
                      padding: const EdgeInsets.symmetric(vertical: 4.5),
                      scrollDirection: Axis.horizontal,
                      itemCount: filters.length,
                      separatorBuilder: (_, _) => const SizedBox(width: 6),
                      itemBuilder: (ctx, i) {
                        final f = filters[i];
                        final selected = _activeFilter == f['id'];
                        return GestureDetector(
                          onTap: () {
                            setState(() {
                              _activeFilter = f['id']!;
                              _applyFilters(rebuildShelves: true);
                            });
                          },
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 10, vertical: 3),
                            decoration: BoxDecoration(
                              color: selected
                                  ? const Color(0xFFA855F7)
                                  : const Color(0xFF111522),
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(
                                color: selected
                                    ? const Color(0xFFA855F7)
                                    : Colors.white12,
                              ),
                            ),
                            child: Center(
                              child: Text(
                                f['label']!,
                                style: TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w700,
                                  color: selected
                                      ? Colors.white
                                      : Colors.white70,
                                ),
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                  const SizedBox(width: 6),
                  InkWell(
                    onTap: _reshuffleShelves,
                    borderRadius: BorderRadius.circular(8),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 7, vertical: 4),
                      decoration: BoxDecoration(
                        color: const Color(0xFF111522),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: Colors.white12),
                      ),
                      child: const Icon(Icons.shuffle_rounded,
                          size: 14, color: Color(0xFFC084FC)),
                    ),
                  ),
                ],
              ),
            ),
            const Divider(height: 1, color: Colors.white10),

            // ── MAIN STAGE: SEARCH RESULTS OR 8 DYNAMIC TOP 10 SHELVES ──
            Expanded(
              child: isSearching
                  ? (_filteredTracks.isEmpty
                      ? const Center(
                          child: Text(
                            'No matching tracks in this filter.',
                            style: TextStyle(color: Colors.white54),
                          ),
                        )
                      : ListView.builder(
                          padding: const EdgeInsets.only(bottom: 12),
                          itemCount: _filteredTracks.length,
                          itemBuilder: (_, i) => _buildTrackRow(
                            _filteredTracks[i],
                            fromSearch: true,
                          ),
                        ))
                  : _top10Shelves.isEmpty
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.all(28),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(Icons.library_music_outlined,
                                    size: 46, color: Colors.white24),
                                const SizedBox(height: 12),
                                Text(
                                  !_isPaired
                                      ? 'Scan MSpot PC QR to pair and sync your categorized library.'
                                      : (_activeFilter != 'all'
                                          ? 'No $_activeFilter tracks on device yet. Play songs on Wi-Fi or pin favorites to build your offline vault.'
                                          : 'Pull down to refresh your Top 60 shelves.'),
                                  textAlign: TextAlign.center,
                                  style: const TextStyle(color: Colors.white60),
                                ),
                                if (!_isPaired) ...[
                                  const SizedBox(height: 14),
                                  FilledButton.icon(
                                    style: FilledButton.styleFrom(
                                      backgroundColor: const Color(0xFFA855F7),
                                      foregroundColor: Colors.white,
                                    ),
                                    onPressed: _openQrScanner,
                                    icon:
                                        const Icon(Icons.qr_code_scanner_rounded),
                                    label: const Text('Scan PC QR (Instant Pair)'),
                                  ),
                                  if (_gatewayOnline) ...[
                                    const SizedBox(height: 8),
                                    OutlinedButton.icon(
                                      onPressed: _showOneTimePairingModal,
                                      icon: const Icon(Icons.vpn_key_rounded),
                                      label: const Text(
                                          'Pair with Gateway Password'),
                                    ),
                                  ],
                                ],
                              ],
                            ),
                          ),
                        )
                      : RefreshIndicator(
                          color: const Color(0xFFA855F7),
                          backgroundColor: const Color(0xFF111522),
                          onRefresh: () async {
                            _reshuffleShelves();
                            if (_gatewayOnline && _isPaired) {
                              await _syncCatalogFromGateway();
                            }
                          },
                          child: ListView.builder(
                            padding: const EdgeInsets.fromLTRB(0, 8, 0, 10),
                            itemCount: _top10Shelves.length,
                            itemBuilder: (ctx, idx) {
                              final shelf = _top10Shelves[idx];
                              return Padding(
                                padding: const EdgeInsets.only(bottom: 14),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Padding(
                                      padding: const EdgeInsets.fromLTRB(
                                          14, 0, 10, 7),
                                      child: Row(
                                        children: [
                                          Expanded(
                                            child: Row(
                                              children: [
                                                Text(
                                                  shelf.title,
                                                  style: const TextStyle(
                                                    fontSize: 15,
                                                    fontWeight: FontWeight.w800,
                                                    color: Colors.white,
                                                    letterSpacing: -0.2,
                                                  ),
                                                ),
                                                const SizedBox(width: 7),
                                                Flexible(
                                                  child: Text(
                                                    shelf.subtitle,
                                                    maxLines: 1,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                    style: const TextStyle(
                                                      fontSize: 11,
                                                      color: Colors.white38,
                                                    ),
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                          InkWell(
                                            onTap: () =>
                                                _openShelfDetailSheet(shelf),
                                            borderRadius:
                                                BorderRadius.circular(8),
                                            child: Padding(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                      horizontal: 6,
                                                      vertical: 2),
                                              child: Row(
                                                mainAxisSize: MainAxisSize.min,
                                                children: [
                                                  Text(
                                                    '${shelf.tracks.length}',
                                                    style: const TextStyle(
                                                      fontSize: 11,
                                                      fontWeight:
                                                          FontWeight.w800,
                                                      color: Color(0xFFC084FC),
                                                    ),
                                                  ),
                                                  const Icon(
                                                    Icons
                                                        .chevron_right_rounded,
                                                    size: 16,
                                                    color: Color(0xFFC084FC),
                                                  ),
                                                ],
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    SizedBox(
                                      height: 158,
                                      child: ListView.separated(
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 14),
                                        scrollDirection: Axis.horizontal,
                                        itemCount: shelf.tracks.length,
                                        separatorBuilder: (_, _) =>
                                            const SizedBox(width: 9),
                                        itemBuilder: (_, cIdx) =>
                                            _buildTop10Card(
                                          shelf.tracks[cIdx],
                                          cIdx + 1,
                                          categoryScope: shelf.categoryFilter,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              );
                            },
                          ),
                        ),
            ),

            // ── PULL-UP FULL LIBRARY BAR (Stacked above Now Playing like Wireframe) ──
            GestureDetector(
              onTap: _openFullLibrarySheet,
              onVerticalDragEnd: (details) {
                if ((details.primaryVelocity ?? 0) < -180) {
                  _openFullLibrarySheet();
                }
              },
              child: Container(
                margin: const EdgeInsets.fromLTRB(12, 2, 12, 5),
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
                decoration: BoxDecoration(
                  color: const Color(0xFF111522),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: Colors.white12),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.queue_music_rounded,
                        size: 15, color: Color(0xFFC084FC)),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        scopeBarTitle,
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: Colors.white70,
                        ),
                      ),
                    ),
                    Container(
                      width: 28,
                      height: 3,
                      margin: const EdgeInsets.only(right: 8),
                      decoration: BoxDecoration(
                        color: Colors.white24,
                        borderRadius: BorderRadius.circular(99),
                      ),
                    ),
                    const Icon(Icons.keyboard_arrow_up_rounded,
                        size: 18, color: Colors.white60),
                  ],
                ),
              ),
            ),

            // ── FLOATING NOW PLAYING MINI-PLAYER BAR (Tap to expand, Swipe Left/Right to skip) ──
            if (_currentTrack != null)
              GestureDetector(
                onTap: _openNowPlayingFullSheet,
                onHorizontalDragEnd: (details) {
                  final vx = details.primaryVelocity ?? 0.0;
                  if (vx < -220) {
                    HapticFeedback.selectionClick();
                    _playNextTrack(fromUser: true);
                  } else if (vx > 220) {
                    HapticFeedback.selectionClick();
                    _playPreviousTrack();
                  }
                },
                child: Container(
                  margin: const EdgeInsets.fromLTRB(10, 0, 10, 8),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: const Color(0xFF161B2E),
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                      color: const Color(0xFFA855F7).withValues(alpha: 0.35),
                    ),
                    boxShadow: const [
                      BoxShadow(
                        color: Colors.black54,
                        blurRadius: 16,
                        offset: Offset(0, 6),
                      ),
                    ],
                  ),
                  child: Row(
                    children: [
                      _buildTrackArtwork(_currentTrack!, size: 44, radius: 10),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              _currentTrack!.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w800,
                                color: Colors.white,
                              ),
                            ),
                            Text(
                              '${_currentTrack!.artist} • ${_currentTrack!.isAvailableOffline ? "⚡ Offline Cached" : "Wi-Fi Stream"}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 11.5,
                                color: Colors.white60,
                              ),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        onPressed: _playPreviousTrack,
                        icon: const Icon(Icons.skip_previous_rounded,
                            color: Colors.white),
                      ),
                      IconButton(
                        onPressed: _togglePlayPause,
                        icon: Icon(
                          _isPlaying
                              ? Icons.pause_circle_filled_rounded
                              : Icons.play_circle_fill_rounded,
                          color: const Color(0xFFA855F7),
                          size: 34,
                        ),
                      ),
                      IconButton(
                        onPressed: () => _playNextTrack(fromUser: true),
                        icon: const Icon(Icons.skip_next_rounded,
                            color: Colors.white),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
