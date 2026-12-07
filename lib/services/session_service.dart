import 'package:cloud_firestore/cloud_firestore.dart';
import '../models/session_model.dart';
import '../utils/read_logger.dart';

class SessionService {
  final FirebaseFirestore _db = FirebaseFirestore.instance;

  /// How far ahead regular users can browse and book.
  static const int bookingWindowDays = 14;

  /// Real-time stream of active sessions from the start of today through
  /// [bookingWindowDays] days ahead. The Book tab opens ONE listener on this
  /// window and filters per day on the client, so switching days costs no
  /// reads and calendar dots come from the same data. Spot counts
  /// (`bookedCount`) stay live: 1 read per booking/cancel in the window.
  /// Index: sessions | active ASC, startsAt ASC
  Stream<List<Session>> streamBookableWindow() {
    final now = DateTime.now();
    final from = DateTime(now.year, now.month, now.day);
    final to = from.add(const Duration(days: bookingWindowDays + 1));
    return _db
        .collection('sessions')
        .where('active', isEqualTo: true)
        .where('startsAt', isGreaterThanOrEqualTo: Timestamp.fromDate(from))
        .where('startsAt', isLessThan: Timestamp.fromDate(to))
        .orderBy('startsAt')
        .loggedSnapshots('book.sessionWindow')
        .map((snap) => snap.docs
            .where((d) => d.data()['startsAt'] != null)
            .map((d) => Session.fromFirestore(d))
            .toList());
  }

  /// Admin calendar: every session (active or cancelled) in the month that
  /// starts at [month]. Re-created only when the admin changes month.
  Stream<List<Session>> streamSessionsForMonth(DateTime month) {
    final from = DateTime(month.year, month.month);
    final to = DateTime(month.year, month.month + 1);
    return _db
        .collection('sessions')
        .where('startsAt', isGreaterThanOrEqualTo: Timestamp.fromDate(from))
        .where('startsAt', isLessThan: Timestamp.fromDate(to))
        .orderBy('startsAt')
        .loggedSnapshots('admin.sessionsMonth')
        .map((snap) => snap.docs.map((d) => Session.fromFirestore(d)).toList());
  }

  /// Get the next [limit] upcoming sessions that aren't full.
  /// Used for the quick-booking section on the Home screen.
  Future<List<Session>> getUpcomingSessions({int limit = 3}) async {
    final now = DateTime.now();

    final snap = await _db
        .collection('sessions')
        .where('active', isEqualTo: true)
        .where('startsAt', isGreaterThan: Timestamp.fromDate(now))
        .orderBy('startsAt')
        .limit(limit * 3) // fetch more so we can filter full sessions client-side
        .loggedGet('home.quickBookSessions');

    final sessions = snap.docs
        .where((d) => d.data()['startsAt'] != null)
        .map((d) => Session.fromFirestore(d))
        .where((s) => s.bookedCount < s.capacity)
        .take(limit)
        .toList();

    return sessions;
  }

  Future<void> createSession({
    required DateTime startsAt,
    required DateTime endsAt,
    required int capacity,
  }) async {
    // Fetch all active sessions on the same day and check for overlap.
    final startOfDay = DateTime(startsAt.year, startsAt.month, startsAt.day);
    final endOfDay = startOfDay.add(const Duration(days: 1));

    final snap = await _db
        .collection('sessions')
        .where('active', isEqualTo: true)
        .where('startsAt', isGreaterThanOrEqualTo: Timestamp.fromDate(startOfDay))
        .where('startsAt', isLessThan: Timestamp.fromDate(endOfDay))
        .loggedGet('admin.createSession.overlapCheck');

    final hasOverlap = snap.docs.any((doc) {
      final existingStart = (doc['startsAt'] as Timestamp).toDate();
      final existingEnd = (doc['endsAt'] as Timestamp).toDate();
      // Two intervals [a,b) and [c,d) overlap when a < d && c < b.
      return startsAt.isBefore(existingEnd) && existingStart.isBefore(endsAt);
    });

    if (hasOverlap) {
      throw Exception('This time slot overlaps with an existing session.');
    }

    await _db.collection('sessions').add({
      'startsAt': Timestamp.fromDate(startsAt),
      'endsAt': Timestamp.fromDate(endsAt),
      'capacity': capacity,
      'bookedCount': 0,
      'active': true,
      'createdAt': Timestamp.fromDate(DateTime.now()),
    });
  }

  Future<void> updateSession({
    required String sessionId,
    required DateTime startsAt,
    required int capacity,
  }) async {
    await _db.collection('sessions').doc(sessionId).update({
      'startsAt': Timestamp.fromDate(startsAt),
      'capacity': capacity,
    });
  }

  Future<void> deactivateSession(String sessionId) async {
    await _db.collection('sessions').doc(sessionId).update({
      'active': false,
    });
  }

  /// Cancels a session as admin: marks every active booking as
  /// cancelled_by_admin, refunds the credit back to the correct promotion
  /// (checking both active promotions and promotionHistory), then deactivates
  /// the session. Runs entirely client-side — no Cloud Function needed.
  Future<void> cancelSessionByAdmin(String sessionId) async {
    final bookingsSnap = await _db
        .collection('bookings')
        .where('sessionId', isEqualTo: sessionId)
        .where('status', isEqualTo: 'active')
        .loggedGet('admin.cancelSession.bookings');

    for (final bookingDoc in bookingsSnap.docs) {
      final bookingData = bookingDoc.data();
      final userId = bookingData['userId'] as String;
      final userRef = _db.collection('users').doc(userId);
      final isTrialBooking = bookingData['isTrialBooking'] == true;
      final promoCreatedAt = bookingData['promotionCreatedAt'] as Timestamp?;

      await _db.runTransaction((tx) async {
        final userSnap = await tx.get(userRef);
        ReadLogger.manual('admin.cancelSession.tx(user)', 1);
        if (!userSnap.exists) return;

        final userData = userSnap.data()!;

        tx.update(bookingDoc.reference, {
          'status': 'cancelled_by_admin',
          'cancelledAt': Timestamp.fromDate(DateTime.now()),
          'cancelledByAdmin': true,
        });

        // Trial booking not yet absorbed by a promotion.
        if (isTrialBooking && promoCreatedAt == null) {
          tx.update(userRef, {'trialSessionUsed': false});
          return;
        }

        if (promoCreatedAt != null) {
          final targetMs = promoCreatedAt.millisecondsSinceEpoch;

          // First look in the active promotions array.
          if (userData['promotions'] != null) {
            final promos = (userData['promotions'] as List)
                .map((e) => Map<String, dynamic>.from(e as Map))
                .toList();

            final idx = promos.indexWhere((p) =>
                p['createdAt'] is Timestamp &&
                (p['createdAt'] as Timestamp).millisecondsSinceEpoch ==
                    targetMs);

            if (idx != -1) {
              final current = (promos[idx]['booked'] as int? ?? 0);
              promos[idx] = {
                ...promos[idx],
                'booked': (current - 1).clamp(0, 999),
              };
              tx.update(userRef, {'promotions': promos});
              return;
            }
          }

          // Not in active promotions — check promotionHistory (can happen when
          // a promotion is expired & fully booked/attended, so it gets archived
          // by syncAttendedSessions even while a future session is still booked).
          if (userData['promotionHistory'] != null) {
            final history = (userData['promotionHistory'] as List)
                .map((e) => Map<String, dynamic>.from(e as Map))
                .toList();

            final idx = history.indexWhere((p) =>
                p['createdAt'] is Timestamp &&
                (p['createdAt'] as Timestamp).millisecondsSinceEpoch ==
                    targetMs);

            if (idx != -1) {
              final current = (history[idx]['booked'] as int? ?? 0);
              final restored = {
                ...history[idx],
                'booked': (current - 1).clamp(0, 999),
              };
              history.removeAt(idx);

              final activePromos = userData['promotions'] != null
                  ? (userData['promotions'] as List)
                      .map((e) => Map<String, dynamic>.from(e as Map))
                      .toList()
                  : <Map<String, dynamic>>[];
              activePromos.add(restored);

              tx.update(userRef, {
                'promotions': activePromos,
                'promotionHistory': history,
              });
              return;
            }
          }
        } else if (userData['promotion'] != null && !isTrialBooking) {
          // Legacy single-field path.
          tx.update(userRef, {
            'promotion.booked': FieldValue.increment(-1),
          });
        }
      });
    }

    await _db.collection('sessions').doc(sessionId).update({'active': false});
  }

}
