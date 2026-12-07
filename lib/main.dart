import 'dart:io' show Platform;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:firebase_core/firebase_core.dart';
import 'firebase_options.dart';
import 'services/auth_service.dart';
import 'services/notification_service.dart';
import 'services/version_check_service.dart';
import 'screens/login_screen.dart';
import 'screens/main_shell.dart';
import 'screens/update_required_screen.dart';
import 'models/user_model.dart';
import 'screens/admin/admin_shell.dart';
import 'screens/verification_screen.dart';
import 'theme.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Firebase.initializeApp(
    options: DefaultFirebaseOptions.currentPlatform,
  );

  // Must run before any other Firestore/Auth call.
  await _configureFirebase();

  // Initialise FCM, local notifications, and timezone data.
  // The service also registers the background FCM handler and starts
  // listening to auth-state changes to keep the FCM token in sync.
  await NotificationService().init();

  runApp(const MyApp());
}

/// Debug builds started with `--dart-define=USE_EMULATOR=true` talk to the
/// local Firebase Emulator Suite instead of production, so development and
/// testing never consume the production read quota.
///
///   flutter run --dart-define=USE_EMULATOR=true
///       (Android emulator: host defaults to 10.0.2.2)
///   flutter run --dart-define=USE_EMULATOR=true --dart-define=EMULATOR_HOST=192.168.1.20
///       (physical device: your computer's LAN IP)
///
/// Release builds ignore both flags.
const bool _useEmulator = bool.fromEnvironment('USE_EMULATOR');
const String _emulatorHostOverride = String.fromEnvironment('EMULATOR_HOST');

Future<void> _configureFirebase() async {
  // Offline persistence is on by default on Android/iOS; set it explicitly so
  // the cache-first reads (GetOptions(source: Source.cache)) and listener
  // resume tokens can always rely on it.
  FirebaseFirestore.instance.settings = const Settings(
    persistenceEnabled: true,
    cacheSizeBytes: 50 * 1024 * 1024, // 50 MB
  );

  if (kDebugMode && _useEmulator) {
    final host = _emulatorHostOverride.isNotEmpty
        ? _emulatorHostOverride
        : (!kIsWeb && Platform.isAndroid ? '10.0.2.2' : 'localhost');
    FirebaseFirestore.instance.useFirestoreEmulator(host, 8080);
    await FirebaseAuth.instance.useAuthEmulator(host, 9099);
    debugPrint('⚠️  Using Firebase emulators at $host (Firestore :8080, Auth :9099)');
  }
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: AppTheme.lightTheme,
      home: const VersionGate(),
    );
  }
}

class VersionGate extends StatefulWidget {
  const VersionGate({super.key});

  @override
  State<VersionGate> createState() => _VersionGateState();
}

class _VersionGateState extends State<VersionGate> {
  late final Future<bool> _versionCheck;

  @override
  void initState() {
    super.initState();
    _versionCheck = VersionCheckService().isUpToDate();
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<bool>(
      future: _versionCheck,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Scaffold(
            body: Center(child: CircularProgressIndicator()),
          );
        }
        if (snapshot.data == false) {
          return const UpdateRequiredScreen();
        }
        return const AuthGate();
      },
    );
  }
}

class AuthGate extends StatefulWidget {
  const AuthGate({super.key});

  @override
  State<AuthGate> createState() => _AuthGateState();
}

class _AuthGateState extends State<AuthGate> {
  final AuthService authService = AuthService();
  late final Stream<User?> _authStream = authService.authStateChanges();

  // The user-doc read is cached per uid, so rebuilds of this widget don't
  // re-read it (it used to be created inside build()).
  String? _appUserUid;
  Future<AppUser?>? _appUserFuture;

  Future<AppUser?> _appUserFor(String uid) {
    if (_appUserUid != uid || _appUserFuture == null) {
      _appUserUid = uid;
      // On failure (e.g. the doc isn't written yet right after sign-up) drop
      // the cached future so the next rebuild retries.
      _appUserFuture = authService.getCurrentAppUser().catchError((Object e) {
        _appUserFuture = null;
        throw e;
      });
    }
    return _appUserFuture!;
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<User?>(
      stream: _authStream,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Scaffold(
            body: Center(child: CircularProgressIndicator()),
          );
        }

        if (!snapshot.hasData) {
          return LoginScreen(authService: authService);
        }

        return FutureBuilder(
          future: _appUserFor(snapshot.data!.uid),
          builder: (context, userSnapshot) {
            if (userSnapshot.connectionState == ConnectionState.waiting) {
              return const Scaffold(
                body: Center(child: CircularProgressIndicator()),
              );
            }

            // Block unverified accounts from reaching the app.
            final firebaseUser = authService.currentFirebaseUser;
            if (firebaseUser != null && !firebaseUser.emailVerified) {
              return VerificationScreen(
                authService: authService,
                email: firebaseUser.email ?? '',
              );
            }

            if (!userSnapshot.hasData) {
              return const Scaffold(
                body: Center(child: Text('User data error')),
              );
            }

            final appUser = userSnapshot.data!;
            if (appUser.role == UserRole.admin ||
                appUser.role == UserRole.owner) {
              return AdminShell(role: appUser.role);
            } else {
              return const MainShell();
            }
          },
        );
      },
    );
  }
}
