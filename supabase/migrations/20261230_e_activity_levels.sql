-- 원픽리그: 활동 레벨 (글 · 댓글 · 업다운 투표를 많이 하면 레벨이 올라감)
-- 추가만 하는 변경입니다. 로그인 1단계(a) 파일만 있으면 동작하고, 다른 함수는 건드리지 않습니다.
-- 점수는 따로 쌓아두지 않고, 남아 있는 글 · 댓글 · 투표로 그때그때 계산합니다.
-- 그래서 글이나 댓글이 지워지면 점수도 같이 빠집니다.
-- 레벨은 1등 순위나 상품과는 상관없습니다.

-- 1) 점수 기준 (숫자만 바꾸면 바로 반영됨)
create table if not exists public.level_settings (
  id int primary key default 1 check (id = 1),
  post_points int not null default 10 check (post_points >= 0),          -- 글 1개
  comment_points int not null default 2 check (comment_points >= 0),    -- 댓글 1개
  comment_daily_cap int not null default 10 check (comment_daily_cap >= 0), -- 하루에 점수 받는 댓글 수
  comment_min_len int not null default 5 check (comment_min_len >= 1),   -- 이보다 짧은 댓글은 점수 없음
  vote_points int not null default 1 check (vote_points >= 0),          -- 업다운 투표 1번
  vote_daily_cap int not null default 20 check (vote_daily_cap >= 0)     -- 하루에 점수 받는 투표 수
);
insert into public.level_settings (id) values (1) on conflict (id) do nothing;
alter table public.level_settings enable row level security;
revoke all on public.level_settings from anon, authenticated;

-- 2) 레벨 표 (필요한 점수와 이름)
create table if not exists public.levels (
  level int primary key check (level >= 1),
  min_points int not null unique check (min_points >= 0),
  name text not null check (char_length(name) between 1 and 10)
);
insert into public.levels (level, min_points, name) values
  (1, 0, '새싹'), (2, 30, '새내기'), (3, 80, '단골'), (4, 150, '이야기꾼'), (5, 250, '인기인'),
  (6, 400, '터줏대감'), (7, 600, '고수'), (8, 850, '달인'), (9, 1150, '전설'), (10, 1500, '원픽킹')
on conflict (level) do nothing;
alter table public.levels enable row level security;
drop policy if exists levels_public_read on public.levels;
create policy levels_public_read on public.levels for select to anon, authenticated using (true);
revoke all on public.levels from anon, authenticated;
grant select on public.levels to anon, authenticated;

-- 점수 계산을 빠르게 하기 위한 색인
create index if not exists comments_user_created_idx on public.comments (user_id, created_at);
create index if not exists votes_user_created_idx on public.votes (user_id, created_at) where user_id is not null;

-- 3) 점수 계산 (내부용, 바깥에서 직접 부를 수 없음)
-- 글: 숨겨지지 않은 내 글 1개당 post_points
-- 댓글: 숨겨지지 않았고, comment_min_len 글자 이상, 남의 글에 단, 그 글에 단 첫 댓글만. 한국시간 하루 comment_daily_cap 개까지
-- 투표: 한국시간 하루 vote_daily_cap 번까지
create or replace function public.activity_points(p_user_ids uuid[])
returns table (user_id uuid, post_pts int, comment_pts int, vote_pts int, today_comments int, today_votes int)
language sql stable security definer set search_path = public as $$
  with s as (select * from public.level_settings where id = 1),
  today as (select (now() at time zone 'Asia/Seoul')::date as d),
  posts as (
    select st.user_id, count(*)::int as n
      from public.stories st
     where st.user_id = any(p_user_ids) and not coalesce(st.is_hidden, false)
     group by st.user_id
  ),
  c_ok as (
    select c.user_id, (c.created_at at time zone 'Asia/Seoul')::date as d,
           row_number() over (partition by c.user_id, c.story_id order by c.created_at, c.id) as nth
      from public.comments c
      join public.stories st on st.id = c.story_id
     where c.user_id = any(p_user_ids)
       and not c.is_hidden
       and char_length(trim(c.body)) >= (select comment_min_len from s)
       and st.user_id is distinct from c.user_id
  ),
  c_day as (
    select user_id, d, count(*)::int as n from c_ok where nth = 1 group by user_id, d
  ),
  v_day as (
    select v.user_id, (v.created_at at time zone 'Asia/Seoul')::date as d, count(*)::int as n
      from public.votes v
     where v.user_id = any(p_user_ids)
     group by v.user_id, (v.created_at at time zone 'Asia/Seoul')::date
  )
  select u.id,
         coalesce((select p.n from posts p where p.user_id = u.id), 0) * (select post_points from s),
         coalesce((select sum(least(cd.n, (select comment_daily_cap from s)))::int from c_day cd where cd.user_id = u.id), 0)
           * (select comment_points from s),
         coalesce((select sum(least(vd.n, (select vote_daily_cap from s)))::int from v_day vd where vd.user_id = u.id), 0)
           * (select vote_points from s),
         coalesce((select cd.n from c_day cd, today where cd.user_id = u.id and cd.d = today.d), 0),
         coalesce((select vd.n from v_day vd, today where vd.user_id = u.id and vd.d = today.d), 0)
    from unnest(p_user_ids) as u(id);
$$;
revoke execute on function public.activity_points(uuid[]) from public, anon, authenticated;

-- 4) 닉네임으로 레벨 보기 (글 · 댓글 옆에 붙이는 용도, 점수 자세한 내용은 공개하지 않음)
create or replace function public.levels_for(p_nicknames text[])
returns table (nickname text, level int, level_name text)
language sql stable security definer set search_path = public as $$
  with names as (
    select distinct lower(n) as ln from unnest(coalesce(p_nicknames, '{}'::text[])) as n limit 200
  ),
  ppl as (
    select p.id, p.nickname from public.profiles p join names on lower(p.nickname) = names.ln
  ),
  pts as (
    select a.user_id, a.post_pts + a.comment_pts + a.vote_pts as total
      from public.activity_points(array(select id from ppl)) a
  )
  select ppl.nickname, l.level, l.name
    from ppl join pts on pts.user_id = ppl.id
    cross join lateral (
      select lv.level, lv.name from public.levels lv where lv.min_points <= pts.total
       order by lv.min_points desc limit 1
    ) l;
$$;

-- 5) 내 레벨 (점수, 다음 레벨까지 남은 점수, 오늘 점수 받은 댓글 · 투표 수)
create or replace function public.my_level() returns json
language plpgsql stable security definer set search_path = public as $$
declare v_uid uuid := auth.uid(); a record; v_total int; cur record; nxt record; s record;
begin
  if v_uid is null then return json_build_object('ok', false, 'reason', 'not_logged_in'); end if;
  select * into s from public.level_settings where id = 1;
  select * into a from public.activity_points(array[v_uid]);
  v_total := a.post_pts + a.comment_pts + a.vote_pts;
  select level, name, min_points into cur from public.levels where min_points <= v_total order by min_points desc limit 1;
  select level, name, min_points into nxt from public.levels where min_points > v_total order by min_points asc limit 1;
  return json_build_object(
    'ok', true,
    'points', v_total,
    'post_points', a.post_pts, 'comment_points', a.comment_pts, 'vote_points', a.vote_pts,
    'level', cur.level, 'level_name', cur.name, 'level_min', cur.min_points,
    'next_level', nxt.level, 'next_name', nxt.name, 'next_min', nxt.min_points,
    'today_comments', least(a.today_comments, s.comment_daily_cap), 'comment_daily_cap', s.comment_daily_cap,
    'today_votes', least(a.today_votes, s.vote_daily_cap), 'vote_daily_cap', s.vote_daily_cap,
    'rules', json_build_object('post', s.post_points, 'comment', s.comment_points, 'vote', s.vote_points,
                               'comment_min_len', s.comment_min_len)
  );
end; $$;

revoke execute on function public.levels_for(text[]), public.my_level() from public;
grant execute on function public.levels_for(text[]) to anon, authenticated;
grant execute on function public.my_level() to authenticated;

notify pgrst, 'reload schema';

-- 되돌리기 (필요할 때만):
-- drop function if exists public.my_level(); drop function if exists public.levels_for(text[]);
-- drop function if exists public.activity_points(uuid[]);
-- drop table if exists public.levels; drop table if exists public.level_settings;
