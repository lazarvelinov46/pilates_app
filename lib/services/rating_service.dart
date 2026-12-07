import 'package:cloud_firestore/cloud_firestore.dart';
import '../models/rating_model.dart';
import '../utils/read_logger.dart';

class RatingService {
  final FirebaseFirestore _db = FirebaseFirestore.instance;

  // Doc ID encodes userId+sessionId — enforces one rating per user per session.
  String _docId(String userId, String sessionId) => '${userId}_$sessionId';

  Future<void> submitRating({
    required String sessionId,
    required String bookingId,
    required String userId,
    required String userName,
    required String userEmail,
    required int rating,
    required String comment,
    required DateTime sessionStartsAt,
  }) async {
    await _db
        .collection('ratings')
        .doc(_docId(userId, sessionId))
        .set({
      'sessionId': sessionId,
      'bookingId': bookingId,
      'userId': userId,
      'userName': userName,
      'userEmail': userEmail,
      'rating': rating,
      'comment': comment,
      'sessionStartsAt': Timestamp.fromDate(sessionStartsAt),
      'createdAt': Timestamp.now(),
    });
  }

  /// The user's ratings for the given sessions only (≤30 ids per query,
  /// batched). Replaces the old "read every rating the user ever wrote".
  Future<Map<String, SessionRating>> getUserRatingsForSessions(
    String userId,
    Iterable<String> sessionIds,
  ) async {
    final ids = sessionIds.toSet().toList();
    final result = <String, SessionRating>{};
    for (var i = 0; i < ids.length; i += 30) {
      final chunk = ids.sublist(i, i + 30 > ids.length ? ids.length : i + 30);
      final snap = await _db
          .collection('ratings')
          .where('userId', isEqualTo: userId)
          .where('sessionId', whereIn: chunk)
          .loggedGet('user.ratingsForSessions');
      for (final doc in snap.docs) {
        result[doc.data()['sessionId'] as String] =
            SessionRating.fromFirestore(doc);
      }
    }
    return result;
  }

  /// Admin: one page of ratings, newest first. Pass the last document of the
  /// previous page as [startAfter] to load more.
  Future<RatingsPage> getRatingsPage({
    int pageSize = 20,
    DocumentSnapshot? startAfter,
  }) async {
    Query<Map<String, dynamic>> q = _db
        .collection('ratings')
        .orderBy('createdAt', descending: true)
        .limit(pageSize);
    if (startAfter != null) q = q.startAfterDocument(startAfter);
    final snap = await q.loggedGet('admin.ratingsPage');
    return RatingsPage(
      ratings: snap.docs.map(SessionRating.fromFirestore).toList(),
      lastDoc: snap.docs.isEmpty ? null : snap.docs.last,
      hasMore: snap.docs.length == pageSize,
    );
  }

  /// Admin: overall count + average computed server-side with an aggregation
  /// query — billed as 1 read per 1,000 ratings instead of 1 per rating.
  Future<({int count, double average})> getRatingsSummary() async {
    final snap = await _db
        .collection('ratings')
        .aggregate(count(), average('rating'))
        .loggedGet('admin.ratingsSummary');
    return (
      count: snap.count ?? 0,
      average: snap.getAverage('rating') ?? 0.0,
    );
  }
}

class RatingsPage {
  final List<SessionRating> ratings;
  final DocumentSnapshot? lastDoc;
  final bool hasMore;
  const RatingsPage({
    required this.ratings,
    required this.lastDoc,
    required this.hasMore,
  });
}
