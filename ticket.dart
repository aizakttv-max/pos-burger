import 'package:esc_pos_utils_plus/esc_pos_utils_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:image/image.dart' as img;
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'common.dart';
import 'data.dart';
import 'usb_printer.dart';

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
  final String? printer; // nombre de la impresora en Windows
  final bool mm58;
  final int feed; // líneas en blanco antes del corte
  final bool logoCompat; // logo con ESC * en vez de GS v 0
  const PrinterConfig(this.printer, this.mm58,
      {this.feed = 2, this.logoCompat = false});

  static Future<PrinterConfig> load() async {
    final p = await SharedPreferences.getInstance();
    return PrinterConfig(
      p.getString('printer_name'),
      p.getBool('printer_58') ?? true,
      feed: p.getInt('printer_feed') ?? 2,
      logoCompat: p.getBool('printer_logo_compat') ?? false,
    );
  }

  Future<void> save() async {
    final p = await SharedPreferences.getInstance();
    if (printer != null) await p.setString('printer_name', printer!);
    await p.setBool('printer_58', mm58);
    await p.setInt('printer_feed', feed);
    await p.setBool('printer_logo_compat', logoCompat);
  }
}

/// Logo en blanco y negro con el comando raster GS v 0, centrado.
List<int> _logoBytes(img.Image source, int width) {
  final logo = img.copyResize(
    source.convert(format: img.Format.uint8, numChannels: 4),
    width: width,
  );
  final rowBytes = (logo.width + 7) ~/ 8;
  final out = <int>[0x1B, 0x61, 1]; // centrar
  // en franjas, para no llenar la memoria de la impresora
  for (var top = 0; top < logo.height; top += 128) {
    final rows = logo.height - top < 128 ? logo.height - top : 128;
    out.addAll([0x1D, 0x76, 0x30, 0, rowBytes, 0, rows, 0]);
    for (var y = top; y < top + rows; y++) {
      for (var x = 0; x < rowBytes; x++) {
        var byte = 0;
        for (var bit = 0; bit < 8; bit++) {
          final px = x * 8 + bit;
          if (px >= logo.width) break;
          final p = logo.getPixel(px, y);
          final lum = 0.299 * p.r + 0.587 * p.g + 0.114 * p.b;
          if (p.a > 127 && lum < 128) byte |= 0x80 >> bit;
        }
        out.add(byte);
      }
    }
  }
  out.addAll([0x1B, 0x61, 0]); // volver a la izquierda
  return out;
}

/// Logo con ESC * (franjas de 24 puntos), para impresoras sin GS v 0.
List<int> _logoCompatBytes(img.Image source, int width) {
  final logo = img.copyResize(
    source.convert(format: img.Format.uint8, numChannels: 4),
    width: width,
  );
  final out = <int>[0x1B, 0x61, 1, 0x1B, 0x33, 24]; // centrar, sin huecos
  for (var top = 0; top < logo.height; top += 24) {
    out.addAll([0x1B, 0x2A, 33, logo.width & 0xFF, logo.width >> 8]);
    for (var x = 0; x < logo.width; x++) {
      for (var k = 0; k < 3; k++) {
        var byte = 0;
        for (var bit = 0; bit < 8; bit++) {
          final y = top + k * 8 + bit;
          if (y >= logo.height) break;
          final p = logo.getPixel(x, y);
          final lum = 0.299 * p.r + 0.587 * p.g + 0.114 * p.b;
          if (p.a > 127 && lum < 128) byte |= 0x80 >> bit;
        }
        out.add(byte);
      }
    }
    out.add(0x0A);
  }
  out.addAll([0x1B, 0x32, 0x1B, 0x61, 0]); // interlineado normal, izquierda
  return out;
}

/// Parte un texto en líneas de [max] caracteres sin cortar palabras.
List<String> _wrap(String text, int max) {
  final out = <String>[];
  var line = '';
  for (var word in text.split(' ')) {
    if (line.isNotEmpty && line.length + 1 + word.length > max) {
      out.add(line);
      line = '';
    }
    while (word.length > max) {
      out.add(word.substring(0, max));
      word = word.substring(max);
    }
    line = line.isEmpty ? word : '$line $word';
  }
  if (line.isNotEmpty) out.add(line);
  return out;
}

/// Avanza lo mínimo y corta (GS V 66 0: llega a la cuchilla y corta).
List<int> _finTicket(Generator g, int feed) =>
    [...g.feed(feed), ...g.rawBytes([0x1D, 0x56, 0x42, 0x00])];

/// Comanda de cocina: pedido y cantidades, sin precios ni logo.
Future<List<int>> buildKitchen(
  DataRowMap sale,
  List<DataRowMap> lines, {
  required bool mm58,
}) async {
  final g = Generator(
    mm58 ? PaperSize.mm58 : PaperSize.mm80,
    await CapabilityProfile.load(),
  );
  const big = PosStyles(
    bold: true,
    height: PosTextSize.size2,
    width: PosTextSize.size2,
  );
  final hora =
      DateFormat('HH:mm').format(_parseSaleDate(sale['created_at']));
  var b = <int>[];
  b += g.reset();
  b += g.text('COCINA', styles: const PosStyles(align: PosAlign.center, bold: true));
  b += g.text('#${sale['number'] ?? 0}  $hora', styles: big);
  b += g.hr();
  for (final l in lines) {
    final qty = (l['qty'] as num?)?.toInt() ?? 0;
    for (final t in _wrap(clean('$qty x ${l['name'] ?? ''}'), mm58 ? 16 : 24)) {
      b += g.text(t, styles: big);
    }
  }
  b += _finTicket(g, (await PrinterConfig.load()).feed);
  return b;
}

Future<List<int>> buildEscPos(
  DataRowMap sale,
  List<DataRowMap> lines, {
  required bool mm58,
}) async {
  final g = Generator(
    mm58 ? PaperSize.mm58 : PaperSize.mm80,
    await CapabilityProfile.load(),
  );
  var b = <int>[];
  b += g.reset();
  final cfg = await PrinterConfig.load();

  try {
    final data = await rootBundle.load('assets/logo.png');
    final logo = img.decodeImage(data.buffer.asUint8List());
    if (logo == null) throw const FormatException('logo.png no es válido');
    b += cfg.logoCompat
        ? _logoCompatBytes(logo, mm58 ? 240 : 320)
        : _logoBytes(logo, mm58 ? 240 : 320);
  } catch (e) {
    // se imprime igual, con el motivo a la vista
    b += g.text(clean('[Logo no impreso: $e]'));
  }

  b += g.text(
    clean(shopName),
    styles: const PosStyles(
      align: PosAlign.center,
      bold: true,
      height: PosTextSize.size2,
      width: PosTextSize.size2,
    ),
  );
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

    // nombre completo, en las líneas que haga falta
    for (final t in _wrap(clean('$qty x ${l['name'] ?? ''}'), mm58 ? 32 : 48)) {
      b += g.text(t);
    }
    b += g.row([
      PosColumn(
        text: qty > 1 ? '   ${price.toStringAsFixed(2)} c/u' : ' ',
        width: 7,
      ),
      PosColumn(
        text: (qty * price).toStringAsFixed(2),
        width: 5,
        styles: const PosStyles(align: PosAlign.right),
      ),
    ]);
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
  b += _finTicket(g, cfg.feed);
  return b;
}

/// Envía bytes a la impresora USB instalada en Windows.
/// Devuelve null si salió bien, o el motivo del error.
Future<String?> sendToPrinter(List<int> bytes, PrinterConfig cfg) async {
  if (cfg.printer == null || cfg.printer!.trim().isEmpty) {
    return 'Falta elegir la impresora (botón Impresora).';
  }
  try {
    return printRaw(cfg.printer!, bytes);
  } catch (e) {
    return 'Error de impresión: $e';
  }
}

Future<String?> printTicket(DataRowMap sale, List<DataRowMap> lines) async {
  final cfg = await PrinterConfig.load();
  return sendToPrinter(await buildEscPos(sale, lines, mm58: cfg.mm58), cfg);
}

/// Imprime el ticket del cliente y, 7 segundos después, el de cocina.
/// No espera los 7 segundos, así la caja no se queda bloqueada.
Future<String?> printSale(
  DataRowMap sale,
  List<DataRowMap> lines, {
  required void Function(String error) onKitchenError,
}) async {
  final err = await printTicket(sale, lines);
  Future<void>.delayed(const Duration(seconds: 7), () async {
    try {
      final cfg = await PrinterConfig.load();
      final e = await sendToPrinter(
          await buildKitchen(sale, lines, mm58: cfg.mm58), cfg);
      if (e != null) onKitchenError(e);
    } catch (e) {
      onKitchenError('$e');
    }
  });
  return err;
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
                            shopName,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              fontFamily: 'monospace',
                              fontSize: 18,
                              fontWeight: FontWeight.w800,
                              color: inkColor,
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
