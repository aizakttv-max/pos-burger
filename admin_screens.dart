import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'common.dart';
import 'data.dart';
import 'updater.dart';

/// Panel del administrador (solo celular). `branch == null` = todas las sucursales.
class AdminHome extends StatefulWidget {
  const AdminHome({super.key});
  @override
  State<AdminHome> createState() => _AdminHomeState();
}

class _AdminHomeState extends State<AdminHome> {
  int i = 0;
  String? branch;
  late final branches = branchesStream();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => checkForUpdate(context, 'admin'));
  }

  @override
  Widget build(BuildContext context) {
    final pages = [
      SummaryScreen(key: ValueKey('s$branch'), branch: branch),
      InventoryScreen(key: ValueKey('i$branch'), branch: branch),
      ExpensesScreen(key: ValueKey('e$branch'), branch: branch),
      const BranchesScreen(),
    ];
    return Scaffold(
      appBar: AppBar(
        title: StreamBuilder<List<DataRowMap>>(
          stream: branches,
          builder: (_, s) => DropdownButton<String?>(
            value: branch,
            underline: const SizedBox(),
            items: [
              const DropdownMenuItem(value: null, child: Text('Todas las sucursales')),
              for (final b in s.data ?? <DataRowMap>[])
                DropdownMenuItem(value: b['id'] as String, child: Text(b['name'])),
            ],
            onChanged: (v) => setState(() => branch = v),
          ),
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.logout),
            onPressed: () => db.auth.signOut(),
          ),
        ],
      ),
      body: pages[i],
      bottomNavigationBar: NavigationBar(
        selectedIndex: i,
        onDestinationSelected: (v) => setState(() => i = v),
        destinations: const [
          NavigationDestination(icon: Icon(Icons.bar_chart), label: 'Resumen'),
          NavigationDestination(icon: Icon(Icons.inventory_2), label: 'Inventario'),
          NavigationDestination(icon: Icon(Icons.receipt_long), label: 'Gastos'),
          NavigationDestination(icon: Icon(Icons.store), label: 'Sucursales'),
        ],
      ),
    );
  }
}

// ---------- Resumen ----------
class SummaryScreen extends StatefulWidget {
  final String? branch;
  const SummaryScreen({super.key, this.branch});
  @override
  State<SummaryScreen> createState() => _SummaryState();
}

class _SummaryState extends State<SummaryScreen> {
  late Future<List<List<DataRowMap>>> data = load();
  Future<List<List<DataRowMap>>> load() =>
      Future.wait([summary('daily_summary'), summary('monthly_summary')]);

  /// Suma las filas por día o mes, de una sucursal o de todas.
  List<DataRowMap> agg(List<DataRowMap> rows, String key) {
    final m = <String, DataRowMap>{};
    for (final r in rows.where((r) => widget.branch == null || r['branch_id'] == widget.branch)) {
      final a = m.putIfAbsent(
        r[key] as String,
        () => {key: r[key], 'income': 0, 'expenses': 0, 'difference': 0},
      );
      for (final f in ['income', 'expenses', 'difference']) {
        a[f] = (a[f] as num) + (r[f] as num);
      }
    }
    return m.values.toList()
      ..sort((a, b) => (b[key] as String).compareTo(a[key] as String));
  }

  Widget line(String t, DataRowMap r) => ListTile(
        title: Text(t),
        subtitle: Text('Ventas ${money.format(r['income'])} · Gastos ${money.format(r['expenses'])}'),
        trailing: Text(
          money.format(r['difference']),
          style: TextStyle(
            fontWeight: FontWeight.bold,
            color: (r['difference'] as num) < 0 ? Colors.red : Colors.green.shade700,
          ),
        ),
      );

  @override
  Widget build(BuildContext context) => RefreshIndicator(
        onRefresh: () async => setState(() => data = load()),
        child: FutureBuilder<List<List<DataRowMap>>>(
          future: data,
          builder: (context, snap) {
            if (!snap.hasData) return const Center(child: CircularProgressIndicator());
            final days = agg(snap.data![0], 'day'), months = agg(snap.data![1], 'month');
            return ListView(children: [
              const ListTile(title: Text('Por mes (acumulado)')),
              for (final m in months)
                line(DateFormat('MMMM yyyy').format(DateTime.parse(m['month'])), m),
              const Divider(),
              const ListTile(title: Text('Por día (ganancia − gastos)')),
              for (final d in days.take(31))
                line(DateFormat('dd/MM/yyyy').format(DateTime.parse(d['day'])), d),
            ]);
          },
        ),
      );
}

// ---------- Inventario ----------
class InventoryScreen extends StatefulWidget {
  final String? branch;
  const InventoryScreen({super.key, this.branch});
  @override
  State<InventoryScreen> createState() => _InventoryState();
}

class _InventoryState extends State<InventoryScreen> {
  late final products = productsStream();
  late final Stream<List<DataRowMap>>? stock =
      widget.branch == null ? null : stockStream(widget.branch!);

  Future<void> edit([DataRowMap? p, int qty = 0]) async {
    final name = TextEditingController(text: p?['name']);
    final price = TextEditingController(text: '${p?['price'] ?? 0}');
    final st = TextEditingController(text: '$qty');
    var cat = p?['category'] ?? 'comida';
    var active = p?['active'] ?? true;
    var track = p?['track_stock'] ?? true;
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => StatefulBuilder(
        builder: (ctx, set) => AlertDialog(
          title: Text(p == null ? 'Nuevo producto' : 'Editar'),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              TextField(controller: name, decoration: const InputDecoration(labelText: 'Nombre')),
              DropdownButtonFormField<String>(
                value: cat,
                items: const [
                  DropdownMenuItem(value: 'comida', child: Text('Comida')),
                  DropdownMenuItem(value: 'bebida', child: Text('Bebida')),
                  DropdownMenuItem(value: 'insumo', child: Text('Insumo')),
                ],
                onChanged: (v) => set(() => cat = v!),
              ),
              TextField(
                controller: price,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'Precio (todas las sucursales)'),
              ),
              if (widget.branch != null)
                TextField(
                  controller: st,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'Stock en esta sucursal'),
                ),
              SwitchListTile(
                title: const Text('En el menú'),
                value: active,
                onChanged: (v) => set(() => active = v),
              ),
              SwitchListTile(
                title: const Text('Controlar stock propio'),
                subtitle: const Text('Apágalo si solo depende de sus insumos'),
                value: track,
                onChanged: (v) => set(() => track = v),
              ),
              if (p != null && cat != 'insumo')
                TextButton.icon(
                  icon: const Icon(Icons.restaurant_menu),
                  label: const Text('Receta (insumos que gasta)'),
                  onPressed: () => editRecipe(context, p),
                ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Guardar')),
          ],
        ),
      ),
    );
    if (ok == true && name.text.trim().isNotEmpty) {
      final saved = await saveProduct({
        if (p != null) 'id': p['id'],
        'name': name.text.trim(),
        'category': cat,
        'price': num.tryParse(price.text) ?? 0,
        'active': active,
        'track_stock': track,
      });
      if (widget.branch != null) {
        await setStock(widget.branch!, saved['id'], int.tryParse(st.text) ?? 0);
      }
    }
  }

  Future<void> _adjustQuickStock(DataRowMap p, int currentQty, int delta) async {
    if (widget.branch == null) {
      snack(context, 'Elige una sucursal arriba para ajustar su stock.');
      return;
    }
    final nextQty = (currentQty + delta).clamp(0, 999999);
    try {
      await setStock(widget.branch!, p['id'], nextQty);
    } catch (e) {
      if (mounted) snack(context, 'Error al actualizar stock: $e');
    }
  }

  Widget _buildSection({
    required BuildContext context,
    required String title,
    required IconData icon,
    required List<DataRowMap> items,
    required Map<String, int> qtyMap,
    required bool initiallyExpanded,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    return Card(
      elevation: 1,
      margin: const EdgeInsets.only(bottom: 12),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      clipBehavior: Clip.antiAlias,
      child: ExpansionTile(
        initiallyExpanded: initiallyExpanded,
        leading: Icon(icon, color: colors.primary),
        title: Text(
          '$title (${items.length})',
          style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold),
        ),
        children: [
          if (items.isEmpty)
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                'No hay elementos en $title',
                style: TextStyle(color: colors.onSurfaceVariant),
              ),
            )
          else
            for (final p in items) ...[
              Builder(builder: (_) {
                final currentQty = qtyMap[p['id'] as String] ?? 0;
                final isOut = currentQty <= 0;

                return ListTile(
                  title: Text(
                    '${p['name']}${p['active'] == true ? '' : '  (fuera del menú)'}',
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  subtitle: Text('${p['category']} · ${money.format(p['price'])}'),
                  trailing: widget.branch == null
                      ? null
                      : Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton.outlined(
                              visualDensity: VisualDensity.compact,
                              icon: const Icon(Icons.remove, size: 16),
                              onPressed: currentQty <= 0
                                  ? null
                                  : () => _adjustQuickStock(p, currentQty, -1),
                            ),
                            Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 8),
                              child: Text(
                                '$currentQty',
                                style: TextStyle(
                                  fontSize: 18,
                                  fontWeight: FontWeight.bold,
                                  color: isOut ? Colors.red : null,
                                ),
                              ),
                            ),
                            IconButton.outlined(
                              visualDensity: VisualDensity.compact,
                              icon: const Icon(Icons.add, size: 16),
                              onPressed: () => _adjustQuickStock(p, currentQty, 1),
                            ),
                          ],
                        ),
                  onTap: () => edit(p, currentQty),
                );
              }),
              const Divider(height: 1, indent: 16, endIndent: 16),
            ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        floatingActionButton: FloatingActionButton(
          onPressed: () => edit(),
          child: const Icon(Icons.add),
        ),
        body: StreamBuilder<List<DataRowMap>>(
          stream: products,
          builder: (context, ps) => StreamBuilder<List<DataRowMap>>(
            stream: stock,
            builder: (context, ss) {
              final qty = {
                for (final s in ss.data ?? <DataRowMap>[])
                  s['product_id'] as String: s['qty'] as int
              };
              final all = ps.data ?? <DataRowMap>[];

              List<DataRowMap> byCategory(List<String> cats) => all.where((p) {
                    final c = (p['category'] ?? '').toString().trim().toLowerCase();
                    return cats.contains(c);
                  }).toList();

              final insumos = byCategory(['insumo', 'insumos']);
              final comidas = byCategory(['comida', 'comidas', 'plato', 'platos']);
              final bebidas = byCategory(['bebida', 'bebidas', 'refresco', 'refrescos']);

              return ListView(
                padding: const EdgeInsets.all(12),
                children: [
                  if (widget.branch == null)
                    const Card(
                      margin: EdgeInsets.only(bottom: 12),
                      child: ListTile(
                        leading: Icon(Icons.info_outline),
                        subtitle: Text(
                          'Elige una sucursal arriba para ver y ajustar su stock.',
                        ),
                      ),
                    ),
                  _buildSection(
                    context: context,
                    title: 'Insumo',
                    icon: Icons.inventory_2_outlined,
                    items: insumos,
                    qtyMap: qty,
                    initiallyExpanded: true,
                  ),
                  _buildSection(
                    context: context,
                    title: 'Comida',
                    icon: Icons.restaurant,
                    items: comidas,
                    qtyMap: qty,
                    initiallyExpanded: false,
                  ),
                  _buildSection(
                    context: context,
                    title: 'Bebida',
                    icon: Icons.local_drink,
                    items: bebidas,
                    qtyMap: qty,
                    initiallyExpanded: false,
                  ),
                ],
              );
            },
          ),
        ),
      );
}

// ---------- Gastos ----------
class ExpensesScreen extends StatefulWidget {
  final String? branch;
  const ExpensesScreen({super.key, this.branch});
  @override
  State<ExpensesScreen> createState() => _ExpensesState();
}

class _ExpensesState extends State<ExpensesScreen> {
  late final expenses = expensesStream(widget.branch);

  Future<void> add() async {
    if (widget.branch == null) {
      snack(context, 'Elige una sucursal arriba para registrar el gasto');
      return;
    }
    final c = TextEditingController(), a = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Nuevo gasto'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: c, decoration: const InputDecoration(labelText: 'Concepto')),
          TextField(
            controller: a,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(labelText: 'Monto'),
          ),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Guardar')),
        ],
      ),
    );
    final amt = num.tryParse(a.text);
    if (ok == true && c.text.trim().isNotEmpty && amt != null) {
      await addExpense(widget.branch!, c.text.trim(), amt);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        floatingActionButton: FloatingActionButton(onPressed: add, child: const Icon(Icons.add)),
        body: StreamBuilder<List<DataRowMap>>(
          stream: expenses,
          builder: (context, snap) {
            final now = DateTime.now();
            final today = (snap.data ?? <DataRowMap>[]).where((e) {
              final d = DateTime.parse(e['created_at']).toLocal();
              return d.year == now.year && d.month == now.month && d.day == now.day;
            }).toList();
            final total = today.fold<num>(0, (s, e) => s + e['amount']);
            return ListView(children: [
              ListTile(
                title: const Text('Gastos de hoy'),
                trailing: Text(money.format(total), style: Theme.of(context).textTheme.titleLarge),
              ),
              const Divider(),
              for (final e in today.reversed)
                ListTile(title: Text(e['concept']), trailing: Text(money.format(e['amount']))),
            ]);
          },
        ),
      );
}

// ---------- Sucursales y cajeros ----------
class BranchesScreen extends StatefulWidget {
  const BranchesScreen({super.key});
  @override
  State<BranchesScreen> createState() => _BranchesState();
}

class _BranchesState extends State<BranchesScreen> {
  late final branches = branchesStream();
  late Future<List<DataRowMap>> staff = cashiers();

  Future<void> edit([DataRowMap? b]) async {
    final name = TextEditingController(text: b?['name']);
    final phone = TextEditingController(text: b?['phone']);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(b == null ? 'Nueva sucursal' : 'Editar sucursal'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: name, decoration: const InputDecoration(labelText: 'Nombre')),
          TextField(
            controller: phone,
            keyboardType: TextInputType.phone,
            decoration: const InputDecoration(labelText: 'Teléfono (sale en el ticket)'),
          ),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Guardar')),
        ],
      ),
    );
    if (ok == true && name.text.trim().isNotEmpty) {
      await saveBranch({
        if (b != null) 'id': b['id'],
        'name': name.text.trim(),
        'phone': phone.text.trim(),
      });
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        floatingActionButton: FloatingActionButton(onPressed: () => edit(), child: const Icon(Icons.add)),
        body: StreamBuilder<List<DataRowMap>>(
          stream: branches,
          builder: (context, bs) {
            final list = bs.data ?? <DataRowMap>[];
            return ListView(children: [
              const ListTile(title: Text('Sucursales')),
              for (final b in list)
                ListTile(
                  title: Text(b['name']),
                  subtitle: Text(b['phone'] ?? 'sin teléfono'),
                  trailing: const Icon(Icons.edit),
                  onTap: () => edit(b),
                ),
              const Divider(),
              const ListTile(title: Text('Cajeros (asigna su sucursal)')),
              FutureBuilder<List<DataRowMap>>(
                future: staff,
                builder: (context, s) => Column(children: [
                  for (final c in s.data ?? <DataRowMap>[])
                    ListTile(
                      title: Text(c['username'] ?? ''),
                      trailing: DropdownButton<String?>(
                        value: list.any((b) => b['id'] == c['branch_id']) ? c['branch_id'] : null,
                        hint: const Text('Sin sucursal'),
                        items: [
                          for (final b in list)
                            DropdownMenuItem(value: b['id'] as String, child: Text(b['name'])),
                        ],
                        onChanged: (v) async {
                          await assignBranch(c['id'], v);
                          setState(() => staff = cashiers());
                        },
                      ),
                    ),
                  if (s.hasData && s.data!.isEmpty)
                    const ListTile(
                      subtitle: Text('Aún no hay cajeros. Créalos en Supabase (ver README).'),
                    ),
                ]),
              ),
            ]);
          },
        ),
      );
}

// ---------- Receta (insumos por unidad vendida) ----------
Future<void> editRecipe(BuildContext context, DataRowMap product) async {
  final supplies = List<DataRowMap>.from(
    await db.from('products').select().eq('category', 'insumo').eq('active', true).order('name'),
  );
  final current = List<DataRowMap>.from(
    await db.from('recipes').select().eq('product_id', product['id']),
  );
  if (!context.mounted) return;
  if (supplies.isEmpty) {
    snack(context, 'Primero crea insumos (categoría Insumo), por ejemplo Pan o Carne.');
    return;
  }
  final ctrl = {
    for (final s in supplies)
      s['id'] as String: TextEditingController(
        text:
            '${current.firstWhere((r) => r['supply_id'] == s['id'], orElse: () => {'qty': 0})['qty']}',
      )
  };
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text('Receta: ${product['name']}'),
      content: SizedBox(
        width: 360,
        child: ListView(shrinkWrap: true, children: [
          const Text('Cuántas unidades de cada insumo gasta 1 unidad vendida (0 = no lo usa).'),
          for (final s in supplies)
            Row(children: [
              Expanded(child: Text(s['name'])),
              SizedBox(
                width: 70,
                child: TextField(controller: ctrl[s['id']], keyboardType: TextInputType.number),
              ),
            ]),
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Guardar')),
      ],
    ),
  );
  if (ok == true) {
    await saveRecipe(
      product['id'],
      {for (final e in ctrl.entries) e.key: int.tryParse(e.value.text) ?? 0},
    );
  }
}
