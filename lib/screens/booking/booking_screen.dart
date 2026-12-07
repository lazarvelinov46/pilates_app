import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:intl/intl.dart';
import 'package:firebase_auth/firebase_auth.dart';

import '../../models/session_model.dart';
import '../../models/booking_model.dart';
import '../../models/user_model.dart';
import '../../services/session_service.dart';
import '../../services/booking_service.dart';
import '../../services/notification_service.dart';
import '../../services/user_data_repository.dart';
import '../../theme.dart';
import '../../utils/firestore_errors.dart';

import 'widgets/date_selector.dart';
import 'widgets/session_card.dart';

class BookingScreen extends StatefulWidget {
  const BookingScreen({super.key});

  @override
  State<BookingScreen> createState() => _BookingScreenState();
}

class _BookingScreenState extends State<BookingScreen> {
  final SessionService _sessionService = SessionService();
  final BookingService _bookingService = BookingService();
  final NotificationService _notificationService = NotificationService();
  final ScrollController _scrollController = ScrollController();

  DateTime selectedDate = DateTime.now();
  final String userId = FirebaseAuth.instance.currentUser!.uid;

  late final UserDataRepository _repo = UserDataRepository.forUser(userId);

  /// ONE listener on the whole bookable window (today → +14 days). Day
  /// switching filters this list locally (0 reads) and the calendar dots are
  /// derived from it, replacing the old 365-day one-shot read plus a new
  /// listener on every date change.
  late final Stream<List<Session>> _windowStream =
      _sessionService.streamBookableWindow();

  final Set<String> _cancelledSessionIds = {};

  bool _calendarVisible = true;

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  void _onDateChanged(DateTime date) {
    setState(() {
      selectedDate = date;
      _cancelledSessionIds.clear();
    });
    if (_scrollController.hasClients) {
      _scrollController.animateTo(
        0,
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOut,
      );
    }
  }

  void _expandCalendar() {
    if (!_calendarVisible) setState(() => _calendarVisible = true);
    if (_scrollController.hasClients && _scrollController.offset > 0) {
      _scrollController.animateTo(
        0,
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOut,
      );
    }
  }

  // ── Booking ───────────────────────────────────────────────────────────────

  Future<void> _confirmBooking(Session session) async {
    try {
      await _bookingService.bookSession(
        userId: userId,
        sessionId: session.id,
      );

      setState(() => _cancelledSessionIds.remove(session.id));

      await _notificationService.notifyBookingConfirmed(session);

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Session booked for '
              '${DateFormat('EEE dd MMM • HH:mm').format(session.startsAt)}',
            ),
            backgroundColor: AppTheme.successGreen,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Booking failed: ${friendlyError(e)}'),
            backgroundColor: AppTheme.errorRed,
          ),
        );
      }
    }
  }

  // ── Build ─────────────────────────────────────────────────────────────────

  static bool _sameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Book a Session')),
      body: StreamBuilder<List<Session>>(
        stream: _windowStream,
        builder: (context, windowSnap) {
          final now = DateTime.now();
          final windowSessions = (windowSnap.data ?? [])
              .where((s) => s.startsAt.isAfter(now))
              .toList();
          final availableDates = windowSessions
              .map((s) =>
                  DateTime(s.startsAt.year, s.startsAt.month, s.startsAt.day))
              .toSet();
          final sessions = windowSessions
              .where((s) => _sameDay(s.startsAt, selectedDate))
              .toList();

          return Column(
            children: [
              // ── Collapsible calendar ────────────────────────────────────
              AnimatedSize(
                duration: const Duration(milliseconds: 280),
                curve: Curves.easeInOut,
                child: _calendarVisible
                    ? DateSelector(
                        selectedDate: selectedDate,
                        onChanged: _onDateChanged,
                        availableDates: availableDates,
                      )
                    : const SizedBox.shrink(),
              ),

              // ── Collapsed date chip ─────────────────────────────────────
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 200),
                child: _calendarVisible
                    ? const SizedBox.shrink()
                    : GestureDetector(
                        key: const ValueKey('date-chip'),
                        onTap: _expandCalendar,
                        child: Container(
                          width: double.infinity,
                          padding: const EdgeInsets.symmetric(
                              horizontal: 16, vertical: 10),
                          color: Theme.of(context)
                              .colorScheme
                              .surfaceContainerHigh,
                          child: Row(
                            children: [
                              const Icon(Icons.calendar_today,
                                  size: 15, color: AppTheme.primary),
                              const SizedBox(width: 8),
                              Text(
                                DateFormat('EEEE, dd MMMM yyyy')
                                    .format(selectedDate),
                                style: const TextStyle(
                                    fontWeight: FontWeight.w500, fontSize: 14),
                              ),
                              const Spacer(),
                              const Icon(Icons.expand_more,
                                  size: 16, color: AppTheme.primary),
                            ],
                          ),
                        ),
                      ),
              ),

              // ── Sessions list (real-time) ────────────────────────────────
              Expanded(
                child: StreamBuilder<AppUser>(
                  stream: _repo.user.stream,
                  builder: (context, userSnap) {
                    final user = userSnap.data;
                    return Column(
                      children: [
                        if (user != null && !user.hasActivePromotion)
                          _TrialStatusBanner(
                              trialSessionUsed: user.trialSessionUsed),
                        Expanded(
                          child: StreamBuilder<List<Booking>>(
                            stream: _repo.upcomingBookings.stream,
                            builder: (context, bookingsSnap) {
                              final activeBookingIds = (bookingsSnap.data ?? [])
                                  .map((b) => b.sessionId)
                                  .toSet();
                              return _buildSessionList(
                                windowLoading: !windowSnap.hasData,
                                sessions: sessions,
                                activeBookingIds: activeBookingIds,
                              );
                            },
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildSessionList({
    required bool windowLoading,
    required List<Session> sessions,
    required Set<String> activeBookingIds,
  }) {
    if (windowLoading) {
      return const Center(child: CircularProgressIndicator());
    }

    if (sessions.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.event_busy,
                size: 48, color: AppTheme.textColor.withValues(alpha: 0.3)),
            const SizedBox(height: 12),
            Text(
              'No sessions on '
              '${DateFormat('dd MMM').format(selectedDate)}',
              style:
                  TextStyle(color: AppTheme.textColor.withValues(alpha: 0.5)),
            ),
          ],
        ),
      );
    }

    return NotificationListener<UserScrollNotification>(
      onNotification: (notification) {
        if (notification.direction == ScrollDirection.reverse) {
          if (_calendarVisible) setState(() => _calendarVisible = false);
        } else if (notification.direction == ScrollDirection.forward) {
          if (!_calendarVisible && _scrollController.offset < 20) {
            setState(() => _calendarVisible = true);
          }
        }
        return false;
      },
      child: ListView.builder(
        controller: _scrollController,
        // Stay draggable even when the sessions fit on screen. Otherwise
        // collapsing the calendar (which makes the list taller) can make the
        // list unscrollable mid-drag: Flutter cancels the drag during layout
        // ("Build scheduled during frame") and the user can never scroll
        // back up to re-expand the calendar.
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
        itemCount: sessions.length,
        itemBuilder: (context, index) {
          final session = sessions[index];
          final isCancelled = _cancelledSessionIds.contains(session.id);
          final alreadyBooked = activeBookingIds.contains(session.id);
          return SessionCard(
            session: session,
            alreadyBooked: alreadyBooked && !isCancelled,
            isCancelled: isCancelled,
            onBook: () => _confirmBooking(session),
          );
        },
      ),
    );
  }
}

class _TrialStatusBanner extends StatelessWidget {
  final bool trialSessionUsed;
  const _TrialStatusBanner({required this.trialSessionUsed});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      color: cs.secondaryContainer.withValues(alpha: 0.45),
      child: Row(
        children: [
          Icon(
            trialSessionUsed
                ? Icons.check_circle_outline
                : Icons.card_giftcard_outlined,
            color: cs.secondary,
            size: 18,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              trialSessionUsed
                  ? 'Trial session booked — purchase a package to continue.'
                  : 'No active promotion. You can book 1 free trial session.',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: AppTheme.textColor.withValues(alpha: 0.8),
                  ),
            ),
          ),
        ],
      ),
    );
  }
}
