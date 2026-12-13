import 'dart:typed_data';
import 'package:esc_pos_utils_plus/esc_pos_utils_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_libserialport/flutter_libserialport.dart';
import 'package:image/image.dart' as img;
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'common.dart';
import 'data.dart';

const shopName = 'WilBurger'; // <- cambiar (sin tildes se imprime mejor)

/// Quita tildes: muchas impresoras térmicas no las imprimen bien.
String clean(String s) {
  const from = 'áéíóúüñÁÉÍÓÚÜÑ¡¿', to = 'aeiouunAEIOUUN!?';
  var r = s;
  for (var i = 0; i < from.length; i++) {
    r = r.replaceAll(from[i], to[i]);
  }
  return r;
}

DateTime _parseSaleDate(dynamic rawDate) {
  final str = rawDate?.toString();
  if (str != null && str.isNotEmpty) {
    final parsed = DateTime.tryParse(str);
    if (parsed != null) return parsed.toLocal();
  }
  return DateTime.now();
}

double _resolveSaleTotal(DataRowMap sale, List<DataRowMap> lines) {
  final rawTotal = sale['total'];
  if (rawTotal is num) return rawTotal.toDouble();
  final parsedTotal = double.tryParse(rawTotal?.toString() ?? '');
  if (parsedTotal != null) return parsedTotal;

  final sum = lines.fold<num>(0, (acc, l) {
    final qty = (l['qty'] as num?) ?? 0;
    final price = (l['unit_price'] as num?) ?? 0;
    return acc + (qty * price);
  });
  return sum.toDouble();
}

class PrinterConfig {
  final String? port; // ej. COM5
  final bool mm58;
  const PrinterConfig(this.port, this.mm58);

  static Future<PrinterConfig> load() async {
    final p = await SharedPreferences.getInstance();
    return PrinterConfig(
      p.getString('printer_port'),
      p.getBool('printer_58') ?? true,
    );
  }

  Future<void> save() async {
    final p = await SharedPreferences.getInstance();
    if (port != null) await p.setString('printer_port', port!);
    await p.setBool('printer_58', mm58);
  }
}

List<String> availablePorts() => SerialPort.availablePorts;

Future<List<int>> buildEscPos(
  DataRowMap sale,
  List<DataRowMap> lines, {
  required bool mm58,
}) async {
  final g = Generator(
    mm58 ? PaperSize.mm58 : PaperSize.mm80,
    await CapabilityProfile.load(),
  );
  final maxName = mm58 ? 20 : 34;
  var b = <int>[];
  b += g.reset();

  try {
    final data = await rootBundle.load('assets/logo.png');
    final logo = img.decodeImage(data.buffer.asUint8List());
    if (logo != null) {
      b += g.imageRaster(img.copyResize(logo, width: mm58 ? 300 : 440));
    }
  } catch (_) {
    // sin logo: se imprime igual
  }

  const center = PosStyles(align: PosAlign.center, bold: true);
  b += g.text(clean(shopName), styles: center);
  b += g.text(
    clean('Sucursal: ${sale['branch_name'] ?? ''}'),
    styles: const PosStyles(align: PosAlign.center),
  );

  final t = DateFormat('dd/MM/yyyy HH:mm').format(_parseSaleDate(sale['created_at']));
  b += g.text('Pedido #${sale['number'] ?? 0}   $t');
  b += g.text(clean('Cajero: ${sale['cashier'] ?? ''}'));
  b += g.hr();

  for (final l in lines) {
    final qty = (l['qty'] as num?)?.toInt() ?? 0;
    final price = ((l['unit_price'] as num?) ?? 0).toDouble();
    var name = clean('$qty x ${l['name'] ?? ''}');
    if (name.length > maxName) name = name.substring(0, maxName);

    b += g.row([
      PosColumn(text: name, width: 8),
      PosColumn(
        text: (qty * price).toStringAsFixed(2),
        width: 4,
        styles: const PosStyles(align: PosAlign.right),
      ),
    ]);
    b += g.text('   ${price.toStringAsFixed(2)} c/u');
  }

  b += g.hr();
  final total = _resolveSaleTotal(sale, lines);
  b += g.text(
    'TOTAL: Bs ${total.toStringAsFixed(2)}',
    styles: const PosStyles(
      align: PosAlign.right,
      bold: true,
      height: PosTextSize.size2,
      width: PosTextSize.size2,
    ),
  );

  final phone = (sale['branch_phone'] ?? '').toString().trim();
  if (phone.isNotEmpty) {
    b += g.text(
      clean('Tel: $phone'),
      styles: const PosStyles(align: PosAlign.center),
    );
  }

  b += g.text(
    clean('Gracias por su compra!'),
    styles: const PosStyles(align: PosAlign.center),
  );
  b += g.feed(3);
  b += g.cut();
  return b;
}

/// Envía bytes a la impresora (puerto COM de la impresora Bluetooth emparejada en Windows).
/// Devuelve null si salió bien, o el motivo del error.
Future<String?> sendToPrinter(List<int> bytes, PrinterConfig cfg) async {
  if (cfg.port == null || cfg.port!.trim().isEmpty) {
    return 'Falta elegir la impresora (botón Impresora).';
  }
  final port = SerialPort(cfg.port!);
  try {
    if (!port.openWrite()) {
      return 'No se pudo abrir ${cfg.port}. ¿Está encendida y emparejada?';
    }
    final data = Uint8List.fromList(bytes);
    for (var i = 0; i < data.length; i += 512) {
      final end = i + 512 > data.length ? data.length : i + 512;
      port.write(data.sublist(i, end), timeout: 3000);
      await Future<void>.delayed(const Duration(milliseconds: 30));
    }
    return null;
  } catch (e) {
    return 'Error de impresión: $e';
  } finally {
    if (port.isOpen) port.close();
    port.dispose();
  }
}

Future<String?> printTicket(DataRowMap sale, List<DataRowMap> lines) async {
  final cfg = await PrinterConfig.load();
  return sendToPrinter(await buildEscPos(sale, lines, mm58: cfg.mm58), cfg);
}

Future<String?> printTest() async {
  final cfg = await PrinterConfig.load();
  final sale = {
    'created_at': DateTime.now().toUtc().toIso8601String(),
    'number': 0,
    'cashier': 'prueba',
    'total': 33.0,
    'branch_name': 'Prueba',
    'branch_phone': '70000000',
  };
  final lines = [
    {'name': 'Hamburguesa de prueba', 'qty': 1, 'unit_price': 25},
    {'name': 'Gaseosa', 'qty': 1, 'unit_price': 8},
  ];
  return sendToPrinter(await buildEscPos(sale, lines, mm58: cfg.mm58), cfg);
}

/// Vista previa visual del ticket en pantalla antes o después de imprimir.
class TicketPreviewDialog extends StatefulWidget {
  final DataRowMap sale;
  final List<DataRowMap> lines;
  final bool mm58;
  final Future<String?> Function()? onPrint;

  const TicketPreviewDialog({
    super.key,
    required this.sale,
    required this.lines,
    this.mm58 = true,
    this.onPrint,
  });

  @override
  State<TicketPreviewDialog> createState() => _TicketPreviewDialogState();
}

class _TicketPreviewDialogState extends State<TicketPreviewDialog> {
  bool _printing = false;
  String? _statusMessage;

  Future<void> _handlePrint() async {
    if (widget.onPrint == null || _printing) return;
    setState(() {
      _printing = true;
      _statusMessage = null;
    });
    try {
      final err = await widget.onPrint!.call();
      if (!mounted) return;
      setState(() {
        _statusMessage = err ?? 'Ticket enviado a impresión.';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _statusMessage = 'Error al imprimir: $e';
      });
    } finally {
      if (mounted) {
        setState(() => _printing = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final maxName = widget.mm58 ? 20 : 34;

    final fechaStr =
        DateFormat('dd/MM/yyyy HH:mm').format(_parseSaleDate(widget.sale['created_at']));
    final branchName = clean((widget.sale['branch_name'] ?? '').toString());
    final cashier = clean((widget.sale['cashier'] ?? '').toString());
    final number = widget.sale['number'] ?? 0;
    final total = _resolveSaleTotal(widget.sale, widget.lines);
    final phone = clean((widget.sale['branch_phone'] ?? '').toString().trim());

    return AlertDialog(
      title: Text('Vista previa (${widget.mm58 ? "58 mm" : "80 mm"})'),
      content: SizedBox(
        width: widget.mm58 ? 290 : 360,
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: colors.surfaceContainerLow,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: colors.outlineVariant),
          ),
          child: SingleChildScrollView(
            child: DefaultTextStyle(
              style: TextStyle(
                fontFamily: 'monospace',
                fontSize: 12,
                color: colors.onSurface,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Image.asset(
                    'assets/logo.png',
                    height: 54,
                    fit: BoxFit.contain,
                    errorBuilder: (_, __, ___) => const SizedBox.shrink(),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    clean(shopName),
                    textAlign: TextAlign.center,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontFamily: 'monospace',
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  if (branchName.isNotEmpty)
                    Text(
                      'Sucursal: $branchName',
                      textAlign: TextAlign.center,
                    ),
                  const SizedBox(height: 6),
                  Text('Pedido #$number   $fechaStr'),
                  if (cashier.isNotEmpty) Text('Cajero: $cashier'),
                  const Divider(height: 14),
                  for (final l in widget.lines) ...[
                    Builder(
                      builder: (_) {
                        final qty = (l['qty'] as num?)?.toInt() ?? 0;
                        final price = ((l['unit_price'] as num?) ?? 0).toDouble();
                        var name = clean('$qty x ${l['name'] ?? ''}');
                        if (name.length > maxName) {
                          name = name.substring(0, maxName);
                        }
                        final sub = (qty * price).toStringAsFixed(2);
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Expanded(child: Text(name)),
                                const SizedBox(width: 8),
                                Text(sub),
                              ],
                            ),
                            Text('   ${price.toStringAsFixed(2)} c/u'),
                            const SizedBox(height: 4),
                          ],
                        );
                      },
                    ),
                  ],
                  const Divider(height: 14),
                  Align(
                    alignment: Alignment.centerRight,
                    child: Text(
                      'TOTAL: Bs ${total.toStringAsFixed(2)}',
                      style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 15,
                      ),
                    ),
                  ),
                  if (phone.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Text('Tel: $phone', textAlign: TextAlign.center),
                  ],
                  const SizedBox(height: 4),
                  Text(
                    clean('Gracias por su compra!'),
                    textAlign: TextAlign.center,
                  ),
                  if (_statusMessage != null) ...[
                    const SizedBox(height: 10),
                    Text(
                      _statusMessage!,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontFamily: null,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: colors.primary,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
      actions: [
        if (widget.onPrint != null)
          TextButton.icon(
            onPressed: _printing ? null : _handlePrint,
            icon: const Icon(Icons.print),
            label: Text(_printing ? 'Imprimiendo...' : 'Imprimir'),
          ),
        FilledButton(
          onPressed: _printing ? null : () => Navigator.pop(context),
          child: const Text('Cerrar'),
        ),
      ],
    );
  }
}
