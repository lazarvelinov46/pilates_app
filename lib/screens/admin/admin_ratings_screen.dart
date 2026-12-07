import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../models/rating_model.dart';
import '../../services/rating_service.dart';
import '../../theme.dart';
import '../../utils/firestore_errors.dart';

/// Ratings overview. Previously a live listener on the WHOLE ratings
/// collection (re-created on every tab switch) with the average computed on
/// the phone. Now:
///   • count + average come from a server-side aggregation (1 read per 1,000
///     ratings),
///   • the list is paged, 20 at a time, newest first,
///   • pull to refresh reloads both.
class AdminRatingsScreen extends StatefulWidget {
  const AdminRatingsScreen({super.key});

  @override
  State<AdminRatingsScreen> createState() => _AdminRatingsScreenState();
}

class _AdminRatingsScreenState extends State<AdminRatingsScreen> {
  final RatingService _service = RatingService();

  final List<SessionRating> _ratings = [];
  DocumentSnapshot? _lastDoc;
  bool _hasMore = true;
  bool _loading = true;
  bool _loadingMore = false;
  int _count = 0;
  double _average = 0;
  String? _error;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final results = await Future.wait([
        _service.getRatingsSummary(),
        _service.getRatingsPage(),
      ]);
      final summary = results[0] as ({int count, double average});
      final page = results[1] as RatingsPage;
      if (!mounted) return;
      setState(() {
        _count = summary.count;
        _average = summary.average;
        _ratings
          ..clear()
          ..addAll(page.ratings);
        _lastDoc = page.lastDoc;
        _hasMore = page.hasMore;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = friendlyError(e);
        _loading = false;
      });
    }
  }

  Future<void> _loadMore() async {
    if (_loadingMore || !_hasMore || _lastDoc == null) return;
    setState(() => _loadingMore = true);
    try {
      final page = await _service.getRatingsPage(startAfter: _lastDoc);
      if (!mounted) return;
      setState(() {
        _ratings.addAll(page.ratings);
        _lastDoc = page.lastDoc ?? _lastDoc;
        _hasMore = page.hasMore;
      });
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(friendlyError(e))),
        );
      }
    } finally {
      if (mounted) setState(() => _loadingMore = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }

    return Scaffold(
      body: RefreshIndicator(
        onRefresh: _refresh,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: EdgeInsets.zero,
          children: [
            // ── Summary card ─────────────────────────────────────────
            _SummaryCard(average: _average, totalCount: _count),
            const Divider(height: 1),

            if (_error != null)
              Padding(
                padding: const EdgeInsets.all(24),
                child: Text(_error!,
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: AppTheme.errorRed)),
              )
            else if (_ratings.isEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 80),
                child: Column(
                  children: [
                    Icon(Icons.star_outline,
                        size: 48,
                        color: AppTheme.textColor.withValues(alpha: 0.3)),
                    const SizedBox(height: 12),
                    Text(
                      'No ratings yet.',
                      style: TextStyle(
                          color: AppTheme.textColor.withValues(alpha: 0.45)),
                    ),
                  ],
                ),
              )
            else ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: Column(
                  children: [
                    for (final r in _ratings) ...[
                      _RatingTile(rating: r),
                      const SizedBox(height: 8),
                    ],
                  ],
                ),
              ),
              if (_hasMore)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
                  child: Center(
                    child: _loadingMore
                        ? const CircularProgressIndicator()
                        : OutlinedButton(
                            onPressed: _loadMore,
                            child: const Text('Load more'),
                          ),
                  ),
                )
              else
                const SizedBox(height: 32),
            ],
          ],
        ),
      ),
    );
  }
}

// ─── Summary card ─────────────────────────────────────────────────────────────

class _SummaryCard extends StatelessWidget {
  final double average;
  final int totalCount;

  const _SummaryCard({required this.average, required this.totalCount});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(vertical: 24, horizontal: 20),
      color: AppTheme.secondary.withValues(alpha: 0.5),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          // Big star + number
          Column(
            children: [
              Text(
                average == 0 ? '—' : average.toStringAsFixed(1),
                style: Theme.of(context).textTheme.displaySmall?.copyWith(
                      fontWeight: FontWeight.bold,
                      color: Theme.of(context).colorScheme.primary,
                    ),
              ),
              const SizedBox(height: 6),
              _StarRowDisplay(rating: average),
              const SizedBox(height: 4),
              Text(
                '$totalCount rating${totalCount == 1 ? '' : 's'}',
                style: TextStyle(
                    fontSize: 13, color: AppTheme.textColor.withValues(alpha: 0.5)),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _StarRowDisplay extends StatelessWidget {
  final double rating;
  const _StarRowDisplay({required this.rating});

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: List.generate(5, (i) {
        final filled = i + 1 <= rating;
        final half = !filled && i < rating;
        return Icon(
          half
              ? Icons.star_half
              : filled
                  ? Icons.star
                  : Icons.star_border,
          color: Colors.amber,
          size: 22,
        );
      }),
    );
  }
}

// ─── Individual rating tile ───────────────────────────────────────────────────

class _RatingTile extends StatelessWidget {
  final SessionRating rating;
  const _RatingTile({required this.rating});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // ── User info + stars row ────────────────────────────────────
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              CircleAvatar(
                radius: 18,
                backgroundColor:
                    Theme.of(context).colorScheme.primaryContainer,
                child: Text(
                  rating.userName.isNotEmpty
                      ? rating.userName[0].toUpperCase()
                      : '?',
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    color:
                        Theme.of(context).colorScheme.primary,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      rating.userName.isNotEmpty
                          ? rating.userName
                          : '—',
                      style: const TextStyle(
                          fontWeight: FontWeight.w600, fontSize: 14),
                    ),
                    Text(
                      rating.userEmail,
                      style: TextStyle(
                          fontSize: 12, color: AppTheme.textColor.withValues(alpha: 0.5)),
                    ),
                  ],
                ),
              ),
              // Stars
              _StarRowSmall(rating: rating.rating),
            ],
          ),

          const SizedBox(height: 10),
          const Divider(height: 1),
          const SizedBox(height: 10),

          // ── Session date + rating date ───────────────────────────────
          Row(
            children: [
              Icon(Icons.fitness_center,
                  size: 14, color: AppTheme.textColor.withValues(alpha: 0.4)),
              const SizedBox(width: 4),
              Text(
                'Session: ${DateFormat('EEE dd MMM yyyy • HH:mm').format(rating.sessionStartsAt)}',
                style: TextStyle(
                    fontSize: 12, color: AppTheme.textColor.withValues(alpha: 0.5)),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Row(
            children: [
              Icon(Icons.schedule, size: 14, color: AppTheme.textColor.withValues(alpha: 0.4)),
              const SizedBox(width: 4),
              Text(
                'Rated: ${DateFormat('dd MMM yyyy').format(rating.createdAt)}',
                style: TextStyle(
                    fontSize: 12, color: AppTheme.textColor.withValues(alpha: 0.5)),
              ),
            ],
          ),

          // ── Comment ─────────────────────────────────────────────────
          if (rating.comment.isNotEmpty) ...[
            const SizedBox(height: 10),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: AppTheme.surfaceContainerLowest,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                '"${rating.comment}"',
                style: TextStyle(
                  fontSize: 13,
                  color: AppTheme.textColor.withValues(alpha: 0.7),
                  fontStyle: FontStyle.italic,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _StarRowSmall extends StatelessWidget {
  final int rating;
  const _StarRowSmall({required this.rating});

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: List.generate(
        5,
        (i) => Icon(
          i < rating ? Icons.star : Icons.star_border,
          color: Colors.amber,
          size: 16,
        ),
      ),
    );
  }
}