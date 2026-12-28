// Game rules shared with the browser game (generated from index.html).
// ===== FROSK ENGINE =====
const RANKS = ['JK', 'A', '2', '3', '4', '5', '6', '7', '8', '9', '10', 'J', 'Q', 'K'];
const SUITS = ['♠', '♥', '♦', '♣'];
// [three-of-a-kinds, four-of-a-kinds] per round
const GOALS = [[1,0],[2,0],[0,1],[1,1],[0,2],[3,0],[2,1],[1,2],[0,3],[3,1],[2,2],[2,3]];
const DEAL  = [7,7,8,8,9,10,11,11,11,11,12,12];
const START_DECKS = 4, MAX_DECKS = 6, JOKERS_PER_DECK = 3;
const START_CHIPS = 12, WIN_BONUS = 50, CHIP_VALUE = 50, TURN_CAP = 600;

function val(c) { return c.r === 0 ? 50 : c.r === 1 ? 20 : c.r <= 7 ? 5 : 10; }
function sum(cs) { return cs.reduce((a, c) => a + val(c), 0); }
function minCards(round) { const [t, q] = GOALS[round]; return 3 * t + 4 * q; }
// Seeded random numbers (mulberry32), so the server can replay a game from its seed and its move log.
function rnd(G) {
  if (G.rs === undefined) return Math.random();
  let t = (G.rs = (G.rs + 0x6D2B79F5) >>> 0);
  t = Math.imul(t ^ (t >>> 15), t | 1); t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
  return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
}
function shuffle(a, G) {
  for (let i = a.length - 1; i > 0; i--) { const j = Math.floor(rnd(G) * (i + 1)); [a[i], a[j]] = [a[j], a[i]]; }
  return a;
}
// Every successful move is recorded: [code, seat, ...args]
function rec(G, a) { if (G.acts) G.acts.push(a); }
function newDeck(G) {
  const d = [];
  for (let s = 0; s < 4; s++) for (let r = 1; r <= 13; r++) d.push({ id: G.nid++, r, s });
  for (let k = 0; k < JOKERS_PER_DECK; k++) d.push({ id: G.nid++, r: 0, s: -1 });
  return d;
}
const ok = () => ({ ok: true });
const err = e => ({ ok: false, err: e });
const nx = (G, i) => (i + 1) % G.players.length;
function log(G, k, a) { G.log.push([k, a || {}]); if (G.log.length > 60) G.log.shift(); }
const cc = c => ({ r: c.r, s: c.s });

function newGame(players, seed) {
  const G = {
    players: players.map(p => ({ name: p.name, ai: !!p.ai, net: !!p.net, cid: p.cid || null, uid: p.uid || null, chips: START_CHIPS, score: 0, hand: [], melds: [], extras: [], down: false, won: 0, hist: [], boughtChip: 0, st: { on: 0, off: 0, mim: 0 } })),
    round: 0, dealer: 0, cur: 0, phase: 'draw',
    stock: [], discard: [], decks: 0, nid: 1, log: [], turns: 0, result: null,
    rs: (seed >>> 0) || ((Math.random() * 4294967295) >>> 0), seed: seed || null, acts: []
  };
  G.dealer = Math.floor(rnd(G) * players.length);
  startRound(G);
  return G;
}

function startRound(G) {
  for (const p of G.players) { p.hand = []; p.melds = []; p.extras = []; p.down = false; }
  G.stock = []; for (let i = 0; i < START_DECKS; i++) G.stock.push(...newDeck(G));
  shuffle(G.stock, G); G.decks = START_DECKS; G.discard = []; G.turns = 0; G.result = null; resetTurn(G);
  const n = DEAL[G.round], d = G.players[G.dealer];
  log(G, 'roundStart', { r: G.round + 1, p: G.dealer });
  // The cut: every joker exposed goes to the dealer
  let j = 0;
  while (G.stock[G.stock.length - 1].r === 0 && d.hand.length < n) { d.hand.push(G.stock.pop()); j++; }
  if (j) log(G, 'cutJoker', { p: G.dealer, n: j });
  let i = nx(G, G.dealer);
  while (G.players.some(p => p.hand.length < n)) {
    const p = G.players[i]; if (p.hand.length < n) p.hand.push(G.stock.pop()); i = nx(G, i);
  }
  G.discard.push(G.stock.pop());
  G.cur = nx(G, G.dealer); G.phase = 'draw';
}

function drawOne(G) {
  if (!G.stock.length) {
    if (G.decks < MAX_DECKS) { G.stock = shuffle(newDeck(G), G); G.decks++; log(G, 'deckAdded', { n: G.decks }); }
    else if (G.discard.length > 1) { const top = G.discard.pop(); G.stock = shuffle(G.discard, G); G.discard = [top]; log(G, 'reshuffle'); }
    else return null;
  }
  return G.stock.pop();
}
function drawN(G, p, k) { const ids = []; for (let i = 0; i < k; i++) { const c = drawOne(G); if (!c) break; G.players[p].hand.push(c); ids.push(c.id); } return ids; }
// Per-turn state: one purchase per turn; once someone buys out of turn before the player in turn draws,
// the face-up card is gone for that turn; 'fresh' remembers the cards each player just got.
function resetTurn(G) { G.bought = false; G.drewPile = false; G.upLocked = false; G.fresh = {}; }
function buyAvailable(G) { return !G.bought && !G.upLocked && G.discard.length > 0 && (G.phase === 'draw' || (G.phase === 'play' && G.drewPile)); }
const canAct = (G, p, ph) => G.cur === p && G.phase === ph;
const faceUp = G => G.discard[G.discard.length - 1] || null;

function takeFaceUp(G, p) {
  if (!canAct(G, p, 'draw') || !G.discard.length) return err('notNow');
  if (G.players[p].down) return err('deckOnly');
  if (G.upLocked) return err('upGone');
  const c = G.discard.pop(); G.players[p].hand.push(c); G.phase = 'play'; G.fresh[p] = [c.id];
  log(G, 'tookUp', { p, c: cc(c) }); rec(G, ['u', p]); return ok();
}
function buyOnTurn(G, p) {
  const P = G.players[p];
  if (!canAct(G, p, 'draw') || !G.discard.length) return err('notNow');
  if (P.down) return err('deckOnly');
  if (G.upLocked) return err('upGone');
  if (G.bought) return err('oneBuy');
  if (P.chips < 1) return err('noChips');
  const c = G.discard.pop(); P.chips--; P.hand.push(c); G.fresh[p] = [c.id, ...drawN(G, p, 4)]; G.phase = 'play'; G.bought = true;
  P.st.on++; log(G, 'boughtTurn', { p, c: cc(c) }); rec(G, ['bt', p]); return ok();
}
// Out-of-turn buying is open from the moment the current player draws from the pile until they discard.
// Players who may buy out of turn, in turn order after the current player
function buyOrder(G) { const o = []; for (let i = nx(G, G.cur); i !== G.cur; i = nx(G, i)) o.push(i); return o; }
function buyOffTurn(G, b) {
  const P = G.players[b];
  if (b === G.cur || !buyAvailable(G)) return err('notNow');
  if (P.down) return err('deckOnly');
  if (P.chips < 1) return err('noChips');
  const c = G.discard.pop(); P.chips--; P.hand.push(c); G.fresh[b] = [c.id, ...drawN(G, b, 3)]; G.bought = true;
  if (G.phase === 'draw') G.upLocked = true;
  P.st.off++; log(G, 'boughtOff', { p: b, c: cc(c) }); rec(G, ['bo', b]); return ok();
}
function drawPile(G, p) {
  if (!canAct(G, p, 'draw')) return err('notNow');
  const c = drawOne(G);
  rec(G, ['p', p]);
  if (!c) { endRound(G, -1); return ok(); }
  G.players[p].hand.push(c); G.phase = 'play'; G.drewPile = true; G.fresh[p] = [c.id];
  log(G, 'drewPile', { p }); return ok();
}

function setInfo(cards) {
  const nat = cards.filter(c => c.r);
  if (nat.length < 2) return null;
  const r = nat[0].r;
  if (nat.some(c => c.r !== r)) return null;
  return { r };
}
function layDown(G, p, groups) {
  const P = G.players[p];
  if (!canAct(G, p, 'play') || P.down) return err('notNow');
  const [T, Q] = GOALS[G.round];
  if (groups.length !== T + Q) return err('wrongCount');
  const used = new Set(), gs = [];
  for (const g of groups) {
    const cards = [];
    for (const id of g) {
      const c = P.hand.find(x => x.id === id);
      if (!c || used.has(id)) return err('badSet');
      used.add(id); cards.push(c);
    }
    const inf = setInfo(cards);
    if (!inf || cards.length < 3) return err('badSet');
    gs.push({ cards, r: inf.r });
  }
  gs.sort((a, b) => b.cards.length - a.cards.length);
  for (let i = 0; i < Q; i++) if (gs[i].cards.length < 4) return err('needFour');
  P.melds = gs.map((g, i) => ({ t: i < Q ? 4 : 3, r: g.r, cards: g.cards }));
  P.hand = P.hand.filter(c => !used.has(c.id)); P.down = true;
  P.st.mim += gs.reduce((a, g) => a + g.cards.filter(c => c.r === 0).length, 0);
  log(G, 'laidDown', { p }); rec(G, ['ld', p, groups.map(g => [...g])]);
  checkOut(G, p); return ok();
}
// Can player p put card c on meld t = {p: owner, m: index}? Returns null if yes, else error key.
function layOffError(G, p, c, t) {
  const P = G.players[p], O = G.players[t.p];
  if (!P.down) return 'mustLayDown';
  if (!O || !O.down || !O.melds[t.m]) return 'badTarget';
  const M = O.melds[t.m], own = t.p === p;
  if (c.r === 0) return own ? null : 'jokerOwn';
  if (c.r !== M.r) return 'wrongRank';
  if (!own && P.melds.some(m => m.r === c.r)) return 'useOwn';
  return null;
}
function layOff(G, p, id, t) {
  if (!canAct(G, p, 'play')) return err('notNow');
  const P = G.players[p], c = P.hand.find(x => x.id === id);
  if (!c) return err('badTarget');
  const e = layOffError(G, p, c, t); if (e) return err(e);
  P.hand = P.hand.filter(x => x !== c);
  if (t.p === p) P.melds[t.m].cards.push(c); else P.extras.push({ c, on: t.p });
  if (c.r === 0) P.st.mim++;
  log(G, 'laidOff', { p, c: cc(c), on: t.p }); rec(G, ['lo', p, id, t.p, t.m]);
  checkOut(G, p); return ok();
}
function discardCard(G, p, id) {
  if (!canAct(G, p, 'play')) return err('notNow');
  const P = G.players[p], c = P.hand.find(x => x.id === id);
  if (!c) return err('pickOne');
  P.hand = P.hand.filter(x => x !== c); G.discard.push(c); resetTurn(G);
  log(G, 'discarded', { p, c: cc(c) }); rec(G, ['d', p, id]);
  if (!P.hand.length) { endRound(G, p); return ok(); }
  G.turns++;
  if (G.turns >= TURN_CAP) { endRound(G, -1); return ok(); }
  G.cur = nx(G, G.cur); G.phase = 'draw'; return ok();
}
function checkOut(G, p) { if (!G.players[p].hand.length) endRound(G, p); }

function endRound(G, w) {
  const rows = G.players.map((P, i) => {
    const table = sum(P.melds.flatMap(m => m.cards)) + sum(P.extras.map(e => e.c));
    const hand = sum(P.hand), bonus = i === w ? WIN_BONUS : 0, pts = table - hand + bonus;
    P.score += pts; P.hist.push(pts); if (i === w) P.won++;
    return { table, hand, bonus, pts };
  });
  G.result = { w, rows, round: G.round }; resetTurn(G);
  G.phase = 'roundEnd';
  log(G, w >= 0 ? 'wonRound' : 'noWinner', { p: w });
}
function nextRound(G) {
  if (G.phase !== 'roundEnd') return;
  rec(G, ['n']);
  if (G.round >= GOALS.length - 1) { G.phase = 'gameEnd'; return; }
  G.round++; G.dealer = nx(G, G.dealer); startRound(G);
}
// One chip per player per game can be bought with Lotus (casual tables). It can be played,
// but a bought chip never counts toward the end-of-game chip bonus.
function buyChip(G, p) {
  const P = G.players[p];
  if (!P || P.ai || P.boughtChip) return err('oneChip');
  if (G.phase !== 'draw' && G.phase !== 'play') return err('notNow');
  P.chips++; P.boughtChip = 1;
  log(G, 'boughtChip', { p }); rec(G, ['c', p]); return ok();
}
const bonusChips = P => Math.max(0, P.chips - (P.boughtChip || 0));
// Final ranking: points + 50 per chip (bought chip excluded); ties go to more chips, then more rounds won
function standings(G) {
  return G.players.map((P, i) => ({ i, name: P.name, score: P.score, chips: bonusChips(P), chipPts: bonusChips(P) * CHIP_VALUE, total: P.score + bonusChips(P) * CHIP_VALUE, won: P.won }))
    .sort((a, b) => b.total - a.total || b.chips - a.chips || b.won - a.won);
}

// Replays a recorded game from its seed: used by the server to verify results.
function applyAct(G, a) {
  const k = a[0], p = a[1];
  if (k === 'u') return takeFaceUp(G, p);
  if (k === 'bt') return buyOnTurn(G, p);
  if (k === 'bo') return buyOffTurn(G, p);
  if (k === 'p') return drawPile(G, p);
  if (k === 'ld') return Array.isArray(a[2]) && a[2].every(Array.isArray) ? layDown(G, p, a[2]) : err('badAct');
  if (k === 'lo') return layOff(G, p, a[2], { p: a[3], m: a[4] });
  if (k === 'd') return discardCard(G, p, a[2]);
  if (k === 'n') { if (G.phase !== 'roundEnd') return err('notNow'); nextRound(G); return ok(); }
  if (k === 'c') return buyChip(G, p);
  return err('badAct');
}
function replay(players, seed, acts) {
  const G = newGame(players, seed);
  for (let i = 0; i < acts.length; i++) { const r = applyAct(G, acts[i]); if (!r.ok) throw new Error('move ' + i + ': ' + r.err); }
  return G;
}

// ===== AI =====
const AI = {
  counts(h) { const c = Array(14).fill(0); for (const x of h) c[x.r]++; return c; },
  deficit(h, T, Q) {
    const c = AI.counts(h), ranks = c.slice(1).sort((a, b) => b - a);
    const slots = [...Array(Q).fill(4), ...Array(T).fill(3)];
    let miss = 0; slots.forEach((s, k) => { miss += Math.max(0, s - (ranks[k] || 0)); });
    return Math.max(0, miss - c[0]);
  },
  plan(h, T, Q) {
    const c = AI.counts(h), slots = [...Array(Q).fill(4), ...Array(T).fill(3)];
    const bt = (k, J) => {
      if (k === slots.length) return [];
      const s = slots[k], rs = [];
      for (let r = 1; r <= 13; r++) if (c[r] >= 2) rs.push(r);
      rs.sort((a, b) => c[b] - c[a]);
      for (const r of rs) {
        const n = Math.min(c[r], s), j = s - n;
        if (j > J) continue;
        c[r] -= n; const rest = bt(k + 1, J - j); c[r] += n;
        if (rest) return [{ r, n, j }, ...rest];
      }
      return null;
    };
    const pl = bt(0, c[0]); if (!pl) return null;
    const pool = [...h], take = f => pool.splice(pool.findIndex(f), 1)[0].id;
    return pl.map(g => { const ids = []; for (let i = 0; i < g.n; i++) ids.push(take(x => x.r === g.r)); for (let i = 0; i < g.j; i++) ids.push(take(x => x.r === 0)); return ids; });
  },
  canPlace(G, p, c) {
    const P = G.players[p];
    if (c.r === 0) return P.down;
    return P.melds.some(m => m.r === c.r) || G.players.some((O, i) => i !== p && O.down && O.melds.some(m => m.r === c.r));
  },
  useful(G, p, c) {
    const P = G.players[p];
    if (c.r === 0) return true;
    if (P.down) return AI.canPlace(G, p, c);
    const [T, Q] = GOALS[G.round];
    return AI.deficit([...P.hand, c], T, Q) < AI.deficit(P.hand, T, Q);
  },
  reserve(G) { // chips worth keeping for the rounds that can't be won without buying
    let n = 0; for (let r = G.round + 1; r < GOALS.length; r++) n += Math.max(0, Math.ceil((minCards(r) - DEAL[r] - 1) / 4)); return n;
  },
  needMore(G, p) { const P = G.players[p]; return !P.down && P.hand.length + 1 < minCards(G.round); },
  decideDraw(G, p) {
    const P = G.players[p], c = faceUp(G); if (!c || P.down || G.upLocked) return 'pile';
    const use = AI.useful(G, p, c), spare = P.chips - AI.reserve(G);
    if (P.chips > 0 && !G.bought && !P.down && (AI.needMore(G, p) || (use && spare > 3 && Math.random() < 0.4))) return 'buy';
    return use ? 'up' : 'pile';
  },
  wantsOff(G, b) {
    const P = G.players[b], c = faceUp(G);
    if (!c || P.chips < 1 || P.down || !buyAvailable(G) || !AI.useful(G, b, c)) return false;
    if (AI.needMore(G, b)) return true;
    return P.chips - AI.reserve(G) > 4 && Math.random() < 0.3;
  },
  play(G, p) {
    const P = G.players[p], [T, Q] = GOALS[G.round];
    if (!P.down) { const pl = AI.plan(P.hand, T, Q); if (pl) layDown(G, p, pl); }
    if (!canAct(G, p, 'play')) return;
    if (P.down) {
      let moved = true;
      while (moved && canAct(G, p, 'play')) {
        moved = false;
        for (const c of [...P.hand]) {
          if (!canAct(G, p, 'play')) return;
          let t = null;
          const mi = P.melds.findIndex(m => c.r === 0 || m.r === c.r);
          if (mi >= 0) t = { p, m: mi };
          else for (let i = 0; i < G.players.length && !t; i++) {
            if (i === p || !G.players[i].down) continue;
            const mm = G.players[i].melds.findIndex(m => m.r === c.r);
            if (mm >= 0) t = { p: i, m: mm };
          }
          if (t && layOff(G, p, c.id, t).ok) moved = true;
        }
      }
    }
    if (!canAct(G, p, 'play')) return;
    discardCard(G, p, AI.pickDiscard(G, p));
  },
  pickDiscard(G, p) {
    const P = G.players[p], h = P.hand; if (h.length === 1) return h[0].id;
    const c = AI.counts(h); let best = h[0], bs = Infinity;
    for (const x of h) {
      const s = x.r === 0 ? 1e6 : P.down ? -val(x) : c[x.r] * 100 - val(x);
      if (s < bs) { bs = s; best = x; }
    }
    return best.id;
  }
};



export { replay, standings, bonusChips };
