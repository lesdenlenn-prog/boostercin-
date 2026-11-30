// TESTS K1 du Cinéma : couloirs libres, nouvelles tailles, passages, mur de l'écran. Tout dans UNE transaction annulée
// (joueur de test fictif, rien ne reste). Nécessite `pg`. Aucun secret affiché.
// usage : node supabase/tests/cinema_corridors.mjs .env <migration.sql | ->   (« - » : migration déjà appliquée)
import fs from 'node:fs';
import pg from 'pg';
const env = Object.fromEntries(fs.readFileSync(process.argv[2], 'utf8').split(/\r?\n/)
  .filter(l => /^[A-Z_]+=/.test(l)).map(l => { const i = l.indexOf('='); return [l.slice(0, i), l.slice(i + 1).trim().replace(/^["']|["']$/g, '')]; }));
const mask = s => String(s).split(env.SUPABASE_DB_URL).join('[DB_URL]');
const c = new pg.Client({ connectionString: env.SUPABASE_DB_URL, ssl: { rejectUnauthorized: false } });
let ok = 0, ko = 0;
const check = (name, cond, info = '') => { cond ? ok++ : ko++; console.log((cond ? 'OK  ' : 'RATÉ') + ' ' + name + (cond ? '' : '  → ' + info)); };
const UID = '11111111-2222-4333-8444-' + Date.now().toString(16).padStart(12, '0').slice(-12);
const sql = (q, a) => c.query(q, a);
async function as(fn, args = []) {
  await sql('savepoint sp');
  try {
    await sql(`select set_config('request.jwt.claims', $1, true)`, [JSON.stringify({ sub: UID, role: 'authenticated' })]);
    await sql('set local role authenticated');
    const r = await sql(`select public.${fn}(${args.map((_, i) => '$' + (i + 1)).join(',')}) as j`, args);
    await sql('reset role'); await sql('release savepoint sp');
    return r.rows[0].j;
  } catch (e) { await sql('rollback to savepoint sp'); await sql('reset role'); return { error: e.message }; }
}
const room = (st, id) => st.rooms.find(r => r.id === id);
const ofType = (st, t) => st.rooms.filter(r => r.type === t);
const J = x => JSON.stringify(x);
try {
  await c.connect(); await sql('begin');
  if (process.argv[3] !== '-') {
    const before = (await sql(`select p.username, p.tickets, (select count(*) from public.cine_rooms r where r.user_id = p.id)::int pieces
                                 from public.profiles p order by p.username`)).rows;
    await sql(fs.readFileSync(process.argv[3], 'utf8'));
    const after = (await sql(`select p.username, p.tickets from public.profiles p order by p.username`)).rows;
    before.forEach((b, i) => console.log(`remboursement : ${b.username} (${b.pieces} pièces) ${b.tickets} → ${after[i].tickets} billets (+${after[i].tickets - b.tickets})`));
    if (process.argv[3].includes('20261127120000'))       // la migration K1 remet les cinémas à la base
      check('0. cinémas existants remis à zéro', (await sql(`select count(*)::int n from public.cine_states`)).rows[0].n === 0);
  }
  // 00. PostgREST charge pg_safeupdate : tout DELETE / UPDATE sans WHERE échoue depuis le jeu (et pas ici, en connexion
  //     directe). On vérifie donc le texte de toutes les fonctions du Cinéma.
  const fns = (await sql(`select p.proname, p.prosrc from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                           where n.nspname = 'public' and (p.proname like 'cine\\_%' or p.proname like '\\_cine\\_%')`)).rows;
  const bad = [];
  for (const f of fns) for (const stmt of f.prosrc.replace(/--[^\n]*/g, '').split(';'))
    if (/^\s*(delete\s+from|update)\s/i.test(stmt) && !/\bwhere\b/i.test(stmt)) bad.push(f.proname + ' : ' + stmt.trim().split('\n')[0]);
  check(`00. aucun DELETE / UPDATE sans WHERE dans les ${fns.length} fonctions du Cinéma (pg_safeupdate)`, !bad.length, bad.join(' | '));
  await sql(`insert into auth.users (id, aud, role, email, instance_id, created_at, updated_at)
             values ($1, 'authenticated', 'authenticated', $2, '00000000-0000-0000-0000-000000000000', now(), now())`, [UID, 'k1-' + UID.slice(-6) + '@example.invalid']);
  await sql('update public.profiles set is_admin = true, gems = 50 where id = $1', [UID]);

  // 1. base et offres
  let st = await as('cine_get_state');
  const nCells = (await sql(`select count(*)::int n from public.cine_cells where user_id = $1`, [UID])).rows[0].n;
  check('1a. base : 2 pièces, 116 cases occupées', st.rooms.length === 2 && nCells === 116, J([st.rooms.length, nCells]));
  const off = (t, s) => st.offers.find(o => o.type === t && o.size === s);
  check('1b. salles × 2 (8×10, 10×12, 12×16 à 5/case), 1re offerte', off('projection', 'S').w === 8 && off('projection', 'L').h === 16
    && st.offers.filter(o => o.type === 'projection').every(o => o.cost === 0), J(st.offers.filter(o => o.type === 'projection')));
  check('1c. arcades 7×7 / 8×8 / 9×9, 6 / 12 / 20 machines', off('arcade', 'S').w === 7 && off('arcade', 'M').max_machines === 12 && off('arcade', 'L').h === 9,
    J(st.offers.filter(o => o.type === 'arcade')));
  check('1d. réglages des couloirs ; plus d\'offre de couloir rectangulaire', !st.offers.some(o => o.type === 'corridor')
    && st.corridor.cost == 5 && st.corridor.max_cells == 40 && st.corridor.max_width == 3 && st.corridor.floors.length === 4, J(st.corridor));
  const rect = await as('cine_build_room', ['corridor', 'S', 22, 27, false]);
  check('1e. couloir rectangulaire refusé (« Pièce inconnue »)', /Pièce inconnue/.test(rect.error || ''), J(rect).slice(0, 120));
  const hall = ofType(st, 'hall')[0], box = ofType(st, 'box_office')[0];

  // 2. salle de projection offerte, au nord du couloir d'accueil (porte de 3 dans le mur du fond du hall)
  let r = await as('cine_build_room', ['projection', 'S', 12, 20, false]);
  const p = r.ok && room(r.state, r.room_id);
  check('2a. salle 8×10 au nord du hall, offerte et immédiate ; la suivante : S 600, M 900 (× 1,5)', r.ok && r.cost === 0 && p.built && p.w === 8 && p.h === 10
    && r.state.offers.find(o => o.type === 'projection' && o.size === 'S').cost === 600 && r.state.offers.find(o => o.type === 'projection' && o.size === 'M').cost === 900, J(r).slice(0, 200));
  const same = (d, e) => d && Object.keys(e).every(k => d[k] === e[k]);
  check('2b. porte : salle s at 2 len 3 / hall n at 1 len 3', p && same(p.doors[0], {side:'s', at:2, len:3, to:hall.id})
    && room(r.state, hall.id).doors.some(d => d.side === 'n' && d.at === 1 && d.len === 3 && d.to === p.id), J([p && p.doors, room(r.state, hall.id).doors]));
  r = await as('cine_admin_add_tickets', [100000]);

  // 3. mur de l'écran : ni pièce ni couloir
  r = await as('cine_build_room', ['toilets', 'S', 14, 16, false]);
  check('3a. pièce collée au mur de l\'écran seulement : refusée', r.reason === 'no_door', r.reason || r.error);
  r = await as('cine_build_corridor', [J([[15, 19], [16, 19]]), 'parquet']);
  check('3b. couloir collé au mur de l\'écran seulement : refusé', r.reason === 'no_door', r.reason || r.error);

  // 4. couloir à angle, 1 case de large, depuis le mur nord du guichet
  const path = [[22, 31], [22, 30], [22, 29], [23, 29], [24, 29]];
  r = await as('cine_build_corridor', [J(path), 'carpet']);
  const cor = r.ok && room(r.state, r.room_id);
  check('4a. couloir en L de 5 cases : 25 billets, 100 s, sol moquette', r.ok && r.cost === 25 && r.seconds === 100 && cor.floor === 'carpet'
    && cor.cells.length === 5 && !cor.built && r.state.build.room_id === cor.id, J(r).slice(0, 200));
  check('4b. porte d\'1 case dans le mur nord du guichet, notée des deux côtés', cor && room(r.state, box.id).doors.some(d => d.side === 'n' && d.at === 3 && d.len === 1 && d.to === cor.id)
    && cor.doors.some(d => d.side === 's' && d.x === 22 && d.y === 31 && d.len === 1 && d.to === box.id), J([room(r.state, box.id).doors, cor && cor.doors]));
  r = await as('cine_build_corridor', [J([[30, 20]]), 'parquet']);
  check('4c. 2e chantier refusé', r.reason === 'busy', r.reason || r.error);
  r = await as('cine_admin_finish_build');

  // 5. refus du tracé
  r = await as('cine_build_corridor', [J([[25, 29], [27, 29]]), 'parquet']);
  check('5a. cases qui ne se suivent pas', r.reason === 'bad_shape', r.reason || r.error);
  const big = []; for (let y = 25; y < 29; y++) for (let x = 25; x < 29; x++) big.push([x, y]);
  r = await as('cine_build_corridor', [J(big), 'parquet']);
  check('5b. 4 cases de large refusé', r.reason === 'too_wide', r.reason || r.error);
  const long = []; for (let x = 0; x < 41; x++) long.push([x, 0]);
  r = await as('cine_build_corridor', [J(long), 'parquet']);
  check('5c. plus de 40 cases refusé', r.reason === 'too_long', r.reason || r.error);
  r = await as('cine_build_corridor', [J([[2, 2], [3, 2]]), 'parquet']);
  check('5d. couloir isolé refusé', r.reason === 'no_door', r.reason || r.error);
  r = await as('cine_build_corridor', [J([[24, 29], [25, 29]]), 'parquet']);
  check('5e. sur une case occupée refusé', r.reason === 'overlap', r.reason || r.error);
  r = await as('cine_build_corridor', [J([[25, 29]]), 'lava']);
  check('5f. sol inconnu refusé', /Sol inconnu/.test(r.error || ''), J(r).slice(0, 100));

  // 6. arcade 7×7 à l'est du guichet : porte de 3, 1re machine hors du passage
  r = await as('cine_build_room', ['arcade', 'S', 27, 32, false]);
  const arcId = r.room_id;
  r = await as('cine_admin_finish_build');
  let a = room(r, arcId);
  check('6a. arcade : porte w at 2 len 3, max 6, 1re machine en (2,2) (la colonne 1 est un passage)',
    a && same(a.doors[0], {side:'w', at:2, len:3, to:box.id}) && a.max_machines === 6 && a.machines.length === 1 && a.machines[0].x === 2 && a.machines[0].y === 2,
    J(a).slice(0, 300));
  r = await as('cine_buy_machine', [arcId, 1, 3]);
  check('6b. machine devant la porte refusée', r.reason === 'bad_cell', r.reason || r.error);
  for (const [x, y] of [[3, 2], [4, 2], [5, 2], [2, 3], [3, 3]]) r = await as('cine_buy_machine', [arcId, x, y]);
  a = room(r.state, arcId);
  check('6c. 6 machines achetées', r.ok && a.machines.length === 6, J(r).slice(0, 150));
  r = await as('cine_buy_machine', [arcId, 4, 4]);
  check('6d. 7e machine : salle pleine', r.reason === 'full', r.reason || r.error);

  // 7. couloir qui arrive par le haut de l'arcade : la machine devant la nouvelle porte est déplacée
  const m42 = a.machines.find(m => m.x === 4 && m.y === 2);
  r = await as('cine_build_corridor', [J([[25, 29], [26, 29], [27, 29], [28, 29], [29, 29], [30, 29], [31, 29], [31, 30], [31, 31]]), 'tiles']);
  const cor2 = r.ok && room(r.state, r.room_id);
  a = r.ok && room(r.state, arcId);
  const dN = a && a.doors.find(d => d.side === 'n');
  const moved = a && a.machines.find(m => m.id === m42.id);
  check('7a. couloir raccordé au 1er couloir (sans porte) et porte nord de l\'arcade en colonne 4', r.ok && dN && dN.at === 4 && dN.len === 1 && dN.to === cor2.id, J(r).slice(0, 250));
  check('7b. la machine qui était devant la porte a été déplacée sur un emplacement libre', moved && !(moved.x === 4 && moved.y === 2)
    && a.machines.length === 6 && new Set(a.machines.map(m => m.x + ',' + m.y)).size === 6, J(a && a.machines));
  r = await as('cine_admin_finish_build');

  // 8. pièce rectangulaire collée à un couloir
  r = await as('cine_build_room', ['snacks', 'S', 22, 25, false]);
  const sn = r.ok && room(r.state, r.room_id), c1 = r.ok && room(r.state, cor.id);
  check('8a. boutique au nord du couloir : porte s, 2 cases ; porte notée sur le couloir', r.ok && sn.doors[0].side === 's' && sn.doors[0].len === 2 && sn.doors[0].to === cor.id
    && c1.doors.some(d => d.side === 'n' && d.x === 23 && d.y === 29 && d.len === 2 && d.to === sn.id), J([sn && sn.doors, c1 && c1.doors]));
  r = await as('cine_admin_finish_build');

  // 8b. guichet et fin en gemmes (prix monté, gemmes insuffisantes, puis payé)
  r = await as('cine_upgrade_box_office');
  check('8b. guichet niveau 1 lancé : 300 billets, 2 gemmes', r.ok && r.cost === 300 && r.state.build.kind === 'box_office' && r.state.build.gem_price === 2, J(r).slice(0, 160));
  await sql('update public.profiles set gems = 1 where id = $1', [UID]);
  r = await as('cine_finish_with_gems', [1]);
  check('8c. prix des gemmes monté : refus', r.reason === 'price_changed', r.reason || r.error);
  r = await as('cine_finish_with_gems', [2]);
  check('8d. gemmes insuffisantes : refus', r.reason === 'insufficient_gems', r.reason || r.error);
  await sql('update public.profiles set gems = 5 where id = $1', [UID]);
  r = await as('cine_finish_with_gems', [2]);
  check('8e. payé 2 gemmes : guichet niveau 1 (+10 %)', r.ok && r.cost_gems === 2 && r.state.box_office.level === 1, J(r).slice(0, 160));

  // 8f. film rare dans la salle, refus dans une arcade, revenu × rareté × bonus
  const film = (await sql(`select id from public.films order by id limit 1`)).rows[0].id;
  await sql(`insert into public.collection (user_id, film_id, rarity, rank) values ($1, $2, 'rare', 100)`, [UID, film]);
  r = await as('cine_set_film', [p.id, film]);
  const ps = r.ok && room(r.state, p.id);
  check('8f. film rare : revenu de la salle = 20 × 1,6 × (1 + bonus)', r.ok && Math.abs(ps.income - 20 * 1.6 * (1 + r.state.bonus_pct / 100)) < .01, J([ps && ps.income, r.state && r.state.bonus_pct]));
  r = await as('cine_set_film', [arcId, film]);
  check('8g. film dans une arcade refusé', /projection/.test(r.error || ''), J(r).slice(0, 100));

  // 8h. caisse : 20 h écoulées → 12 h produites, puis récolte
  await sql(`update public.cine_states set accrue_from = now() - interval '20 hours', last_collect_at = now() - interval '20 hours', banked = 0 where user_id = $1`, [UID]);
  st = await as('cine_get_state');
  const expect = Math.floor(12 * st.rate);
  check('8h. plafond : 12 h de revenu', Math.abs(st.pending - expect) <= 1, J([st.pending, st.rate]));
  r = await as('cine_collect');
  check('8i. récolte : caisse vide, billets crédités', r.ok && r.collected === st.pending && r.state.pending === 0, J(r).slice(0, 120));

  // 8j. sécurité : jeton sans utilisateur, visiteur anonyme, fonction interne
  await sql('savepoint sec');
  await sql(`select set_config('request.jwt.claims', '{"role":"authenticated"}', true)`); await sql('set local role authenticated');
  r = await sql(`select public.cine_get_state()`).catch(e => ({ error: e.message }));
  check('8j. jeton sans utilisateur : « Connexion requise »', /Connexion/.test(r.error || ''), J(r).slice(0, 100));
  await sql('rollback to savepoint sec'); await sql('reset role'); await sql('set local role anon');
  r = await sql(`select public.cine_build_corridor('[[0,0]]', 'parquet')`).catch(e => ({ error: e.message }));
  check('8k. visiteur anonyme : exécution interdite', /permission denied/.test(r.error || ''), J(r).slice(0, 100));
  await sql('rollback to savepoint sec'); await sql('reset role'); await sql('set local role authenticated');
  r = await sql(`select public._cine_fit_machines(1)`).catch(e => ({ error: e.message }));
  check('8l. fonction interne interdite aux joueurs', /permission denied/.test(r.error || ''), J(r).slice(0, 100));
  await sql('rollback to savepoint sec'); await sql('reset role');

  // 9. lecture des cases (RLS) et écriture interdite
  await sql('savepoint rls');
  await sql(`select set_config('request.jwt.claims', $1, true)`, [J({ sub: '00000000-0000-4000-8000-000000000000', role: 'authenticated' })]);
  await sql('set local role authenticated');
  const seen = (await sql(`select count(*)::int n from public.cine_cells`)).rows[0].n;
  const w = await sql(`delete from public.cine_cells`).then(() => ({}), e => ({ error: e.message }));
  await sql('rollback to savepoint rls'); await sql('reset role');
  check('9. cases : un autre joueur ne voit rien, écriture directe interdite', seen === 0 && /permission denied/.test(w.error || ''), J([seen, w]));

  // 10. remise à la base (admin) : cases nettoyées
  r = await as('cine_admin_reset');
  const n2 = (await sql(`select count(*)::int n from public.cine_cells where user_id = $1`, [UID])).rows[0].n;
  check('10. remise à la base : 2 pièces, 116 cases', r.rooms.length === 2 && n2 === 116, J([r.rooms && r.rooms.length, n2]));
} catch (e) { ko++; console.log('ERREUR :', mask(e.message)); }
finally { await c.query('rollback').catch(() => {}); await c.end(); console.log(`\n${ok} réussis, ${ko} ratés — transaction annulée, rien n'a été écrit.`); }
