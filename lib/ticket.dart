import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'data.dart';
import 'ticket.dart';

class WilBurgerTicketPreview extends StatelessWidget {
  final DataRowMap sale;
  final List<DataRowMap> lines;
  final bool mm58;
  final VoidCallback? onPrint;

  const WilBurgerTicketPreview({
    super.key,
    required this.sale,
    required this.lines,
    this.mm58 = true,
    this.onPrint,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final maxName = mm58 ? 20 : 34;

    final rawDate = sale['created_at']?.toString();
    final fechaStr = rawDate != null && rawDate.isNotEmpty
        ? DateFormat('dd/MM/yyyy HH:mm').format(DateTime.parse(rawDate).toLocal())
        : DateFormat('dd/MM/yyyy HH:mm').format(DateTime.now());

    final branchName = clean((sale['branch_name'] ?? '').toString());
    final cashier = clean((sale['cashier'] ?? '').toString());
    final number = sale['number'] ?? 0;
    final total = ((sale['total'] ??
                lines.fold<num>(
                  0,
                  (acc, l) =>
                      acc + ((l['qty'] ?? 0) as num) * ((l['unit_price'] ?? 0) as num),
                )) as num)
        .toDouble();
    final phone = (sale['branch_phone'] ?? '').toString();

    return AlertDialog(
      title: Text('Vista previa (${mm58 ? "58 mm" : "80 mm"})'),
      content: SizedBox(
        width: mm58 ? 290 : 360,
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
                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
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
                  for (final l in lines) ...[
                    Builder(builder: (_) {
                      final qty = (l['qty'] ?? 0) as int;
                      final price = ((l['unit_price'] ?? 0) as num).toDouble();
                      var name = clean('$qty x ${l['name']}');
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
                    }),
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
                  const Text(
                    'Gracias por su compra!',
                    textAlign: TextAlign.center,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
      actions: [
        if (onPrint != null)
          TextButton.icon(
            onPressed: onPrint,
            icon: const Icon(Icons.print),
            label: const Text('Imprimir'),
          ),
        FilledButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cerrar'),
        ),
      ],
    );
  }
}
