-- SOLO si ya ejecutaste el schema.sql de la versión anterior.
-- Si tu proyecto es nuevo, NO uses este archivo: usa schema.sql.

-- Productos sin stock propio (se venden mientras haya insumos)
alter table products add column if not exists track_stock boolean not null default true;

-- Receta: cuántos insumos gasta UNA unidad de un producto
create table if not exists recipes (
  product_id uuid not null references products on delete cascade,
  supply_id uuid not null references products on delete cascade,
  qty int not null check (qty > 0),
  primary key (product_id, supply_id)
);

-- Versión más reciente de cada app (para el aviso de actualización)
create table if not exists app_version (
  app text primary key check (app in ('caja','admin')),
  version text not null,
  url text
);
insert into app_version(app, version, url) values ('caja','1.0.0',''), ('admin','1.0.0','')
  on conflict do nothing;

alter table recipes enable row level security;
alter table app_version enable row level security;
drop policy if exists "leer" on recipes;
drop policy if exists "admin" on recipes;
drop policy if exists "leer" on app_version;
drop policy if exists "admin" on app_version;
create policy "leer" on recipes for select to authenticated using (true);
create policy "admin" on recipes for all to authenticated using (is_admin()) with check (is_admin());
create policy "leer" on app_version for select to authenticated using (true);
create policy "admin" on app_version for all to authenticated using (is_admin()) with check (is_admin());

-- Venta atómica: descuenta el producto Y sus insumos; si algo falta, no guarda nada
create or replace function create_sale(p_items jsonb, p_payment text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare it jsonb; p products; st stock; s sales; b branches; me profiles; r record;
        tot numeric := 0; q int;
begin
  select * into me from profiles where id = auth.uid();
  if me.branch_id is null then raise exception 'SIN_SUCURSAL'; end if;
  select * into b from branches where id = me.branch_id;
  insert into sales(branch_id, cashier, payment, total)
    values (me.branch_id, me.username, p_payment, 0) returning * into s;
  for it in select * from jsonb_array_elements(p_items) loop
    q := (it->>'qty')::int;
    if q <= 0 then raise exception 'Cantidad inválida'; end if;
    select * into p from products where id = (it->>'product_id')::uuid and active;
    if not found then raise exception 'SIN_STOCK:producto no disponible'; end if;
    if p.track_stock then
      select * into st from stock where branch_id = me.branch_id and product_id = p.id for update;
      if not found or st.qty < q then raise exception 'SIN_STOCK:%', p.name; end if;
      update stock set qty = qty - q where branch_id = me.branch_id and product_id = p.id;
    end if;
    for r in select rc.supply_id, rc.qty as rq, sp.name as sname
             from recipes rc join products sp on sp.id = rc.supply_id
             where rc.product_id = p.id loop
      select * into st from stock where branch_id = me.branch_id and product_id = r.supply_id for update;
      if not found or st.qty < r.rq * q then
        raise exception 'SIN_STOCK:% (falta %)', p.name, r.sname;
      end if;
      update stock set qty = qty - r.rq * q
        where branch_id = me.branch_id and product_id = r.supply_id;
    end loop;
    insert into sale_items(sale_id, product_id, name, qty, unit_price)
      values (s.id, p.id, p.name, q, p.price);
    tot := tot + p.price * q;
  end loop;
  update sales set total = tot where id = s.id returning * into s;
  return to_jsonb(s) || jsonb_build_object('branch_name', b.name, 'branch_phone', b.phone);
end $$;
revoke execute on function create_sale(jsonb, text) from public, anon;
grant execute on function create_sale(jsonb, text) to authenticated;

alter publication supabase_realtime add table recipes;
