import 'package:flutter/material.dart';
import '../../models/package_model.dart';
import '../../services/package_service.dart';
import '../../theme.dart';
import '../../utils/firestore_errors.dart';

class AdminPackagesScreen extends StatefulWidget {
  final bool canEdit;
  const AdminPackagesScreen({super.key, this.canEdit = false});

  @override
  State<AdminPackagesScreen> createState() => _AdminPackagesScreenState();
}

/// Packages rarely change, so this is a one-time server read when the tab is
/// first opened (kept alive afterwards) plus a reload after each edit,
/// instead of a live listener re-created on every rebuild.
class _AdminPackagesScreenState extends State<AdminPackagesScreen> {
  final PackageService service = PackageService();
  late Future<List<Package>> _future = service.getPackages();

  bool get canEdit => widget.canEdit;

  void _reload() {
    if (!mounted) return;
    setState(() => _future = service.getPackages());
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<Package>>(
      future: _future,
      builder: (context, snapshot) {
        final packages = snapshot.data ?? [];
        return Scaffold(
          body: snapshot.connectionState == ConnectionState.waiting
              ? const Center(child: CircularProgressIndicator())
              : snapshot.hasError
                  ? Center(child: Text(friendlyError(snapshot.error!)))
              : packages.isEmpty
                  ? const Center(child: Text('No packages yet.'))
                  : ListView.separated(
                      padding: const EdgeInsets.all(16),
                      itemCount: packages.length,
                      separatorBuilder: (context, i) => const Divider(),
                      itemBuilder: (context, i) {
                        final pkg = packages[i];
                        return ListTile(
                          leading: const CircleAvatar(child: Icon(Icons.inventory_2_outlined)),
                          title: Text(pkg.name, style: const TextStyle(fontWeight: FontWeight.bold)),
                          subtitle: Text('${pkg.numberOfSessions} sessions'),
                          trailing: canEdit
                              ? Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    IconButton(icon: const Icon(Icons.edit_outlined), onPressed: () => _showDialog(context, service, pkg)),
                                    IconButton(icon: Icon(Icons.delete_outline, color: AppTheme.errorRed), onPressed: () => _confirmDelete(context, service, pkg)),
                                  ],
                                )
                              : null,
                        );
                      }),
          floatingActionButton: canEdit
              ? FloatingActionButton.extended(
                  onPressed: () => _showDialog(context, service, null),
                  icon: const Icon(Icons.add),
                  label: const Text('New Package'),
                )
              : null,
        );
      },
    );
  }

  void _showDialog(BuildContext context, PackageService service, Package? existing) {
    final nameCtrl = TextEditingController(text: existing?.name ?? '');
    final sessCtrl = TextEditingController(text: existing != null ? '${existing.numberOfSessions}' : '');
    final formKey = GlobalKey<FormState>();
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        title: Text(existing == null ? 'New Package' : 'Edit Package'),
        content: Form(
          key: formKey,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            TextFormField(controller: nameCtrl, decoration: const InputDecoration(labelText: 'Package Name'), validator: (v) => (v == null || v.trim().isEmpty) ? 'Required' : null),
            const SizedBox(height: 12),
            TextFormField(controller: sessCtrl, decoration: const InputDecoration(labelText: 'Number of Sessions'), keyboardType: TextInputType.number, validator: (v) => (int.tryParse(v ?? '') ?? 0) <= 0 ? 'Enter valid number' : null),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          ElevatedButton(
            onPressed: () async {
              if (!formKey.currentState!.validate()) return;
              if (existing == null) {
                await service.createPackage(name: nameCtrl.text.trim(), numberOfSessions: int.parse(sessCtrl.text.trim()));
              } else {
                await service.updatePackage(packageId: existing.id, name: nameCtrl.text.trim(), numberOfSessions: int.parse(sessCtrl.text.trim()));
              }
              _reload();
              if (context.mounted) Navigator.pop(context);
            },
            child: Text(existing == null ? 'Create' : 'Save'),
          ),
        ],
      ),
    );
  }

  void _confirmDelete(BuildContext context, PackageService service, Package pkg) {
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Delete Package'),
        content: Text('Delete "${pkg.name}"? Existing promotions using this package are not affected.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: AppTheme.errorRed),
            onPressed: () async {
              await service.deletePackage(pkg.id);
              _reload();
              if (context.mounted) Navigator.pop(context);
            },
            child: const Text('Delete', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
  }
}