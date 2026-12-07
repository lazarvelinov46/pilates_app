import 'package:firebase_core/firebase_core.dart';

/// Turns any exception thrown by a service call into a short, user-facing
/// message. Firebase errors get a friendly explanation instead of the raw
/// "[cloud_firestore/resource-exhausted] Some resource has been exhausted…".
String friendlyError(Object e) {
  if (e is FirebaseException) {
    switch (e.code) {
      case 'resource-exhausted':
        return 'The booking system is temporarily over capacity. '
            'Nothing was changed. Please try again in a few hours.';
      case 'unavailable':
      case 'deadline-exceeded':
        return 'Could not reach the server. Check your internet connection '
            'and try again.';
      case 'aborted':
        return 'Someone else was booking at the same moment. '
            'Please try again.';
      case 'permission-denied':
        return 'You are not allowed to do this. Try logging out and back in.';
      case 'failed-precondition':
        return 'The server is not ready for this request yet. '
            'Please try again later.';
      default:
        return e.message ?? 'Something went wrong. Please try again.';
    }
  }
  return e.toString().replaceFirst('Exception: ', '');
}
