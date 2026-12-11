-- Ejecutar completo en Supabase > SQL Editor (proyecto nuevo)

create table branches (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  phone text,
  active boolean not null default true
);
-- Menú y precios compartidos por todas las sucursales
create table products (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  category text not null check (category in ('comida','bebida','insumo')),
  price numeric(10,2) not null default 0,
  active boolean not null default true
);
-- Inventario propio de cada sucursal
create table stock (
  branch_id uuid not null references branches on delete cascade,
  product_id uuid not null references products on delete cascade,
  qty int not null default 0 check (qty >= 0),
  primary key (branch_id, product_id)
);
create table sales (
  id uuid primary key default gen_random_uuid(),
  number serial,
  branch_id uuid not null references branches,
  created_at timestamptz not null default now(),
  cashier text,
  payment text not null default 'efectivo',
  total numeric(10,2) not null
);
create table sale_items (
  id uuid primary key default gen_random_uuid(),
  sale_id uuid not null references sales on delete cascade,
  product_id uuid references products,
  name text not null,
  qty int not null,
  unit_price numeric(10,2) not null
);
create table expenses (
  id uuid primary key default gen_random_uuid(),
  branch_id uuid not null references branches,
  created_at timestamptz not null default now(),
  concept text not null,
  amount numeric(10,2) not null
);
create table profiles (
  id uuid primary key references auth.users on delete cascade,
  username text,
  role text not null default 'cajero' check (role in ('admin','cajero')),
  branch_id uuid references branches
);

insert into branches(name) values ('Principal');

-- Todo usuario nuevo nace como cajero sin sucursal
create function handle_new_user() returns trigger language plpgsql
security definer set search_path = public as $$
begin
  insert into profiles(id, username) values (new.id, split_part(new.email, '@', 1));
  return new;
end $$;
create trigger on_auth_user_created after insert on auth.users
  for each row execute function handle_new_user();

create function is_admin() returns boolean language sql stable
security definer set search_path = public as $$
  select exists (select 1 from profiles where id = auth.uid() and role = 'admin') $$;
create function my_branch() returns uuid language sql stable
security definer set search_path = public as $$
  select branch_id from profiles where id = auth.uid() $$;

-- Resúmenes por sucursal (hora de Bolivia)
create view daily_summary with (security_invoker = true) as
select branch_id, day, sum(income) as income, sum(expenses) as expenses,
       sum(income) - sum(expenses) as difference
from (
  select branch_id, (created_at at time zone 'America/La_Paz')::date as day,
         total as income, 0::numeric as expenses from sales
  union all
  select branch_id, (created_at at time zone 'America/La_Paz')::date,
         0::numeric, amount from expenses
) x group by branch_id, day;

create view monthly_summary with (security_invoker = true) as
select branch_id, date_trunc('month', day)::date as month,
       sum(income) as income, sum(expenses) as expenses, sum(difference) as difference
from daily_summary group by branch_id, date_trunc('month', day)::date;

-- Seguridad: la cajera solo lee el menú y el stock de SU sucursal
alter table branches enable row level security;
alter table products enable row level security;
alter table stock enable row level security;
alter table sales enable row level security;
alter table sale_items enable row level security;
alter table expenses enable row level security;
alter table profiles enable row level security;

create policy "leer" on branches for select to authenticated using (true);
create policy "admin" on branches for all to authenticated using (is_admin()) with check (is_admin());
create policy "leer" on products for select to authenticated using (true);
create policy "admin" on products for all to authenticated using (is_admin()) with check (is_admin());
create policy "leer" on stock for select to authenticated using (is_admin() or branch_id = my_branch());
create policy "admin" on stock for all to authenticated using (is_admin()) with check (is_admin());
create policy "admin" on sales for all to authenticated using (is_admin()) with check (is_admin());
create policy "admin" on sale_items for all to authenticated using (is_admin()) with check (is_admin());
create policy "admin" on expenses for all to authenticated using (is_admin()) with check (is_admin());
create policy "ver" on profiles for select to authenticated using (id = auth.uid() or is_admin());
create policy "admin" on profiles for update to authenticated using (is_admin()) with check (is_admin());

alter publication supabase_realtime add table products, stock, expenses, branches;

-- ===== Recetas, versiones y venta atómica =====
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

-- ===== Hazte administrador =====
-- 1) Crea tu usuario en Authentication > Users:  tuusuario@pos.app  (Auto Confirm User)
-- 2) Ejecuta (cambia tuusuario):
-- update profiles set role = 'admin' where username = 'tuusuario';
