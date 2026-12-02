import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../../core/theme/app_theme.dart';
import '../../core/utils/iterables.dart';
import '../../data/app_store.dart';
import '../../models/booking_model.dart';
import '../../providers/app_providers.dart';

class QrScannerScreen extends ConsumerStatefulWidget {
  const QrScannerScreen({super.key});

  @override
  ConsumerState<QrScannerScreen> createState() => _QrScannerScreenState();
}

class _QrScannerScreenState extends ConsumerState<QrScannerScreen> {
  final _tokenController = TextEditingController();
  final _scanner = MobileScannerController(
    detectionSpeed: DetectionSpeed.noDuplicates,
  );
  bool _torchOn = false;
  bool _verifying = false;
  ScanResult? _result;
  String? _lastToken;
  DateTime _lastTokenAt = DateTime.fromMillisecondsSinceEpoch(0);

  @override
  void dispose() {
    _tokenController.dispose();
    unawaited(_scanner.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(currentUserProvider);
    final state = ref.watch(appStoreProvider);
    final venue =
        firstWhereOrNull(
          state.venues,
          (candidate) => user != null && user.manages(candidate.id),
        ) ??
        (state.venues.isEmpty ? null : state.venues.first);
    if (venue == null) {
      return Scaffold(
        backgroundColor: const Color(0xFF0B1512),
        appBar: AppBar(
          backgroundColor: const Color(0xFF0B1512),
          foregroundColor: Colors.white,
          title: const Text('Scan Pass'),
        ),
        body: Center(
          child: state.isLoading
              ? const CircularProgressIndicator()
              : const Text(
                  'No venue is assigned to this account.',
                  style: TextStyle(color: Colors.white54),
                ),
        ),
      );
    }

    return Scaffold(
      backgroundColor: const Color(0xFF0B1512),
      appBar: AppBar(
        backgroundColor: const Color(0xFF0B1512),
        foregroundColor: Colors.white,
        title: const Text(
          'Scan Pass',
          style: TextStyle(fontWeight: FontWeight.w800, fontSize: 18),
        ),
        actions: [
          IconButton(
            tooltip: 'Toggle torch',
            onPressed: _toggleTorch,
            icon: Icon(_torchOn ? Icons.flashlight_on : Icons.flashlight_off),
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
        children: [
          Center(
            child: Container(
              width: 260,
              height: 260,
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.04),
                borderRadius: BorderRadius.circular(24),
                border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
              ),
              clipBehavior: Clip.antiAlias,
              child: Stack(
                fit: StackFit.expand,
                alignment: Alignment.center,
                children: [
                  MobileScanner(
                    controller: _scanner,
                    onDetect: (capture) => _onDetect(capture, venue.id),
                    errorBuilder: (context, error) => _CameraMessage(
                      icon: Icons.no_photography_outlined,
                      message:
                          error.errorDetails?.message ??
                          'Camera unavailable. Paste the token below.',
                    ),
                    placeholderBuilder: (context) => const _CameraMessage(
                      icon: Icons.qr_code_scanner,
                      message: 'Starting camera…',
                    ),
                  ),
                  IgnorePointer(
                    child: Padding(
                      padding: const EdgeInsets.all(20),
                      child: CustomPaint(
                        painter: _ReticlePainter(
                          color: _torchOn ? AppTheme.lime : Colors.white70,
                        ),
                      ),
                    ),
                  ),
                  Positioned(
                    left: 12,
                    right: 12,
                    bottom: 10,
                    child: Text(
                      'Align the pass inside the frame',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.6),
                        fontSize: 10,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 8),
          Center(
            child: Text(
              '${venue.name} · offline roster ready',
              style: const TextStyle(color: Colors.white38, fontSize: 11),
            ),
          ),
          const SizedBox(height: 20),
          const Text(
            'Pass token',
            style: TextStyle(
              color: Colors.white70,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 6),
          TextField(
            controller: _tokenController,
            maxLines: 3,
            minLines: 1,
            style: const TextStyle(color: Colors.white, fontSize: 12),
            decoration: InputDecoration(
              hintText: 'Scan a pass or paste its token here',
              hintStyle: const TextStyle(color: Colors.white30, fontSize: 12),
              filled: true,
              fillColor: Colors.white.withValues(alpha: 0.06),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(16),
                borderSide: BorderSide.none,
              ),
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: FilledButton(
                  onPressed: _verifying ? null : () => _validate(venue.id),
                  child: _verifying
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Text('Validate token'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.white,
                    side: BorderSide(
                      color: Colors.white.withValues(alpha: 0.24),
                    ),
                  ),
                  onPressed: () => _useDemoToken(state.bookings, venue.id),
                  child: const Text('Use current pass'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 20),
          if (_result != null) _ResultBanner(result: _result!),
          const SizedBox(height: 20),
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.04),
              borderRadius: BorderRadius.circular(16),
            ),
            child: const Text(
              'Signed passes are verified locally with Ed25519, then checked against '
              'the cached roster. Check-ins queue offline and sync when the camera '
              'device reconnects.',
              style: TextStyle(
                color: Colors.white38,
                fontSize: 11,
                height: 1.5,
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _useDemoToken(List<Booking> bookings, String facilityId) {
    final booking = firstWhereOrNull(
      bookings,
      (candidate) =>
          candidate.facilityId == facilityId &&
          candidate.status == BookingStatus.verified &&
          candidate.qrToken != null,
    );
    if (booking == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('No verified pass for this club yet.')),
      );
      return;
    }
    setState(() {
      _tokenController.text = booking.qrToken!;
      _result = null;
    });
    unawaited(_validate(facilityId));
  }

  Future<void> _onDetect(BarcodeCapture capture, String facilityId) async {
    if (capture.barcodes.isEmpty) return;
    final token = capture.barcodes.first.rawValue?.trim();
    if (token == null || token.isEmpty) return;
    final now = DateTime.now();
    if (token == _lastToken &&
        now.difference(_lastTokenAt) < const Duration(seconds: 3)) {
      return;
    }
    _lastToken = token;
    _lastTokenAt = now;
    _tokenController.text = token;
    await _validate(facilityId);
  }

  Future<void> _toggleTorch() async {
    try {
      await _scanner.toggleTorch();
      if (!mounted) return;
      setState(() => _torchOn = _scanner.value.torchState == TorchState.on);
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Torch unavailable: $error')),
      );
    }
  }

  Future<void> _validate(String facilityId) async {
    final token = _tokenController.text.trim();
    if (token.isEmpty) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Paste a token first.')));
      return;
    }
    if (facilityId.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Open this screen from a club workspace.')),
      );
      return;
    }
    if (_verifying) return;
    setState(() {
      _verifying = true;
      _result = null;
    });
    try {
      final result = await ref
          .read(appStoreProvider.notifier)
          .scanToken(token: token, facilityId: facilityId);
      if (!mounted) return;
      setState(() => _result = result);
    } finally {
      if (mounted) setState(() => _verifying = false);
    }
  }
}

class _CameraMessage extends StatelessWidget {
  const _CameraMessage({required this.icon, required this.message});

  final IconData icon;
  final String message;

  @override
  Widget build(BuildContext context) {
    return Container(
      color: Colors.black,
      alignment: Alignment.center,
      padding: const EdgeInsets.all(20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 42, color: Colors.white24),
          const SizedBox(height: 10),
          Text(
            message,
            textAlign: TextAlign.center,
            style: const TextStyle(color: Colors.white38, fontSize: 11),
          ),
        ],
      ),
    );
  }
}

class _ResultBanner extends StatelessWidget {
  const _ResultBanner({required this.result});

  final ScanResult result;

  @override
  Widget build(BuildContext context) {
    final color = switch (result.outcome) {
      ScanOutcome.valid => AppTheme.lime,
      ScanOutcome.offlineQueued => const Color(0xFF8AB4F8),
      ScanOutcome.alreadyCheckedIn => const Color(0xFF8AB4F8),
      ScanOutcome.unverified => const Color(0xFFFFC46B),
      _ => const Color(0xFFFF8A80),
    };
    final icon = result.isSuccess ? Icons.check_circle : Icons.error_outline;

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: color),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  result.isSuccess ? 'Valid pass' : 'Scan rejected',
                  style: TextStyle(color: color, fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 2),
                Text(
                  result.message,
                  style: const TextStyle(
                    color: Colors.white70,
                    fontSize: 12,
                    height: 1.4,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ReticlePainter extends CustomPainter {
  const _ReticlePainter({required this.color});

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 3
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;

    const corner = 34.0;
    final left = 0.0;
    final top = 0.0;
    final right = size.width;
    final bottom = size.height;

    canvas.drawPath(
      Path()
        ..moveTo(left, top + corner)
        ..lineTo(left, top)
        ..lineTo(left + corner, top),
      paint,
    );
    canvas.drawPath(
      Path()
        ..moveTo(right - corner, top)
        ..lineTo(right, top)
        ..lineTo(right, top + corner),
      paint,
    );
    canvas.drawPath(
      Path()
        ..moveTo(left, bottom - corner)
        ..lineTo(left, bottom)
        ..lineTo(left + corner, bottom),
      paint,
    );
    canvas.drawPath(
      Path()
        ..moveTo(right - corner, bottom)
        ..lineTo(right, bottom)
        ..lineTo(right, bottom - corner),
      paint,
    );
  }

  @override
  bool shouldRepaint(covariant _ReticlePainter oldDelegate) =>
      oldDelegate.color != color;
}
