import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:sqflite/sqflite.dart';

import 'review_service.dart';

/// Offline-first MSpot Review & Feedback Screen.
/// Lets users rate MSpot (1–5 stars), pick an optional area, and submit feedback
/// that stores in local SQLite and syncs automatically to MSpot Bridge.
/// Protected by a single calm cooldown timer (no annoying caps or text policing).
class MSpotReviewScreen extends StatefulWidget {
  final Database? db;
  final String appVersion;
  final String deviceName;
  final bool Function() isGatewayOnline;
  final Future<int> Function() onSyncReviews;

  const MSpotReviewScreen({
    super.key,
    required this.db,
    required this.appVersion,
    required this.deviceName,
    required this.isGatewayOnline,
    required this.onSyncReviews,
  });

  @override
  State<MSpotReviewScreen> createState() => _MSpotReviewScreenState();
}

class _MSpotReviewScreenState extends State<MSpotReviewScreen> {
  static const _cooldownGuard = ReviewCooldownGuard(
    cooldownDuration: Duration(seconds: 120),
  );

  static const List<String> _topics = [
    'Playback & Queue',
    'Category Shuffle',
    'Smart Flow',
    'UI & Swipe',
    'Offline Cache',
    'QLinker AI',
    'Other',
  ];

  final TextEditingController _msgCtrl = TextEditingController();
  int _selectedStars = 0;
  String _selectedTopic = 'Playback & Queue';
  bool _isSubmitting = false;
  bool _isSyncing = false;
  List<ReviewEntry> _history = const [];
  DateTime? _lastSubmittedAt;
  Duration _remainingCooldown = Duration.zero;
  Timer? _cooldownTimer;

  @override
  void initState() {
    super.initState();
    _loadReviews();
  }

  @override
  void dispose() {
    _cooldownTimer?.cancel();
    _msgCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadReviews() async {
    final items = await ReviewLocalStore.listReviews(widget.db);
    final lastAt = await ReviewLocalStore.lastSubmittedAt(widget.db);
    if (!mounted) return;
    setState(() {
      _history = items;
      _lastSubmittedAt = lastAt;
      _remainingCooldown = _cooldownGuard.remainingCooldown(
        lastSubmittedAt: lastAt,
      );
    });
    _startCooldownTickerIfNeeded();
  }

  void _startCooldownTickerIfNeeded() {
    _cooldownTimer?.cancel();
    if (_remainingCooldown <= Duration.zero) return;
    _cooldownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      final left = _cooldownGuard.remainingCooldown(
        lastSubmittedAt: _lastSubmittedAt,
      );
      setState(() {
        _remainingCooldown = left;
      });
      if (left <= Duration.zero) {
        timer.cancel();
      }
    });
  }

  String _sentimentLabel(int stars) {
    switch (stars) {
      case 1:
        return 'Needs Urgent Fix';
      case 2:
        return 'Rough Experience';
      case 3:
        return 'Good, Could Be Better';
      case 4:
        return 'Great Experience';
      case 5:
        return 'Loving MSpot!';
      default:
        return 'Tap a star to rate';
    }
  }

  Color _sentimentColor(int stars) {
    switch (stars) {
      case 1:
        return const Color(0xFFEF4444);
      case 2:
        return const Color(0xFFF97316);
      case 3:
        return const Color(0xFFFBBF24);
      case 4:
        return const Color(0xFF34D399);
      case 5:
        return const Color(0xFFC084FC);
      default:
        return Colors.white54;
    }
  }

  Future<void> _submitReview() async {
    if (_isSubmitting) return;
    final check = _cooldownGuard.validate(
      rating: _selectedStars,
      message: _msgCtrl.text,
      lastSubmittedAt: _lastSubmittedAt,
    );
    if (!check.allowed) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(check.errorMessage ?? 'Unable to submit right now.'),
          behavior: SnackBarBehavior.floating,
        ),
      );
      return;
    }

    final db = widget.db;
    if (db == null) return;

    setState(() => _isSubmitting = true);
    HapticFeedback.mediumImpact();

    try {
      final entry = await ReviewLocalStore.saveReview(
        db: db,
        rating: _selectedStars,
        topic: _selectedTopic,
        message: _msgCtrl.text,
        appVersion: widget.appVersion,
        deviceName: widget.deviceName,
      );

      _msgCtrl.clear();
      if (mounted) {
        FocusScope.of(context).unfocus();
      }

      int syncedCount = 0;
      if (widget.isGatewayOnline()) {
        syncedCount = await widget.onSyncReviews();
      }

      await _loadReviews();

      if (!mounted) return;
      setState(() {
        _selectedStars = 0;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            syncedCount > 0 || entry.synced
                ? 'Feedback submitted & synced to MSpot Bridge!'
                : 'Feedback saved offline — will auto-sync to MSpot Bridge on Wi-Fi.',
          ),
          behavior: SnackBarBehavior.floating,
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _isSubmitting = false);
      }
    }
  }

  Future<void> _manualSync() async {
    if (_isSyncing) return;
    setState(() => _isSyncing = true);
    try {
      final synced = await widget.onSyncReviews();
      await _loadReviews();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            synced > 0
                ? 'Synced $synced review(s) to MSpot Bridge.'
                : (widget.isGatewayOnline()
                    ? 'All reviews are already synced with MSpot Bridge.'
                    : 'Gateway offline — reviews stay safely queued locally.'),
          ),
          behavior: SnackBarBehavior.floating,
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _isSyncing = false);
      }
    }
  }

  String _formatDate(DateTime dt) {
    const months = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    final hh = dt.hour.toString().padLeft(2, '0');
    final mm = dt.minute.toString().padLeft(2, '0');
    return '${months[dt.month - 1]} ${dt.day}, $hh:$mm';
  }

  @override
  Widget build(BuildContext context) {
    final unsyncedCount = _history.where((r) => !r.synced).length;
    final inCooldown = _remainingCooldown > Duration.zero;
    final online = widget.isGatewayOnline();

    return Scaffold(
      backgroundColor: const Color(0xFF07090F),
      appBar: AppBar(
        backgroundColor: const Color(0xFF07090F),
        surfaceTintColor: Colors.transparent,
        title: const Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Review & Feedback',
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w800,
                color: Colors.white,
              ),
            ),
            Text(
              'Syncs to MSpot Bridge DB',
              style: TextStyle(fontSize: 11, color: Colors.white54),
            ),
          ],
        ),
        actions: [
          if (unsyncedCount > 0 || online)
            IconButton(
              tooltip: 'Sync Reviews to MSpot Bridge',
              onPressed: _isSyncing ? null : _manualSync,
              icon: _isSyncing
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Badge(
                      isLabelVisible: unsyncedCount > 0,
                      label: Text('$unsyncedCount'),
                      child: Icon(
                        Icons.cloud_sync_rounded,
                        color: online
                            ? const Color(0xFF34D399)
                            : Colors.white38,
                      ),
                    ),
            ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 28),
        children: [
          // ── FEEDBACK COMPOSER CARD ──
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: const Color(0xFF111522),
              borderRadius: BorderRadius.circular(18),
              border: Border.all(
                color: const Color(0xFFA855F7).withValues(alpha: 0.28),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'How is MSpot feeling today?',
                  style: TextStyle(
                    fontSize: 15.5,
                    fontWeight: FontWeight.w800,
                    color: Colors.white,
                  ),
                ),
                const SizedBox(height: 4),
                const Text(
                  'Spot a bug or have an idea? Rate and drop a quick note — stored locally and synced straight to your MSpot Bridge.',
                  style: TextStyle(fontSize: 12, color: Colors.white60),
                ),
                const SizedBox(height: 16),

                // Star Picker
                Center(
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: List.generate(5, (idx) {
                      final starVal = idx + 1;
                      final active = starVal <= _selectedStars;
                      return GestureDetector(
                        onTap: () {
                          HapticFeedback.selectionClick();
                          setState(() => _selectedStars = starVal);
                        },
                        child: AnimatedScale(
                          scale: active ? 1.12 : 1.0,
                          duration: const Duration(milliseconds: 140),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 6),
                            child: Icon(
                              active
                                  ? Icons.star_rounded
                                  : Icons.star_outline_rounded,
                              size: 40,
                              color: active
                                  ? const Color(0xFFFBBF24)
                                  : Colors.white24,
                            ),
                          ),
                        ),
                      );
                    }),
                  ),
                ),
                const SizedBox(height: 6),
                Center(
                  child: Text(
                    _sentimentLabel(_selectedStars),
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: _sentimentColor(_selectedStars),
                    ),
                  ),
                ),
                const SizedBox(height: 16),

                // Topic Chips
                const Text(
                  'Area',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: Colors.white70,
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: _topics.map((topic) {
                    final selected = _selectedTopic == topic;
                    return GestureDetector(
                      onTap: () => setState(() => _selectedTopic = topic),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 11, vertical: 6),
                        decoration: BoxDecoration(
                          color: selected
                              ? const Color(0xFFA855F7)
                              : const Color(0xFF191F33),
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(
                            color: selected
                                ? const Color(0xFFA855F7)
                                : Colors.white12,
                          ),
                        ),
                        child: Text(
                          topic,
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                            color: selected ? Colors.white : Colors.white70,
                          ),
                        ),
                      ),
                    );
                  }).toList(),
                ),
                const SizedBox(height: 14),

                // Message Input
                TextField(
                  controller: _msgCtrl,
                  minLines: 3,
                  maxLines: 6,
                  maxLength: 800,
                  style: const TextStyle(color: Colors.white, fontSize: 13.5),
                  decoration: InputDecoration(
                    hintText:
                        'Tell us what worked well or what bugged out...',
                    hintStyle: const TextStyle(
                        color: Colors.white38, fontSize: 13),
                    filled: true,
                    fillColor: const Color(0xFF0A0D18),
                    counterStyle: const TextStyle(
                        color: Colors.white38, fontSize: 10.5),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: const BorderSide(color: Colors.white12),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: const BorderSide(color: Colors.white12),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: const BorderSide(color: Color(0xFFA855F7)),
                    ),
                  ),
                ),
                const SizedBox(height: 10),

                // Submit Button with Single Cooldown Countdown
                SizedBox(
                  width: double.infinity,
                  height: 46,
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: inCooldown
                          ? const Color(0xFF272B3F)
                          : const Color(0xFFA855F7),
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(13),
                      ),
                    ),
                    onPressed: (_isSubmitting || inCooldown)
                        ? null
                        : _submitReview,
                    icon: _isSubmitting
                        ? const SizedBox(
                            width: 17,
                            height: 17,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : Icon(
                            inCooldown
                                ? Icons.timer_outlined
                                : Icons.send_rounded,
                            size: 18,
                          ),
                    label: Text(
                      inCooldown
                          ? 'Next review in ${ReviewCooldownGuard.formatCooldown(_remainingCooldown)}'
                          : 'Submit Review',
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),

          const SizedBox(height: 20),

          // ── SUBMITTED REVIEWS HISTORY ──
          Row(
            children: [
              Text(
                'Your Submitted Reviews (${_history.length})',
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w800,
                  color: Colors.white,
                ),
              ),
              const Spacer(),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: (online
                          ? const Color(0xFF10B981)
                          : const Color(0xFFF59E0B))
                      .withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  online ? 'Bridge Online' : 'Offline Queue',
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                    color: online
                        ? const Color(0xFF34D399)
                        : const Color(0xFFFBBF24),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),

          if (_history.isEmpty)
            Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: const Color(0xFF111522),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: Colors.white10),
              ),
              child: const Text(
                'No reviews submitted from this phone yet. Your feedback helps shape every MSpot update!',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12.5, color: Colors.white54),
              ),
            )
          else
            ..._history.map((r) => Container(
                  margin: const EdgeInsets.only(bottom: 10),
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: const Color(0xFF111522),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: Colors.white10),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: List.generate(
                              5,
                              (i) => Icon(
                                i < r.rating
                                    ? Icons.star_rounded
                                    : Icons.star_outline_rounded,
                                size: 15,
                                color: i < r.rating
                                    ? const Color(0xFFFBBF24)
                                    : Colors.white24,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 7, vertical: 2),
                            decoration: BoxDecoration(
                              color: const Color(0xFFA855F7)
                                  .withValues(alpha: 0.16),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              r.topic,
                              style: const TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w700,
                                color: Color(0xFFC084FC),
                              ),
                            ),
                          ),
                          const Spacer(),
                          Icon(
                            r.synced
                                ? Icons.cloud_done_rounded
                                : Icons.schedule_rounded,
                            size: 14,
                            color: r.synced
                                ? const Color(0xFF34D399)
                                : const Color(0xFFFBBF24),
                          ),
                          const SizedBox(width: 4),
                          Text(
                            r.synced ? 'Synced' : 'Queued',
                            style: TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w700,
                              color: r.synced
                                  ? const Color(0xFF34D399)
                                  : const Color(0xFFFBBF24),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Text(
                        r.message,
                        style: const TextStyle(
                          fontSize: 13,
                          color: Colors.white,
                          height: 1.38,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        '${_formatDate(r.createdAt)}${r.appVersion.isNotEmpty ? " • v${r.appVersion}" : ""}',
                        style: const TextStyle(
                          fontSize: 10.5,
                          color: Colors.white38,
                        ),
                      ),
                    ],
                  ),
                )),
        ],
      ),
    );
  }
}
