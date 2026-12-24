// App de WINDOWS para la cajera. Compilar con: flutter build windows --release -t lib/main_caja.dart
import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:window_manager/legacy.dart'; // API clásica, compatible con window_manager 0.7
import 'common.dart';
import 'data.dart';
import 'ticket.dart';
import 'usb_printer.dart';
import 'updater.dart';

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

class CajaHome extends StatefulWidget {
  final DataRowMap profile;
  const CajaHome({super.key, required this.profile});

  @override
  State<CajaHome> createState() => _CajaHomeState();
}

class _CajaHomeState extends State<CajaHome> {
  double _efectivoDia = 0;
  double _qrDia = 0;

  late final Stream<List<DataRowMap>> _productsStream = productsStream();
  late final Stream<List<DataRowMap>>? _stockStream =
      widget.profile['branch_id'] == null
          ? null
          : stockStream(widget.profile['branch_id'] as String);
  late final Stream<List<DataRowMap>> _recipesStream = recipesStream();

  final Map<String, int> _cart = {};
  String _payment = 'efectivo';
  bool _busy = false;
  (DataRowMap, List<DataRowMap>)? _lastSale;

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
    final inicioDia =
        DateTime(now.year, now.month, now.day).toIso8601String();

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
        final metodo = (r['payment_method'] ?? r['method'] ?? '')
            .toString()
            .toLowerCase();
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

  void _clearCart() {
    setState(_cart.clear);
  }

  void _addProduct(DataRowMap product, int maxAvailable) {
    final id = product['id'].toString();
    final current = _cart[id] ?? 0;
    if (current >= maxAvailable) {
      snack(context, 'Ya no quedan más unidades de ${product['name']}');
      return;
    }
    setState(() => _cart[id] = current + 1);
  }

  void _setQty(String productId, int newQty, int maxAvailable) {
    if (newQty <= 0) {
      setState(() => _cart.remove(productId));
      return;
    }
    if (newQty > maxAvailable) {
      snack(context, 'Solo quedan $maxAvailable disponibles según stock/receta');
      return;
    }
    setState(() => _cart[productId] = newQty);
  }

  void _removeItem(String productId) {
    setState(() => _cart.remove(productId));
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

  Future<void> _reprintLast() async {
    if (_lastSale == null) return;
    await _abrirVistaPrevia(_lastSale!);
  }

  Future<void> _pay(Map<String, DataRowMap> byId) async {
    final items = [
      for (final e in _cart.entries) {'product_id': e.key, 'qty': e.value}
    ];
    final lines = <DataRowMap>[
      for (final e in _cart.entries)
        {
          'name': byId[e.key]!['name'],
          'qty': e.value,
          'unit_price': byId[e.key]!['price'],
        }
    ];
    final totalCalculado = _cart.entries.fold<num>(
      0,
      (s, e) => s + ((byId[e.key]?['price'] ?? 0) as num) * e.value,
    );

    setState(() => _busy = true);
    try {
      final rawSale = await createSale(items, _payment);
      final sale = <String, dynamic>{
        'created_at': DateTime.now().toIso8601String(),
        'cashier': widget.profile['username'] ?? '',
        'payment_method': _payment,
        'total': totalCalculado,
        ...rawSale,
      };
      final totalCobrado = ((sale['total'] ?? totalCalculado) as num);
      final ventaRegistrada = (sale, lines);

      _lastSale = ventaRegistrada;
      _acumularVenta(_payment, totalCobrado);
      setState(_cart.clear);

      final err = await printSale(
        sale,
        lines,
        onKitchenError: (e) {
          if (mounted) snack(context, 'No se imprimió la comanda de cocina: $e');
        },
      );
      if (!mounted) return;
      if (err != null) {
        snack(context, 'Venta registrada, pero no se imprimió: $err');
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
      if (mounted) setState(() => _busy = false);
    }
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
      return const Notice(
          'No tienes sucursal asignada. Avisa al administrador.');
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
            onPressed: _clearCart,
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
                  builder: (_) => const _PrinterSettingsDialog(),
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
      body: StreamBuilder<List<DataRowMap>>(
        stream: _productsStream,
        builder: (context, ps) => StreamBuilder<List<DataRowMap>>(
          stream: _stockStream,
          builder: (context, ss) => StreamBuilder<List<DataRowMap>>(
            stream: _recipesStream,
            builder: (context, rs) {
              final allProducts = ps.data ?? <DataRowMap>[];
              final productById = {
                for (final p in allProducts) p['id'].toString(): p
              };
              final stockById = {
                for (final s in ss.data ?? <DataRowMap>[])
                  s['product_id'].toString(): ((s['qty'] ?? 0) as num).toInt()
              };
              final allRecipes = rs.data ?? <DataRowMap>[];

              const unlimited = 9999;

              int maxUnitsFor(DataRowMap product) {
                var limit = product['track_stock'] == false
                    ? unlimited
                    : (stockById[product['id'].toString()] ?? 0);

                final reqs = allRecipes.where(
                  (r) => r['product_id'].toString() == product['id'].toString(),
                );
                for (final r in reqs) {
                  final supplyId = r['supply_id'].toString();
                  final neededPerUnit = ((r['qty'] ?? 0) as num).toInt();
                  if (neededPerUnit > 0) {
                    final supplyStock = stockById[supplyId] ?? 0;
                    limit = math.min(limit, supplyStock ~/ neededPerUnit);
                  }
                }
                return limit;
              }

              // Calcula cuánto de cada insumo/producto se está usando en el carrito actual
              final usedStockById = <String, int>{};
              for (final entry in _cart.entries) {
                final pid = entry.key;
                final qtyInCart = entry.value;
                final prod = productById[pid];
                if (prod == null) continue;

                if (prod['track_stock'] != false) {
                  usedStockById[pid] = (usedStockById[pid] ?? 0) + qtyInCart;
                }

                final reqs = allRecipes.where(
                  (r) => r['product_id'].toString() == pid,
                );
                for (final r in reqs) {
                  final supplyId = r['supply_id'].toString();
                  final neededPerUnit = ((r['qty'] ?? 0) as num).toInt();
                  if (neededPerUnit > 0) {
                    usedStockById[supplyId] =
                        (usedStockById[supplyId] ?? 0) +
                            (qtyInCart * neededPerUnit);
                  }
                }
              }

              int remainingUnitsFor(DataRowMap product) {
                final pid = product['id'].toString();
                final inCart = _cart[pid] ?? 0;
                var rem = product['track_stock'] == false
                    ? unlimited
                    : math.max(0, (stockById[pid] ?? 0) - inCart);

                final reqs = allRecipes.where(
                  (r) => r['product_id'].toString() == pid,
                );
                for (final r in reqs) {
                  final supplyId = r['supply_id'].toString();
                  final neededPerUnit = ((r['qty'] ?? 0) as num).toInt();
                  if (neededPerUnit > 0) {
                    final totalSupply = stockById[supplyId] ?? 0;
                    final usedSupply = usedStockById[supplyId] ?? 0;
                    final remSupply = math.max(0, totalSupply - usedSupply);
                    rem = math.min(rem, remSupply ~/ neededPerUnit);
                  }
                }
                return rem;
              }

              final sellableProducts = allProducts
                  .where((p) =>
                      p['active'] == true &&
                      (p['category'] ?? '').toString().toLowerCase() !=
                          'insumo')
                  .toList();

              final totalCart = _cart.entries.fold<num>(
                0,
                (s, e) =>
                    s +
                    ((productById[e.key]?['price'] ?? 0) as num) * e.value,
              );

              Widget buildGrid(
                  String title, IconData icon, List<String> categories) {
                final list = sellableProducts
                    .where((p) => categories.contains(
                        (p['category'] ?? '').toString().toLowerCase()))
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
                            itemCount: list.length,
                            gridDelegate:
                                const SliverGridDelegateWithMaxCrossAxisExtent(
                              maxCrossAxisExtent: 185,
                              mainAxisExtent: 108,
                              crossAxisSpacing: 10,
                              mainAxisSpacing: 10,
                            ),
                            itemBuilder: (_, idx) {
                              final p = list[idx];
                              final pid = p['id'].toString();
                              final maxAvail = maxUnitsFor(p);
                              final remAvail = remainingUnitsFor(p);
                              final inCart = _cart[pid] ?? 0;
                              final canAdd = remAvail > 0;
                              final hasFinite = maxAvail < unlimited;

                              return InkWell(
                                borderRadius: BorderRadius.circular(12),
                                onTap: canAdd
                                    ? () => _addProduct(p, maxAvail)
                                    : null,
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
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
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
                                                color: canAdd || inCart > 0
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
                                                    fontSize: 11),
                                              ),
                                            ),
                                        ],
                                      ),
                                      Row(
                                        mainAxisAlignment:
                                            MainAxisAlignment.spaceBetween,
                                        children: [
                                          Text(
                                            maxAvail <= 0
                                                ? 'AGOTADO'
                                                : money.format(p['price']),
                                            style: theme.textTheme.bodyMedium
                                                ?.copyWith(
                                              fontWeight: FontWeight.bold,
                                              color: maxAvail <= 0
                                                  ? colors.error
                                                  : colors.primary,
                                            ),
                                          ),
                                          if (hasFinite)
                                            Text(
                                              'Quedan: $remAvail',
                                              style: theme.textTheme.bodySmall
                                                  ?.copyWith(
                                                fontWeight: FontWeight.w600,
                                                color: remAvail <= 0
                                                    ? colors.error
                                                    : colors.onSurfaceVariant,
                                              ),
                                            ),
                                        ],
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

              // Resumen de stock restante de insumos/productos usados en el pedido actual
              final neededSummary = <String>[];
              for (final entry in _cart.entries) {
                final pid = entry.key;
                final qtyInCart = entry.value;
                final prod = productById[pid];
                if (prod == null) continue;

                final reqs = allRecipes
                    .where((r) => r['product_id'].toString() == pid)
                    .toList();
                if (reqs.isNotEmpty) {
                  for (final r in reqs) {
                    final supplyId = r['supply_id'].toString();
                    final supplyName =
                        productById[supplyId]?['name']?.toString() ?? 'Insumo';
                    final totalSupply = stockById[supplyId] ?? 0;
                    final usedSupply = usedStockById[supplyId] ?? 0;
                    final remSupply = math.max(0, totalSupply - usedSupply);
                    neededSummary.add(
                      '$supplyName: quedan $remSupply (gasta $usedSupply de $totalSupply)',
                    );
                  }
                } else if (prod['track_stock'] != false) {
                  final totalProd = stockById[pid] ?? 0;
                  final remProd = math.max(0, totalProd - qtyInCart);
                  neededSummary.add(
                    '${prod['name']}: quedan $remProd de $totalProd',
                  );
                }
              }

              return SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SizedBox(
                      height: 570,
                      child: Row(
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
                                  buildGrid(
                                    'Platos',
                                    Icons.restaurant,
                                    ['comida', 'plato'],
                                  ),
                                  const VerticalDivider(width: 1),
                                  buildGrid(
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
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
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
                                          tooltip:
                                              'Ver / reimprimir último ticket',
                                          icon: const Icon(Icons.receipt_long),
                                          onPressed: _lastSale == null
                                              ? null
                                              : _reprintLast,
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 8),
                                    Expanded(
                                      child: _cart.isEmpty
                                          ? Center(
                                              child: Text(
                                                'Toca un plato o bebida para agregarlo',
                                                style: theme.textTheme.bodyMedium
                                                    ?.copyWith(
                                                  color:
                                                      colors.onSurfaceVariant,
                                                ),
                                              ),
                                            )
                                          : ListView.separated(
                                              itemCount: _cart.length,
                                              separatorBuilder: (_, __) =>
                                                  const Divider(height: 16),
                                              itemBuilder: (context, idx) {
                                                final entry =
                                                    _cart.entries.elementAt(idx);
                                                final pid = entry.key;
                                                final qtyItem = entry.value;
                                                final prod = productById[pid];
                                                if (prod == null) {
                                                  return const SizedBox.shrink();
                                                }
                                                final unitPrice =
                                                    ((prod['price'] ?? 0)
                                                            as num)
                                                        .toDouble();
                                                final subtotal =
                                                    unitPrice * qtyItem;
                                                final maxAvail =
                                                    maxUnitsFor(prod);
                                                final remAvail =
                                                    remainingUnitsFor(prod);

                                                return Column(
                                                  crossAxisAlignment:
                                                      CrossAxisAlignment.start,
                                                  children: [
                                                    Row(
                                                      children: [
                                                        Expanded(
                                                          child: Text(
                                                            prod['name']
                                                                .toString(),
                                                            style: theme
                                                                .textTheme
                                                                .bodyMedium,
                                                          ),
                                                        ),
                                                        IconButton.outlined(
                                                          visualDensity:
                                                              VisualDensity
                                                                  .compact,
                                                          icon: const Icon(
                                                              Icons.remove,
                                                              size: 16),
                                                          onPressed: _busy
                                                              ? null
                                                              : () => _setQty(
                                                                    pid,
                                                                    qtyItem -
                                                                        1,
                                                                    maxAvail,
                                                                  ),
                                                        ),
                                                        SizedBox(
                                                          width: 30,
                                                          child: Text(
                                                            '$qtyItem',
                                                            textAlign:
                                                                TextAlign
                                                                    .center,
                                                            style: theme
                                                                .textTheme
                                                                .bodyMedium
                                                                ?.copyWith(
                                                              fontWeight:
                                                                  FontWeight
                                                                      .bold,
                                                            ),
                                                          ),
                                                        ),
                                                        IconButton.outlined(
                                                          visualDensity:
                                                              VisualDensity
                                                                  .compact,
                                                          icon: const Icon(
                                                              Icons.add,
                                                              size: 16),
                                                          onPressed: _busy ||
                                                                  remAvail <= 0
                                                              ? null
                                                              : () => _setQty(
                                                                    pid,
                                                                    qtyItem +
                                                                        1,
                                                                    maxAvail,
                                                                  ),
                                                        ),
                                                        IconButton(
                                                          visualDensity:
                                                              VisualDensity
                                                                  .compact,
                                                          tooltip: 'Quitar',
                                                          icon: Icon(
                                                            Icons.close,
                                                            size: 18,
                                                            color: colors
                                                                .onSurfaceVariant,
                                                          ),
                                                          onPressed: _busy
                                                              ? null
                                                              : () =>
                                                                  _removeItem(
                                                                      pid),
                                                        ),
                                                        const SizedBox(width: 6),
                                                        SizedBox(
                                                          width: 76,
                                                          child: Text(
                                                            money.format(
                                                                subtotal),
                                                            textAlign:
                                                                TextAlign.right,
                                                            style: theme
                                                                .textTheme
                                                                .bodyMedium
                                                                ?.copyWith(
                                                              fontWeight:
                                                                  FontWeight
                                                                      .w500,
                                                            ),
                                                          ),
                                                        ),
                                                      ],
                                                    ),
                                                    if (maxAvail < unlimited)
                                                      Text(
                                                        'Puedes armar $remAvail más',
                                                        style: theme
                                                            .textTheme.bodySmall
                                                            ?.copyWith(
                                                          color: colors
                                                              .onSurfaceVariant,
                                                        ),
                                                      ),
                                                  ],
                                                );
                                              },
                                            ),
                                    ),
                                    if (neededSummary.isNotEmpty) ...[
                                      const Divider(height: 14),
                                      Text(
                                        'Stock restante de lo que se arma:',
                                        style: theme.textTheme.labelMedium
                                            ?.copyWith(
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                      const SizedBox(height: 4),
                                      for (final line in neededSummary.take(4))
                                        Text(
                                          '• $line',
                                          style: theme.textTheme.bodySmall
                                              ?.copyWith(
                                            color: colors.onSurfaceVariant,
                                          ),
                                        ),
                                    ],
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
                                          money.format(totalCart),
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
                                      selected: {_payment},
                                      onSelectionChanged: (s) {
                                        if (s.isNotEmpty) {
                                          setState(() => _payment = s.first);
                                        }
                                      },
                                    ),
                                    const SizedBox(height: 12),
                                    SizedBox(
                                      height: 46,
                                      child: FilledButton(
                                        onPressed: _cart.isEmpty || _busy
                                            ? null
                                            : () => _pay(productById),
                                        child: Text(
                                          _busy
                                              ? 'Procesando...'
                                              : 'Cobrar e imprimir',
                                        ),
                                      ),
                                    ),
                                    const SizedBox(height: 8),
                                    SizedBox(
                                      height: 40,
                                      child: OutlinedButton(
                                        onPressed:
                                            _cart.isEmpty || _busy ? null : _clearCart,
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
              );
            },
          ),
        ),
      ),
    );
  }
}

class _PrinterSettingsDialog extends StatefulWidget {
  const _PrinterSettingsDialog();

  @override
  State<_PrinterSettingsDialog> createState() => _PrinterSettingsDialogState();
}

class _PrinterSettingsDialogState extends State<_PrinterSettingsDialog> {
  List<String> printers = installedPrinters();
  String? printer;
  bool mm58 = true;
  int feed = 2;
  bool logoCompat = false;
  String? result;

  @override
  void initState() {
    super.initState();
    PrinterConfig.load().then((c) {
      if (!mounted) return;
      setState(() {
        printer = printers.contains(c.printer) ? c.printer : null;
        mm58 = c.mm58;
        feed = c.feed;
        logoCompat = c.logoCompat;
      });
    });
  }

  Future<void> _save() => PrinterConfig(printer, mm58, feed: feed, logoCompat: logoCompat)
          .save();

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Impresora USB'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Elige la impresora USB instalada en Windows.',
              ),
              DropdownButton<String>(
                value: printer,
                isExpanded: true,
                hint: Text(
                    printers.isEmpty
                        ? 'No hay impresoras instaladas'
                        : 'Elige una impresora'),
                items: [
                  for (final p in printers)
                    DropdownMenuItem(value: p, child: Text(p)),
                ],
                onChanged: (v) => setState(() => printer = v),
              ),
              TextButton.icon(
                icon: const Icon(Icons.refresh),
                label: const Text('Buscar de nuevo'),
                onPressed: () => setState(() => printers = installedPrinters()),
              ),
              SegmentedButton<bool>(
                segments: const [
                  ButtonSegment(value: true, label: Text('Papel 58 mm')),
                  ButtonSegment(value: false, label: Text('Papel 80 mm')),
                ],
                selected: {mm58},
                onSelectionChanged: (s) => setState(() => mm58 = s.first),
              ),
              const SizedBox(height: 12),
              const Text('Papel en blanco al final (líneas)'),
              DropdownButton<int>(
                value: feed,
                items: [
                  for (var n = 0; n <= 6; n++)
                    DropdownMenuItem(value: n, child: Text('$n')),
                ],
                onChanged: (v) => setState(() => feed = v!),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Modo compatible para el logo'),
                value: logoCompat,
                onChanged: (v) => setState(() => logoCompat = v),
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
              await _save();
              final r = await printTest();
              if (mounted) {
                setState(
                    () => result = r ?? 'Prueba enviada. ¿Salió el ticket?');
              }
            },
            child: const Text('Imprimir prueba'),
          ),
          FilledButton(
            onPressed: () async {
              await _save();
              if (context.mounted) Navigator.pop(context);
            },
            child: const Text('Guardar'),
          ),
        ],
      );
}
