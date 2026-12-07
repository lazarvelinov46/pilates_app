import '../models/booking_model.dart';
import '../models/user_model.dart';
import '../utils/shared_stream.dart';
import 'booking_service.dart';
import 'notification_service.dart';
import 'user_service.dart';

/// One place that owns the signed-in user's live Firestore listeners.
///
/// Before, Home, Book and Profile each opened their own `users/{uid}`
/// listener (and Home re-created its listeners on every rebuild). Now every
/// screen listens to the SAME stream instances here, so each listener exists
/// once for the whole app:
///
///   • [user]                   – users/{uid}                (1 doc)
///   • [upcomingBookings]       – the user's future active bookings
///   • [adminCancelledUpcoming] – future bookings the studio cancelled
///   • [unreadCount]            – unread notifications, capped at 10
///
/// Each underlying listener starts when the first widget subscribes and is
/// cancelled when the last one unsubscribes (e.g. on logout), so nothing
/// leaks.
class UserDataRepository {
  UserDataRepository._(this.userId) {
    final userService = UserService();
    final bookingService = BookingService();
    final notificationService = NotificationService();

    user = SharedStream(() => userService.getUserStream(userId));
    upcomingBookings =
        SharedStream(() => bookingService.getUpcomingBookingsStream(userId));
    adminCancelledUpcoming = SharedStream(
        () => bookingService.getAdminCancelledUpcomingStream(userId));
    unreadCount =
        SharedStream(() => notificationService.unreadCountStream(userId));
  }

  static UserDataRepository? _instance;

  /// Returns the repository for [uid], replacing (and disposing) the previous
  /// one if a different user signed in.
  static UserDataRepository forUser(String uid) {
    final current = _instance;
    if (current != null && current.userId == uid) return current;
    current?.dispose();
    return _instance = UserDataRepository._(uid);
  }

  /// Stops every listener immediately (called on sign-out, so nothing keeps
  /// listening during the grace period after the screens are gone).
  static void reset() {
    _instance?.dispose();
    _instance = null;
  }

  final String userId;

  late final SharedStream<AppUser> user;
  late final SharedStream<List<Booking>> upcomingBookings;
  late final SharedStream<List<Booking>> adminCancelledUpcoming;
  late final SharedStream<int> unreadCount;

  void dispose() {
    user.dispose();
    upcomingBookings.dispose();
    adminCancelledUpcoming.dispose();
    unreadCount.dispose();
  }
}
