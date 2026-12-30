import 'package:flutter_test/flutter_test.dart';
import 'package:mspot_flutter/review_service.dart';

void main() {
  group('ReviewCooldownGuard — Clean Single-Cooldown Anti-Spam', () {
    const guard = ReviewCooldownGuard(
      cooldownDuration: Duration(seconds: 120),
    );

    test('allows immediate first submission with valid stars and message', () {
      final res = guard.validate(
        rating: 5,
        message: 'Swipe feels super smooth now!',
        lastSubmittedAt: null,
      );
      expect(res.allowed, isTrue);
      expect(res.remainingCooldown, Duration.zero);
    });

    test('rejects invalid star ratings and empty messages', () {
      final noStars = guard.validate(
        rating: 0,
        message: 'Great app',
        lastSubmittedAt: null,
      );
      expect(noStars.allowed, isFalse);

      final tooManyStars = guard.validate(
        rating: 6,
        message: 'Great app',
        lastSubmittedAt: null,
      );
      expect(tooManyStars.allowed, isFalse);

      final emptyMsg = guard.validate(
        rating: 4,
        message: '   ',
        lastSubmittedAt: null,
      );
      expect(emptyMsg.allowed, isFalse);
    });

    test('enforces single 120s cooldown and allows unlimited subsequent reviews once expired', () {
      final t0 = DateTime.utc(2026, 12, 19, 20, 0, 0);

      // 30 seconds later -> blocked with 90s remaining
      final blocked = guard.validate(
        rating: 4,
        message: 'Another note',
        lastSubmittedAt: t0,
        now: t0.add(const Duration(seconds: 30)),
      );
      expect(blocked.allowed, isFalse);
      expect(blocked.remainingCooldown, const Duration(seconds: 90));

      // 119 seconds later -> still 1s remaining
      final almostDone = guard.validate(
        rating: 4,
        message: 'ok',
        lastSubmittedAt: t0,
        now: t0.add(const Duration(seconds: 119)),
      );
      expect(almostDone.allowed, isFalse);
      expect(almostDone.remainingCooldown, const Duration(seconds: 1));

      // 120 seconds later -> allowed again cleanly (even with short or similar text — no extra restrictions!)
      final allowedAgain = guard.validate(
        rating: 4,
        message: 'ok',
        lastSubmittedAt: t0,
        now: t0.add(const Duration(seconds: 120)),
      );
      expect(allowedAgain.allowed, isTrue);
      expect(allowedAgain.remainingCooldown, Duration.zero);
    });

    test('formats cooldown durations cleanly for UI countdown', () {
      expect(ReviewCooldownGuard.formatCooldown(const Duration(seconds: 120)), '2m 00s');
      expect(ReviewCooldownGuard.formatCooldown(const Duration(seconds: 65)), '1m 05s');
      expect(ReviewCooldownGuard.formatCooldown(const Duration(seconds: 42)), '42s');
      expect(ReviewCooldownGuard.formatCooldown(Duration.zero), '0s');
    });
  });
}
