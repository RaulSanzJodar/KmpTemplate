-- Comprobación en pgTAP (`supabase test db`) de la tabla `profiles` de 0001: el trigger de alta y sus políticas. Todo
-- va en una transacción que termina en `rollback`: no deja usuarios ni perfiles.
--
-- Usuarios: A y B. Se simulan con `set local role authenticated` y `request.jwt.claims`, que es lo que lee
-- `auth.uid()`; el visitante sin sesión, con el rol `anon`.
--
-- Bajo RLS, un insert (o un update cuya fila nueva) que no cumple `with check` falla con 42501; un update o un delete
-- sobre filas que ninguna política deja tocar no falla, pero no cambia ninguna fila (se comprueba con `returning`).

begin;

create extension if not exists pgtap with schema extensions;

select plan(18);

-- Usuarios de prueba (como `postgres`): A trae `full_name` (correo o Apple) y B solo `name` (Google).
insert into auth.users (
    instance_id, id, aud, role, email, raw_app_meta_data, raw_user_meta_data, created_at, updated_at
)
values
    ('00000000-0000-0000-0000-000000000000', '0a000000-0000-4000-8000-00000000000a', 'authenticated',
     'authenticated', 'ana@example.com', '{}', '{"full_name": "Ana"}', now(), now()),
    ('00000000-0000-0000-0000-000000000000', '0b000000-0000-4000-8000-00000000000b', 'authenticated',
     'authenticated', 'bruno@example.com', '{}', '{"name": "Bruno"}', now(), now());

-- Trigger de alta ---------------------------------------------------------------------------------------------------
select is(
    (select name from public.profiles where id = '0a000000-0000-4000-8000-00000000000a'),
    'Ana',
    'El trigger crea el perfil con el nombre de full_name'
);
select is(
    (select name from public.profiles where id = '0b000000-0000-4000-8000-00000000000b'),
    'Bruno',
    'Sin full_name, el trigger toma el nombre de name'
);
select is(
    (select email from public.profiles where id = '0a000000-0000-4000-8000-00000000000a'),
    'ana@example.com',
    'El trigger copia el correo'
);
select ok(
    not has_function_privilege('authenticated', 'public.handle_new_user()', 'execute')
        and not has_function_privilege('anon', 'public.handle_new_user()', 'execute'),
    'La API no puede ejecutar handle_new_user'
);

-- A -----------------------------------------------------------------------------------------------------------------
set local role authenticated;
set local request.jwt.claims = '{"sub": "0a000000-0000-4000-8000-00000000000a", "role": "authenticated"}';

select isnt_empty(
    $$select 1 from public.profiles where id = '0a000000-0000-4000-8000-00000000000a'$$,
    'A ve su perfil'
);
select is_empty(
    $$select 1 from public.profiles where id = '0b000000-0000-4000-8000-00000000000b'$$,
    'A no ve el perfil de B'
);
select is(
    (select count(*) from public.profiles),
    1::bigint,
    'A solo ve un perfil, el suyo'
);
select isnt_empty(
    $$update public.profiles set name = 'Ana María'
      where id = '0a000000-0000-4000-8000-00000000000a' returning id$$,
    'A edita su perfil'
);
select is(
    (select name from public.profiles where id = '0a000000-0000-4000-8000-00000000000a'),
    'Ana María',
    'El cambio de A queda guardado'
);
select is_empty(
    $$update public.profiles set name = 'Robado'
      where id = '0b000000-0000-4000-8000-00000000000b' returning id$$,
    'A no puede editar el perfil de B'
);
-- La fila nueva ya no es de A: `with check` la rechaza antes de mirar la clave ajena.
select throws_ok(
    $$update public.profiles set id = '0c000000-0000-4000-8000-00000000000c'
      where id = '0a000000-0000-4000-8000-00000000000a'$$,
    '42501',
    'new row violates row-level security policy for table "profiles"',
    'A no puede pasar su perfil a otro id'
);
-- No hay política de insert: los perfiles solo los crea el trigger.
select throws_ok(
    $$insert into public.profiles (id, name, email)
      values ('0c000000-0000-4000-8000-00000000000c', 'Carla', 'carla@example.com')$$,
    '42501',
    'new row violates row-level security policy for table "profiles"',
    'A no puede crear perfiles'
);
-- No hay política de delete: el perfil solo se borra con la cuenta (`on delete cascade`).
select is_empty(
    $$delete from public.profiles where id = '0a000000-0000-4000-8000-00000000000a' returning id$$,
    'A no puede borrar su perfil'
);
select isnt_empty(
    $$select 1 from public.profiles where id = '0a000000-0000-4000-8000-00000000000a'$$,
    'El perfil de A sigue existiendo'
);

-- B -----------------------------------------------------------------------------------------------------------------
set local request.jwt.claims = '{"sub": "0b000000-0000-4000-8000-00000000000b", "role": "authenticated"}';

select is(
    (select name from public.profiles where id = '0b000000-0000-4000-8000-00000000000b'),
    'Bruno',
    'El perfil de B no cambia tras el intento de A'
);
select is_empty(
    $$delete from public.profiles where id = '0a000000-0000-4000-8000-00000000000a' returning id$$,
    'B no puede borrar el perfil de A'
);

-- Sin sesión --------------------------------------------------------------------------------------------------------
set local role anon;
set local request.jwt.claims = '{"role": "anon"}';

select is_empty(
    $$select 1 from public.profiles$$,
    'Sin sesión no se ve ningún perfil'
);
select is_empty(
    $$update public.profiles set name = 'Anónimo' returning id$$,
    'Sin sesión no se puede editar ningún perfil'
);

reset role;

select * from finish();

rollback;
