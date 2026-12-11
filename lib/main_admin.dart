// App del CELULAR para el administrador. Compilar con: flutter build apk -t lib/main_admin.dart
import 'admin_screens.dart';
import 'common.dart';

Future<void> main() => startApp(role: 'admin', home: (_) => const AdminHome());
