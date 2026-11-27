-- =====================================================================
-- CINÉMA K1 : couloirs libres (tracé de cases), salles de projection × 2, arcades plus grandes, passages devant les portes,
-- aucune porte sur le mur de l'écran. Remise à la base des cinémas existants, avec remboursement des Billets dépensés.
--
-- Occupation : table cine_cells (une ligne par case occupée, toutes pièces confondues) → chevauchement impossible
--   (clé primaire) et voisinage calculé case par case (les couloirs ne sont plus des rectangles).
-- Couloir : ensemble de 1 à corridor_max_cells cases reliées par les côtés, pas plus de corridor_max_width de large
--   (aucun carré 4 × 4 entièrement couvert), sol au choix (parquet, carpet, tiles, marble), prix = cases × corridor_cost,
--   durée = max(corridor_min_seconds, cases × corridor_seconds). Il doit toucher un couloir construit (raccord sans porte)
--   ou ouvrir au moins une porte dans une pièce construite (une porte par pièce touchée).
-- Portes (pièce ↔ pièce, pièce ↔ couloir) : positions possibles sur un mur
--   mur vertical (e/w) d'une pièce : rangées [y + 2, y + h − 1) ; mur horizontal (n/s) : colonnes [x + 1, x + w − 1) ;
--   pas de porte sur le mur nord d'une salle de projection (mur de l'écran) ; un couloir n'a pas de bande (murs bas).
--   On garde la plus longue suite de positions valides (sur tous les murs, dans l'ordre n, s, e, w : la première l'emporte
--   à égalité) ; porte = min(3, suite) cases, centrée. Pièce neuve : un seul voisin (suite la plus longue × 10, + 1 pour un
--   couloir ou le hall, puis la pièce la plus ancienne).
-- Passages : la case juste devant chaque porte d'une pièce reste libre (n : rangée 2 ; s : rangée h − 2 ; w : colonne 1 ;
--   e : colonne w − 2). Arcade : emplacements = sol [1, w − 1) × [2, h − 1) moins les passages ; maximum de machines =
--   min(max_machines de la taille, emplacements). Une nouvelle porte sur une arcade déplace les machines gênées vers
--   l'emplacement libre le plus proche (refus si impossible).
-- =====================================================================

-- ---------------------------------------------------------------------
-- 1. Remise à la base des cinémas existants (cinémas de test) : Billets dépensés et caisse remboursés, calculés avec
--    l'équilibrage en vigueur AVANT cette migration. Gemmes non remboursées.
-- ---------------------------------------------------------------------
do $$
declare
  s record;
  v_refund numeric;
begin
  for s in select user_id from public.cine_states loop
    perform 1 from public.profiles where id = s.user_id for update;
    perform public._cine_settle(s.user_id, now());
  end loop;

  for s in select st.user_id, st.banked, st.box_office_level, st.build_box_office from public.cine_states st loop
    -- pièces (chantiers compris) : même calcul que _cine_room_offer au moment de l'achat
    select coalesce(sum(case when q.type = 'projection' and q.n = 0 and public._cine_param('first_screen_free') > 0 then 0
                             else round(t.w * t.h * t.cost_per_cell * power(public._cine_param('price_growth'), q.n)) end), 0)
      into v_refund
      from (select r.type, r.size, row_number() over (partition by r.type order by r.id) - 1 as n
              from public.cine_rooms r where r.user_id = s.user_id and r.type not in ('hall', 'box_office')) q
      join public.cine_room_types t on t.type = q.type and t.size = q.size;
    -- machines achetées (celles offertes avec chaque arcade ne comptent pas)
    v_refund := v_refund + coalesce((select sum(round(public._cine_param('machine_cost') * power(public._cine_param('machine_growth'), k)))
      from generate_series(0, greatest(0, (select count(*) from public.cine_machines where user_id = s.user_id)
                                         - (select count(*) from public.cine_rooms where user_id = s.user_id and type = 'arcade' and built_at is not null)) - 1) k), 0);
    -- niveaux du guichet (en cours compris)
    v_refund := v_refund + coalesce((select sum(cost) from public.cine_box_office
                                      where level <= greatest(s.box_office_level, coalesce(s.build_box_office, 0))), 0);
    -- caisse non récoltée
    v_refund := v_refund + floor(s.banked);
    update public.profiles set tickets = tickets + v_refund::integer where id = s.user_id;
  end loop;

  delete from public.cine_states;                       -- pièces et machines partent avec (cascade)
end $$;

-- ---------------------------------------------------------------------
-- 2. Équilibrage
-- ---------------------------------------------------------------------
alter table public.cine_room_types add column max_machines smallint not null default 0 check (max_machines >= 0);
update public.cine_room_types set w = v.w, h = v.h, cost_per_cell = v.c, max_machines = v.m
  from (values ('projection', 'S',  8, 10, 5,  0), ('projection', 'M', 10, 12, 5,  0), ('projection', 'L', 12, 16, 5,  0),
               ('arcade',     'S',  7,  7, 9,  6), ('arcade',     'M',  8,  8, 9, 12), ('arcade',     'L',  9,  9, 9, 20))
       as v(type, size, w, h, c, m)
 where cine_room_types.type = v.type and cine_room_types.size = v.size;
-- les couloirs rectangulaires (lignes 'corridor') restent pour l'ancien client jusqu'à la fusion ; le nouveau ne les propose plus
insert into public.cine_params (key, value) values
  ('corridor_cost', 5), ('corridor_seconds', 20), ('corridor_min_seconds', 60), ('corridor_max_cells', 40), ('corridor_max_width', 3);

-- ---------------------------------------------------------------------
-- 3. Données : cases occupées, sol des couloirs
-- ---------------------------------------------------------------------
alter table public.cine_rooms add column floor text check (floor in ('parquet', 'carpet', 'tiles', 'marble'));

create table public.cine_cells (
  user_id uuid     not null references public.cine_states (user_id) on delete cascade,
  x       smallint not null check (x >= 0),
  y       smallint not null check (y >= 0),
  room_id bigint   not null references public.cine_rooms (id) on delete cascade,
  primary key (user_id, x, y)
);
create index cine_cells_room on public.cine_cells (room_id);
alter table public.cine_cells enable row level security;
revoke all on table public.cine_cells from anon, authenticated;
grant select on table public.cine_cells to authenticated;
grant all on table public.cine_cells to service_role;
create policy "cine_cells: lecture des siennes" on public.cine_cells for select to authenticated
  using (user_id = (select auth.uid()));

-- ---------------------------------------------------------------------
-- 4. Fonctions internes
-- ---------------------------------------------------------------------
drop function public._cine_door(int, int, int, int, int, int, int, int);

-- Cases d'un rectangle → cine_cells
create function public._cine_fill(p_uid uuid, p_room bigint, p_x int, p_y int, p_w int, p_h int)
returns void language sql volatile set search_path = '' as $$
  insert into public.cine_cells (user_id, x, y, room_id)
  select p_uid, x, y, p_room from generate_series(p_x, p_x + p_w - 1) x, generate_series(p_y, p_y + p_h - 1) y;
$$;

-- Une position de porte est-elle permise sur le mur « p_side » de la pièce rectangulaire o ? (pos = colonne pour n/s,
-- rangée pour e/w, en coordonnées absolues). Un couloir accepte toute position (murs bas).
create function public._cine_wall_ok(o public.cine_rooms, p_side text, p_pos int)
returns boolean language sql immutable set search_path = '' as $$
  select case when o.type = 'corridor' then true
              when p_side in ('n', 's') then p_pos >= o.x + 1 and p_pos < o.x + o.w - 1 and not (p_side = 'n' and o.type = 'projection')
              else p_pos >= o.y + 2 and p_pos < o.y + o.h - 1 end;
$$;

-- Porte entre une pièce rectangulaire N (pas encore enregistrée) et une pièce construite o : null si impossible.
-- {side, at, len, span, side_o, at_o, cx, cy} : side/at pour N ; side_o/at_o pour o (rectangle) ; cx, cy = 1re case de o.
create function public._cine_rect_door(p_uid uuid, nx int, ny int, nw int, nh int, ntype text, o public.cine_rooms)
returns jsonb language plpgsql stable set search_path = '' as $$
declare
  sd text; so text; lo int; hi int; pos int; cx int; cy int; run int; bl int; bs int;
  best jsonb; len int; st int;
begin
  foreach sd in array array['n', 's', 'e', 'w'] loop
    so := case sd when 'n' then 's' when 's' then 'n' when 'e' then 'w' else 'e' end;
    if sd in ('n', 's') then lo := nx + 1; hi := nx + nw - 1; else lo := ny + 2; hi := ny + nh - 1; end if;
    run := 0; bl := 0; bs := 0;
    for pos in lo .. hi - 1 loop
      cx := case sd when 'e' then nx + nw when 'w' then nx - 1 else pos end;
      cy := case sd when 'n' then ny - 1 when 's' then ny + nh else pos end;
      if not (sd = 'n' and ntype = 'projection')
         and exists (select 1 from public.cine_cells c where c.user_id = p_uid and c.x = cx and c.y = cy and c.room_id = o.id)
         and public._cine_wall_ok(o, so, pos) then
        run := run + 1;
        if run > bl then bl := run; bs := pos - run + 1; end if;
      else run := 0; end if;
    end loop;
    if bl >= 1 and (best is null or bl > (best->>'span')::int) then
      len := least(3, bl); st := bs + (bl - len) / 2;
      best := jsonb_build_object('side', sd, 'at', st - case when sd in ('n', 's') then nx else ny end, 'len', len, 'span', bl,
                'side_o', so, 'at_o', st - case when sd in ('n', 's') then o.x else o.y end,
                'cx', case sd when 'e' then nx + nw when 'w' then nx - 1 else st end,
                'cy', case sd when 'n' then ny - 1 when 's' then ny + nh else st end);
    end if;
  end loop;
  return best;
end;
$$;

-- Porte entre un couloir (déjà dans cine_cells) et une pièce rectangulaire construite o, vue depuis o : null si impossible.
-- {side, at, len, span, cx, cy} : mur de o, position relative à o ; cx, cy = 1re case du couloir devant la porte.
create function public._cine_corridor_door(p_uid uuid, p_corr bigint, o public.cine_rooms)
returns jsonb language plpgsql stable set search_path = '' as $$
declare
  sd text; lo int; hi int; pos int; cx int; cy int; run int; bl int; bs int; best jsonb; len int; st int;
begin
  foreach sd in array array['n', 's', 'e', 'w'] loop
    if sd in ('n', 's') then lo := o.x + 1; hi := o.x + o.w - 1; else lo := o.y + 2; hi := o.y + o.h - 1; end if;
    run := 0; bl := 0; bs := 0;
    for pos in lo .. hi - 1 loop
      cx := case sd when 'w' then o.x - 1 when 'e' then o.x + o.w else pos end;
      cy := case sd when 'n' then o.y - 1 when 's' then o.y + o.h else pos end;
      if not (sd = 'n' and o.type = 'projection')
         and exists (select 1 from public.cine_cells c where c.user_id = p_uid and c.x = cx and c.y = cy and c.room_id = p_corr) then
        run := run + 1;
        if run > bl then bl := run; bs := pos - run + 1; end if;
      else run := 0; end if;
    end loop;
    if bl >= 1 and (best is null or bl > (best->>'span')::int) then
      len := least(3, bl); st := bs + (bl - len) / 2;
      best := jsonb_build_object('side', sd, 'at', st - case when sd in ('n', 's') then o.x else o.y end, 'len', len, 'span', bl,
                'cx', case sd when 'w' then o.x - 1 when 'e' then o.x + o.w else st end,
                'cy', case sd when 'n' then o.y - 1 when 's' then o.y + o.h else st end);
    end if;
  end loop;
  return best;
end;
$$;

-- Case (relative) devant une porte de la pièce : passage à garder libre
create function public._cine_passage(r public.cine_rooms, px int, py int)
returns boolean language sql immutable set search_path = '' as $$
  select exists (select 1 from jsonb_array_elements(r.doors) d
                  where case d->>'side'
                          when 'n' then py = 2           and px between (d->>'at')::int and (d->>'at')::int + (d->>'len')::int - 1
                          when 's' then py = r.h - 2     and px between (d->>'at')::int and (d->>'at')::int + (d->>'len')::int - 1
                          when 'w' then px = 1           and py between (d->>'at')::int and (d->>'at')::int + (d->>'len')::int - 1
                          when 'e' then px = r.w - 2     and py between (d->>'at')::int and (d->>'at')::int + (d->>'len')::int - 1
                          else false end);
$$;
-- Emplacement de machine : sol de l'arcade, hors passage
create function public._cine_slot(r public.cine_rooms, px int, py int)
returns boolean language sql immutable set search_path = '' as $$
  select px >= 1 and px < r.w - 1 and py >= 2 and py < r.h - 1 and not public._cine_passage(r, px, py);
$$;
-- Maximum de machines d'une arcade : celui de sa taille, sans dépasser le nombre d'emplacements
create function public._cine_machine_max(r public.cine_rooms)
returns integer language sql stable set search_path = '' as $$
  select least(coalesce((select t.max_machines from public.cine_room_types t where t.type = r.type and t.size = r.size), 0),
               (select count(*)::int from generate_series(1, r.w - 2) x, generate_series(2, r.h - 2) y where public._cine_slot(r, x, y)));
$$;
-- Machines sur un passage (nouvelle porte) → emplacement libre le plus proche ; false s'il n'y en a pas
create function public._cine_fit_machines(p_room bigint)
returns boolean language plpgsql volatile set search_path = '' as $$
declare
  r public.cine_rooms%rowtype;
  m record;
  t record;
begin
  select * into r from public.cine_rooms where id = p_room;
  if r.type is distinct from 'arcade' then return true; end if;
  for m in select * from public.cine_machines where room_id = p_room order by id loop
    continue when public._cine_slot(r, m.x, m.y);
    select gx.vx, gy.vy into t from generate_series(1, r.w - 2) gx(vx), generate_series(2, r.h - 2) gy(vy)
     where public._cine_slot(r, gx.vx, gy.vy)
       and not exists (select 1 from public.cine_machines k where k.room_id = p_room and k.x = gx.vx and k.y = gy.vy)
     order by abs(gx.vx - m.x) + abs(gy.vy - m.y), gy.vy, gx.vx limit 1;
    if not found then return false; end if;
    update public.cine_machines set x = t.vx, y = t.vy where id = m.id;
  end loop;
  return true;
end;
$$;

-- Construction terminée : la 1re machine d'une arcade va sur le 1er emplacement (hors passage)
create or replace function public._cine_apply_build(p_uid uuid, p_at timestamptz)
returns void language plpgsql volatile set search_path = '' as $$
declare
  s public.cine_states%rowtype;
  r public.cine_rooms%rowtype;
  t record;
begin
  select * into s from public.cine_states where user_id = p_uid;
  if s.build_room_id is not null then
    update public.cine_rooms set built_at = p_at where id = s.build_room_id and user_id = p_uid returning * into r;
    if r.type = 'arcade' then
      select x, y into t from generate_series(2, r.h - 2) y, generate_series(1, r.w - 2) x where public._cine_slot(r, x, y) order by y, x limit 1;
      if found then insert into public.cine_machines (user_id, room_id, x, y, bought_at) values (p_uid, r.id, t.x, t.y, p_at) on conflict do nothing; end if;
    end if;
  elsif s.build_box_office is not null then
    update public.cine_states set box_office_level = greatest(box_office_level, s.build_box_office) where user_id = p_uid;
  end if;
  update public.cine_states
     set build_room_id = null, build_box_office = null, build_started_at = null, build_ends_at = null
   where user_id = p_uid;
end;
$$;

-- Base créée au 1er passage : cases occupées enregistrées
create or replace function public._cine_settle(p_uid uuid, p_now timestamptz)
returns void language plpgsql volatile set search_path = '' as $$
declare
  s        public.cine_states%rowtype;
  v_banked numeric;
  v_from   timestamptz;
  v_rate   numeric;
  v_hall   bigint;
  v_box    bigint;
begin
  select * into s from public.cine_states where user_id = p_uid for update;
  if not found then
    insert into public.cine_states (user_id, accrue_from, last_collect_at, created_at) values (p_uid, p_now, p_now, p_now);
    insert into public.cine_rooms (user_id, type, x, y, w, h, built_at, created_at)
    values (p_uid, 'hall', 13, 30, 6, 10, p_now, p_now) returning id into v_hall;
    insert into public.cine_rooms (user_id, type, x, y, w, h, built_at, created_at)
    values (p_uid, 'box_office', 19, 32, 8, 7, p_now, p_now) returning id into v_box;
    update public.cine_rooms set doors = jsonb_build_array(jsonb_build_object('side', 's', 'at', 2, 'len', 2, 'to', null),
                                                           jsonb_build_object('side', 'e', 'at', 5, 'len', 3, 'to', v_box))
     where id = v_hall;
    update public.cine_rooms set doors = jsonb_build_array(jsonb_build_object('side', 'w', 'at', 3, 'len', 3, 'to', v_hall))
     where id = v_box;
    perform public._cine_fill(p_uid, v_hall, 13, 30, 6, 10);
    perform public._cine_fill(p_uid, v_box, 19, 32, 8, 7);
    return;
  end if;

  v_banked := s.banked;
  v_from := least(s.accrue_from, p_now);
  v_rate := s.rate;
  if s.build_ends_at is not null and s.build_ends_at <= p_now then
    v_banked := v_banked + public._cine_accrued(v_rate, v_from, s.build_ends_at, s.last_collect_at);
    v_from := greatest(v_from, s.build_ends_at);
    perform public._cine_apply_build(p_uid, s.build_ends_at);
    v_rate := public._cine_rate(p_uid);
  end if;
  v_banked := v_banked + public._cine_accrued(v_rate, v_from, p_now, s.last_collect_at);
  update public.cine_states set banked = v_banked, accrue_from = p_now, rate = public._cine_rate(p_uid)
   where user_id = p_uid;
end;
$$;

-- État : cases et sol des couloirs, maximum de machines, réglages des couloirs
create or replace function public._cine_state_json(p_uid uuid, p_now timestamptz)
returns jsonb language plpgsql stable set search_path = '' as $$
declare
  s       public.cine_states%rowtype;
  prof    public.profiles%rowtype;
  v_bonus numeric := public._cine_bonus_pct(p_uid);
  v_cap   numeric := public._cine_param('cap_hours');
  v_mi    numeric := public._cine_param('machine_income');
  v_pend  numeric;
  v_rooms jsonb;
  v_offer jsonb;
  v_next  jsonb;
begin
  select * into s from public.cine_states where user_id = p_uid;
  if not found then raise exception 'Cinéma introuvable'; end if;
  select * into prof from public.profiles where id = p_uid;
  v_pend := s.banked + public._cine_accrued(s.rate, s.accrue_from, p_now, s.last_collect_at);

  select coalesce(jsonb_agg(jsonb_build_object(
           'id', r.id, 'type', r.type, 'size', r.size, 'x', r.x, 'y', r.y, 'w', r.w, 'h', r.h,
           'doors', r.doors, 'built', r.built_at is not null, 'floor', r.floor,
           'cells', case when r.type = 'corridor' then (select jsonb_agg(jsonb_build_array(c.x, c.y) order by c.y, c.x)
                                                         from public.cine_cells c where c.room_id = r.id) end,
           'film', case when r.film_id is null then null else jsonb_build_object(
                     'id', r.film_id, 'title', f.title, 'year', f.year, 'poster', f.poster_path, 'rarity', c.rarity,
                     'mult', ra.mult) end,
           'income', case when r.built_at is null then 0
                          when r.type = 'projection' then round(public._cine_screen_income(p_uid, r.id) * (1 + v_bonus / 100), 2)
                          when r.type = 'arcade' then round((select count(*) from public.cine_machines m where m.room_id = r.id)
                                                             * v_mi * (1 + v_bonus / 100), 2)
                          else 0 end,
           'bonus_pct', coalesce(t.bonus_pct, 0),
           'max_machines', case when r.type = 'arcade' then public._cine_machine_max(r) end,
           'machines', coalesce((select jsonb_agg(jsonb_build_object('id', m.id, 'x', m.x, 'y', m.y) order by m.id)
                                   from public.cine_machines m where m.room_id = r.id), '[]'::jsonb))
         order by r.id), '[]'::jsonb)
    into v_rooms
    from public.cine_rooms r
    left join public.cine_room_types t on t.type = r.type and t.size = r.size
    left join public.collection c on c.user_id = r.user_id and c.film_id = r.film_id
    left join public.films f on f.id = r.film_id
    left join public.cinema_rarity ra on ra.rarity = c.rarity
   where r.user_id = p_uid;

  select coalesce(jsonb_agg(jsonb_build_object('type', t.type, 'size', t.size, 'w', t.w, 'h', t.h,
                    'cost', (o.v->>'cost')::int, 'minutes', (o.v->>'minutes')::int, 'income', t.income, 'bonus_pct', t.bonus_pct,
                    'max_machines', t.max_machines)
                  order by array_position(array['projection','arcade','toilets','snacks'], t.type), t.size desc), '[]'::jsonb)
    into v_offer
    from public.cine_room_types t
    cross join lateral (select public._cine_room_offer(p_uid, t.type, t.size) as v) o;
  -- les offres 'corridor' (rectangles) restent pour l'ancien client jusqu'à la fusion ; le nouveau client les ignore

  select jsonb_build_object('level', b.level, 'cost', b.cost, 'minutes', b.build_minutes, 'bonus_pct', b.bonus_pct)
    into v_next from public.cine_box_office b where b.level = s.box_office_level + 1;

  return jsonb_build_object(
    'tickets', prof.tickets, 'gems', prof.gems,
    'rate', round(s.rate, 2), 'pending', floor(v_pend)::bigint, 'pending_exact', round(v_pend, 4),
    'cap_hours', v_cap, 'last_collect_at', s.last_collect_at,
    'full_at', s.last_collect_at + make_interval(secs => (v_cap * 3600)::float8),
    'server_now', p_now, 'bonus_pct', v_bonus,
    'grid', jsonb_build_object('cols', public._cine_param('grid_cols'), 'rows', public._cine_param('grid_rows')),
    'rooms', v_rooms, 'offers', v_offer,
    'corridor', jsonb_build_object('cost', public._cine_param('corridor_cost'), 'seconds', public._cine_param('corridor_seconds'),
                  'min_seconds', public._cine_param('corridor_min_seconds'), 'max_cells', public._cine_param('corridor_max_cells'),
                  'max_width', public._cine_param('corridor_max_width'), 'floors', jsonb_build_array('parquet', 'carpet', 'tiles', 'marble')),
    'machine_price', public._cine_machine_price(p_uid), 'machine_income', v_mi,
    'box_office', jsonb_build_object('level', s.box_office_level,
                    'bonus_pct', coalesce((select bonus_pct from public.cine_box_office where level = s.box_office_level), 0),
                    'next', v_next),
    'build', case when s.build_ends_at is null then null else jsonb_build_object(
      'kind', case when s.build_room_id is not null then 'room' else 'box_office' end,
      'room_id', s.build_room_id, 'level', s.build_box_office,
      'started_at', s.build_started_at, 'ends_at', s.build_ends_at,
      'ms_left', greatest(0, floor(extract(epoch from (s.build_ends_at - p_now)) * 1000))::bigint,
      'gem_price', public._cine_gem_price(s.build_ends_at, p_now)) end);
end;
$$;

-- ---------------------------------------------------------------------
-- 5. API
-- ---------------------------------------------------------------------

-- Pièce rectangulaire (salle, arcade, toilettes, boutique ; l'ancien client peut encore poser un couloir rectangulaire)
-- {ok:true, room_id, cost, state} | refus : busy, out_of_grid, overlap, no_door, insufficient_tickets
create or replace function public.cine_build_room(p_type text, p_size text, p_x integer, p_y integer, p_rotated boolean default false)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare
  v_uid   uuid := public._cine_begin(auth.uid());
  s       public.cine_states%rowtype;
  t       public.cine_room_types%rowtype;
  o       public.cine_rooms%rowtype;
  v_w     int; v_h int;
  v_door  jsonb; v_best jsonb; v_best_room public.cine_rooms%rowtype; v_best_rank int; v_rank int;
  v_offer jsonb; v_cost int; v_min int;
  v_tick  int;
  v_id    bigint;
begin
  select * into t from public.cine_room_types where type = p_type and size = p_size;
  if not found then raise exception 'Pièce inconnue : % %', p_type, p_size using errcode = '22023'; end if;
  if p_x is null or p_y is null then raise exception 'Position manquante' using errcode = '22023'; end if;
  select * into s from public.cine_states where user_id = v_uid;
  if s.build_ends_at is not null then return public._cine_refuse(v_uid, 'busy', 'Une construction est déjà en cours.'); end if;

  v_w := case when coalesce(p_rotated, false) then t.h else t.w end;
  v_h := case when coalesce(p_rotated, false) then t.w else t.h end;
  if p_x < 0 or p_y < 0 or p_x + v_w > public._cine_param('grid_cols') or p_y + v_h > public._cine_param('grid_rows') then
    return public._cine_refuse(v_uid, 'out_of_grid', 'La pièce sort du terrain.');
  end if;
  if exists (select 1 from public.cine_cells c where c.user_id = v_uid
               and c.x >= p_x and c.x < p_x + v_w and c.y >= p_y and c.y < p_y + v_h) then
    return public._cine_refuse(v_uid, 'overlap', 'La place est déjà prise.');
  end if;

  for o in select * from public.cine_rooms r where r.user_id = v_uid and r.built_at is not null order by r.id loop
    v_door := public._cine_rect_door(v_uid, p_x, p_y, v_w, v_h, p_type, o);
    continue when v_door is null;
    v_rank := (v_door->>'span')::int * 10 + case when o.type in ('corridor', 'hall') then 1 else 0 end;
    if v_best is null or v_rank > v_best_rank then v_best := v_door; v_best_room := o; v_best_rank := v_rank; end if;
  end loop;
  if v_best is null then
    return public._cine_refuse(v_uid, 'no_door', 'La pièce doit toucher le bâtiment par un mur où une porte est possible.');
  end if;

  v_offer := public._cine_room_offer(v_uid, p_type, p_size);
  v_cost := (v_offer->>'cost')::int; v_min := (v_offer->>'minutes')::int;
  select tickets into v_tick from public.profiles where id = v_uid;
  if v_tick < v_cost then
    return public._cine_refuse(v_uid, 'insufficient_tickets', format('Il te manque %s billets.', v_cost - v_tick));
  end if;

  update public.profiles set tickets = tickets - v_cost where id = v_uid;
  insert into public.cine_rooms (user_id, type, size, x, y, w, h, doors, floor)
  values (v_uid, p_type, p_size, p_x, p_y, v_w, v_h,
          jsonb_build_array(jsonb_build_object('side', v_best->>'side', 'at', (v_best->>'at')::int, 'len', (v_best->>'len')::int, 'to', v_best_room.id)),
          case when p_type = 'corridor' then 'parquet' end)
  returning id into v_id;
  perform public._cine_fill(v_uid, v_id, p_x, p_y, v_w, v_h);
  if v_best_room.type = 'corridor' then                    -- couloir voisin : porte notée par sa 1re case (murs bas)
    update public.cine_rooms set doors = doors || jsonb_build_array(jsonb_build_object('side', v_best->>'side_o',
             'x', (v_best->>'cx')::int, 'y', (v_best->>'cy')::int, 'len', (v_best->>'len')::int, 'to', v_id))
     where id = v_best_room.id;
  else
    update public.cine_rooms set doors = doors || jsonb_build_array(jsonb_build_object('side', v_best->>'side_o',
             'at', (v_best->>'at_o')::int, 'len', (v_best->>'len')::int, 'to', v_id))
     where id = v_best_room.id;
    if not public._cine_fit_machines(v_best_room.id) then
      raise exception 'L''arcade voisine n''aurait plus la place pour ses machines.' using errcode = 'P0001';
    end if;
  end if;
  update public.cine_states set build_room_id = v_id, build_started_at = now(), build_ends_at = now() + v_min * interval '1 minute'
   where user_id = v_uid;
  if v_min = 0 then perform public._cine_settle(v_uid, now()); end if;
  return jsonb_build_object('ok', true, 'room_id', v_id, 'cost', v_cost, 'state', public._cine_state_json(v_uid, now()));
end;
$$;

-- Couloir libre : p_cells = [[x, y], …] (cases absolues), p_floor = parquet | carpet | tiles | marble
-- {ok:true, room_id, cost, seconds, state} | refus : busy, bad_shape, too_long, too_wide, out_of_grid, overlap, no_door,
--   insufficient_tickets
create function public.cine_build_corridor(p_cells jsonb, p_floor text)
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
  delete from pg_temp.cine_trace;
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

-- Machines : seulement sur un emplacement (hors passage), dans la limite du maximum de la salle
-- {ok:true, machine_id, cost, state} | refus : bad_cell, cell_taken, full, insufficient_tickets
create or replace function public.cine_buy_machine(p_room bigint, p_x integer, p_y integer)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare
  v_uid  uuid := public._cine_begin(auth.uid());
  r      public.cine_rooms%rowtype;
  v_cost int := public._cine_machine_price(v_uid);
  v_tick int;
  v_id   bigint;
begin
  select * into r from public.cine_rooms where id = p_room and user_id = v_uid and type = 'arcade' and built_at is not null;
  if not found then raise exception 'Salle d''arcade inconnue : %', p_room using errcode = '22023'; end if;
  if (select count(*) from public.cine_machines where room_id = p_room) >= public._cine_machine_max(r) then
    return public._cine_refuse(v_uid, 'full', 'La salle est pleine.');
  end if;
  if p_x is null or p_y is null or not public._cine_slot(r, p_x, p_y) then
    return public._cine_refuse(v_uid, 'bad_cell', 'Une machine ne peut pas aller ici (hors du sol ou devant une porte).');
  end if;
  if exists (select 1 from public.cine_machines where room_id = p_room and x = p_x and y = p_y) then
    return public._cine_refuse(v_uid, 'cell_taken', 'Il y a déjà une machine ici.');
  end if;
  select tickets into v_tick from public.profiles where id = v_uid;
  if v_tick < v_cost then
    return public._cine_refuse(v_uid, 'insufficient_tickets', format('Il te manque %s billets.', v_cost - v_tick));
  end if;
  update public.profiles set tickets = tickets - v_cost where id = v_uid;
  insert into public.cine_machines (user_id, room_id, x, y) values (v_uid, p_room, p_x, p_y) returning id into v_id;
  perform public._cine_settle(v_uid, now());
  return jsonb_build_object('ok', true, 'machine_id', v_id, 'cost', v_cost, 'state', public._cine_state_json(v_uid, now()));
end;
$$;

create or replace function public.cine_move_machine(p_machine bigint, p_x integer, p_y integer)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare
  v_uid uuid := public._cine_begin(auth.uid());
  m     public.cine_machines%rowtype;
  r     public.cine_rooms%rowtype;
begin
  select * into m from public.cine_machines where id = p_machine and user_id = v_uid;
  if not found then raise exception 'Machine inconnue : %', p_machine using errcode = '22023'; end if;
  select * into r from public.cine_rooms where id = m.room_id;
  if p_x is null or p_y is null or not public._cine_slot(r, p_x, p_y) then
    return public._cine_refuse(v_uid, 'bad_cell', 'Une machine ne peut pas aller ici (hors du sol ou devant une porte).');
  end if;
  if exists (select 1 from public.cine_machines where room_id = m.room_id and x = p_x and y = p_y and id <> p_machine) then
    return public._cine_refuse(v_uid, 'cell_taken', 'Il y a déjà une machine ici.');
  end if;
  update public.cine_machines set x = p_x, y = p_y where id = p_machine;
  return jsonb_build_object('ok', true, 'state', public._cine_state_json(v_uid, now()));
end;
$$;

-- ---------------------------------------------------------------------
-- 6. Droits
-- ---------------------------------------------------------------------
revoke execute on function public._cine_fill(uuid, bigint, int, int, int, int), public._cine_wall_ok(public.cine_rooms, text, int),
  public._cine_rect_door(uuid, int, int, int, int, text, public.cine_rooms), public._cine_corridor_door(uuid, bigint, public.cine_rooms),
  public._cine_passage(public.cine_rooms, int, int), public._cine_slot(public.cine_rooms, int, int),
  public._cine_machine_max(public.cine_rooms), public._cine_fit_machines(bigint)
  from public, anon, authenticated;
revoke execute on function public.cine_build_corridor(jsonb, text) from public, anon, authenticated;
grant execute on function public.cine_build_corridor(jsonb, text) to authenticated;
