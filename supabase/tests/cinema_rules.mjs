// RÈGLES DE POSE : compare celles du client (cpBuildOcc, wallOk, cineDoor, cineCheck, extraites d'index.html) à
// cine_build_room, sur des placements tirés au hasard (3 sur 4 collés au bâtiment), autour d'un cinéma qui contient des
// couloirs libres (en L, 1 à 3 cases de large) et des salles de projection (mur de l'écran). Transaction annulée : rien ne
// reste. Nécessite `pg`.   usage : node supabase/tests/cinema_rules.mjs .env index.html [essais]
import fs from 'node:fs';
import pg from 'pg';
const env = Object.fromEntries(fs.readFileSync(process.argv[2], 'utf8').split(/\r?\n/)
  .filter(l => /^[A-Z_]+=/.test(l)).map(l => { const i = l.indexOf('='); return [l.slice(0, i), l.slice(i + 1).trim().replace(/^["']|["']$/g, '')]; }));
const html = fs.readFileSync(process.argv[3], 'utf8').replace(/\r\n/g, '\n');
const N = +(process.argv[4] || 600);
const part = (a, b) => { const i = html.indexOf(a), j = html.indexOf(b, i); if (i < 0 || j < 0) throw new Error('introuvable : ' + a); return html.slice(i, j); };
const occ = part('let cpOcc = new Map();', '\n\n') .split('\nconst cellOwner')[0] + '\nconst cellOwner = (x, y) => cpOcc.get(x + \',\' + y);';
const rules = part('// Position de porte permise sur le mur', '// Cases libres collées');
const client = new Function(`let cpRooms = [], cpGrid; ${occ.replace('cpBuildOcc();', '')}\n${rules}
  return (rooms, grid, n) => { cpRooms = rooms; cpGrid = grid; cpBuildOcc(); return cineCheck(n); };`)();

const c = new pg.Client({ connectionString: env.SUPABASE_DB_URL, ssl: { rejectUnauthorized: false } });
const UID = '11111111-2222-4333-8444-' + Date.now().toString(16).padStart(12, '0').slice(-12);
const as = async (fn, args = []) => {
  await c.query(`select set_config('request.jwt.claims', $1, true)`, [JSON.stringify({ sub: UID, role: 'authenticated' })]);
  await c.query('set local role authenticated');
  const r = await c.query(`select public.${fn}(${args.map((_, i) => '$' + (i + 1)).join(',')}) as j`, args);
  await c.query('reset role');
  return r.rows[0].j;
};
let seed = 12345; const rnd = () => (seed = (seed * 1103515245 + 12345) % 2147483648) / 2147483648;
let ok = 0, ko = 0, valid = 0;
try {
  await c.connect(); await c.query('begin');
  await c.query(`insert into auth.users (id, aud, role, email, instance_id, created_at, updated_at)
                 values ($1, 'authenticated', 'authenticated', $2, '00000000-0000-0000-0000-000000000000', now(), now())`, [UID, 'rules-' + UID.slice(-6) + '@example.invalid']);
  await c.query('update public.profiles set is_admin = true, tickets = 10000000 where id = $1', [UID]);
  await as('cine_get_state');
  const build = async (fn, args) => { const j = await as(fn, args); if (!j.ok) throw new Error('préparation ' + fn + ' : ' + j.message); await as('cine_admin_finish_build'); };
  await build('cine_build_room', ['projection', 'S', 12, 20, false]);                                   // salle au nord du hall
  await build('cine_build_corridor', [JSON.stringify([[22, 31], [22, 30], [22, 29], [23, 29], [24, 29]]), 'carpet']);   // L de 1 case
  const wide = []; for (let x = 27; x < 30; x++) for (let y = 30; y < 38; y++) wide.push([x, y]);
  await build('cine_build_corridor', [JSON.stringify(wide), 'tiles']);                                 // 3 cases de large à l'est du guichet
  const two = []; for (let x = 25; x < 32; x++) for (let y = 28; y < 30; y++) two.push([x, y]);
  await build('cine_build_corridor', [JSON.stringify(two), 'marble']);                                 // 2 cases de large, raccordé
  await build('cine_build_room', ['arcade', 'S', 30, 30, false]);
  await build('cine_build_corridor', [JSON.stringify([[32, 29], [33, 29], [34, 29]]), 'parquet']);     // 2e porte de l'arcade, par le haut
  const st = await as('cine_get_state');
  const rooms = st.rooms.map(r => ({ id: r.id, type: r.type, x: r.x, y: r.y, w: r.w, h: r.h, built: r.built, cells: r.cells || null }));
  const types = st.offers.filter(o => o.type !== 'corridor');
  for (let i = 0; i < N; i++) {
    const o = types[Math.floor(rnd() * types.length)], rot = rnd() < .5;
    const w = rot ? o.h : o.w, h = rot ? o.w : o.h;
    let x = Math.floor(rnd() * 36), y = 4 + Math.floor(rnd() * 34);
    if (i % 4) {
      const R = rooms[Math.floor(rnd() * rooms.length)], side = Math.floor(rnd() * 4);
      if (side === 0) { x = R.x + R.w; y = R.y - h + 1 + Math.floor(rnd() * (R.h + h - 1)); }
      if (side === 1) { x = R.x - w;   y = R.y - h + 1 + Math.floor(rnd() * (R.h + h - 1)); }
      if (side === 2) { y = R.y + R.h; x = R.x - w + 1 + Math.floor(rnd() * (R.w + w - 1)); }
      if (side === 3) { y = R.y - h;   x = R.x - w + 1 + Math.floor(rnd() * (R.w + w - 1)); }
    }
    const cl = client(rooms, { cols: +st.grid.cols, rows: +st.grid.rows }, { x, y, w, h, type: o.type });
    await c.query('savepoint t');
    const j = await as('cine_build_room', [o.type, o.size, x, y, rot]);
    await c.query('rollback to savepoint t');
    let same = cl.ok === j.ok && (j.ok || cl.reason === j.reason);
    if (same && j.ok) {
      valid++;
      const d = j.state.rooms.find(r => r.id === j.room_id).doors[0];
      same = d.side === cl.door.side && d.at === cl.door.at && d.len === cl.door.len;
    }
    same ? ok++ : ko++;
    if (!same && ko <= 5) console.log('ÉCART', o.type, o.size, x, y, rot, 'client', JSON.stringify(cl), 'serveur', j.ok ? JSON.stringify(j.state.rooms.find(r => r.id === j.room_id).doors) : j.reason);
  }
  // --- couloirs libres : corridorCheck (client) contre cine_build_corridor (serveur), sur des marches aléatoires
  const cor = part('// Porte entre un couloir (ensemble de cases', '// Carré de largeur w');
  const cclient = new Function(`let cpRooms = [], cpGrid; ${occ.replace('cpBuildOcc();', '')}\nconst cellTaken = (x, y) => cpOcc.has(x + ',' + y);\n${cor}
    return (rooms, grid, cells, lim) => { cpRooms = rooms; cpGrid = grid; cpBuildOcc(); return corridorCheck(cells, lim); };`)();
  const lim = st.corridor;
  let cok = 0, cvalid = 0;
  for (let i = 0; i < Math.round(N / 2); i++) {
    const w = 1 + Math.floor(rnd() * 3), steps = 1 + Math.floor(rnd() * (i % 5 ? 14 : 30));
    // départ : une case libre collée au bâtiment (5 fois sur 6) ou n'importe où ; marche qui préfère les cases libres
    const taken = new Set(); for (const r of rooms) { if (r.cells) r.cells.forEach(([a, b]) => taken.add(a + ',' + b)); else for (let b = r.y; b < r.y + r.h; b++) for (let a = r.x; a < r.x + r.w; a++) taken.add(a + ',' + b); }
    const spots = []; for (const k of taken) { const [a, b] = k.split(',').map(Number); for (const [dx, dy] of [[1, 0], [-1, 0], [0, 1], [0, -1]]) if (!taken.has((a + dx) + ',' + (b + dy))) spots.push([a + dx, b + dy]); }
    let [x, y] = i % 6 ? spots[Math.floor(rnd() * spots.length)] : [Math.floor(rnd() * 38), Math.floor(rnd() * 38)];
    const free = (px, py) => { for (let b = 0; b < w; b++) for (let a = 0; a < w; a++) if (taken.has((px + a) + ',' + (py + b))) return false; return true; };
    const m = new Map(), add = (px, py) => { for (let b = 0; b < w; b++) for (let a = 0; a < w; a++) m.set((px + a) + ',' + (py + b), [px + a, py + b]); };
    if (i % 3 && !free(x, y)) for (const [ox, oy] of [[-1, 0], [0, -1], [-1, -1], [-2, 0], [0, -2], [-2, -2], [-1, -2], [-2, -1]]) if (free(x + ox, y + oy)) { x += ox; y += oy; break; }
    add(x, y);
    for (let s = 0; s < steps; s++) {
      const dirs = [[1, 0], [-1, 0], [0, 1], [0, -1]].sort(() => rnd() - .5), d = (i % 3 ? dirs.find(([dx, dy]) => free(x + dx, y + dy)) : null) || dirs[0];
      x += d[0]; y += d[1]; add(x, y);
    }
    const cells = [...m.values()];
    const cl = cclient(rooms, { cols: +st.grid.cols, rows: +st.grid.rows }, cells, lim);
    await c.query('savepoint u');
    const j = await as('cine_build_corridor', [JSON.stringify(cells), 'parquet']);
    let same = !j.error && cl.ok === j.ok && (j.ok || cl.reason === j.reason || (j.reason === 'insufficient_tickets'));
    if (same && j.ok) {
      cvalid++;
      const sdoors = j.state.rooms.flatMap(r => (r.doors || []).filter(d => d.to === j.room_id && d.at !== undefined).map(d => r.id + d.side + d.at + ':' + d.len)).sort().join(' ');
      const cdoors = cl.doors.map(d => d.room.id + d.side + d.at + ':' + d.len).sort().join(' ');
      same = sdoors === cdoors;
      if (!same && ko <= 5) console.log('ÉCART portes', cells.length, 'client', cdoors, 'serveur', sdoors);
    } else if (!same && ko <= 5) console.log('ÉCART couloir', cells.length, 'cases, client', cl.reason || 'ok', 'serveur', j.reason || (j.ok ? 'ok' : j.error));
    await c.query('rollback to savepoint u');
    same ? (ok++, cok++) : ko++;
  }
  console.log(`couloirs : ${cok} identiques (dont ${cvalid} valides, portes comparées)`);

  // --- emplacements de machines : arcPassage / arcSlot (client) contre cine_buy_machine (serveur), case par case,
  //     sur une arcade qui a des portes (couloirs à l'ouest et au nord)
  const slot = new Function(`${part('// Passage devant une porte et emplacement de machine', 'const arcMax')}; return arcSlot;`)();
  const ar = (await as('cine_get_state')).rooms.find(r => r.type === 'arcade');
  let sok = 0, slots = 0;
  for (let y = 0; y < ar.h; y++) for (let x = 0; x < ar.w; x++) {
    const taken = ar.machines.some(m => m.x === x && m.y === y), want = slot(ar, x, y) ? (taken ? 'cell_taken' : 'ok') : 'bad_cell';
    await c.query('savepoint m');
    const j = await as('cine_buy_machine', [ar.id, x, y]);
    await c.query('rollback to savepoint m');
    const got = j.ok ? 'ok' : j.reason;
    if (want === 'ok') slots++;
    got === want ? (ok++, sok++) : (ko++, console.log('ÉCART emplacement', x, y, 'client', want, 'serveur', got));
  }
  console.log(`emplacements de l'arcade : ${sok} / ${ar.w * ar.h} cases identiques (${slots} libres, portes : ${ar.doors.map(d => d.side + d.at + ':' + d.len).join(' ')})`);
} catch (e) { ko++; console.log('ERREUR :', String(e.message).split(env.SUPABASE_DB_URL).join('[DB_URL]')); }
finally { await c.query('rollback').catch(() => {}); await c.end(); console.log(`${ok} identiques (dont ${valid} places valides, porte comparée), ${ko} écarts — transaction annulée.`); }
