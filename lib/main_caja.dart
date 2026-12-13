// App de WINDOWS para la cajera. Compilar con: flutter build windows --release -t lib/main_caja.dart
import 'dart:io';
import 'package:flutter/widgets.dart';
import 'package:window_manager/legacy.dart'; // API clásica, compatible con window_manager 0.7
import 'common.dart';
import 'sales_screen.dart';

/// false = la app abre en ventana normal y permite minimizar.
const kioskFullscreen = false;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (Platform.isWindows) {
    await windowManager.ensureInitialized();
    const options = WindowOptions(
      size: Size(1280, 820),
      minimumSize: Size(900, 620),
      center: true,
      fullScreen: kioskFullscreen,
      title: 'POS - Caja',
    );
    windowManager.waitUntilReadyToShow(options, () async {
      await windowManager.setFullScreen(kioskFullscreen);
      await windowManager.setMinimizable(true);
      await windowManager.show();
      await windowManager.focus();
    });
  }
  await startApp(role: 'cajero', home: (p) => CajaHome(profile: p));
}
