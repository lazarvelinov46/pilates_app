import 'package:cloud_firestore/cloud_firestore.dart';
import '../models/booking_model.dart';
import '../utils/read_logger.dart';

class BookingService {
  final FirebaseFirestore _db = FirebaseFirestore.instance;

  // ---------------- BOOK SESSION ----------------
  // Charges the oldest bookable promotion (earliest createdAt).
  // Stores `promotionCreatedAt` on the booking for precise refund routing.

  Future<void> bookSession({
    required String userId,
    required String sessionId,
  }) async {
    final sessionRef = _db.collection('sessions').doc(sessionId);
    final userRef = _db.collection('users').doc(userId);
    final bookingsRef = _db.collection('bookings');

    await _db.runTransaction((tx) async {
      // ── ALL READS FIRST ──────────────────────────────────────────────────
      final userSnap = await tx.get(userRef);
      final sessionSnap = await tx.get(sessionRef);
      ReadLogger.manual('bookSession.tx(user+session)', 2);

      final userData = userSnap.data()!;
      // Denormalized onto the booking so the admin attendees list needs no
      // per-attendee user read.
      final userName =
          '${userData['name'] ?? ''} ${userData['surname'] ?? ''}'.trim();
      final userEmail = userData['email'] as String? ?? '';

      // ── Session validation ───────────────────────────────────────────────
      if (!sessionSnap.exists) throw Exception('Session does not exist');

      final sessionData = sessionSnap.data()!;
      if (sessionData['active'] != true) {
        throw Exception('Session is no longer active');
      }

      final int capacity = sessionData['capacity'];
      final int bookedCount = sessionData['bookedCount'];
      if (bookedCount >= capacity) throw Exception('Session is full');

      final DateTime sessionStart =
          (sessionData['startsAt'] as Timestamp).toDate();

      if (DateTime.now().isAfter(sessionStart)) {
        throw Exception('Cannot book a session that has already started.');
      }

      // If nobody has booked yet, close booking 30 minutes before start.
      if (bookedCount == 0 &&
          sessionStart.difference(DateTime.now()).inMinutes < 30) {
        throw Exception(
          'Booking is closed. Sessions with no bookings cannot be reserved '
          'less than 30 minutes before they start.',
        );
      }

      // ── Load promotions (supports both new array and legacy single field) ──
      List<Map<String, dynamic>> promosRaw = [];
      if (userData['promotions'] != null) {
        promosRaw = (userData['promotions'] as List)
            .map((e) => Map<String, dynamic>.from(e as Map))
            .toList();
      } else if (userData['promotion'] != null) {
        promosRaw = [
          Map<String, dynamic>.from(userData['promotion'] as Map)
        ];
      }

      // Sort oldest-first.
      promosRaw.sort((a, b) {
        final aMs = a['createdAt'] != null
            ? (a['createdAt'] as Timestamp).millisecondsSinceEpoch
            : 0;
        final bMs = b['createdAt'] != null
            ? (b['createdAt'] as Timestamp).millisecondsSinceEpoch
            : 0;
        return aMs.compareTo(bMs);
      });

      // Find the first bookable promotion.
      // A promotion is bookable if the session starts before the promotion
      // expires (not when the booking is made) and sessions remain.
      int? targetIdx;
      for (int i = 0; i < promosRaw.length; i++) {
        final p = promosRaw[i];
        final expiresAt = (p['expiresAt'] as Timestamp).toDate();
        final total = p['totalSessions'] as int;
        final booked = p['booked'] as int;
        final attended = p['attended'] as int;
        if (!sessionStart.isAfter(expiresAt) &&
            total - booked - attended > 0) {
          targetIdx = i;
          break;
        }
      }

      // Duplicate-booking guard.
      final existing = await bookingsRef
          .where('userId', isEqualTo: userId)
          .where('sessionId', isEqualTo: sessionId)
          .where('status', isEqualTo: 'active')
          .limit(1)
          .loggedGet('bookSession.duplicateGuard');
      if (existing.docs.isNotEmpty) {
        throw Exception('You already booked this session');
      }

      final bookingRef = bookingsRef.doc();

      // ── TRIAL PATH: no bookable promotion found ──────────────────────────
      if (targetIdx == null) {
        final trialAlreadyUsed =
            userData['trialSessionUsed'] as bool? ?? false;
        if (trialAlreadyUsed) {
          throw Exception(
            'You have no active promotion and your free trial session '
            'has already been used.',
          );
        }

        tx.set(bookingRef, {
          'userId': userId,
          'sessionId': sessionId,
          'sessionStartsAt': sessionData['startsAt'],
          'createdAt': Timestamp.now(),
          'status': 'active',
          'reminderSent': false,
          'isTrialBooking': true,
          'attendanceRecorded': false,
          'userName': userName,
          'userEmail': userEmail,
          // No promotionCreatedAt — linked when promotion is assigned.
        });

        tx.update(sessionRef, {'bookedCount': bookedCount + 1});
        tx.update(userRef, {'trialSessionUsed': true});
        return;
      }

      // ── NORMAL PATH: charge the target promotion ─────────────────────────
      final targetPromo = promosRaw[targetIdx];
      final promoCreatedAt = targetPromo['createdAt'] as Timestamp?;

      promosRaw[targetIdx] = Map<String, dynamic>.from(targetPromo)
        ..['booked'] = (targetPromo['booked'] as int) + 1;

      tx.set(bookingRef, {
        'userId': userId,
        'sessionId': sessionId,
        'sessionStartsAt': sessionData['startsAt'],
        'createdAt': Timestamp.now(),
        'status': 'active',
        'reminderSent': false,
        'isTrialBooking': false,
        'attendanceRecorded': false,
        'userName': userName,
        'userEmail': userEmail,
        if (promoCreatedAt != null) 'promotionCreatedAt': promoCreatedAt,
      });

      tx.update(sessionRef, {'bookedCount': bookedCount + 1});

      final userUpdates = <String, dynamic>{'promotions': promosRaw};
      if (userData['promotion'] != null) {
        userUpdates['promotion'] = FieldValue.delete();
      }
      tx.update(userRef, userUpdates);
    });
  }

  // ---------------- CANCEL BOOKING ----------------
  // Refunds the credit to the exact promotion that was originally charged,
  // identified by `booking.promotionCreatedAt`.

  Future<void> cancelBooking({required Booking booking}) async {
    final bookingRef = _db.collection('bookings').doc(booking.id);
    final sessionRef = _db.collection('sessions').doc(booking.sessionId);
    final userRef = _db.collection('users').doc(booking.userId);

    await _db.runTransaction((tx) async {
      // ── ALL READS FIRST ──────────────────────────────────────────────────
      final bookingSnap = await tx.get(bookingRef);
      final sessionSnap = await tx.get(sessionRef);
      final userSnap = await tx.get(userRef);
      ReadLogger.manual('cancelBooking.tx(booking+session+user)', 3);

      // ── VALIDATION ───────────────────────────────────────────────────────
      if (!bookingSnap.exists) throw Exception('Booking not found');

      final bookingData = bookingSnap.data()!;
      if (bookingData['status'] != 'active') {
        throw Exception('Booking is already cancelled');
      }

      if (!sessionSnap.exists) throw Exception('Session not found');

      // ── WRITES ───────────────────────────────────────────────────────────
      final int bookedCount = sessionSnap['bookedCount'];

      tx.update(bookingRef, {
        'status': 'cancelled',
        'cancelledAt': Timestamp.now(),
      });

      tx.update(sessionRef, {
        'bookedCount': bookedCount > 0 ? bookedCount - 1 : 0,
      });

      if (!booking.canCancel()) return;

      final userData = userSnap.data()!;

      // ── Trial booking, not yet absorbed by a promotion ───────────────────
      if (booking.isTrialBooking && booking.promotionCreatedAt == null) {
        tx.update(userRef, {'trialSessionUsed': false});
        return;
      }

      // ── Regular path (or trial already absorbed → has promotionCreatedAt) ─
      if (userData['promotions'] != null &&
          booking.promotionCreatedAt != null) {
        final promosRaw = (userData['promotions'] as List)
            .map((e) => Map<String, dynamic>.from(e as Map))
            .toList();

        final targetMs = booking.promotionCreatedAt!.millisecondsSinceEpoch;
        final idx = promosRaw.indexWhere((p) {
          if (p['createdAt'] == null) return false;
          return (p['createdAt'] as Timestamp).millisecondsSinceEpoch ==
              targetMs;
        });

        if (idx != -1) {
          final current = promosRaw[idx]['booked'] as int;
          promosRaw[idx] = Map<String, dynamic>.from(promosRaw[idx])
            ..['booked'] = current > 0 ? current - 1 : 0;
          tx.update(userRef, {'promotions': promosRaw});
        }
      } else if (!booking.isTrialBooking) {
        // Legacy single-field path.
        tx.update(userRef, {
          'promotion.booked': FieldValue.increment(-1),
        });
      }
    });
  }

  // ---------------- QUERIES ----------------
  //
  // Every query here is bounded: by a time window, by a promotion, or by
  // limit(). None of them grows with the user's lifetime booking history.

  /// The user's future active bookings. A user only ever has a handful.
  /// Shared app-wide through [UserDataRepository]; don't call this from
  /// `build()`.
  Stream<List<Booking>> getUpcomingBookingsStream(String userId) {
    final now = Timestamp.fromDate(DateTime.now());
    return _db
        .collection('bookings')
        .where('userId', isEqualTo: userId)
        .where('status', isEqualTo: 'active')
        .where('sessionStartsAt', isGreaterThan: now)
        .orderBy('sessionStartsAt')
        .loggedSnapshots('user.upcomingBookings')
        .map((snap) =>
            snap.docs.map((d) => Booking.fromFirestore(d)).toList());
  }

  /// Future bookings the admin cancelled, shown as "Cancelled by Studio".
  /// Index: bookings | userId ASC, status ASC, sessionStartsAt ASC
  Stream<List<Booking>> getAdminCancelledUpcomingStream(String userId) {
    final now = Timestamp.fromDate(DateTime.now());
    return _db
        .collection('bookings')
        .where('userId', isEqualTo: userId)
        .where('status', isEqualTo: 'cancelled_by_admin')
        .where('sessionStartsAt', isGreaterThan: now)
        .orderBy('sessionStartsAt')
        .loggedSnapshots('user.adminCancelledUpcoming')
        .map((snap) =>
            snap.docs.map((d) => Booking.fromFirestore(d)).toList());
  }

  /// The single most recent past booking (Home "Last session" card).
  /// Index: bookings | userId ASC, status ASC, sessionStartsAt DESC
  Future<Booking?> getLastCompletedBooking(String userId) async {
    final snap = await _db
        .collection('bookings')
        .where('userId', isEqualTo: userId)
        .where('status', isEqualTo: 'active')
        .where('sessionStartsAt',
            isLessThan: Timestamp.fromDate(DateTime.now()))
        .orderBy('sessionStartsAt', descending: true)
        .limit(1)
        .loggedGet('home.lastCompletedBooking');
    if (snap.docs.isEmpty) return null;
    return Booking.fromFirestore(snap.docs.first);
  }

  /// Past bookings charged to the promotion created at [promotionCreatedAt].
  /// Bounded by the promotion's size. Matches on a 1 ms window because the
  /// app has always compared these timestamps at millisecond precision.
  /// Index: bookings | userId ASC, status ASC, promotionCreatedAt ASC
  Future<List<Booking>> getCompletedBookingsForPromotion(
    String userId,
    DateTime promotionCreatedAt,
  ) async {
    final ms = promotionCreatedAt.millisecondsSinceEpoch;
    final snap = await _db
        .collection('bookings')
        .where('userId', isEqualTo: userId)
        .where('status', isEqualTo: 'active')
        .where('promotionCreatedAt',
            isGreaterThanOrEqualTo: Timestamp.fromMillisecondsSinceEpoch(ms))
        .where('promotionCreatedAt',
            isLessThan: Timestamp.fromMillisecondsSinceEpoch(ms + 1))
        .loggedGet('home.completedForPromotion');
    final now = DateTime.now();
    return snap.docs
        .map((d) => Booking.fromFirestore(d))
        .where((b) => b.sessionStartsAt.isBefore(now))
        .toList()
      ..sort((a, b) => b.sessionStartsAt.compareTo(a.sessionStartsAt));
  }

  /// Most recent past bookings without a promotion link (legacy single-field
  /// promotions). Firestore can't query "field missing", so this reads a
  /// bounded page and filters on the client.
  Future<List<Booking>> getRecentLegacyCompletedBookings(String userId,
      {int limit = 30}) async {
    final snap = await _db
        .collection('bookings')
        .where('userId', isEqualTo: userId)
        .where('status', isEqualTo: 'active')
        .where('sessionStartsAt',
            isLessThan: Timestamp.fromDate(DateTime.now()))
        .orderBy('sessionStartsAt', descending: true)
        .limit(limit)
        .loggedGet('home.legacyCompleted');
    return snap.docs
        .map((d) => Booking.fromFirestore(d))
        .where((b) => b.promotionCreatedAt == null)
        .toList();
  }

  /// Real-time stream of all active bookings for one session (≤ capacity).
  /// Used by the admin attendees screen.
  Stream<List<Booking>> getBookingsForSession(String sessionId) {
    return _db
        .collection('bookings')
        .where('sessionId', isEqualTo: sessionId)
        .where('status', isEqualTo: 'active')
        .loggedSnapshots('admin.sessionAttendees')
        .map((snap) =>
            snap.docs.map((d) => Booking.fromFirestore(d)).toList());
  }
}
