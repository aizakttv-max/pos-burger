import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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
  double _efectivoDia = 0;
  double _qrDia = 0;
  final GlobalKey<_SalesState> _salesKey = GlobalKey<_SalesState>();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      checkForUpdate(context, 'caja');
      _cargarTotalesHoy();
    });
  }

  Future<void> _cargarTotalesHoy() async {
    final bid = widget.profile['branch_id'] as String?;
    if (bid == null) return;

    final now = DateTime.now();
    final inicioDia = DateTime(now.year, now.month, now.day).toIso8601String();

    double ef = 0;
    double qr = 0;
    try {
      final rows = await db
          .from('sales')
          .select()
          .eq('branch_id', bid)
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
    } catch (_) {}
  }

  void _acumularVenta(String metodo, num monto) {
    setState(() {
      if (metodo.toLowerCase().contains('qr')) {
        _qrDia += monto.toDouble();
      } else {
        _efectivoDia += monto.toDouble();
      }
    });
  }

  Future<void> _mostrarCuadreYCerrar() async {
    final totalGeneral = _efectivoDia + _qrDia;
    final confirmar = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Cuadre de caja'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text('Total en efectivo:'),
                    Text(
                      money.format(_efectivoDia),
                      style: const TextStyle(fontWeight: FontWeight.w600),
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
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ],
                ),
                const Divider(height: 20),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text(
                      'Total que debe haber:',
                      style: TextStyle(fontWeight: FontWeight.bold),
                    ),
                    Text(
                      money.format(totalGeneral),
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                const Text(
                  'Al pulsar Cerrar caja se cerrará la sesión y la aplicación.',
                  style: TextStyle(fontSize: 12),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancelar'),
              ),
              FilledButton.icon(
                onPressed: () => Navigator.pop(ctx, true),
                icon: const Icon(Icons.lock),
                label: const Text('Cerrar caja'),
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
    final bid = widget.profile['branch_id'] as String?;
    if (bid == null) {
      return const Notice('No tienes sucursal asignada. Avisa al administrador.');
    }

    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final totalGeneral = _efectivoDia + _qrDia;

    return Scaffold(
      appBar: AppBar(
        title: Row(
          children: [
            const Icon(Icons.storefront),
            const SizedBox(width: 8),
            Text(
              '$shopName · Punto de venta',
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(width: 12),
            Text(
              '${widget.profile['username']} · v$appVersion',
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
          ],
        ),
        actions: [
          FilledButton.tonalIcon(
            onPressed: () => _salesKey.currentState?.clearCart(),
            icon: const Icon(Icons.add_shopping_cart, size: 18),
            label: const Text('Nueva venta'),
          ),
          const SizedBox(width: 8),
          OutlinedButton.icon(
            onPressed: _mostrarCuadreYCerrar,
            icon: const Icon(Icons.account_balance_wallet_outlined, size: 18),
            label: const Text('Cuadre / Cerrar caja'),
          ),
          const SizedBox(width: 8),
          PopupMenuButton<String>(
            tooltip: 'Menú',
            icon: const Icon(Icons.settings),
            onSelected: (value) async {
              if (value == 'printer') {
                await showDialog<void>(
                  context: context,
                  builder: (_) => const PrinterDialog(),
                );
              } else if (value == 'refresh') {
                await _cargarTotalesHoy();
              } else if (value == 'logout') {
                await db.auth.signOut();
              }
            },
            itemBuilder: (_) => const [
              PopupMenuItem(
                value: 'printer',
                child: ListTile(
                  leading: Icon(Icons.print),
                  title: Text('Configurar impresora'),
                  contentPadding: EdgeInsets.zero,
                ),
              ),
              PopupMenuItem(
                value: 'refresh',
                child: ListTile(
                  leading: Icon(Icons.refresh),
                  title: Text('Actualizar totales del día'),
                  contentPadding: EdgeInsets.zero,
                ),
              ),
              PopupMenuDivider(),
              PopupMenuItem(
                value: 'logout',
                child: ListTile(
                  leading: Icon(Icons.logout),
                  title: Text('Cerrar sesión'),
                  contentPadding: EdgeInsets.zero,
                ),
              ),
            ],
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              height: 560,
              child: SalesScreen(
                key: _salesKey,
                branchId: bid,
                profile: widget.profile,
                onSaleCompleted: _acumularVenta,
              ),
            ),
            const SizedBox(height: 16),
            Card(
              elevation: 1,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
              ),
              child: Padding(
                padding: const EdgeInsets.all(18),
                child: Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  runAlignment: WrapAlignment.center,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 24,
                  runSpacing: 12,
                  children: [
                    Text(
                      'Cuadre de caja',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    Text('Efectivo: ${money.format(_efectivoDia)}'),
                    Text('QR: ${money.format(_qrDia)}'),
                    Text(
                      'Total que debe haber: ${money.format(totalGeneral)}',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    FilledButton.icon(
                      onPressed: _mostrarCuadreYCerrar,
                      icon: const Icon(Icons.lock),
                      label: const Text('Cerrar caja'),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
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
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Elige el puerto COM de la impresora (Windows lo crea al emparejarla).',
              ),
              DropdownButton<String>(
                value: port,
                isExpanded: true,
                hint: Text(ports.isEmpty ? 'No hay puertos COM' : 'Elige un puerto'),
                items: [
                  for (final p in ports)
                    DropdownMenuItem(value: p, child: Text(p))
                ],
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
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(result!),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () async {
              await save();
              final r = await printTest();
              if (mounted) {
                setState(() => result = r ?? 'Prueba enviada. ¿Salió el ticket?');
              }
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
  final DataRowMap? profile;
  final void Function(String paymentMethod, num total)? onSaleCompleted;

  const SalesScreen({
    super.key,
    required this.branchId,
    this.profile,
    this.onSaleCompleted,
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
  (DataRowMap, List<DataRowMap>)? last; // última venta, para vista previa / reimprimir

  void clearCart() {
    setState(cart.clear);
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

  Future<void> _abrirVistaPrevia((DataRowMap, List<DataRowMap>) venta) async {
    final cfg = await PrinterConfig.load();
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (_) => TicketPreviewDialog(
        sale: venta.$1,
        lines: venta.$2,
        mm58: cfg.mm58,
        onPrint: () => printTicket(venta.$1, venta.$2),
      ),
    );
  }

  Future<void> reprint() async {
    if (last == null) return;
    await _abrirVistaPrevia(last!);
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
          'unit_price': byId[e.key]!['price'],
        }
    ];
    final totalCalculado = cart.entries.fold<num>(
      0,
      (s, e) => s + ((byId[e.key]?['price'] ?? 0) as num) * e.value,
    );

    setState(() => busy = true);
    try {
      final rawSale = await createSale(items, payment);
      final sale = <String, dynamic>{
        'created_at': DateTime.now().toIso8601String(),
        'cashier': widget.profile?['username'] ?? '',
        'total': totalCalculado,
        ...rawSale,
      };
      final totalCobrado = ((sale['total'] ?? totalCalculado) as num);
      final ventaRegistrada = (sale, lines);

      last = ventaRegistrada;
      widget.onSaleCompleted?.call(payment, totalCobrado);
      setState(cart.clear);

      final err = await printTicket(sale, lines);
      if (!mounted) return;

      if (err != null) {
        snack(
          context,
          'Venta registrada, pero no se imprimió: $err',
        );
      }
      await _abrirVistaPrevia(ventaRegistrada);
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

              final theme = Theme.of(context);
              final colors = theme.colorScheme;

              Widget productGrid(String title, IconData icon, List<String> cats) {
                final itemsCat = all
                    .where((p) =>
                        cats.contains((p['category'] ?? '').toString().toLowerCase()))
                    .toList();

                return Expanded(
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(icon, size: 18, color: colors.primary),
                            const SizedBox(width: 8),
                            Text(
                              title.toUpperCase(),
                              style: theme.textTheme.labelLarge?.copyWith(
                                fontWeight: FontWeight.bold,
                                letterSpacing: 0.8,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        Expanded(
                          child: GridView.builder(
                            itemCount: itemsCat.length,
                            gridDelegate:
                                const SliverGridDelegateWithMaxCrossAxisExtent(
                              maxCrossAxisExtent: 175,
                              mainAxisExtent: 92,
                              crossAxisSpacing: 10,
                              mainAxisSpacing: 10,
                            ),
                            itemBuilder: (_, idx) {
                              final p = itemsCat[idx];
                              final available = avail(p);
                              final inCart = cart[p['id']] ?? 0;
                              final enabled = available > 0;

                              return InkWell(
                                borderRadius: BorderRadius.circular(12),
                                onTap: enabled ? () => add(p, available) : null,
                                child: Container(
                                  padding: const EdgeInsets.all(12),
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(12),
                                    border: Border.all(
                                      color: inCart > 0
                                          ? colors.primary
                                          : colors.outlineVariant,
                                      width: inCart > 0 ? 1.8 : 1,
                                    ),
                                  ),
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    mainAxisAlignment:
                                        MainAxisAlignment.spaceBetween,
                                    children: [
                                      Row(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Expanded(
                                            child: Text(
                                              p['name'].toString(),
                                              maxLines: 2,
                                              overflow: TextOverflow.ellipsis,
                                              style: theme.textTheme.bodyMedium
                                                  ?.copyWith(
                                                fontWeight: FontWeight.w600,
                                                color: enabled
                                                    ? colors.onSurface
                                                    : colors.onSurface
                                                        .withValues(alpha: 0.4),
                                              ),
                                            ),
                                          ),
                                          if (inCart > 0)
                                            CircleAvatar(
                                              radius: 11,
                                              child: Text(
                                                '$inCart',
                                                style: const TextStyle(
                                                  fontSize: 11,
                                                ),
                                              ),
                                            ),
                                        ],
                                      ),
                                      Text(
                                        !enabled
                                            ? 'AGOTADO'
                                            : money.format(p['price']),
                                        style: theme.textTheme.bodyMedium
                                            ?.copyWith(
                                          fontWeight: FontWeight.bold,
                                          color: enabled
                                              ? colors.primary
                                              : colors.error,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              }

              return Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    flex: 7,
                    child: Card(
                      elevation: 1,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Row(
                        children: [
                          productGrid(
                            'Platos',
                            Icons.restaurant,
                            ['comida', 'plato'],
                          ),
                          const VerticalDivider(width: 1),
                          productGrid(
                            'Bebidas y refrescos',
                            Icons.local_drink,
                            ['bebida', 'bebidas', 'refresco'],
                          ),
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
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Text(
                                  'Pedido actual',
                                  style: theme.textTheme.titleMedium?.copyWith(
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                                IconButton(
                                  tooltip: 'Ver / reimprimir último ticket',
                                  icon: const Icon(Icons.receipt_long),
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
                                        style: theme.textTheme.bodyMedium?.copyWith(
                                          color: colors.onSurfaceVariant,
                                        ),
                                      ),
                                    )
                                  : ListView.separated(
                                      itemCount: cart.length,
                                      separatorBuilder: (_, __) =>
                                          const Divider(height: 16),
                                      itemBuilder: (context, idx) {
                                        final entry = cart.entries.elementAt(idx);
                                        final pid = entry.key;
                                        final qtyItem = entry.value;
                                        final prod = byId[pid];
                                        if (prod == null) {
                                          return const SizedBox.shrink();
                                        }
                                        final unitPrice =
                                            ((prod['price'] ?? 0) as num).toDouble();
                                        final subtotal = unitPrice * qtyItem;
                                        final maxAvail = avail(prod);

                                        return Row(
                                          children: [
                                            Expanded(
                                              child: Text(
                                                prod['name'].toString(),
                                                style: theme.textTheme.bodyMedium,
                                              ),
                                            ),
                                            IconButton.outlined(
                                              visualDensity: VisualDensity.compact,
                                              icon: const Icon(Icons.remove, size: 16),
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
                                                textAlign: TextAlign.center,
                                                style: theme.textTheme.bodyMedium
                                                    ?.copyWith(
                                                  fontWeight: FontWeight.bold,
                                                ),
                                              ),
                                            ),
                                            IconButton.outlined(
                                              visualDensity: VisualDensity.compact,
                                              icon: const Icon(Icons.add, size: 16),
                                              onPressed: busy
                                                  ? null
                                                  : () => setQty(
                                                        pid,
                                                        qtyItem + 1,
                                                        maxAvail,
                                                      ),
                                            ),
                                            IconButton(
                                              visualDensity: VisualDensity.compact,
                                              tooltip: 'Quitar',
                                              icon: Icon(
                                                Icons.close,
                                                size: 18,
                                                color: colors.onSurfaceVariant,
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
                                                style: theme.textTheme.bodyMedium
                                                    ?.copyWith(
                                                  fontWeight: FontWeight.w500,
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
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Text(
                                  'Total',
                                  style: theme.textTheme.titleMedium?.copyWith(
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                                Text(
                                  money.format(total),
                                  style: theme.textTheme.titleLarge?.copyWith(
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
                                  busy ? 'Procesando...' : 'Cobrar e imprimir',
                                ),
                              ),
                            ),
                            const SizedBox(height: 8),
                            SizedBox(
                              height: 40,
                              child: OutlinedButton(
                                onPressed: cart.isEmpty || busy
                                    ? null
                                    : clearCart,
                                child: const Text('Vaciar'),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      );
}
