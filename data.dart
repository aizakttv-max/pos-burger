import 'package:supabase_flutter/supabase_flutter.dart';

final db = Supabase.instance.client;
typedef DataRowMap = Map<String, dynamic>;

/// Supabase exige correo; la app lo oculta: se escribe "jose" y se usa jose@pos.app.
const internalDomain = 'pos.app';
String userToEmail(String user) => '${user.trim().toLowerCase()}@$internalDomain';

Future<DataRowMap> myProfile() async => Map<String, dynamic>.from(
    await db.from('profiles').select().eq('id', db.auth.currentUser!.id).single());

Stream<List<DataRowMap>> productsStream() =>
    db.from('products').stream(primaryKey: ['id']).order('name');
Stream<List<DataRowMap>> branchesStream() =>
    db.from('branches').stream(primaryKey: ['id']).order('name');
Stream<List<DataRowMap>> stockStream(String branchId) => db
    .from('stock').stream(primaryKey: ['branch_id', 'product_id']).eq('branch_id', branchId);
Stream<List<DataRowMap>> expensesStream(String? branchId) {
  final s = db.from('expenses').stream(primaryKey: ['id']);
  return (branchId == null ? s : s.eq('branch_id', branchId)).order('created_at');
}

Future<DataRowMap> saveProduct(DataRowMap p) async => Map<String, dynamic>.from(
    await db.from('products').upsert(p).select().single());
Future<void> setStock(String branchId, String productId, int qty) =>
    db.from('stock').upsert({'branch_id': branchId, 'product_id': productId, 'qty': qty},
        onConflict: 'branch_id,product_id');
Future<void> saveBranch(DataRowMap b) => db.from('branches').upsert(b);
Future<void> addExpense(String branchId, String concept, num amount) => db
    .from('expenses').insert({'branch_id': branchId, 'concept': concept, 'amount': amount});
Future<List<DataRowMap>> cashiers() async => List<DataRowMap>.from(
    await db.from('profiles').select().eq('role', 'cajero').order('username'));
Future<void> assignBranch(String profileId, String? branchId) =>
    db.from('profiles').update({'branch_id': branchId}).eq('id', profileId);

/// Lanza PostgrestException "SIN_STOCK:<producto>" si no alcanza el inventario.
Future<DataRowMap> createSale(List<DataRowMap> items, String payment) async => Map<String, dynamic>.from(
    await db.rpc('create_sale', params: {'p_items': items, 'p_payment': payment}) as Map);

Future<List<DataRowMap>> summary(String view) async => List<DataRowMap>.from(await db
    .from(view).select().order(view == 'daily_summary' ? 'day' : 'month', ascending: false)
    .limit(2000));

Stream<List<DataRowMap>> recipesStream() => db.from('recipes').stream(primaryKey: ['product_id', 'supply_id']);

/// Reemplaza la receta de un producto. [items]: insumo -> cantidad por unidad vendida.
Future<void> saveRecipe(String productId, Map<String, int> items) async {
  await db.from('recipes').delete().eq('product_id', productId);
  final rows = [
    for (final e in items.entries)
      if (e.value > 0) {'product_id': productId, 'supply_id': e.key, 'qty': e.value}
  ];
  if (rows.isNotEmpty) await db.from('recipes').insert(rows);
}

Future<DataRowMap?> latestVersion(String app) async =>
    await db.from('app_version').select().eq('app', app).maybeSingle();
