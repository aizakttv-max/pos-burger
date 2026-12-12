// App de WINDOWS para la cajera. Compilar con: flutter build windows -t lib/main_caja.dart
import 'dart:io';
import 'package:flutter/widgets.dart';
import 'package:window_manager/legacy.dart'; // API clásica, compatible con window_manager 0.7
import 'common.dart';
import 'sales_screen.dart';

/// true = la app abre en pantalla completa (modo caja).
const kioskFullscreen = true;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (Platform.isWindows && kioskFullscreen) {
    await windowManager.ensureInitialized();
    windowManager.waitUntilReadyToShow(const WindowOptions(fullScreen: true, title: 'POS'), () async {
      await windowManager.show();
      await windowManager.focus();
    });
  }
  await startApp(role: 'cajero', home: (p) => CajaHome(profile: p));
}
