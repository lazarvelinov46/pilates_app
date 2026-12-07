import 'package:cloud_firestore/cloud_firestore.dart';
import '../models/package_model.dart';
import '../utils/read_logger.dart';

class PackageService {
  final CollectionReference _col =
      FirebaseFirestore.instance.collection('packages');

  // ---------------- FETCH ONE-TIME ----------------
  //
  // Packages change only when the owner edits them, so there is no live
  // listener. [preferCache] serves the last-known list from the local cache
  // (0 reads) and only asks the server when nothing is cached. The Packages
  // tab itself always loads from the server (once per admin session, and
  // after every edit), which keeps that cache fresh.

  Future<List<Package>> getPackages({bool preferCache = false}) async {
    final query = _col.orderBy('name');
    final snap = preferCache
        ? await getQueryCacheFirst(query, 'packages.list(cacheFirst)')
        : await query.loggedGet('packages.list');
    return snap.docs.map((d) => Package.fromFirestore(d)).toList();
  }

  // ---------------- CREATE ----------------

  Future<void> createPackage({
    required String name,
    required int numberOfSessions,
  }) async {
    await _col.add({'name': name, 'numberOfSessions': numberOfSessions});
  }

  // ---------------- UPDATE ----------------

  Future<void> updatePackage({
    required String packageId,
    required String name,
    required int numberOfSessions,
  }) async {
    await _col.doc(packageId).update({'name': name, 'numberOfSessions': numberOfSessions});
  }

  // ---------------- DELETE ----------------

  Future<void> deletePackage(String packageId) async {
    await _col.doc(packageId).delete();
  }
}