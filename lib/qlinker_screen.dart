import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'qlinker_engine.dart';

class QLinkerNowPlayingSnapshot {
  final String? trackId;
  final String title;
  final String artist;
  final bool isPlaying;
  final bool isOfflineReady;
  final String modeLabel;

  const QLinkerNowPlayingSnapshot({
    this.trackId,
    this.title = '',
    this.artist = '',
    this.isPlaying = false,
    this.isOfflineReady = false,
    this.modeLabel = 'Shuffle ON',
  });
}

/// Spacious, 0ms-latency offline MSpot QLinker chat workspace modeled after Zwanane's QLinker.
/// Opens into a fresh New Chat while persisting all chats, wishlist & telemetry locally for LAN sync.
class MSpotQLinkerScreen<T extends QLinkerTrackData> extends StatefulWidget {
  final MSpotQLinkerEngine<T> engine;
  final T? Function(String trackId) findTrackById;
  final Future<void> Function(T track, {String? categoryScope}) onInstaPlay;
  final void Function(T track) onQueueNext;
  final VoidCallback onTogglePlayPause;
  final VoidCallback onSkipNext;
  final VoidCallback? onOpenNowPlaying;
  final ValueListenable<QLinkerNowPlayingSnapshot> nowPlayingListenable;
  final bool Function() isGatewayOnline;
  final Future<void> Function(List<T> tracks)? onPlayFlow;

  const MSpotQLinkerScreen({
    super.key,
    required this.engine,
    required this.findTrackById,
    required this.onInstaPlay,
    required this.onQueueNext,
    required this.onTogglePlayPause,
    required this.onSkipNext,
    this.onOpenNowPlaying,
    required this.nowPlayingListenable,
    required this.isGatewayOnline,
    this.onPlayFlow,
  });

  @override
  State<MSpotQLinkerScreen<T>> createState() => _MSpotQLinkerScreenState<T>();
}

class _MSpotQLinkerScreenState<T extends QLinkerTrackData>
    extends State<MSpotQLinkerScreen<T>> {
  final TextEditingController _inputCtrl = TextEditingController();
  final ScrollController _scrollCtrl = ScrollController();
  final FocusNode _focusNode = FocusNode();

  late String _sessionId;
  final List<QLinkerMessage> _messages = [];
  bool _isBusy = false;
  bool _isHistoryMode = false;

  @override
  void initState() {
    super.initState();
    _startNewChat(focusInput: false);
    widget.engine.logQLinkerOpen(_sessionId);
  }

  @override
  void dispose() {
    _inputCtrl.dispose();
    _scrollCtrl.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _startNewChat({bool focusInput = true}) {
    widget.engine.resetFlow();
    final newId = widget.engine.newId('sess');
    setState(() {
      _sessionId = newId;
      _isHistoryMode = false;
      _messages
        ..clear()
        ..add(widget.engine.createInitialGreeting(newId));
    });
    if (focusInput) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _focusNode.requestFocus();
      });
    }
  }

  Future<void> _send(String commandOrText, {String? displayLabel}) async {
    final trimmed = commandOrText.trim();
    if (trimmed.isEmpty || _isBusy) return;

    if (displayLabel == null) {
      _inputCtrl.clear();
    }

    setState(() => _isBusy = true);
    try {
      final result = await widget.engine.processInput(
        sessionId: _sessionId,
        commandOrText: trimmed,
        displayLabel: displayLabel,
      );
      if (!mounted) return;
      setState(() {
        _messages.add(result.userMessage);
        _messages.add(result.botMessage);
        _isBusy = false;
      });
      _scrollToBottom();
    } catch (_) {
      if (mounted) setState(() => _isBusy = false);
    }
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scrollCtrl.hasClients) return;
      _scrollCtrl.animateTo(
        _scrollCtrl.position.maxScrollExtent + 80,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
      );
    });
  }

  Future<void> _handleTrackCardPlay(QLinkerCard card) async {
    final track = widget.findTrackById(card.entityId);
    if (track == null) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Track no longer in catalog.'),
          behavior: SnackBarBehavior.floating,
        ),
      );
      return;
    }

    if (!track.isAvailableOffline && !widget.isGatewayOnline()) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '"${track.title}" is not cached offline yet. Pick an Offline Ready match or reconnect on Wi-Fi.',
          ),
          behavior: SnackBarBehavior.floating,
        ),
      );
      return;
    }

    await widget.engine.recordCardPlayed(sessionId: _sessionId, card: card);
    final catScope =
        card.sourceIntent == 'category' && card.category.trim().isNotEmpty
            ? card.category.trim()
            : null;
    await widget.onInstaPlay(track, categoryScope: catScope);
  }

  Future<void> _handleTrackCardQueue(QLinkerCard card) async {
    final track = widget.findTrackById(card.entityId);
    if (track == null) return;
    await widget.engine.recordQueueAdded(sessionId: _sessionId, card: card);
    widget.onQueueNext(track);
  }

  Future<void> _handlePlayFlow(List<QLinkerCard> cards, {int startIndex = 0}) async {
    if (cards.isEmpty) return;
    final safeStart = startIndex.clamp(0, cards.length - 1);
    final leadCard = cards[safeStart];
    final online = widget.isGatewayOnline();

    final tracks = <T>[];
    for (int i = safeStart; i < cards.length; i++) {
      final t = widget.findTrackById(cards[i].entityId);
      if (t != null && (t.isAvailableOffline || online)) {
        tracks.add(t);
      }
    }

    if (tracks.isEmpty) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('No offline-ready tracks in this flow. Reconnect on Wi-Fi or pin songs.'),
          behavior: SnackBarBehavior.floating,
        ),
      );
      return;
    }

    await widget.engine.recordCardPlayed(sessionId: _sessionId, card: leadCard);
    if (widget.onPlayFlow != null) {
      await widget.onPlayFlow!(tracks);
    } else {
      await widget.onInstaPlay(tracks.first);
    }
  }

  Future<void> _showHistorySheet() async {
    final sessions = await widget.engine.getAllSessions();
    if (!mounted) return;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF111522),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (sheetCtx) {
        return StatefulBuilder(
          builder: (sheetCtx, setSheetState) {
            return DraggableScrollableSheet(
              initialChildSize: 0.65,
              minChildSize: 0.4,
              maxChildSize: 0.9,
              expand: false,
              builder: (_, sc) {
                return Padding(
                  padding: const EdgeInsets.fromLTRB(18, 12, 18, 24),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Center(
                        child: Container(
                          width: 38,
                          height: 4,
                          margin: const EdgeInsets.only(bottom: 14),
                          decoration: BoxDecoration(
                            color: Colors.white24,
                            borderRadius: BorderRadius.circular(4),
                          ),
                        ),
                      ),
                      Row(
                        children: [
                          const Icon(
                            Icons.history_rounded,
                            size: 19,
                            color: Color(0xFFC084FC),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            'QLinker Chat History (${sessions.length})',
                            style: const TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w800,
                              color: Colors.white,
                            ),
                          ),
                          const Spacer(),
                          TextButton.icon(
                            onPressed: () {
                              Navigator.pop(sheetCtx);
                              _startNewChat();
                            },
                            icon: const Icon(Icons.add_rounded, size: 16),
                            label: const Text('New Chat'),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      if (sessions.isEmpty)
                        const Expanded(
                          child: Center(
                            child: Text(
                              'No saved QLinker chats yet — all searches & quick actions are archived here.',
                              textAlign: TextAlign.center,
                              style: TextStyle(fontSize: 13, color: Colors.white54),
                            ),
                          ),
                        )
                      else
                        Expanded(
                          child: ListView.builder(
                            controller: sc,
                            itemCount: sessions.length,
                            itemBuilder: (_, idx) {
                              final s = sessions[idx];
                              final isActive = s.id == _sessionId;
                              return Padding(
                                padding: const EdgeInsets.only(bottom: 8),
                                child: Material(
                                  color: isActive
                                      ? const Color(0xFFA855F7).withValues(alpha: 0.16)
                                      : const Color(0xFF161B2E),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(14),
                                    side: BorderSide(
                                      color: isActive
                                          ? const Color(0xFFA855F7)
                                          : Colors.white10,
                                    ),
                                  ),
                                  clipBehavior: Clip.antiAlias,
                                  child: ListTile(
                                    onTap: () async {
                                      Navigator.pop(sheetCtx);
                                      await _loadSession(s);
                                    },
                                    title: Text(
                                      s.title,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w700,
                                        color: Colors.white,
                                      ),
                                    ),
                                    subtitle: Text(
                                      '${_fmtShortTime(s.updatedAt)} • ${s.lastSnippet}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontSize: 11,
                                        color: Colors.white54,
                                      ),
                                    ),
                                    trailing: IconButton(
                                      icon: const Icon(
                                        Icons.delete_outline_rounded,
                                        size: 18,
                                        color: Colors.white54,
                                      ),
                                      onPressed: () async {
                                        await widget.engine.deleteSession(s.id);
                                        setSheetState(() {
                                          sessions.removeAt(idx);
                                        });
                                        if (s.id == _sessionId && mounted) {
                                          _startNewChat(focusInput: false);
                                        }
                                      },
                                    ),
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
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

  Future<void> _loadSession(QLinkerSession session) async {
    final msgs = await widget.engine.getSessionMessages(session.id);
    if (!mounted) return;
    widget.engine.resetFlow();
    setState(() {
      _sessionId = session.id;
      _isHistoryMode = true;
      _messages
        ..clear()
        ..addAll(msgs.isEmpty
            ? [widget.engine.createInitialGreeting(session.id)]
            : msgs);
    });
    _scrollToBottom();
  }

  String _fmtShortTime(DateTime dt) {
    final hh = dt.hour.toString().padLeft(2, '0');
    final mm = dt.minute.toString().padLeft(2, '0');
    return '${dt.day}/${dt.month} $hh:$mm';
  }

  String _composerHint() {
    switch (widget.engine.step) {
      case QLinkerFlowStep.awaitSearchQuery:
        return 'Song title, artist, or genre...';
      case QLinkerFlowStep.awaitWishlistQuery:
        return 'Missing song to record (e.g. Artist - Title)...';
      case QLinkerFlowStep.root:
        return 'Search any song, "recommend", "random", or "wish ..."';
    }
  }

  @override
  Widget build(BuildContext context) {
    final online = widget.isGatewayOnline();
    final isFreshNewChat = _messages.length == 1 && !_isHistoryMode;

    return Scaffold(
      backgroundColor: const Color(0xFF07090F),
      appBar: AppBar(
        backgroundColor: const Color(0xFF0A0D18),
        elevation: 0,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_rounded, color: Colors.white),
          tooltip: 'Back to MSpot',
          onPressed: () => Navigator.pop(context),
        ),
        titleSpacing: 0,
        title: Row(
          children: [
            Container(
              width: 32,
              height: 32,
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                  colors: [Color(0xFFA855F7), Color(0xFFEC4899)],
                ),
                borderRadius: BorderRadius.circular(10),
              ),
              child: const Icon(
                Icons.smart_toy_outlined,
                size: 18,
                color: Colors.white,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'MSpot QLinker',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w800,
                      color: Colors.white,
                    ),
                  ),
                  Text(
                    _isHistoryMode
                        ? 'Chat History • Offline 0ms'
                        : (online
                            ? 'InstaPlay Bot • LAN + Offline 0ms'
                            : 'InstaPlay Bot • 100% Offline 0ms'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w600,
                      color: online
                          ? const Color(0xFF34D399)
                          : const Color(0xFF38BDF8),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.bar_chart_rounded, color: Colors.white70, size: 21),
            tooltip: 'QLinker Telemetry Stats',
            onPressed: () => _send('cmd:stats', displayLabel: 'QLinker Stats'),
          ),
          IconButton(
            icon: const Icon(Icons.history_rounded, color: Colors.white, size: 21),
            tooltip: 'Chat History',
            onPressed: _showHistorySheet,
          ),
          IconButton(
            icon: const Icon(
              Icons.add_comment_outlined,
              color: Color(0xFFC084FC),
              size: 21,
            ),
            tooltip: 'New Chat',
            onPressed: _startNewChat,
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: ListView.builder(
                controller: _scrollCtrl,
                padding: EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: isFreshNewChat ? 22 : 14,
                ),
                itemCount: _messages.length,
                itemBuilder: (ctx, idx) {
                  final msg = _messages[idx];
                  final isLastBot =
                      idx == _messages.length - 1 && msg.role == 'bot';
                  return _buildMessageTurn(msg, showChips: isLastBot);
                },
              ),
            ),

            // Compact Live Mini Now-Playing Strip inside QLinker (Tap to expand Now Playing!)
            ValueListenableBuilder<QLinkerNowPlayingSnapshot>(
              valueListenable: widget.nowPlayingListenable,
              builder: (_, np, _) {
                if (np.trackId == null || np.title.isEmpty) {
                  return const SizedBox.shrink();
                }
                return Container(
                  margin: const EdgeInsets.fromLTRB(14, 0, 14, 6),
                  decoration: BoxDecoration(
                    color: const Color(0xFF141828),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: const Color(0xFFA855F7).withValues(alpha: 0.4),
                    ),
                  ),
                  child: Material(
                    color: Colors.transparent,
                    child: InkWell(
                      borderRadius: BorderRadius.circular(14),
                      onTap: widget.onOpenNowPlaying,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 7),
                        child: Row(
                          children: [
                            Container(
                              width: 28,
                              height: 28,
                              decoration: BoxDecoration(
                                gradient: const LinearGradient(
                                  colors: [Color(0xFFA855F7), Color(0xFFEC4899)],
                                ),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Icon(
                                np.isPlaying
                                    ? Icons.graphic_eq_rounded
                                    : Icons.music_note_rounded,
                                size: 16,
                                color: Colors.white,
                              ),
                            ),
                            const SizedBox(width: 9),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          np.title,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.w800,
                                            color: Colors.white,
                                          ),
                                        ),
                                      ),
                                      if (widget.onOpenNowPlaying != null)
                                        const Icon(
                                          Icons.keyboard_arrow_up_rounded,
                                          size: 16,
                                          color: Color(0xFFC084FC),
                                        ),
                                    ],
                                  ),
                                  Text(
                                    '${np.artist} • ${np.modeLabel}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 10,
                                      color: Colors.white54,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            IconButton(
                              visualDensity: VisualDensity.compact,
                              onPressed: widget.onTogglePlayPause,
                              icon: Icon(
                                np.isPlaying
                                    ? Icons.pause_circle_filled_rounded
                                    : Icons.play_circle_filled_rounded,
                                color: const Color(0xFFC084FC),
                                size: 28,
                              ),
                            ),
                            IconButton(
                              visualDensity: VisualDensity.compact,
                              onPressed: widget.onSkipNext,
                              icon: const Icon(
                                Icons.skip_next_rounded,
                                color: Colors.white70,
                                size: 22,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),

            // Airy Zwanane-style Bottom Composer Pill
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 4, 14, 12),
              child: Container(
                decoration: BoxDecoration(
                  color: const Color(0xFF111522),
                  borderRadius: BorderRadius.circular(24),
                  border: Border.all(color: Colors.white12, width: 1.2),
                ),
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                child: Row(
                  children: [
                    Tooltip(
                      message: 'Show Main Menu',
                      child: IconButton(
                        icon: const Icon(
                          Icons.grid_view_rounded,
                          size: 20,
                          color: Color(0xFFC084FC),
                        ),
                        onPressed: () =>
                            _send('menu:root', displayLabel: 'Main Menu'),
                      ),
                    ),
                    Expanded(
                      child: TextField(
                        controller: _inputCtrl,
                        focusNode: _focusNode,
                        onSubmitted: (val) => _send(val),
                        textInputAction: TextInputAction.send,
                        style: const TextStyle(
                          fontSize: 14,
                          color: Colors.white,
                        ),
                        decoration: InputDecoration(
                          hintText: _composerHint(),
                          hintStyle: const TextStyle(
                            fontSize: 13,
                            color: Colors.white38,
                          ),
                          border: InputBorder.none,
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 10,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Material(
                      color: const Color(0xFFA855F7),
                      borderRadius: BorderRadius.circular(18),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(18),
                        onTap: _isBusy ? null : () => _send(_inputCtrl.text),
                        child: const Padding(
                          padding: EdgeInsets.all(10),
                          child: Icon(
                            Icons.arrow_upward_rounded,
                            size: 18,
                            color: Colors.white,
                          ),
                        ),
                      ),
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

  Widget _buildMessageTurn(QLinkerMessage msg, {required bool showChips}) {
    if (msg.role == 'user') {
      return Padding(
        padding: const EdgeInsets.only(bottom: 14),
        child: Align(
          alignment: Alignment.centerRight,
          child: Container(
            constraints: const BoxConstraints(maxWidth: 320),
            padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 10),
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                colors: [Color(0xFFA855F7), Color(0xFF9333EA)],
              ),
              borderRadius: BorderRadius.circular(18).copyWith(
                bottomRight: const Radius.circular(5),
              ),
            ),
            child: Text(
              msg.text,
              style: const TextStyle(
                fontSize: 13.5,
                color: Colors.white,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            constraints: const BoxConstraints(maxWidth: 520),
            padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 12),
            decoration: BoxDecoration(
              color: const Color(0xFF111522),
              borderRadius: BorderRadius.circular(18).copyWith(
                topLeft: const Radius.circular(5),
              ),
              border: Border.all(color: Colors.white10),
            ),
            child: Text(
              msg.text,
              style: const TextStyle(
                fontSize: 13.5,
                height: 1.45,
                color: Colors.white,
              ),
            ),
          ),
          if (msg.cards.isNotEmpty) ...[
            const SizedBox(height: 10),
            if (msg.intent == 'recommend' && msg.cards.length > 1)
              _buildSmartFlowBox(msg.cards)
            else
              ...msg.cards.map(_buildCard),
          ],
          if (showChips && msg.chips.isNotEmpty) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: msg.chips.map(_buildQuickChip).toList(),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildSmartFlowBox(List<QLinkerCard> cards) {
    return ValueListenableBuilder<QLinkerNowPlayingSnapshot>(
      valueListenable: widget.nowPlayingListenable,
      builder: (_, np, _) {
        final online = widget.isGatewayOnline();
        return Container(
          margin: const EdgeInsets.only(bottom: 8),
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [Color(0xFF111C2D), Color(0xFF0E1322)],
            ),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: const Color(0xFF34D399).withValues(alpha: 0.36),
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Flow Header + Play Full Flow CTA
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                decoration: BoxDecoration(
                  color: const Color(0xFF10B981).withValues(alpha: 0.1),
                  border: const Border(
                    bottom: BorderSide(color: Colors.white10),
                  ),
                ),
                child: Row(
                  children: [
                    const Icon(
                      Icons.auto_awesome_rounded,
                      size: 15,
                      color: Color(0xFF6EE7B7),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        'PREDICTED FLOW • ${cards.length} TRACKS',
                        style: const TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 0.6,
                          color: Color(0xFF6EE7B7),
                        ),
                      ),
                    ),
                    Material(
                      color: Colors.transparent,
                      child: InkWell(
                        onTap: () => _handlePlayFlow(cards, startIndex: 0),
                        borderRadius: BorderRadius.circular(99),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 11,
                            vertical: 5,
                          ),
                          decoration: BoxDecoration(
                            gradient: const LinearGradient(
                              colors: [Color(0xFF10B981), Color(0xFF059669)],
                            ),
                            borderRadius: BorderRadius.circular(99),
                          ),
                          child: const Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.play_arrow_rounded,
                                  size: 14, color: Colors.white),
                              SizedBox(width: 3),
                              Text(
                                'Play Flow',
                                style: TextStyle(
                                  fontSize: 11,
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
              for (int i = 0; i < cards.length; i++) ...[
                _buildSmartFlowRow(cards, i, np, online),
                if (i < cards.length - 1)
                  const Divider(height: 1, thickness: 1, color: Colors.white10),
              ],
            ],
          ),
        );
      },
    );
  }

  Widget _buildSmartFlowRow(
    List<QLinkerCard> cards,
    int idx,
    QLinkerNowPlayingSnapshot np,
    bool online,
  ) {
    final card = cards[idx];
    final isCurrent = np.trackId == card.entityId;
    final liveTrack = widget.findTrackById(card.entityId);
    final offlineReady = liveTrack?.isAvailableOffline ?? card.isOfflineReady;
    final playable = offlineReady || online;

    return Material(
      color: isCurrent
          ? const Color(0xFFA855F7).withValues(alpha: 0.16)
          : (idx == 0
              ? const Color(0xFFA855F7).withValues(alpha: 0.06)
              : Colors.transparent),
      child: InkWell(
        onTap: () => _handlePlayFlow(cards, startIndex: idx),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(
            children: [
              Container(
                width: 26,
                height: 26,
                decoration: BoxDecoration(
                  gradient: idx == 0
                      ? const LinearGradient(
                          colors: [Color(0xFF10B981), Color(0xFFA855F7)],
                        )
                      : null,
                  color: idx == 0 ? null : Colors.white10,
                  borderRadius: BorderRadius.circular(8),
                ),
                alignment: Alignment.center,
                child: Text(
                  '${idx + 1}',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w900,
                    color: idx == 0 ? Colors.white : Colors.white70,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      card.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w800,
                        color: playable ? Colors.white : Colors.white54,
                      ),
                    ),
                    const SizedBox(height: 1),
                    Text(
                      card.subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 11, color: Colors.white60),
                    ),
                    if (card.flowReason != null && card.flowReason!.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        '↳ ${card.flowReason!}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600,
                          color: Color(0xFF6EE7B7),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 6),
              if (card.confidence != null)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: const Color(0xFF10B981).withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(7),
                  ),
                  child: Text(
                    '${card.confidence}%',
                    style: const TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w800,
                      color: Color(0xFF6EE7B7),
                    ),
                  ),
                ),
              IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: 'Queue Up Next',
                onPressed: () => _handleTrackCardQueue(card),
                icon: const Icon(
                  Icons.playlist_add_rounded,
                  size: 19,
                  color: Colors.white54,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildCard(QLinkerCard card) {
    if (card.kind == 'wishlist') {
      final isFetched = card.wishlistStatus == 'fetched';
      final accent = isFetched ? const Color(0xFF34D399) : const Color(0xFFEC4899);
      return Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 11),
          decoration: BoxDecoration(
            color: const Color(0xFF111522),
            borderRadius: BorderRadius.circular(15),
            border: Border.all(color: accent.withValues(alpha: 0.35)),
          ),
          child: Row(
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(
                  isFetched ? Icons.check_circle_rounded : Icons.bookmark_rounded,
                  size: 19,
                  color: accent,
                ),
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      card.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                        color: Colors.white,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      card.subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 11, color: Colors.white54),
                    ),
                  ],
                ),
              ),
              if (card.badge != null) ...[
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                  decoration: BoxDecoration(
                    color: accent.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    card.badge!,
                    style: TextStyle(
                      fontSize: 9.5,
                      fontWeight: FontWeight.w800,
                      color: accent,
                    ),
                  ),
                ),
                const SizedBox(width: 4),
              ],
              IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: 'Remove from Wishlist',
                icon: const Icon(Icons.delete_outline_rounded,
                    size: 18, color: Colors.white54),
                onPressed: () async {
                  await widget.engine.deleteWishlistItem(card.entityId);
                  if (!mounted) return;
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text('Removed "${card.title}" from Wishlist'),
                      behavior: SnackBarBehavior.floating,
                    ),
                  );
                  _send('cmd:wishlist_view', displayLabel: 'Refresh Wishlist');
                },
              ),
            ],
          ),
        ),
      );
    }

    // Track InstaPlay card
    return ValueListenableBuilder<QLinkerNowPlayingSnapshot>(
      valueListenable: widget.nowPlayingListenable,
      builder: (_, np, _) {
        final isCurrent = np.trackId == card.entityId;
        final isPlayingThis = isCurrent && np.isPlaying;
        final online = widget.isGatewayOnline();
        final liveTrack = widget.findTrackById(card.entityId);
        final offlineReady = liveTrack?.isAvailableOffline ?? card.isOfflineReady;
        final playable = offlineReady || online;

        final accent = isCurrent
            ? const Color(0xFFEC4899)
            : (card.sourceIntent == 'random'
                ? const Color(0xFF38BDF8)
                : (card.sourceIntent == 'recommend'
                    ? const Color(0xFF34D399)
                    : const Color(0xFFA855F7)));

        return Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: () => _handleTrackCardPlay(card),
              borderRadius: BorderRadius.circular(15),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: isCurrent
                      ? const Color(0xFFA855F7).withValues(alpha: 0.14)
                      : const Color(0xFF111522),
                  borderRadius: BorderRadius.circular(15),
                  border: Border.all(
                    color: isCurrent
                        ? const Color(0xFFA855F7)
                        : accent.withValues(alpha: 0.32),
                  ),
                ),
                child: Row(
                  children: [
                    // 1-Tap InstaPlay Circle Button
                    GestureDetector(
                      onTap: () {
                        if (isCurrent) {
                          widget.onTogglePlayPause();
                        } else {
                          _handleTrackCardPlay(card);
                        }
                      },
                      child: Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                          gradient: playable
                              ? LinearGradient(
                                  colors: [accent, const Color(0xFFEC4899)],
                                )
                              : null,
                          color: playable ? null : Colors.white10,
                          shape: BoxShape.circle,
                        ),
                        child: Icon(
                          isPlayingThis
                              ? Icons.pause_rounded
                              : Icons.play_arrow_rounded,
                          size: 22,
                          color: playable ? Colors.white : Colors.white38,
                        ),
                      ),
                    ),
                    const SizedBox(width: 11),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            card.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w800,
                              color: playable ? Colors.white : Colors.white54,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            card.subtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 11,
                              color: Colors.white60,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 6),
                    if (offlineReady)
                      const Padding(
                        padding: EdgeInsets.only(right: 4),
                        child: Icon(
                          Icons.bolt_rounded,
                          size: 15,
                          color: Color(0xFF34D399),
                        ),
                      ),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      tooltip: 'Queue Up Next',
                      onPressed: () => _handleTrackCardQueue(card),
                      icon: const Icon(
                        Icons.playlist_add_rounded,
                        size: 20,
                        color: Colors.white60,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildQuickChip(QLinkerQuickChip chip) {
    final isBack = chip.command == 'menu:root';
    final isWish = chip.iconKey == 'wishlist_add';
    final isRec = chip.iconKey == 'recommend';
    final accent = isBack
        ? Colors.white60
        : (isRec
            ? const Color(0xFF34D399)
            : (isWish ? const Color(0xFFEC4899) : const Color(0xFFC084FC)));

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () => _send(chip.command, displayLabel: chip.label),
        borderRadius: BorderRadius.circular(14),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: isBack
                ? const Color(0xFF141828)
                : accent.withValues(alpha: 0.14),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: isBack ? Colors.white12 : accent.withValues(alpha: 0.42),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(_chipIcon(chip.iconKey), size: 15, color: accent),
              const SizedBox(width: 6),
              Text(
                chip.label,
                style: const TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  color: Colors.white,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  IconData _chipIcon(String key) {
    switch (key) {
      case 'search':
        return Icons.search_rounded;
      case 'category':
        return Icons.category_rounded;
      case 'recommend':
        return Icons.auto_awesome_rounded;
      case 'random':
        return Icons.casino_rounded;
      case 'wishlist_add':
        return Icons.bookmark_add_rounded;
      case 'wishlist':
        return Icons.bookmarks_rounded;
      case 'stats':
        return Icons.bar_chart_rounded;
      case 'menu':
        return Icons.grid_view_rounded;
      default:
        return Icons.bolt_rounded;
    }
  }
}

