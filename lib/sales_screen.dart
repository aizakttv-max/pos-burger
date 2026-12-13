import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'common.dart';
import 'data.dart';
import 'ticket.dart';

class SalesScreen extends StatefulWidget {
  final String branchId;
  final DataRowMap? profile;

  const SalesScreen({
    super.key,
    required this.branchId,
    this.profile,
  });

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

  double _efectivoDia = 0;
  double _qrDia = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _cargarTotalesHoy());
  }

  Future<void> _cargarTotalesHoy() async {
    final now = DateTime.now();
    final inicioDia = DateTime(now.year, now.month, now.day).toIso8601String();

    double ef = 0;
    double qr = 0;
    try {
      final rows = await db
          .from('sales')
          .select()
          .eq('branch_id', widget.branchId)
          .gte('created_at', inicioDia);

      for (final raw in rows) {
        final r = Map<String, dynamic>.from(raw);
        final monto = ((r['total'] ?? r['amount'] ?? 0) as num).toDouble();
        final metodo =
            (r['payment_method'] ?? r['method'] ?? '').toString().toLowerCase();
        if (metodo.contains('qr')) {
          qr += monto;
        } else {
          ef += monto;
        }
      }

      if (!mounted) return;
      setState(() {
        _efectivoDia = ef;
        _qrDia = qr;
      });
    } catch (_) {
      // Si aún no existe la tabla 'sales' o tiene otro nombre, suma en vivo al cobrar.
    }
  }

  void _acumularVentaHoy(String metodo, num monto) {
    setState(() {
      if (metodo.toLowerCase().contains('qr')) {
        _qrDia += monto.toDouble();
      } else {
        _efectivoDia += monto.toDouble();
      }
    });
  }

  void add(DataRowMap p, int available) {
    final q = cart[p['id']] ?? 0;
    if (q >= available) {
      snack(context, 'Ya no quedan ${p['name']} disponibles');
      return;
    }
    setState(() => cart[p['id']] = q + 1);
  }

  void setQty(String productId, int newQty, int available) {
    if (newQty <= 0) {
      setState(() => cart.remove(productId));
      return;
    }
    if (newQty > available) {
      snack(context, 'Solo quedan $available disponibles');
      return;
    }
    setState(() => cart[productId] = newQty);
  }

  void removeItem(String productId) {
    setState(() => cart.remove(productId));
  }

  Future<void> reprint() async {
    if (last == null) return;
    final err = await printTicket(last!.$1, last!.$2);
    if (mounted && err != null) snack(context, err);
  }

  Future<void> pay(Map<String, DataRowMap> byId) async {
    final items = [
      for (final e in cart.entries) {'product_id': e.key, 'qty': e.value}
    ];
    final lines = <DataRowMap>[
      for (final e in cart.entries)
        {
          'name': byId[e.key]!['name'],
          'qty': e.value,
          'unit_price': byId[e.key]!['price']
        }
    ];
    final totalCalculado = cart.entries.fold<num>(
      0,
      (s, e) => s + ((byId[e.key]?['price'] ?? 0) as num) * e.value,
    );

    setState(() => busy = true);
    try {
      final sale = await createSale(items, payment);
      final totalCobrado = ((sale['total'] ?? totalCalculado) as num);
      last = (sale, lines);
      _acumularVentaHoy(payment, totalCobrado);
      setState(cart.clear);

      final err = await printTicket(sale, lines);
      if (mounted && err != null) {
        snack(
          context,
          'Venta registrada, pero no se imprimió: $err (usa Reimprimir)',
        );
      }
    } on PostgrestException catch (e) {
      final m = e.message;
      if (mounted) {
        snack(
          context,
          m.startsWith('SIN_STOCK')
              ? 'Ya no quedan disponibles: ${m.split(':').last}. No se imprimió el ticket.'
              : m,
        );
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _cerrarCajaYSalir() async {
    final totalGeneral = _efectivoDia + _qrDia;
    final confirmar = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Cerrar caja'),
            content: Text(
              'Total en efectivo: ${money.format(_efectivoDia)}\n'
              'Total en QR: ${money.format(_qrDia)}\n'
              'Total que debe haber: ${money.format(totalGeneral)}\n\n'
              '¿Deseas cerrar la caja y salir de la aplicación?',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancelar'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Cerrar caja'),
              ),
            ],
          ),
        ) ??
        false;

    if (!confirmar) return;

    try {
      await db.auth.signOut();
    } catch (_) {}

    if (Platform.isWindows) {
      exit(0);
    } else {
      SystemNavigator.pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final totalGeneralDia = _efectivoDia + _qrDia;

    return StreamBuilder<List<DataRowMap>>(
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

            int avail(DataRowMap p) {
              var n = p['track_stock'] == false
                  ? unlimited
                  : (qty[p['id']] ?? 0);
              for (final r in (rs.data ?? <DataRowMap>[]).where(
                (r) => r['product_id'] == p['id'],
              )) {
                n = math.min(
                  n,
                  (qty[r['supply_id']] ?? 0) ~/ (r['qty'] as int),
                );
              }
              return n;
            }

            final total = cart.entries.fold<num>(
              0,
              (s, e) => s + ((byId[e.key]?['price'] ?? 0) as num) * e.value,
            );

            Widget column(String title, String cat) => Expanded(
                  child: Column(
                    children: [
                      Padding(
                        padding: const EdgeInsets.all(8),
                        child: Text(
                          title,
                          style: theme.textTheme.titleMedium,
                        ),
                      ),
                      Expanded(
                        child: ListView(
                          children: [
                            for (final p in all.where((p) => p['category'] == cat))
                              ListTile(
                                enabled: avail(p) > 0,
                                title: Text(p['name']),
                                subtitle: Text(
                                  avail(p) <= 0
                                      ? 'AGOTADO'
                                      : avail(p) >= unlimited
                                          ? money.format(p['price'])
                                          : '${money.format(p['price'])} · quedan ${avail(p)}',
                                ),
                                trailing: (cart[p['id']] ?? 0) > 0
                                    ? CircleAvatar(
                                        radius: 14,
                                        child: Text('${cart[p['id']]}'),
                                      )
                                    : null,
                                onTap: () => add(p, avail(p)),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                );

            return SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(
                    height: 540,
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Expanded(
                          flex: 6,
                          child: Card(
                            elevation: 1,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                            ),
                            child: Row(
                              children: [
                                column('Comidas', 'comida'),
                                const VerticalDivider(width: 1),
                                column('Bebidas', 'bebida'),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(width: 16),
                        Expanded(
                          flex: 4,
                          child: Card(
                            elevation: 1,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                            ),
                            child: Padding(
                              padding: const EdgeInsets.all(18),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Row(
                                    mainAxisAlignment:
                                        MainAxisAlignment.spaceBetween,
                                    children: [
                                      Text(
                                        'Pedido actual',
                                        style: theme.textTheme.titleMedium
                                            ?.copyWith(
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                      IconButton(
                                        tooltip: 'Reimprimir último ticket',
                                        icon: const Icon(Icons.replay),
                                        onPressed: last == null ? null : reprint,
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 8),
                                  Expanded(
                                    child: cart.isEmpty
                                        ? Center(
                                            child: Text(
                                              'Pedido vacío',
                                              style: theme.textTheme.bodyMedium
                                                  ?.copyWith(
                                                color: colors.onSurfaceVariant,
                                              ),
                                            ),
                                          )
                                        : ListView.separated(
                                            itemCount: cart.length,
                                            separatorBuilder: (_, __) =>
                                                const Divider(height: 16),
                                            itemBuilder: (context, idx) {
                                              final entry =
                                                  cart.entries.elementAt(idx);
                                              final pid = entry.key;
                                              final qtyItem = entry.value;
                                              final prod = byId[pid];
                                              if (prod == null) {
                                                return const SizedBox.shrink();
                                              }
                                              final unitPrice =
                                                  ((prod['price'] ?? 0) as num)
                                                      .toDouble();
                                              final subtotal = unitPrice * qtyItem;
                                              final maxAvail = avail(prod);

                                              return Row(
                                                children: [
                                                  Expanded(
                                                    child: Text(
                                                      prod['name'].toString(),
                                                      style: theme
                                                          .textTheme.bodyMedium,
                                                    ),
                                                  ),
                                                  IconButton.outlined(
                                                    visualDensity:
                                                        VisualDensity.compact,
                                                    icon: const Icon(
                                                      Icons.remove,
                                                      size: 16,
                                                    ),
                                                    onPressed: busy
                                                        ? null
                                                        : () => setQty(
                                                              pid,
                                                              qtyItem - 1,
                                                              maxAvail,
                                                            ),
                                                  ),
                                                  SizedBox(
                                                    width: 30,
                                                    child: Text(
                                                      '$qtyItem',
                                                      textAlign:
                                                          TextAlign.center,
                                                      style: theme
                                                          .textTheme.bodyMedium
                                                          ?.copyWith(
                                                        fontWeight:
                                                            FontWeight.bold,
                                                      ),
                                                    ),
                                                  ),
                                                  IconButton.outlined(
                                                    visualDensity:
                                                        VisualDensity.compact,
                                                    icon: const Icon(
                                                      Icons.add,
                                                      size: 16,
                                                    ),
                                                    onPressed: busy
                                                        ? null
                                                        : () => setQty(
                                                              pid,
                                                              qtyItem + 1,
                                                              maxAvail,
                                                            ),
                                                  ),
                                                  IconButton(
                                                    visualDensity:
                                                        VisualDensity.compact,
                                                    tooltip: 'Quitar',
                                                    icon: Icon(
                                                      Icons.close,
                                                      size: 18,
                                                      color:
                                                          colors.onSurfaceVariant,
                                                    ),
                                                    onPressed: busy
                                                        ? null
                                                        : () => removeItem(pid),
                                                  ),
                                                  const SizedBox(width: 6),
                                                  SizedBox(
                                                    width: 76,
                                                    child: Text(
                                                      money.format(subtotal),
                                                      textAlign: TextAlign.right,
                                                      style: theme
                                                          .textTheme.bodyMedium
                                                          ?.copyWith(
                                                        fontWeight:
                                                            FontWeight.w500,
                                                      ),
                                                    ),
                                                  ),
                                                ],
                                              );
                                            },
                                          ),
                                  ),
                                  const SizedBox(height: 12),
                                  Row(
                                    mainAxisAlignment:
                                        MainAxisAlignment.spaceBetween,
                                    children: [
                                      Text(
                                        'Total',
                                        style: theme.textTheme.titleMedium
                                            ?.copyWith(
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                      Text(
                                        money.format(total),
                                        style: theme.textTheme.titleLarge
                                            ?.copyWith(
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 12),
                                  SegmentedButton<String>(
                                    segments: const [
                                      ButtonSegment<String>(
                                        value: 'efectivo',
                                        label: Text('Efectivo'),
                                        icon: Icon(Icons.payments_outlined),
                                      ),
                                      ButtonSegment<String>(
                                        value: 'qr',
                                        label: Text('QR'),
                                        icon: Icon(Icons.qr_code_2),
                                      ),
                                    ],
                                    selected: {payment},
                                    onSelectionChanged: (s) {
                                      if (s.isNotEmpty) {
                                        setState(() => payment = s.first);
                                      }
                                    },
                                  ),
                                  const SizedBox(height: 12),
                                  SizedBox(
                                    height: 46,
                                    child: FilledButton(
                                      onPressed: cart.isEmpty || busy
                                          ? null
                                          : () => pay(byId),
                                      child: Text(
                                        busy
                                            ? 'Procesando...'
                                            : 'Cobrar e imprimir',
                                      ),
                                    ),
                                  ),
                                  const SizedBox(height: 8),
                                  SizedBox(
                                    height: 40,
                                    child: OutlinedButton(
                                      onPressed: cart.isEmpty || busy
                                          ? null
                                          : () => setState(cart.clear),
                                      child: const Text('Vaciar'),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 20),
                  Card(
                    elevation: 1,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(20),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            'Cuadre de caja',
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          const SizedBox(height: 14),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              const Text('Total en efectivo:'),
                              Text(
                                money.format(_efectivoDia),
                                style: theme.textTheme.bodyLarge?.copyWith(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              const Text('Total en QR:'),
                              Text(
                                money.format(_qrDia),
                                style: theme.textTheme.bodyLarge?.copyWith(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                          const Divider(height: 22),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Text(
                                'Total que debe haber:',
                                style: theme.textTheme.titleMedium?.copyWith(
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              Text(
                                money.format(totalGeneralDia),
                                style: theme.textTheme.titleLarge?.copyWith(
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 18),
                          SizedBox(
                            height: 46,
                            child: FilledButton.icon(
                              onPressed: _cerrarCajaYSalir,
                              icon: const Icon(Icons.lock),
                              label: const Text('Cerrar caja'),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}
