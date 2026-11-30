// TEST DE BOUT EN BOUT du Cinéma, par la même voie que le jeu (API PostgREST, où pg_safeupdate est actif) : joueur de
// test créé par l'API admin (SUPABASE_SECRET_KEY), connecté par mot de passe, appels RPC ; TOUJOURS supprimé à la fin.
// usage : node supabase/tests/cinema_e2e.mjs .env [full | repro]. Nécessite `pg`. Aucun secret affiché.
import fs from 'node:fs';
import pg from 'pg';
const env = Object.fromEntries(fs.readFileSync(process.argv[2], 'utf8').split(/\r?\n/)
  .filter(l => /^[A-Z_]+=/.test(l)).map(l => { const i = l.indexOf('='); return [l.slice(0, i), l.slice(i + 1).trim().replace(/^["']|["']$/g, '')]; }));
const URL = env.SUPABASE_URL, SEC = env.SUPABASE_SECRET_KEY, PUB = env.SUPABASE_PUBLISHABLE_KEY;
const mask = s => String(s).split(SEC).join('[SECRET]').split(env.SUPABASE_DB_URL).join('[DB]');
const email = `e2e-${Date.now()}@example.invalid`, password = 'T' + Math.random().toString(36).slice(2) + 'x9!';
let uid = null, token = null;
const admin = (path, opts = {}) => fetch(URL + '/auth/v1/admin' + path, { ...opts, headers: { apikey: SEC, Authorization: 'Bearer ' + SEC, 'Content-Type': 'application/json' } });
const rpc = async (fn, body = {}) => {
  const r = await fetch(`${URL}/rest/v1/rpc/${fn}`, { method: 'POST', headers: { apikey: PUB, Authorization: 'Bearer ' + token, 'Content-Type': 'application/json' }, body: JSON.stringify(body) });
  const t = await r.text(); let j; try { j = JSON.parse(t); } catch { j = t; }
  return { status: r.status, j };
};
const db = new pg.Client({ connectionString: env.SUPABASE_DB_URL, ssl: { rejectUnauthorized: false } });
const scenario = process.argv[3] || 'full';   // « repro » : seulement le couloir du bug K4
try {
  let r = await admin('/users', { method: 'POST', body: JSON.stringify({ email, password, email_confirm: true }) });
  const u = await r.json(); uid = u.id || (u.user && u.user.id);
  if (!uid) throw new Error('création du joueur de test : ' + r.status + ' ' + JSON.stringify(u).slice(0, 200));
  r = await fetch(URL + '/auth/v1/token?grant_type=password', { method: 'POST', headers: { apikey: PUB, 'Content-Type': 'application/json' }, body: JSON.stringify({ email, password }) });
  const s = await r.json(); token = s.access_token;
  if (!token) throw new Error('connexion du joueur de test : ' + r.status + ' ' + JSON.stringify(s).slice(0, 200));
  await db.connect();
  let st = await rpc('cine_get_state');
  console.log('cine_get_state :', st.status, st.j && st.j.rooms ? st.j.rooms.length + ' pièces' : JSON.stringify(st.j).slice(0, 200));
  await db.query('update public.profiles set tickets = 100000 where id = $1', [uid]);
  const tests = scenario === 'repro'
    ? [['couloir droit parquet', [[22, 31], [22, 30], [22, 29]], 'parquet']]
    : [['couloir droit (parquet)', [[22, 31], [22, 30], [22, 29], [22, 28]], 'parquet'],
       ['couloir en angle (moquette)', [[21, 31], [21, 30], [20, 30], [19, 30], [19, 29]], 'carpet'],
       ['couloir 2 de large (carrelage)', [[23, 31], [24, 31], [23, 30], [24, 30], [23, 29], [24, 29]], 'tiles'],
       ['couloir en angle 3 de large (marbre)', [[27, 33], [28, 33], [29, 33], [27, 34], [28, 34], [29, 34], [27, 35], [28, 35], [29, 35], [30, 33], [30, 34], [30, 35]], 'marble']];
  for (const [name, cells, floor] of tests) {
    const b = await rpc('cine_build_corridor', { p_cells: cells, p_floor: floor });
    const ok = b.status === 200 && b.j && b.j.ok;
    console.log((ok ? 'OK  ' : 'RATÉ') + ` ${name} : HTTP ${b.status}`, ok ? `${b.j.cost} billets, ${b.j.seconds} s` : JSON.stringify(b.j).slice(0, 400));
    if (ok) await db.query(`update public.cine_states set build_ends_at = now() where user_id = $1`, [uid]);
  }
  if (scenario !== 'repro') {
    // les autres actions du Cinéma, par la même voie que le jeu
    const step = async (name, fn, body, test) => { const b = await rpc(fn, body); const ok = b.status === 200 && test(b.j);
      console.log((ok ? 'OK  ' : 'RATÉ') + ` ${name} : HTTP ${b.status}`, ok ? '' : JSON.stringify(b.j).slice(0, 300)); return b.j; };
    let j = await step('salle de projection (offerte)', 'cine_build_room', { p_type: 'projection', p_size: 'S', p_x: 5, p_y: 30, p_rotated: false }, x => x.ok);
    const salle = j.room_id;
    const film = (await db.query('select id from public.films order by id limit 1')).rows[0].id;
    await db.query(`insert into public.collection (user_id, film_id, rarity, rank) values ($1, $2, 'rare', 100)`, [uid, film]);
    await step('choisir le film', 'cine_set_film', { p_room: salle, p_film: film }, x => x.ok);
    j = await step('arcade', 'cine_build_room', { p_type: 'arcade', p_size: 'S', p_x: 31, p_y: 32, p_rotated: false }, x => x.ok);
    const arcade = j.room_id;
    await db.query('update public.profiles set gems = 50 where id = $1', [uid]);
    j = await step('finir en gemmes', 'cine_finish_with_gems', { p_max_gems: 50 }, x => x.ok);
    j = await step('acheter une machine', 'cine_buy_machine', { p_room: arcade, p_x: 3, p_y: 4 }, x => x.ok);
    await step('déplacer une machine', 'cine_move_machine', { p_machine: j.machine_id, p_x: 4, p_y: 4 }, x => x.ok);
    await step('améliorer le guichet', 'cine_upgrade_box_office', {}, x => x.ok);
    await db.query('update public.cine_states set build_ends_at = now() where user_id = $1', [uid]);
    await step('récolter la caisse', 'cine_collect', {}, x => x.ok);
    await step('refus en français (place prise)', 'cine_build_room', { p_type: 'toilets', p_size: 'S', p_x: 13, p_y: 30, p_rotated: false }, x => x.ok === false && x.reason === 'overlap' && /déjà prise/.test(x.message));
    st = await rpc('cine_get_state');
    const cors = st.j.rooms.filter(r => r.type === 'corridor');
    console.log('couloirs construits :', cors.map(r => `${r.floor} ${r.cells.length} cases ${r.built ? 'ouvert' : 'chantier'}`).join(' | '));
  }
} catch (e) { console.log('ERREUR :', mask(e.message)); }
finally {
  if (uid) { const d = await admin('/users/' + uid, { method: 'DELETE' }); console.log('joueur de test supprimé :', d.status); }
  await db.end().catch(() => {});
}
