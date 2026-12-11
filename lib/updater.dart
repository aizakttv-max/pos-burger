import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import 'data.dart';

/// Debe coincidir con `version:` de pubspec.yaml (sin el +1). Súbela en cada versión nueva.
const appVersion = '1.0.0';

bool _isNewer(String latest, String current) {
  List<int> p(String v) => v.split('.').map((x) => int.tryParse(x) ?? 0).toList();
  final a = p(latest), b = p(current);
  for (var i = 0; i < 3; i++) {
    final x = i < a.length ? a[i] : 0, y = i < b.length ? b[i] : 0;
    if (x != y) return x > y;
  }
  return false;
}

/// Avisa si hay una versión más nueva (la publicas en la tabla app_version de Supabase).
Future<void> checkForUpdate(BuildContext context, String app) async {
  try {
    final v = await latestVersion(app);
    final url = (v?['url'] as String?) ?? '';
    final latestVer = (v?['version'] as String?) ?? '';
    if (v == null || url.isEmpty || latestVer.isEmpty || !_isNewer(latestVer, appVersion)) {
      return;
    }
    if (!context.mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Hay una versión nueva'),
        content: Text('Tienes la ${appVersion}, ya está la $latestVer.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Después')),
          FilledButton(
            onPressed: () {
              launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
              Navigator.pop(ctx);
            },
            child: const Text('Descargar'),
          ),
        ],
      ),
    );
  } catch (_) {/* sin internet o sin tabla: no molestar */}
}import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import 'data.dart';

/// Debe coincidir con `version:` de pubspec.yaml (sin el +1). Súbela en cada versión nueva.
const appVersion = '1.0.0';

bool _isNewer(String latest, String current) {
  List<int> p(String v) => v.split('.').map((x) => int.tryParse(x) ?? 0).toList();
  final a = p(latest), b = p(current);
  for (var i = 0; i < 3; i++) {
    final x = i < a.length ? a[i] : 0, y = i < b.length ? b[i] : 0;
    if (x != y) return x > y;
  }
  return false;
}

/// Avisa si hay una versión más nueva (la publicas en la tabla app_version de Supabase).
Future<void> checkForUpdate(BuildContext context, String app) async {
  try {
    final v = await latestVersion(app);
    final url = (v?['url'] as String?) ?? '';
    final latestVer = (v?['version'] as String?) ?? '';
    if (v == null || url.isEmpty || latestVer.isEmpty || !_isNewer(latestVer, appVersion)) {
      return;
    }
    if (!context.mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Hay una versión nueva'),
        content: Text('Tienes la ${appVersion}, ya está la $latestVer.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Después')),
          FilledButton(
            onPressed: () {
              launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
              Navigator.pop(ctx);
            },
            child: const Text('Descargar'),
          ),
        ],
      ),
    );
  } catch (_) {/* sin internet o sin tabla: no molestar */}
}
