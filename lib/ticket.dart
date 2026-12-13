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

String _formatPaymentLabel(DataRowMap sale) {
  final raw = (sale['payment_method'] ?? sale['method'] ?? 'efectivo')
      .toString()
      .trim()
      .toLowerCase();
  if (raw.contains('qr')) return 'QR';
  if (raw.isEmpty) return 'Efectivo';
  return '${raw[0].toUpperCase()}${raw.substring(1)}';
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

  final t =
      DateFormat('dd/MM/yyyy HH:mm').format(_parseSaleDate(sale['created_at']));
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

class _DashedDivider extends StatelessWidget {
  final Color color;
  const _DashedDivider({required this.color});

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        const dashWidth = 5.0;
        const dashSpace = 4.0;
        final count =
            (constraints.maxWidth / (dashWidth + dashSpace)).floor().clamp(1, 200);
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: List.generate(
              count,
              (_) => SizedBox(
                width: dashWidth,
                height: 1.2,
                child: ColoredBox(color: color),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Vista previa visual del ticket estilo recibo térmico en pantalla.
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
  bool _isError = false;

  Future<void> _handlePrint() async {
    if (widget.onPrint == null || _printing) return;
    setState(() {
      _printing = true;
      _statusMessage = null;
      _isError = false;
    });
    try {
      final err = await widget.onPrint!.call();
      if (!mounted) return;
      setState(() {
        if (err != null) {
          _statusMessage = 'No se pudo imprimir: $err';
          _isError = true;
        } else {
          _statusMessage = 'Ticket enviado a impresión.';
          _isError = false;
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _statusMessage = 'No se pudo imprimir: $e';
        _isError = true;
      });
    } finally {
      if (mounted) {
        setState(() => _printing = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final dt = _parseSaleDate(widget.sale['created_at']);
    final fechaStr = DateFormat('dd/MM/yyyy HH:mm').format(dt);
    final branchName = (widget.sale['branch_name'] ?? '').toString().trim();
    final number = widget.sale['number'] ?? 1;
    final total = _resolveSaleTotal(widget.sale, widget.lines);
    final paymentText = _formatPaymentLabel(widget.sale);
    final phone = (widget.sale['branch_phone'] ?? '').toString().trim();

    const paperBg = Color(0xFFFFFFFF);
    const inkColor = Color(0xFF1A1A1A);
    const mutedInk = Color(0xFF555555);
    const dashColor = Color(0xFF888888);

    return Dialog(
      backgroundColor: const Color(0xFF231914),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: widget.mm58 ? 350 : 410,
          maxHeight: 620,
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 18, 18, 14),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: SingleChildScrollView(
                  child: Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 18,
                      vertical: 16,
                    ),
                    decoration: BoxDecoration(
                      color: paperBg,
                      borderRadius: BorderRadius.circular(4),
                      boxShadow: const [
                        BoxShadow(
                          color: Colors.black38,
                          blurRadius: 8,
                          offset: Offset(0, 3),
                        ),
                      ],
                    ),
                    child: DefaultTextStyle(
                      style: const TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 12.5,
                        color: inkColor,
                        height: 1.35,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Image.asset(
                            'assets/logo.png',
                            height: 46,
                            fit: BoxFit.contain,
                            errorBuilder: (_, __, ___) => const SizedBox.shrink(),
                          ),
                          Text(
                            shopName.toUpperCase(),
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              fontFamily: 'monospace',
                              fontSize: 16,
                              fontWeight: FontWeight.w800,
                              color: inkColor,
                              letterSpacing: 0.6,
                            ),
                          ),
                          if (branchName.isNotEmpty)
                            Text(
                              branchName,
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                fontFamily: 'monospace',
                                fontSize: 12,
                                color: mutedInk,
                              ),
                            ),
                          _DashedDivider(color: dashColor),
                          Text('Pedido N° $number'),
                          Text(fechaStr),
                          _DashedDivider(color: dashColor),
                          for (final l in widget.lines) ...[
                            Builder(
                              builder: (_) {
                                final qty = (l['qty'] as num?)?.toInt() ?? 0;
                                final price =
                                    ((l['unit_price'] as num?) ?? 0).toDouble();
                                final sub = (qty * price).toStringAsFixed(2);
                                final itemName = (l['name'] ?? '').toString();
                                return Padding(
                                  padding: const EdgeInsets.symmetric(vertical: 2),
                                  child: Row(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Expanded(
                                        child: Text(
                                          '$qty x $itemName',
                                          style: const TextStyle(
                                            fontFamily: 'monospace',
                                            fontSize: 12.5,
                                            color: inkColor,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 10),
                                      Text(
                                        sub,
                                        style: const TextStyle(
                                          fontFamily: 'monospace',
                                          fontSize: 12.5,
                                          color: inkColor,
                                        ),
                                      ),
                                    ],
                                  ),
                                );
                              },
                            ),
                          ],
                          _DashedDivider(color: dashColor),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              const Text(
                                'TOTAL PAGADO',
                                style: TextStyle(
                                  fontFamily: 'monospace',
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w800,
                                  color: inkColor,
                                ),
                              ),
                              Text(
                                'Bs ${total.toStringAsFixed(2)}',
                                style: const TextStyle(
                                  fontFamily: 'monospace',
                                  fontSize: 14,
                                  fontWeight: FontWeight.w800,
                                  color: inkColor,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 2),
                          Text(
                            'Pago: $paymentText',
                            style: const TextStyle(
                              fontFamily: 'monospace',
                              fontSize: 12,
                              color: mutedInk,
                            ),
                          ),
                          _DashedDivider(color: dashColor),
                          const Text(
                            '¡Gracias por visitarnos!\nVuelva pronto',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontFamily: 'monospace',
                              fontSize: 12,
                              color: inkColor,
                            ),
                          ),
                          if (phone.isNotEmpty) ...[
                            const SizedBox(height: 4),
                            Text(
                              'Tel: $phone',
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                fontFamily: 'monospace',
                                fontSize: 11,
                                color: mutedInk,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              if (_statusMessage != null) ...[
                const SizedBox(height: 10),
                Container(
                  width: double.infinity,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: _isError
                        ? const Color(0xFFE5534B)
                        : const Color(0xFF2E7D32),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    _statusMessage!,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 14),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (widget.onPrint != null)
                    ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFFE86A24),
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 10,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                      ),
                      onPressed: _printing ? null : _handlePrint,
                      icon: const Icon(Icons.print, size: 18),
                      label: Text(
                        _printing ? 'Imprimiendo...' : 'Reimprimir',
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ),
                  if (widget.onPrint != null) const SizedBox(width: 10),
                  OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.white70,
                      side: const BorderSide(color: Colors.white24),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 10,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(8),
                      ),
                    ),
                    onPressed:
                        _printing ? null : () => Navigator.of(context).pop(),
                    child: const Text('Cerrar'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
