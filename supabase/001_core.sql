-- Rana Marrana / Frosk: accounts, ponds, games, Lotus, shop, status.
-- Every table has row level security on and no policies: clients only reach data
-- through the SECURITY DEFINER functions below, which check auth.uid() themselves.

create table public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  display_name text not null check (char_length(display_name) between 2 and 20),
  ref_code text not null unique default substr(md5(random()::text || clock_timestamp()::text), 1, 8),
  referred_by uuid references public.profiles(id) on delete set null,
  settings jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);

create table public.shop_items (
  id text primary key,
  kind text not null check (kind in ('back','fx','table','stats')),
  price int not null check (price > 0)
);
insert into public.shop_items (id, kind, price) values
  ('back-sapphire','back',300), ('back-oxblood','back',300), ('back-amber','back',400),
  ('back-midnight','back',600), ('back-ivory','back',800), ('back-custom','back',1000),
  ('fx-buy-flies','fx',200), ('fx-buy-ripple','fx',300), ('fx-win-rain','fx',400), ('fx-win-fireworks','fx',600),
  ('table-emerald','table',500), ('table-midnight','table',800), ('table-pond','table',1200), ('table-custom','table',1500),
  ('stats','stats',750);

create table public.owned_items (
  user_id uuid not null references public.profiles(id) on delete cascade,
  item_id text not null references public.shop_items(id),
  acquired_at timestamptz not null default now(),
  primary key (user_id, item_id)
);

-- amount = what reaches the balance (base + status bonus, or a negative spend)
-- base   = earned points before the status bonus; status is measured on base only
create table public.lotus_ledger (
  id bigserial primary key,
  user_id uuid not null references public.profiles(id) on delete cascade,
  amount int not null,
  base int not null default 0,
  reason text not null,
  ref text,
  created_at timestamptz not null default now()
);
create index on public.lotus_ledger (user_id, created_at);
create index on public.lotus_ledger (user_id, reason, created_at);

create table public.user_status (
  user_id uuid primary key references public.profiles(id) on delete cascade,
  tier text not null check (tier in ('star','pro','legend')),
  since timestamptz not null default now(),
  until timestamptz not null
);

create table public.legend_badges (
  user_id uuid not null references public.profiles(id) on delete cascade,
  month date not null,
  primary key (user_id, month)
);

create table public.award_markers (
  user_id uuid not null references public.profiles(id) on delete cascade,
  key text not null,
  created_at timestamptz not null default now(),
  primary key (user_id, key)
);

create table public.ponds (
  id uuid primary key default gen_random_uuid(),
  name text not null check (char_length(name) between 2 and 40),
  owner uuid not null references public.profiles(id) on delete cascade,
  invite_code text not null unique default substr(md5(random()::text || clock_timestamp()::text), 1, 10),
  create_reward_paid boolean not null default false,
  created_at timestamptz not null default now()
);

create table public.pond_members (
  pond_id uuid not null references public.ponds(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  role text not null default 'member' check (role in ('owner','admin','member')),
  joined_at timestamptz not null default now(),
  primary key (pond_id, user_id)
);
create index on public.pond_members (user_id);

create table public.pond_awards (
  pond_id uuid not null references public.ponds(id) on delete cascade,
  week text not null,
  tier text not null,
  primary key (pond_id, week, tier)
);

create table public.games (
  id uuid primary key default gen_random_uuid(),
  host uuid not null references public.profiles(id) on delete cascade,
  pond_id uuid references public.ponds(id) on delete set null,
  seed bigint not null,
  setup jsonb not null,
  status text not null default 'open' check (status in ('open','done','rejected')),
  created_at timestamptz not null default now(),
  finished_at timestamptz
);
create index on public.games (pond_id, finished_at);

create table public.game_participants (
  game_id uuid not null references public.games(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  seat int not null,
  primary key (game_id, user_id)
);

create table public.game_results (
  game_id uuid not null references public.games(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  seat int not null,
  total int not null,
  score int not null,
  chips_left int not null,
  won boolean not null,
  rank int not null,
  rounds_won int not null default 0,
  mimics_used int not null default 0,
  buys_on int not null default 0,
  buys_off int not null default 0,
  humans int not null default 1,
  created_at timestamptz not null default now(),
  primary key (game_id, user_id)
);
create index on public.game_results (user_id, created_at);

create table public.chip_buys (
  game_id uuid not null references public.games(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (game_id, user_id)
);

alter table public.profiles enable row level security;
alter table public.shop_items enable row level security;
alter table public.owned_items enable row level security;
alter table public.lotus_ledger enable row level security;
alter table public.user_status enable row level security;
alter table public.legend_badges enable row level security;
alter table public.award_markers enable row level security;
alter table public.ponds enable row level security;
alter table public.pond_members enable row level security;
alter table public.pond_awards enable row level security;
alter table public.games enable row level security;
alter table public.game_participants enable row level security;
alter table public.game_results enable row level security;
alter table public.chip_buys enable row level security;

-- ---------- helpers ----------
create or replace function public.lotus_balance(p_user uuid) returns int
language sql stable security definer set search_path = public as $$
  select coalesce(sum(amount), 0)::int from lotus_ledger where user_id = p_user
$$;

create or replace function public.tier_rank(p_tier text) returns int
language sql immutable as $$
  select case p_tier when 'star' then 1 when 'pro' then 2 when 'legend' then 3 else 0 end
$$;

create or replace function public.current_tier(p_user uuid) returns text
language sql stable security definer set search_path = public as $$
  select tier from user_status where user_id = p_user and until > now()
$$;

create or replace function public.base_30d(p_user uuid) returns int
language sql stable security definer set search_path = public as $$
  select coalesce(sum(base), 0)::int from lotus_ledger
  where user_id = p_user and base > 0 and created_at > now() - interval '30 days'
$$;

-- Thresholds on points earned (before bonus) in the last 30 days.
create or replace function public.tier_for(p_base int) returns text
language sql immutable as $$
  select case when p_base >= 7500 then 'legend' when p_base >= 3000 then 'pro' when p_base >= 1000 then 'star' else null end
$$;

-- Give earned Lotus: applies the status bonus (10/25/50%), then checks for a new status.
create or replace function public.award(p_user uuid, p_base int, p_reason text, p_ref text default null) returns int
language plpgsql security definer set search_path = public as $$
declare
  t text := current_tier(p_user);
  bonus int := round(p_base * case t when 'star' then 0.10 when 'pro' then 0.25 when 'legend' then 0.50 else 0 end);
  new_t text;
begin
  if p_base <= 0 then return 0; end if;
  insert into lotus_ledger (user_id, amount, base, reason, ref) values (p_user, p_base + bonus, p_base, p_reason, p_ref);
  new_t := tier_for(base_30d(p_user));
  if new_t is not null and tier_rank(new_t) > tier_rank(t) then
    insert into user_status (user_id, tier, since, until) values (p_user, new_t, now(), now() + interval '30 days')
    on conflict (user_id) do update set tier = excluded.tier, since = excluded.since, until = excluded.until;
    if new_t = 'legend' then
      insert into legend_badges (user_id, month) values (p_user, date_trunc('month', now())::date) on conflict do nothing;
    end if;
  end if;
  return p_base + bonus;
end $$;

create or replace function public.is_member(p_pond uuid, p_user uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from pond_members where pond_id = p_pond and user_id = p_user)
$$;

create or replace function public.require_user() returns uuid
language plpgsql stable as $$
begin
  if auth.uid() is null then raise exception 'not_signed_in'; end if;
  return auth.uid();
end $$;

-- Public card for a player: name, status, Legend badges and equipped cosmetics.
create or replace function public.player_card(p_user uuid) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'id', p.id, 'name', p.display_name, 'tier', current_tier(p.id),
    'legend', (select jsonb_build_object('last', max(month), 'count', count(*)) from legend_badges where user_id = p.id),
    'settings', p.settings)
  from profiles p where p.id = p_user
$$;

-- ---------- account ----------
create or replace function public.ensure_profile(p_name text default null, p_ref text default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare uid uuid := require_user(); inviter uuid;
begin
  if not exists (select 1 from profiles where id = uid) then
    if p_name is null or char_length(trim(p_name)) < 2 then raise exception 'name_required'; end if;
    select id into inviter from profiles where ref_code = p_ref and id <> uid;
    insert into profiles (id, display_name, referred_by) values (uid, left(trim(p_name), 20), inviter);
  elsif p_name is not null and char_length(trim(p_name)) >= 2 then
    update profiles set display_name = left(trim(p_name), 20) where id = uid;
  end if;
  return my_summary();
end $$;

create or replace function public.my_summary() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare uid uuid := require_user(); p profiles;
begin
  select * into p from profiles where id = uid;
  if p.id is null then return null; end if;
  return jsonb_build_object(
    'id', p.id, 'name', p.display_name, 'ref_code', p.ref_code, 'settings', p.settings,
    'balance', lotus_balance(uid), 'tier', current_tier(uid),
    'until', (select until from user_status where user_id = uid and until > now()),
    'base30', base_30d(uid),
    'legend', (select coalesce(jsonb_agg(month order by month), '[]'::jsonb) from legend_badges where user_id = uid),
    'owned', (select coalesce(jsonb_agg(item_id), '[]'::jsonb) from owned_items where user_id = uid),
    'prices', (select jsonb_object_agg(id, price) from shop_items));
end $$;

create or replace function public.player_cards(p_ids uuid[]) returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(player_card(id)), '[]'::jsonb) from profiles where id = any(p_ids)
$$;

-- ---------- shop ----------
create or replace function public.buy_item(p_item text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare uid uuid := require_user(); price int;
begin
  perform pg_advisory_xact_lock(hashtext(uid::text));
  select s.price into price from shop_items s where s.id = p_item;
  if price is null then raise exception 'no_item'; end if;
  if exists (select 1 from owned_items where user_id = uid and item_id = p_item) then raise exception 'owned'; end if;
  if lotus_balance(uid) < price then raise exception 'not_enough'; end if;
  insert into lotus_ledger (user_id, amount, reason, ref) values (uid, -price, 'spend', p_item);
  insert into owned_items (user_id, item_id) values (uid, p_item);
  return my_summary();
end $$;

-- Equipped cosmetics. Only owned items can be equipped.
create or replace function public.save_settings(p_settings jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare uid uuid := require_user(); k text; v text;
begin
  for k in select unnest(array['back','fxBuy','fxWin','table']) loop
    v := p_settings->>k;
    if v is not null and v <> 'default' and not exists (select 1 from owned_items where user_id = uid and item_id = v) then
      raise exception 'not_owned:%', v;
    end if;
  end loop;
  if (p_settings->>'back') = 'back-custom' and jsonb_typeof(p_settings->'backCustom') <> 'object' then raise exception 'bad_custom'; end if;
  if char_length(coalesce(p_settings#>>'{backCustom,text}', '')) > 12 then raise exception 'text_too_long'; end if;
  if char_length(coalesce(p_settings#>>'{tableCustom,text}', '')) > 24 then raise exception 'text_too_long'; end if;
  update profiles set settings = p_settings where id = uid;
  return my_summary();
end $$;

-- ---------- ponds ----------
create or replace function public.create_pond(p_name text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare uid uuid := require_user(); pid uuid;
begin
  if (select count(*) from ponds where owner = uid) >= 10 then raise exception 'pond_limit'; end if;
  insert into ponds (name, owner) values (left(trim(p_name), 40), uid) returning id into pid;
  insert into pond_members (pond_id, user_id, role) values (pid, uid, 'owner');
  return pond_detail(pid);
end $$;

create or replace function public.join_pond(p_code text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare uid uuid := require_user(); pid uuid;
begin
  select id into pid from ponds where invite_code = p_code;
  if pid is null then raise exception 'bad_invite'; end if;
  insert into pond_members (pond_id, user_id) values (pid, uid) on conflict do nothing;
  return pond_detail(pid);
end $$;

create or replace function public.my_ponds() returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', p.id, 'name', p.name, 'role', m.role,
    'members', (select count(*) from pond_members x where x.pond_id = p.id)) order by p.name), '[]'::jsonb)
  from pond_members m join ponds p on p.id = m.pond_id where m.user_id = require_user()
$$;

create or replace function public.pond_detail(p_pond uuid) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare uid uuid := require_user(); p ponds; my_role text;
begin
  select role into my_role from pond_members where pond_id = p_pond and user_id = uid;
  if my_role is null then raise exception 'not_member'; end if;
  select * into p from ponds where id = p_pond;
  return jsonb_build_object(
    'id', p.id, 'name', p.name, 'role', my_role,
    'invite_code', case when my_role in ('owner','admin') then p.invite_code end,
    'members', (select jsonb_agg(player_card(m.user_id) || jsonb_build_object('role', m.role) order by case m.role when 'owner' then 0 when 'admin' then 1 else 2 end, m.joined_at)
                from pond_members m where m.pond_id = p.id),
    'board', (select coalesce(jsonb_agg(jsonb_build_object('id', b.user_id, 'name', b.name, 'wins', b.wins, 'games', b.games) order by b.wins desc, b.games desc), '[]'::jsonb)
              from (select r.user_id, pr.display_name as name, count(*) filter (where r.won) as wins, count(*) as games
                    from game_results r join games g on g.id = r.game_id join profiles pr on pr.id = r.user_id
                    where g.pond_id = p.id and g.finished_at >= date_trunc('month', now())
                    group by r.user_id, pr.display_name limit 20) b),
    'week_games', (select count(*) from games where pond_id = p.id and status = 'done' and finished_at >= date_trunc('week', now())));
end $$;

create or replace function public.rename_pond(p_pond uuid, p_name text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare uid uuid := require_user();
begin
  if not exists (select 1 from ponds where id = p_pond and owner = uid) then raise exception 'owner_only'; end if;
  update ponds set name = left(trim(p_name), 40) where id = p_pond;
  return pond_detail(p_pond);
end $$;

create or replace function public.new_invite_code(p_pond uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare uid uuid := require_user();
begin
  if not exists (select 1 from pond_members where pond_id = p_pond and user_id = uid and role in ('owner','admin')) then raise exception 'admin_only'; end if;
  update ponds set invite_code = substr(md5(random()::text || clock_timestamp()::text), 1, 10) where id = p_pond;
  return pond_detail(p_pond);
end $$;

create or replace function public.set_member_role(p_pond uuid, p_user uuid, p_role text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare uid uuid := require_user();
begin
  if p_role not in ('admin','member') then raise exception 'bad_role'; end if;
  if not exists (select 1 from ponds where id = p_pond and owner = uid) then raise exception 'owner_only'; end if;
  update pond_members set role = p_role where pond_id = p_pond and user_id = p_user and role <> 'owner';
  return pond_detail(p_pond);
end $$;

create or replace function public.remove_member(p_pond uuid, p_user uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare uid uuid := require_user(); my_role text; their_role text;
begin
  select role into my_role from pond_members where pond_id = p_pond and user_id = uid;
  select role into their_role from pond_members where pond_id = p_pond and user_id = p_user;
  if my_role = 'owner' and their_role in ('admin','member') or my_role = 'admin' and their_role = 'member' then
    delete from pond_members where pond_id = p_pond and user_id = p_user;
  else raise exception 'not_allowed'; end if;
  return pond_detail(p_pond);
end $$;

create or replace function public.leave_pond(p_pond uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare uid uuid := require_user(); heir uuid;
begin
  if exists (select 1 from ponds where id = p_pond and owner = uid) then
    select user_id into heir from pond_members where pond_id = p_pond and user_id <> uid
      order by (role = 'admin') desc, joined_at limit 1;
    if heir is null then delete from ponds where id = p_pond; return my_ponds(); end if;
    update ponds set owner = heir where id = p_pond;
    update pond_members set role = 'owner' where pond_id = p_pond and user_id = heir;
  end if;
  delete from pond_members where pond_id = p_pond and user_id = uid;
  return my_ponds();
end $$;

-- ---------- games ----------
create or replace function public.start_game(p_pond uuid, p_setup jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare uid uuid := require_user(); gid uuid; s bigint := floor(random() * 2147483647)::bigint + 1;
begin
  if p_pond is not null and not is_member(p_pond, uid) then raise exception 'not_member'; end if;
  insert into games (host, pond_id, seed, setup) values (uid, p_pond, s, p_setup) returning id into gid;
  return jsonb_build_object('id', gid, 'seed', s);
end $$;

create or replace function public.join_game(p_game uuid, p_seat int) returns boolean
language plpgsql security definer set search_path = public as $$
declare uid uuid := require_user(); g games;
begin
  select * into g from games where id = p_game;
  if g.id is null or g.status <> 'open' or g.created_at < now() - interval '1 day' then raise exception 'bad_game'; end if;
  if (g.setup->'players'->p_seat->>'uid') is distinct from uid::text then raise exception 'wrong_seat'; end if;
  if g.pond_id is not null and not is_member(g.pond_id, uid) then raise exception 'not_member'; end if;
  insert into game_participants (game_id, user_id, seat) values (p_game, uid, p_seat) on conflict do nothing;
  return true;
end $$;

-- One bought chip per player per game, 100 Lotus.
create or replace function public.buy_chip(p_game uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare uid uuid := require_user();
begin
  perform pg_advisory_xact_lock(hashtext(uid::text));
  if not exists (select 1 from game_participants gp join games g on g.id = gp.game_id
                 where gp.game_id = p_game and gp.user_id = uid and g.status = 'open') then raise exception 'bad_game'; end if;
  if exists (select 1 from chip_buys where game_id = p_game and user_id = uid) then raise exception 'one_chip'; end if;
  if lotus_balance(uid) < 100 then raise exception 'not_enough'; end if;
  insert into lotus_ledger (user_id, amount, reason, ref) values (uid, -100, 'chip', p_game::text);
  insert into chip_buys (game_id, user_id) values (p_game, uid);
  return my_summary();
end $$;

-- ---------- stats ----------
create or replace function public.my_stats() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare uid uuid := require_user(); unlocked boolean; basic jsonb; adv jsonb;
begin
  unlocked := exists (select 1 from owned_items where user_id = uid and item_id = 'stats');
  select jsonb_build_object('games', count(*), 'wins', count(*) filter (where won),
         'win_rate', case when count(*) > 0 then round(100.0 * count(*) filter (where won) / count(*)) else 0 end)
    into basic from game_results where user_id = uid;
  if not unlocked then return jsonb_build_object('unlocked', false, 'basic', basic); end if;
  select jsonb_build_object(
    'rounds_won', coalesce(sum(rounds_won), 0), 'avg_score', coalesce(round(avg(total)), 0), 'best_score', coalesce(max(total), 0),
    'mimics_used', coalesce(sum(mimics_used), 0), 'chips_kept', coalesce(sum(chips_left), 0),
    'buys_on', coalesce(sum(buys_on), 0), 'buys_off', coalesce(sum(buys_off), 0),
    'chips_bought', (select count(*) from chip_buys where user_id = uid),
    'longest_streak', (select coalesce(max(n), 0) from (
        select count(*) as n from (select w, w - (row_number() over (order by w))::int * 7 as grp
          from (select distinct (date_trunc('week', created_at)::date - date '2000-01-03') as w from game_results where user_id = uid) a) b
        group by grp) c),
    'favorite_pond', (select p.name from game_results r join games g on g.id = r.game_id join ponds p on p.id = g.pond_id
                      where r.user_id = uid group by p.name order by count(*) desc limit 1),
    'rivals', (select coalesce(jsonb_agg(x order by x->>'games' desc), '[]'::jsonb) from (
        select jsonb_build_object('name', pr.display_name, 'games', count(*),
               'wins', count(*) filter (where me.won), 'losses', count(*) filter (where o.won)) as x
        from game_results me join game_results o on o.game_id = me.game_id and o.user_id <> me.user_id
        join profiles pr on pr.id = o.user_id where me.user_id = uid group by pr.display_name order by count(*) desc limit 5) t))
    into adv from game_results where user_id = uid;
  return jsonb_build_object('unlocked', true, 'basic', basic, 'advanced', adv);
end $$;

-- ---------- permissions ----------
revoke all on all functions in schema public from public, anon, authenticated;
grant execute on function public.ensure_profile(text, text), public.my_summary(), public.player_cards(uuid[]),
  public.buy_item(text), public.save_settings(jsonb), public.create_pond(text), public.join_pond(text),
  public.my_ponds(), public.pond_detail(uuid), public.rename_pond(uuid, text), public.new_invite_code(uuid),
  public.set_member_role(uuid, uuid, text), public.remove_member(uuid, uuid), public.leave_pond(uuid),
  public.start_game(uuid, jsonb), public.join_game(uuid, int), public.buy_chip(uuid), public.my_stats()
  to authenticated;
