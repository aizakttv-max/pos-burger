import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'common.dart';
import 'data.dart';
import 'ticket.dart';
import 'updater.dart';

class CajaHome extends StatefulWidget {
  final DataRowMap profile;
  const CajaHome({super.key, required this.profile});
  @override
  State<CajaHome> createState() => _CajaHomeState();
}

class _CajaHomeState extends State<CajaHome> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => checkForUpdate(context, 'caja'));
  }

  @override
  Widget build(BuildContext context) {
    final bid = widget.profile['branch_id'] as String?;
    if (bid == null) return const Notice('No tienes sucursal asignada. Avisa al administrador.');
    return Scaffold(
      appBar: AppBar(
        title: Text('POS · ${widget.profile['username']}  (v$appVersion)'),
        actions: [
          IconButton(
            tooltip: 'Impresora',
            icon: const Icon(Icons.print),
            onPressed: () => showDialog<void>(context: context, builder: (_) => const PrinterDialog()),
          ),
          IconButton(tooltip: 'Cerrar sesión', icon: const Icon(Icons.logout),
              onPressed: () => db.auth.signOut()),
        ],
      ),
      body: SalesScreen(branchId: bid),
    );
  }
}

class PrinterDialog extends StatefulWidget {
  const PrinterDialog({super.key});
  @override
  State<PrinterDialog> createState() => _PrinterDialogState();
}

class _PrinterDialogState extends State<PrinterDialog> {
  List<String> ports = availablePorts();
  String? port;
  bool mm58 = true;
  String? result;

  @override
  void initState() {
    super.initState();
    PrinterConfig.load().then((c) => setState(() {
          port = ports.contains(c.port) ? c.port : null;
          mm58 = c.mm58;
        }));
  }

  Future<void> save() => PrinterConfig(port, mm58).save();

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Impresora Bluetooth'),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Elige el puerto COM de la impresora (Windows lo crea al emparejarla).'),
            DropdownButton<String>(
              value: port,
              isExpanded: true,
              hint: Text(ports.isEmpty ? 'No hay puertos COM' : 'Elige un puerto'),
              items: [for (final p in ports) DropdownMenuItem(value: p, child: Text(p))],
              onChanged: (v) => setState(() => port = v),
            ),
            TextButton.icon(
              icon: const Icon(Icons.refresh),
              label: const Text('Buscar de nuevo'),
              onPressed: () => setState(() => ports = availablePorts()),
            ),
            SegmentedButton<bool>(
              segments: const [
                ButtonSegment(value: true, label: Text('Papel 58 mm')),
                ButtonSegment(value: false, label: Text('Papel 80 mm')),
              ],
              selected: {mm58},
              onSelectionChanged: (s) => setState(() => mm58 = s.first),
            ),
            if (result != null)
              Padding(padding: const EdgeInsets.only(top: 12), child: Text(result!)),
          ]),
        ),
        actions: [
          TextButton(
            onPressed: () async {
              await save();
              final r = await printTest();
              setState(() => result = r ?? 'Prueba enviada. ¿Salió el ticket?');
            },
            child: const Text('Imprimir prueba'),
          ),
          FilledButton(
            onPressed: () async {
              await save();
              if (context.mounted) Navigator.pop(context);
            },
            child: const Text('Guardar'),
          ),
        ],
      );
}

class SalesScreen extends StatefulWidget {
  final String branchId;
  const SalesScreen({super.key, required this.branchId});
  @override
  State<SalesScreen> createState() => _SalesState();
}

class _SalesState extends State<SalesScreen> {
  late final products = productsStream();
  late final stock = stockStream(widget.branchId);
  late final recipes = recipesStream();
  final cart = <String, int>{};
  String payment = 'efectivo';
  bool busy = false;
  (DataRowMap, List<DataRowMap>)? last; // última venta, para reimprimir

  void add(DataRowMap p, int available) {
    final q = cart[p['id']] ?? 0;
    if (q >= available) {
      snack(context, 'Ya no quedan ${p['name']} disponibles');
      return;
    }
    setState(() => cart[p['id']] = q + 1);
  }

  Future<void> reprint() async {
    if (last == null) return;
    final err = await printTicket(last!.$1, last!.$2);
    if (mounted && err != null) snack(context, err);
  }

  Future<void> pay(Map<String, DataRowMap> byId) async {
    final items = [for (final e in cart.entries) {'product_id': e.key, 'qty': e.value}];
    final lines = <DataRowMap>[
      for (final e in cart.entries)
        {'name': byId[e.key]!['name'], 'qty': e.value, 'unit_price': byId[e.key]!['price']}
    ];
    setState(() => busy = true);
    try {
      final sale = await createSale(items, payment); // aquí se validan producto e insumos
      last = (sale, lines);
      setState(cart.clear);
      final err = await printTicket(sale, lines); // solo imprime si la venta fue aceptada
      if (mounted && err != null) {
        snack(context, 'Venta registrada, pero no se imprimió: $err (usa Reimprimir)');
      }
    } on PostgrestException catch (e) {
      final m = e.message;
      if (mounted) {
        snack(context, m.startsWith('SIN_STOCK')
            ? 'Ya no quedan disponibles: ${m.split(':').last}. No se imprimió el ticket.'
            : m);
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => StreamBuilder<List<DataRowMap>>(
        stream: products,
        builder: (context, ps) => StreamBuilder<List<DataRowMap>>(
          stream: stock,
          builder: (context, ss) => StreamBuilder<List<DataRowMap>>(
            stream: recipes,
            builder: (context, rs) {
              final qty = {
                for (final s in ss.data ?? <DataRowMap>[])
                  s['product_id'] as String: s['qty'] as int
              };
              final all = (ps.data ?? <DataRowMap>[])
                  .where((p) => p['active'] == true && p['category'] != 'insumo')
                  .toList();
              final byId = {for (final p in all) p['id'] as String: p};
              const unlimited = 9999;

              /// Cuántos se pueden vender: stock propio y lo que alcanzan los insumos.
              int avail(DataRowMap p) {
                var n = p['track_stock'] == false ? unlimited : (qty[p['id']] ?? 0);
                for (final r in (rs.data ?? <DataRowMap>[]).where((r) => r['product_id'] == p['id'])) {
                  n = math.min(n, (qty[r['supply_id']] ?? 0) ~/ (r['qty'] as int));
                }
                return n;
              }

              final total = cart.entries
                  .fold<num>(0, (s, e) => s + (byId[e.key]?['price'] ?? 0) * e.value);

              Widget column(String title, String cat) => Expanded(
                    child: Column(children: [
                      Padding(padding: const EdgeInsets.all(8),
                          child: Text(title, style: Theme.of(context).textTheme.titleMedium)),
                      Expanded(
                        child: ListView(children: [
                          for (final p in all.where((p) => p['category'] == cat))
                            ListTile(
                              enabled: avail(p) > 0,
                              title: Text(p['name']),
                              subtitle: Text(avail(p) <= 0
                                  ? 'AGOTADO'
                                  : avail(p) >= unlimited
                                      ? money.format(p['price'])
                                      : '${money.format(p['price'])} · quedan ${avail(p)}'),
                              trailing: (cart[p['id']] ?? 0) > 0
                                  ? CircleAvatar(radius: 14, child: Text('${cart[p['id']]}'))
                                  : null,
                              onTap: () => add(p, avail(p)),
                            ),
                        ]),
                      ),
                    ]),
                  );

              return Column(children: [
                Expanded(child: Row(children: [
                  column('Comidas', 'comida'),
                  const VerticalDivider(width: 1),
                  column('Bebidas', 'bebida'),
                ])),
                Material(
                  elevation: 8,
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Row(children: [
                      Expanded(child: Text(
                        cart.isEmpty ? 'Pedido vacío'
                            : cart.entries.map((e) => '${e.value} ${byId[e.key]?['name']}').join(', '),
                        maxLines: 2, overflow: TextOverflow.ellipsis)),
                      DropdownButton<String>(
                        value: payment,
                        items: const [
                          DropdownMenuItem(value: 'efectivo', child: Text('Efectivo')),
                          DropdownMenuItem(value: 'qr', child: Text('QR')),
                        ],
                        onChanged: (v) => setState(() => payment = v!),
                      ),
                      IconButton(tooltip: 'Vaciar', icon: const Icon(Icons.delete_outline),
                          onPressed: () => setState(cart.clear)),
                      IconButton(tooltip: 'Reimprimir último ticket', icon: const Icon(Icons.replay),
                          onPressed: last == null ? null : reprint),
                      FilledButton(
                        onPressed: cart.isEmpty || busy ? null : () => pay(byId),
                        child: Text('Cobrar ${money.format(total)}'),
                      ),
                    ]),
                  ),
                ),
              ]);
            },
          ),
        ),
      );
}
