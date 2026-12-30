import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

/// Native Camera QR Scanner for MSpot Music.
/// Scans `mspot://pair?...` or `gateway://pair?...` from PC for instant LAN pairing/reconnect
/// without touching any cached songs or local SQLite database.
class MSpotQrScanScreen extends StatefulWidget {
  final Future<Map<String, dynamic>> Function(String raw) onPairRaw;
  final Future<bool> Function() onAutoDiscover;
  final List<String> recentHosts;
  final String currentHost;

  const MSpotQrScanScreen({
    super.key,
    required this.onPairRaw,
    required this.onAutoDiscover,
    required this.recentHosts,
    required this.currentHost,
  });

  @override
  State<MSpotQrScanScreen> createState() => _MSpotQrScanScreenState();
}

class _MSpotQrScanScreenState extends State<MSpotQrScanScreen> {
  final MobileScannerController _scanner = MobileScannerController(
    detectionSpeed: DetectionSpeed.normal,
    facing: CameraFacing.back,
    torchEnabled: false,
  );

  bool _handling = false;
  bool _torchOn = false;
  String? _statusBanner;
  bool _statusIsError = false;

  @override
  void dispose() {
    _scanner.dispose();
    super.dispose();
  }

  Future<void> _handleRawCode(String raw) async {
    if (_handling) return;
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return;

    setState(() {
      _handling = true;
      _statusIsError = false;
      _statusBanner = 'Linking MSpot to Gateway over Wi-Fi...';
    });
    HapticFeedback.mediumImpact();

    final res = await widget.onPairRaw(trimmed);
    if (!mounted) return;

    if (res['ok'] == true) {
      HapticFeedback.lightImpact();
      Navigator.of(context).pop(res);
    } else {
      setState(() {
        _statusIsError = true;
        _statusBanner = res['error']?.toString() ?? 'Could not connect to Gateway';
      });
      await Future<void>.delayed(const Duration(milliseconds: 1600));
      if (mounted) {
        setState(() => _handling = false);
      }
    }
  }

  void _openManualHostDialog() {
    final ctrl = TextEditingController(
      text: widget.currentHost.contains('notak.mphathisi.com') ? '' : widget.currentHost,
    );
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF111522),
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        title: const Text(
          'Enter Gateway IP Manually',
          style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Type the LAN IP shown on MSpot PC (e.g. 10.130.18.179). Your cached songs stay untouched.',
              style: TextStyle(color: Colors.white60, fontSize: 12.5),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: ctrl,
              keyboardType: TextInputType.url,
              autofocus: true,
              style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
              decoration: InputDecoration(
                hintText: '10.130.18.179',
                hintStyle: const TextStyle(color: Colors.white30),
                filled: true,
                fillColor: const Color(0xFF07090F),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: const BorderSide(color: Colors.white12),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: const BorderSide(color: Color(0xFFA855F7), width: 1.5),
                ),
              ),
              onSubmitted: (val) async {
                Navigator.pop(ctx);
                if (val.trim().isNotEmpty) await _handleRawCode(val);
              },
            ),
            if (widget.recentHosts.isNotEmpty) ...[
              const SizedBox(height: 12),
              const Text(
                'Recent Gateways',
                style: TextStyle(color: Colors.white54, fontSize: 11.5, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final h in widget.recentHosts.take(4))
                    ActionChip(
                      label: Text(
                        h,
                        style: const TextStyle(color: Colors.white, fontSize: 11.5, fontWeight: FontWeight.w600),
                      ),
                      backgroundColor: const Color(0xFF1B2034),
                      side: const BorderSide(color: Colors.white12),
                      onPressed: () {
                        Navigator.pop(ctx);
                        _handleRawCode(h);
                      },
                    ),
                ],
              ),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel', style: TextStyle(color: Colors.white60)),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFFA855F7),
              foregroundColor: Colors.white,
            ),
            onPressed: () async {
              final text = ctrl.text.trim();
              Navigator.pop(ctx);
              if (text.isNotEmpty) await _handleRawCode(text);
            },
            child: const Text('Connect'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF07090F),
      appBar: AppBar(
        backgroundColor: const Color(0xFF07090F),
        foregroundColor: Colors.white,
        elevation: 0,
        title: const Text(
          'Scan MSpot PC QR',
          style: TextStyle(fontWeight: FontWeight.w800, fontSize: 17),
        ),
        actions: [
          IconButton(
            tooltip: _torchOn ? 'Turn off flash' : 'Turn on flash',
            icon: Icon(
              _torchOn ? Icons.flash_on_rounded : Icons.flash_off_rounded,
              color: _torchOn ? Colors.amberAccent : Colors.white,
            ),
            onPressed: () async {
              await _scanner.toggleTorch();
              if (mounted) setState(() => _torchOn = !_torchOn);
            },
          ),
        ],
      ),
      body: Stack(
        fit: StackFit.expand,
        children: [
          MobileScanner(
            controller: _scanner,
            onDetect: (capture) {
              if (_handling) return;
              for (final b in capture.barcodes) {
                final raw = b.rawValue;
                if (raw != null && raw.trim().isNotEmpty) {
                  _handleRawCode(raw);
                  break;
                }
              }
            },
          ),
          IgnorePointer(
            child: CustomPaint(painter: _MSpotScannerOverlayPainter()),
          ),
          Positioned(
            top: 22,
            left: 24,
            right: 24,
            child: Center(
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                decoration: BoxDecoration(
                  color: const Color(0xDD07090F),
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(color: Colors.white24),
                ),
                child: const Text(
                  'Point camera at MSpot PC or Gateway QR code',
                  style: TextStyle(color: Colors.white, fontSize: 12.5, fontWeight: FontWeight.w700),
                ),
              ),
            ),
          ),
          Positioned(
            left: 20,
            right: 20,
            bottom: 24,
            child: SafeArea(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (_statusBanner != null)
                    Container(
                      width: double.infinity,
                      margin: const EdgeInsets.only(bottom: 12),
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                      decoration: BoxDecoration(
                        color: _statusIsError ? const Color(0xEE450A0A) : const Color(0xEE111522),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: _statusIsError ? Colors.redAccent : const Color(0xFF10B981),
                        ),
                      ),
                      child: Row(
                        children: [
                          if (!_statusIsError)
                            const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                strokeWidth: 2.2,
                                color: Color(0xFF10B981),
                              ),
                            )
                          else
                            const Icon(Icons.error_outline_rounded, color: Colors.redAccent, size: 18),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              _statusBanner!,
                              style: const TextStyle(color: Colors.white, fontSize: 12.5, fontWeight: FontWeight.w700),
                            ),
                          ),
                        ],
                      ),
                    ),
                  Row(
                    children: [
                      Expanded(
                        child: FilledButton.icon(
                          style: FilledButton.styleFrom(
                            backgroundColor: const Color(0xFF1B2034),
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(vertical: 13),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                          ),
                          onPressed: _openManualHostDialog,
                          icon: const Icon(Icons.keyboard_rounded, size: 18),
                          label: const Text('Type IP', style: TextStyle(fontWeight: FontWeight.w700)),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: FilledButton.icon(
                          style: FilledButton.styleFrom(
                            backgroundColor: const Color(0xFFA855F7),
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(vertical: 13),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                          ),
                          onPressed: _handling
                              ? null
                              : () async {
                                  setState(() {
                                    _handling = true;
                                    _statusIsError = false;
                                    _statusBanner = 'Scanning Wi-Fi via UDP radar...';
                                  });
                                  final nav = Navigator.of(context);
                                  final ok = await widget.onAutoDiscover();
                                  if (!mounted) return;
                                  if (ok) {
                                    nav.pop({'ok': true});
                                  } else {
                                    setState(() {
                                      _handling = false;
                                      _statusIsError = true;
                                      _statusBanner = 'No UDP reply — scan PC QR or type IP';
                                    });
                                  }
                                },
                          icon: const Icon(Icons.radar_rounded, size: 18),
                          label: const Text('Auto-Find', style: TextStyle(fontWeight: FontWeight.w700)),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _MSpotScannerOverlayPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final side = (size.shortestSide * 0.66).clamp(210.0, 300.0);
    final rect = Rect.fromCenter(
      center: Offset(size.width * 0.5, size.height * 0.45),
      width: side,
      height: side,
    );
    final rrect = RRect.fromRectAndRadius(rect, const Radius.circular(22));

    final bgPath = Path()
      ..addRect(Offset.zero & size)
      ..addRRect(rrect)
      ..fillType = PathFillType.evenOdd;
    canvas.drawPath(bgPath, Paint()..color = const Color(0x9907090F));

    final bracket = Paint()
      ..color = const Color(0xFFA855F7)
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;

    const len = 28.0;
    const r = 18.0;
    canvas.drawPath(
      Path()
        ..moveTo(rect.left, rect.top + len)
        ..lineTo(rect.left, rect.top + r)
        ..quadraticBezierTo(rect.left, rect.top, rect.left + r, rect.top)
        ..lineTo(rect.left + len, rect.top),
      bracket,
    );
    canvas.drawPath(
      Path()
        ..moveTo(rect.right - len, rect.top)
        ..lineTo(rect.right - r, rect.top)
        ..quadraticBezierTo(rect.right, rect.top, rect.right, rect.top + r)
        ..lineTo(rect.right, rect.top + len),
      bracket,
    );
    canvas.drawPath(
      Path()
        ..moveTo(rect.left, rect.bottom - len)
        ..lineTo(rect.left, rect.bottom - r)
        ..quadraticBezierTo(rect.left, rect.bottom, rect.left + r, rect.bottom)
        ..lineTo(rect.left + len, rect.bottom),
      bracket,
    );
    canvas.drawPath(
      Path()
        ..moveTo(rect.right - len, rect.bottom)
        ..lineTo(rect.right - r, rect.bottom)
        ..quadraticBezierTo(rect.right, rect.bottom, rect.right, rect.bottom - r)
        ..lineTo(rect.right, rect.bottom - len),
      bracket,
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

