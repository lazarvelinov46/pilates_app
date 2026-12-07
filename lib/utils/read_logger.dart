import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

/// Debug-only Firestore read accounting.
///
/// Every query in the app goes through [LoggedQuery.loggedGet] /
/// [LoggedQuery.loggedSnapshots] (or the [LoggedDoc] equivalents) with a short
/// label. In debug builds each result prints a line like:
///
///   [reads] listen  home.upcomingBookings  docs=3 billed≈3 (server) | label=3 | total=57
///
/// "billed≈" is an estimate of what Firestore charges:
///   • results served from the local cache cost 0,
///   • the first server result of a query costs one read per document
///     (minimum 1, even when the result is empty),
///   • later listener updates cost one read per changed document.
/// Resume tokens can make a re-listen cheaper than this estimate, so treat
/// the numbers as an upper bound.
///
/// In release builds all of this compiles down to the plain Firestore calls.
class ReadLogger {
  ReadLogger._();

  static final Map<String, int> _perLabel = {};
  static int _total = 0;

  static int get total => _total;

  /// Records reads that don't come from a snapshot (e.g. `tx.get`).
  static void manual(String label, int billed) {
    if (!kDebugMode) return;
    _add('manual', label, docs: billed, billed: billed, source: 'server');
  }

  static void _query(
    String kind,
    String label,
    QuerySnapshot snap, {
    required bool firstServerResult,
  }) {
    if (!kDebugMode) return;
    final fromCache = snap.metadata.isFromCache;
    int billed;
    if (fromCache) {
      billed = 0;
    } else if (firstServerResult) {
      billed = snap.docs.isEmpty ? 1 : snap.docs.length;
    } else {
      billed = snap.docChanges.length;
    }
    _add(kind, label,
        docs: snap.docs.length,
        billed: billed,
        source: fromCache ? 'cache' : 'server');
  }

  static void _doc(String kind, String label, DocumentSnapshot snap) {
    if (!kDebugMode) return;
    final fromCache = snap.metadata.isFromCache;
    _add(kind, label,
        docs: snap.exists ? 1 : 0,
        billed: fromCache ? 0 : 1,
        source: fromCache ? 'cache' : 'server');
  }

  static void _add(
    String kind,
    String label, {
    required int docs,
    required int billed,
    required String source,
  }) {
    _perLabel[label] = (_perLabel[label] ?? 0) + billed;
    _total += billed;
    debugPrint('[reads] ${kind.padRight(6)} $label docs=$docs '
        'billed≈$billed ($source) | label=${_perLabel[label]} | total=$_total');
  }

  /// Prints a per-label summary, highest first. Handy to call from a debug
  /// button or a breakpoint: `ReadLogger.dump()`.
  static void dump() {
    if (!kDebugMode) return;
    final entries = _perLabel.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    debugPrint('[reads] ── summary (total≈$_total) ──');
    for (final e in entries) {
      debugPrint('[reads]   ${e.value.toString().padLeft(6)}  ${e.key}');
    }
  }

  static void reset() {
    _perLabel.clear();
    _total = 0;
  }
}

extension LoggedQuery<T> on Query<T> {
  Future<QuerySnapshot<T>> loggedGet(String label, [GetOptions? options]) async {
    final snap = await get(options);
    ReadLogger._query('get', label, snap, firstServerResult: true);
    return snap;
  }

  Stream<QuerySnapshot<T>> loggedSnapshots(String label) {
    if (!kDebugMode) return snapshots();
    var seenServer = false;
    return snapshots().map((snap) {
      final first = !seenServer && !snap.metadata.isFromCache;
      if (!snap.metadata.isFromCache) seenServer = true;
      ReadLogger._query('listen', label, snap, firstServerResult: first);
      return snap;
    });
  }
}

extension LoggedDoc<T> on DocumentReference<T> {
  Future<DocumentSnapshot<T>> loggedGet(String label,
      [GetOptions? options]) async {
    final snap = await get(options);
    ReadLogger._doc('get', label, snap);
    return snap;
  }

  Stream<DocumentSnapshot<T>> loggedSnapshots(String label) {
    if (!kDebugMode) return snapshots();
    return snapshots().map((snap) {
      ReadLogger._doc('listen', label, snap);
      return snap;
    });
  }
}

extension LoggedAggregate on AggregateQuery {
  /// Aggregations cost 1 read per 1,000 index entries scanned (minimum 1).
  Future<AggregateQuerySnapshot> loggedGet(String label) async {
    final snap = await get();
    if (kDebugMode) {
      final n = snap.count ?? 0;
      final billed = n == 0 ? 1 : (n / 1000).ceil();
      ReadLogger._add('agg', label, docs: n, billed: billed, source: 'server');
    }
    return snap;
  }
}

/// Reads a document from the local cache, falling back to the server when it
/// isn't cached. Use only for data that is already being listened to
/// elsewhere, or that rarely changes.
Future<DocumentSnapshot<T>> getCacheFirst<T>(
    DocumentReference<T> ref, String label) async {
  try {
    final cached =
        await ref.loggedGet(label, const GetOptions(source: Source.cache));
    if (cached.exists) return cached;
  } on FirebaseException {
    // Not in cache → fall through to the server.
  }
  return ref.loggedGet(label);
}

/// Query variant of [getCacheFirst]. An empty cached result is treated as a
/// miss, so the server is asked.
Future<QuerySnapshot<T>> getQueryCacheFirst<T>(
    Query<T> query, String label) async {
  try {
    final cached =
        await query.loggedGet(label, const GetOptions(source: Source.cache));
    if (cached.docs.isNotEmpty) return cached;
  } on FirebaseException {
    // fall through
  }
  return query.loggedGet(label);
}
