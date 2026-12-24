-- BORRA las tablas del POS de pruebas anteriores. Úsalo SOLO si ya ejecutaste una versión vieja del
-- schema y te da errores. Después ejecuta schema.sql completo y, al final, el bloque de usuarios de abajo.
drop view if exists monthly_summary, daily_summary;
drop table if exists recipes, app_version, sale_items, sales, expenses, stock, products, branches, profiles cascade;
drop function if exists create_sale(jsonb, text, text) cascade;
drop function if exists create_sale(jsonb, text) cascade;
drop function if exists is_admin() cascade;
drop function if exists my_branch() cascade;
drop function if exists handle_new_user() cascade;
drop trigger if exists on_auth_user_created on auth.users;

-- DESPUÉS de ejecutar schema.sql, ejecuta esto para recrear los perfiles de usuarios que ya tenías:
-- insert into profiles(id, username) select id, split_part(email,'@',1) from auth.users;
-- update profiles set role = 'admin' where username = 'TU-USUARIO';
