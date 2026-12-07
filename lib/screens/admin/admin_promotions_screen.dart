import 'dart:async';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../../models/package_model.dart';
import '../../services/auth_service.dart';
import '../../services/package_service.dart';
import '../../services/user_service.dart';
import '../../theme.dart';
import '../../utils/firestore_errors.dart';

class AdminPromotionsScreen extends StatefulWidget {
  const AdminPromotionsScreen({super.key});
  @override
  State<AdminPromotionsScreen> createState() => _AdminPromotionsScreenState();
}

class _AdminPromotionsScreenState extends State<AdminPromotionsScreen> {
  final UserService _userService = UserService();
  final PackageService _packageService = PackageService();
  final TextEditingController _searchController = TextEditingController();
  List<Map<String, dynamic>> _searchResults = [];
  bool _searching = false;
  String _assignerUid = '';
  String _assignerName = '';

  @override
  void initState() {
    super.initState();
    _loadAssignerInfo();
  }

  Future<void> _loadAssignerInfo() async {
    final appUser = await AuthService().getCurrentAppUser();
    if (appUser == null) return;
    setState(() {
      _assignerUid = appUser.uid;
      _assignerName = '${appUser.name} ${appUser.surname}'.trim();
    });
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  /// Search runs 400 ms after the last keystroke instead of on every
  /// keystroke (each search is a query of up to 20 user docs).
  Timer? _debounce;

  void _search(String query) {
    _debounce?.cancel();
    if (query.trim().isEmpty) { setState(() => _searchResults = []); return; }
    _debounce = Timer(const Duration(milliseconds: 400), () => _runSearch(query));
  }

  Future<void> _runSearch(String query) async {
    if (!mounted) return;
    setState(() => _searching = true);
    try {
      final results = await _userService.searchUsersByEmail(query);
      if (!mounted || query != _searchController.text) return;
      setState(() => _searchResults = results);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(friendlyError(e))));
      }
    } finally {
      if (mounted) setState(() => _searching = false);
    }
  }

  void _showAssignDialog(BuildContext ctx, Map<String, dynamic> user) async {
    // Packages rarely change: served from the local cache (refreshed by the
    // Packages tab), server only when nothing is cached.
    final packages = await _packageService.getPackages(preferCache: true);
    if (!ctx.mounted) return;
    if (packages.isEmpty) {
      ScaffoldMessenger.of(ctx).showSnackBar(const SnackBar(content: Text('No packages available. Create one first.')));
      return;
    }
    Package? selectedPkg;
    DateTime? expiresAt;
    // True while an assignment is in flight: disables the buttons so a second
    // tap cannot start a second assignment (which created duplicate promotions).
    bool submitting = false;
    final formKey = GlobalKey<FormState>();
    showDialog(
      context: ctx,
      barrierDismissible: false,
      builder: (dCtx) => StatefulBuilder(
        builder: (dCtx, setSt) => AlertDialog(
          title: Text('Assign Promotion\n${user['name']} ${user['surname']}'),
          content: Form(
            key: formKey,
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(user['email'], style: TextStyle(color: AppTheme.textColor.withValues(alpha: 0.5), fontSize: 12)),
              const SizedBox(height: 16),
              const Text('Package', style: TextStyle(fontWeight: FontWeight.bold)),
              const SizedBox(height: 8),
              DropdownButtonFormField<Package>(
                value: selectedPkg,
                hint: const Text('Choose package'),
                isExpanded: true,
                items: packages.map((p) => DropdownMenuItem(value: p, child: Text('${p.name} (${p.numberOfSessions} sessions)'))).toList(),
                onChanged: (p) => setSt(() => selectedPkg = p),
                validator: (_) => selectedPkg == null ? 'Select a package' : null,
              ),
              const SizedBox(height: 16),
              const Text('Expiry Date', style: TextStyle(fontWeight: FontWeight.bold)),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                icon: const Icon(Icons.calendar_today_outlined, size: 18),
                label: Text(expiresAt == null ? 'Pick expiry date' : DateFormat('dd MMM yyyy').format(expiresAt!)),
                onPressed: () async {
                  final picked = await showDatePicker(
                    context: dCtx,
                    initialDate: DateTime.now().add(const Duration(days: 30)),
                    firstDate: DateTime.now(),
                    lastDate: DateTime.now().add(const Duration(days: 730)),
                  );
                  if (picked != null) setSt(() => expiresAt = picked);
                },
              ),
              if (expiresAt == null)
                Padding(padding: const EdgeInsets.only(top: 4), child: Text('Expiry date required', style: TextStyle(color: AppTheme.errorRed, fontSize: 12))),
            ]),
          ),
          actions: [
            TextButton(onPressed: submitting ? null : () => Navigator.pop(dCtx), child: const Text('Cancel')),
            ElevatedButton(
              onPressed: submitting ? null : () async {
                if (!formKey.currentState!.validate() || expiresAt == null) return;
                setSt(() => submitting = true);
                try {
                  await _userService.assignPromotionFromPackage(
                    userId: user['uid'],
                    package: selectedPkg!,
                    expiresAt: expiresAt!,
                    assignedByUid: _assignerUid,
                    assignedByName: _assignerName,
                    targetUserName: '${user['name']} ${user['surname']}',
                    targetUserEmail: user['email'],
                  );
                  if (dCtx.mounted) Navigator.pop(dCtx);
                  if (ctx.mounted) {
                    ScaffoldMessenger.of(ctx).showSnackBar(SnackBar(content: Text('Promotion assigned to ${user['email']}')));
                  }
                } catch (e) {
                  // The assignment is atomic, so nothing was saved: it is safe
                  // to let the admin try again.
                  if (dCtx.mounted) setSt(() => submitting = false);
                  if (ctx.mounted) {
                    ScaffoldMessenger.of(ctx).showSnackBar(SnackBar(content: Text(friendlyError(e))));
                  }
                }
              },
              child: submitting
                  ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Text('Assign'),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
          child: TextField(
            controller: _searchController,
            decoration: InputDecoration(
              hintText: 'Search user by email...',
              prefixIcon: const Icon(Icons.search),
              suffixIcon: _searchController.text.isNotEmpty
                  ? IconButton(icon: const Icon(Icons.clear), onPressed: () { _searchController.clear(); setState(() => _searchResults = []); })
                  : null,
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
            ),
            onChanged: _search,
          ),
        ),
        if (_searching) const Padding(padding: EdgeInsets.all(16), child: CircularProgressIndicator())
        else if (_searchController.text.isNotEmpty && _searchResults.isEmpty)
          Padding(padding: const EdgeInsets.all(24), child: Text('No users found.', style: TextStyle(color: AppTheme.textColor.withValues(alpha: 0.45))))
        else Expanded(
          child: ListView.separated(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            itemCount: _searchResults.length,
            separatorBuilder: (context, i) => const Divider(),
            itemBuilder: (context, i) {
              final user = _searchResults[i];
              return ListTile(
                leading: CircleAvatar(child: Text((user['name'] as String).isNotEmpty ? (user['name'] as String)[0].toUpperCase() : '?')),
                title: Text('${user['name']} ${user['surname']}'),
                subtitle: Text(user['email']),
                trailing: ElevatedButton.icon(
                  icon: const Icon(Icons.add, size: 16),
                  label: const Text('Assign'),
                  onPressed: () => _showAssignDialog(context, user),
                ),
              );
            },
          ),
        ),
      ]),
    );
  }
}