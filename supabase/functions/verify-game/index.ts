// @ts-nocheck
// Verifies a finished Rana Marrana / Frosk game by replaying every recorded move from the
// server-issued seed, then records the results and awards Lotus (see finalize_game in SQL).
import { createClient } from 'npm:@supabase/supabase-js@2';
import { replay, standings, bonusChips } from './engine.js';

const cors = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};
const json = (body, status = 200) => new Response(JSON.stringify(body), { status, headers: { ...cors, 'Content-Type': 'application/json' } });

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors });
  try {
    const admin = createClient(Deno.env.get('SUPABASE_URL'), Deno.env.get('SUPABASE_SERVICE_ROLE_KEY'));
    const token = (req.headers.get('Authorization') || '').replace(/^Bearer\s+/i, '');
    const { data: auth } = await admin.auth.getUser(token);
    const user = auth && auth.user;
    if (!user) return json({ error: 'not_signed_in' }, 401);
    const body = await req.json();
    const gameId = body.game_id, acts = body.acts;
    if (!gameId || !Array.isArray(acts) || acts.length > 20000) return json({ error: 'bad_request' }, 400);
    const { data: g } = await admin.from('games').select('*').eq('id', gameId).maybeSingle();
    if (!g || g.host !== user.id || g.status !== 'open') return json({ error: 'bad_game' }, 400);
    const setup = (g.setup && g.setup.players) || [];
    const players = setup.map(p => ({ name: String(p.name || ''), ai: !!p.ai, uid: p.uid || null }));
    let G;
    try { G = replay(players, Number(g.seed), acts); }
    catch (e) {
      await admin.from('games').update({ status: 'rejected' }).eq('id', gameId);
      return json({ error: 'replay_failed', detail: String(e.message || e) }, 400);
    }
    if (G.phase !== 'gameEnd') return json({ error: 'not_finished' }, 400);
    // every bought chip must have been paid for with Lotus
    const chipSeats = acts.filter(a => a[0] === 'c').map(a => a[1]);
    if (chipSeats.length) {
      const { data: paid } = await admin.from('chip_buys').select('user_id').eq('game_id', gameId);
      const paidSet = new Set((paid || []).map(r => r.user_id));
      if (chipSeats.some(s => !players[s] || !players[s].uid || !paidSet.has(players[s].uid))) {
        await admin.from('games').update({ status: 'rejected' }).eq('id', gameId);
        return json({ error: 'unpaid_chip' }, 400);
      }
    }
    const S = standings(G), rankOf = {};
    S.forEach((r, k) => { rankOf[r.i] = k + 1; });
    const results = G.players.map((P, i) => ({
      seat: i, uid: players[i].uid, total: S.find(r => r.i === i).total, score: P.score, chips_left: bonusChips(P),
      won: rankOf[i] === 1, rank: rankOf[i], rounds_won: P.won, mimics_used: P.st.mim, buys_on: P.st.on, buys_off: P.st.off,
    })).filter(r => r.uid);
    const { data: awards, error } = await admin.rpc('finalize_game', { p_game: gameId, p_results: results });
    if (error) return json({ error: error.message }, 400);
    return json({ ok: true, awards: awards || {} });
  } catch (e) {
    return json({ error: String(e && e.message || e) }, 500);
  }
});
