-- =====================================================================
-- CINÉMA K4 (correctif) : cine_build_corridor échouait toujours depuis le jeu.
-- Cause : pour les requêtes de l'API (PostgREST), Supabase charge l'extension pg_safeupdate, qui refuse tout DELETE ou
-- UPDATE sans clause WHERE (« DELETE requires a WHERE clause », HTTP 400). La fonction vidait sa table temporaire de
-- travail par « delete from pg_temp.cine_trace; ». Les tests SQL passaient : en connexion directe, l'extension n'est pas
-- chargée. Corrigé par « where true ». RÈGLE : toujours une clause WHERE sur DELETE / UPDATE dans les fonctions.
-- Seul changement : cette ligne (droits conservés par create or replace).
-- =====================================================================

create or replace function public.cine_build_corridor(p_cells jsonb, p_floor text)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare
  v_uid   uuid := public._cine_begin(auth.uid());
  s       public.cine_states%rowtype;
  o       public.cine_rooms%rowtype;
  v_n     int; v_conn int; v_x0 int; v_y0 int; v_x1 int; v_y1 int;
  v_cost  int; v_sec int; v_tick int; v_id bigint;
  v_door  jsonb; v_doors int := 0; v_join boolean;
begin
  if p_floor is null or p_floor not in ('parquet', 'carpet', 'tiles', 'marble') then
    raise exception 'Sol inconnu : %', p_floor using errcode = '22023';
  end if;
  if p_cells is null or jsonb_typeof(p_cells) <> 'array' then raise exception 'Tracé manquant' using errcode = '22023'; end if;
  select * into s from public.cine_states where user_id = v_uid;
  if s.build_ends_at is not null then return public._cine_refuse(v_uid, 'busy', 'Une construction est déjà en cours.'); end if;

  create temp table if not exists pg_temp.cine_trace (x int, y int) on commit drop;
  delete from pg_temp.cine_trace where true;               -- WHERE obligatoire : PostgREST charge pg_safeupdate
  insert into pg_temp.cine_trace select distinct (e->>0)::int, (e->>1)::int from jsonb_array_elements(p_cells) e;
  select count(*), min(x), min(y), max(x), max(y) into v_n, v_x0, v_y0, v_x1, v_y1 from pg_temp.cine_trace;
  if v_n < 1 or v_n <> jsonb_array_length(p_cells) then
    return public._cine_refuse(v_uid, 'bad_shape', 'Le tracé du couloir est invalide.');
  end if;
  if v_n > public._cine_param('corridor_max_cells') then
    return public._cine_refuse(v_uid, 'too_long', format('Un couloir fait au plus %s cases.', public._cine_param('corridor_max_cells')::int));
  end if;
  if v_x0 < 0 or v_y0 < 0 or v_x1 >= public._cine_param('grid_cols') or v_y1 >= public._cine_param('grid_rows') then
    return public._cine_refuse(v_uid, 'out_of_grid', 'Le couloir sort du terrain.');
  end if;
  -- d'un seul tenant (cases reliées par les côtés)
  with recursive reach(x, y) as (
    (select x, y from pg_temp.cine_trace order by y, x limit 1)
    union
    select t.x, t.y from reach r join pg_temp.cine_trace t on abs(t.x - r.x) + abs(t.y - r.y) = 1)
  select count(*) into v_conn from reach;
  if v_conn <> v_n then return public._cine_refuse(v_uid, 'bad_shape', 'Les cases du couloir doivent se suivre.'); end if;
  -- pas plus de corridor_max_width de large : aucun carré (largeur max + 1) entièrement couvert
  if exists (select 1 from pg_temp.cine_trace a
              where (select count(*) from pg_temp.cine_trace b
                      where b.x between a.x and a.x + public._cine_param('corridor_max_width')
                        and b.y between a.y and a.y + public._cine_param('corridor_max_width'))
                    = power(public._cine_param('corridor_max_width') + 1, 2)) then
    return public._cine_refuse(v_uid, 'too_wide', format('Un couloir fait au plus %s cases de large.', public._cine_param('corridor_max_width')::int));
  end if;
  if exists (select 1 from pg_temp.cine_trace t join public.cine_cells c on c.user_id = v_uid and c.x = t.x and c.y = t.y) then
    return public._cine_refuse(v_uid, 'overlap', 'La place est déjà prise.');
  end if;

  v_cost := v_n * public._cine_param('corridor_cost')::int;
  v_sec := greatest(public._cine_param('corridor_min_seconds'), v_n * public._cine_param('corridor_seconds'))::int;
  select tickets into v_tick from public.profiles where id = v_uid;
  if v_tick < v_cost then
    return public._cine_refuse(v_uid, 'insufficient_tickets', format('Il te manque %s billets.', v_cost - v_tick));
  end if;

  insert into public.cine_rooms (user_id, type, x, y, w, h, floor)
  values (v_uid, 'corridor', v_x0, v_y0, v_x1 - v_x0 + 1, v_y1 - v_y0 + 1, p_floor) returning id into v_id;
  insert into public.cine_cells (user_id, x, y, room_id) select v_uid, x, y, v_id from pg_temp.cine_trace;

  -- raccord sans porte à un couloir construit
  v_join := exists (select 1 from pg_temp.cine_trace t join public.cine_cells c on c.user_id = v_uid and abs(c.x - t.x) + abs(c.y - t.y) = 1
                     join public.cine_rooms r on r.id = c.room_id and r.type = 'corridor' and r.built_at is not null);
  -- une porte dans chaque pièce construite touchée (là où c'est permis)
  for o in select * from public.cine_rooms r where r.user_id = v_uid and r.built_at is not null and r.type <> 'corridor' order by r.id loop
    v_door := public._cine_corridor_door(v_uid, v_id, o);
    continue when v_door is null;
    v_doors := v_doors + 1;
    update public.cine_rooms set doors = doors || jsonb_build_array(jsonb_build_object('side', v_door->>'side',
             'at', (v_door->>'at')::int, 'len', (v_door->>'len')::int, 'to', v_id)) where id = o.id;
    update public.cine_rooms set doors = doors || jsonb_build_array(jsonb_build_object(
             'side', case v_door->>'side' when 'n' then 's' when 's' then 'n' when 'e' then 'w' else 'e' end,
             'x', (v_door->>'cx')::int, 'y', (v_door->>'cy')::int, 'len', (v_door->>'len')::int, 'to', o.id)) where id = v_id;
    if not public._cine_fit_machines(o.id) then
      raise exception 'L''arcade voisine n''aurait plus la place pour ses machines.' using errcode = 'P0001';
    end if;
  end loop;
  if v_doors = 0 and not v_join then
    delete from public.cine_rooms where id = v_id;          -- ses cases partent avec (cascade) ; rien d'autre n'a été écrit
    return public._cine_refuse(v_uid, 'no_door', 'Le couloir doit toucher un couloir ou une pièce, là où une porte est possible.');
  end if;

  update public.profiles set tickets = tickets - v_cost where id = v_uid;
  update public.cine_states set build_room_id = v_id, build_started_at = now(), build_ends_at = now() + v_sec * interval '1 second'
   where user_id = v_uid;
  return jsonb_build_object('ok', true, 'room_id', v_id, 'cost', v_cost, 'seconds', v_sec, 'state', public._cine_state_json(v_uid, now()));
end;
$$;
