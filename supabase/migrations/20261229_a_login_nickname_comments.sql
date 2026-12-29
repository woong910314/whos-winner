-- 원픽리그: 로그인 · 고정 닉네임 · 댓글 (1단계, 추가만 함)
-- 지금 사이트(기기 ID 방식)는 그대로 동작합니다. 예전 방식을 막는 건 2단계 파일에서 합니다.

-- 1) 닉네임 (계정당 1개, 한 번 정하면 못 바꿈, 대소문자 무시하고 중복 불가)
create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  nickname text not null,
  created_at timestamptz not null default now(),
  constraint profiles_nickname_len check (char_length(nickname) between 2 and 12),
  constraint profiles_nickname_chars check (nickname ~ '^[가-힣A-Za-z0-9_]+$')
);
create unique index if not exists profiles_nickname_key on public.profiles (lower(nickname));
alter table public.profiles enable row level security;
drop policy if exists profiles_public_read on public.profiles;
create policy profiles_public_read on public.profiles for select to anon, authenticated using (true);
revoke all on public.profiles from anon, authenticated;
grant select on public.profiles to anon, authenticated;

-- 2) 관리자 (주소창 비밀번호 대신, 관리자 계정으로 로그인해서 삭제)
create table if not exists public.app_admins (
  user_id uuid primary key references auth.users(id) on delete cascade,
  created_at timestamptz not null default now()
);
alter table public.app_admins enable row level security;
revoke all on public.app_admins from anon, authenticated;

create or replace function public.is_admin() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.app_admins where user_id = auth.uid());
$$;

-- 3) 기존 표에 계정 칸 추가 (예전 글·투표는 비어 있는 채로 둠)
alter table public.stories add column if not exists user_id uuid references auth.users(id) on delete set null;
create index if not exists stories_user_day_idx on public.stories (user_id, created_at);

alter table public.votes add column if not exists user_id uuid references auth.users(id) on delete cascade;
alter table public.votes alter column device_id drop not null;
create unique index if not exists votes_story_user_key on public.votes (story_id, user_id) where user_id is not null;

alter table public.story_reports add column if not exists user_id uuid references auth.users(id) on delete cascade;
alter table public.story_reports alter column device_id drop not null;
create unique index if not exists story_reports_story_user_key on public.story_reports (story_id, user_id) where user_id is not null;

alter table public.hall_of_fame add column if not exists user_id uuid;

-- 4) 댓글 (개수 제한 없음, 누구나 읽기, 로그인한 사람만 쓰기)
create table if not exists public.comments (
  id bigint generated always as identity primary key,
  story_id bigint not null references public.stories(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  author text not null,
  body text not null,
  is_hidden boolean not null default false,
  created_at timestamptz not null default now(),
  constraint comments_body_len check (char_length(body) between 1 and 200)
);
create index if not exists comments_story_idx on public.comments (story_id, created_at);
alter table public.comments enable row level security;
drop policy if exists comments_public_read on public.comments;
create policy comments_public_read on public.comments for select to anon, authenticated using (not is_hidden);
revoke all on public.comments from anon, authenticated;
grant select (id, story_id, author, body, created_at, is_hidden) on public.comments to anon, authenticated;

-- 5) 서버 함수들 (모두 로그인한 계정 기준으로 동작)

-- 닉네임 정하기: 계정당 한 번만
create or replace function public.set_nickname(p_nickname text) returns json
language plpgsql security definer set search_path = public as $$
declare v_uid uuid := auth.uid(); v_nick text := trim(coalesce(p_nickname, ''));
begin
  if v_uid is null then return json_build_object('ok', false, 'reason', 'not_logged_in'); end if;
  if exists (select 1 from public.profiles where id = v_uid) then
    return json_build_object('ok', false, 'reason', 'already_set');
  end if;
  if char_length(v_nick) not between 2 and 12 or v_nick !~ '^[가-힣A-Za-z0-9_]+$' then
    return json_build_object('ok', false, 'reason', 'bad_nickname');
  end if;
  begin
    insert into public.profiles (id, nickname) values (v_uid, v_nick);
  exception when unique_violation then
    return json_build_object('ok', false, 'reason', 'nickname_taken');
  end;
  return json_build_object('ok', true, 'nickname', v_nick);
end; $$;

-- 내 정보: 닉네임, 오늘 글 썼는지, 관리자인지
create or replace function public.my_status() returns json
language sql stable security definer set search_path = public as $$
  select json_build_object(
    'logged_in', auth.uid() is not null,
    'nickname', (select nickname from public.profiles where id = auth.uid()),
    'posted_today', exists (select 1 from public.stories where user_id = auth.uid()
                             and (created_at at time zone 'Asia/Seoul')::date = (now() at time zone 'Asia/Seoul')::date),
    'is_admin', public.is_admin()
  );
$$;

-- 글 올리기: 계정당 한국시간 하루 1번, 작성자 이름은 고정 닉네임
create or replace function public.submit_post(p_tag text, p_text text, p_image_url text default '') returns json
language plpgsql security definer set search_path = public as $$
declare
  v_uid uuid := auth.uid();
  v_today date := (now() at time zone 'Asia/Seoul')::date;
  v_nick text; v_text text := trim(coalesce(p_text, '')); v_img text := coalesce(p_image_url, '');
begin
  if v_uid is null then return json_build_object('ok', false, 'reason', 'not_logged_in'); end if;
  select nickname into v_nick from public.profiles where id = v_uid;
  if v_nick is null then return json_build_object('ok', false, 'reason', 'no_nickname'); end if;
  if p_tag not in ('story', 'work', 'life', 'healing') then return json_build_object('ok', false, 'reason', 'bad_tag'); end if;
  if char_length(v_text) not between 1 and 160 then return json_build_object('ok', false, 'reason', 'bad_length'); end if;
  if v_img <> '' and v_img not like 'https://dqwaszjlqmdjbzceypyn.supabase.co/storage/v1/object/public/story-images/%' then v_img := ''; end if;
  perform pg_advisory_xact_lock(hashtext(v_uid::text));
  if exists (select 1 from public.stories where user_id = v_uid and (created_at at time zone 'Asia/Seoul')::date = v_today) then
    return json_build_object('ok', false, 'reason', 'already_posted');
  end if;
  insert into public.stories (tag, author, text, image_url, ups, downs, user_id)
  values (p_tag, v_nick, v_text, v_img, 1, 0, v_uid);
  return json_build_object('ok', true);
end; $$;

-- 투표: 계정당 글 하나에 1번, 내 글에는 투표 불가, 숨김 글 불가
create or replace function public.vote_story(p_story_id bigint, p_vote_type text) returns json
language plpgsql security definer set search_path = public as $$
declare v_uid uuid := auth.uid(); v_owner uuid; v_hidden boolean; v_ups int; v_downs int;
begin
  if v_uid is null then return json_build_object('ok', false, 'reason', 'not_logged_in'); end if;
  if p_vote_type not in ('up', 'down') then return json_build_object('ok', false, 'reason', 'bad_type'); end if;
  select user_id, coalesce(is_hidden, false) into v_owner, v_hidden from public.stories where id = p_story_id;
  if not found or v_hidden then return json_build_object('ok', false, 'reason', 'not_found'); end if;
  if v_owner = v_uid then return json_build_object('ok', false, 'reason', 'own_story'); end if;
  begin
    insert into public.votes (story_id, user_id, vote_type) values (p_story_id, v_uid, p_vote_type);
  exception when unique_violation then
    return json_build_object('ok', false, 'reason', 'already_voted');
  end;
  if p_vote_type = 'up' then
    update public.stories set ups = coalesce(ups, 0) + 1 where id = p_story_id returning ups, downs into v_ups, v_downs;
  else
    update public.stories set downs = coalesce(downs, 0) + 1 where id = p_story_id returning ups, downs into v_ups, v_downs;
  end if;
  return json_build_object('ok', true, 'ups', v_ups, 'downs', v_downs);
end; $$;

-- 내가 투표한 글 목록 (버튼 색 표시용)
create or replace function public.my_votes() returns table (story_id bigint, vote_type text)
language sql stable security definer set search_path = public as $$
  select story_id, vote_type from public.votes where user_id = auth.uid() and auth.uid() is not null;
$$;

-- 신고 설정: 0 이면 자동으로 숨기지 않고 관리자 목록에만 표시 (관리자가 확인 후 삭제). 지금 이 방식으로 정함.
-- 나중에 "3번 쌓이면 자동 숨김"으로 바꾸고 싶으면 auto_hide_reports 를 3으로 바꾸면 됨.
create table if not exists public.app_settings (
  id int primary key default 1 check (id = 1),
  auto_hide_reports int not null default 0 check (auto_hide_reports >= 0)
);
insert into public.app_settings (id, auto_hide_reports) values (1, 0) on conflict (id) do nothing;
alter table public.app_settings enable row level security;
revoke all on public.app_settings from anon, authenticated;

-- 관리자가 복구한 글은 신고로 다시 숨겨지지 않음
alter table public.stories add column if not exists report_locked boolean not null default false;

-- 신고: 계정당 글 하나에 1번 (기본은 숨기지 않고 신고 수만 늘림)
create or replace function public.report_post(p_story_id bigint, p_reason text default '기타') returns json
language plpgsql security definer set search_path = public as $$
declare v_uid uuid := auth.uid(); v_reports int; v_limit int; v_hidden boolean;
begin
  if v_uid is null then return json_build_object('ok', false, 'reason', 'not_logged_in'); end if;
  begin
    insert into public.story_reports (story_id, user_id, reason) values (p_story_id, v_uid, left(coalesce(p_reason, '기타'), 40));
  exception
    when unique_violation then return json_build_object('ok', false, 'reason', 'already_reported');
    when foreign_key_violation then return json_build_object('ok', false, 'reason', 'not_found');
  end;
  select auto_hide_reports into v_limit from public.app_settings where id = 1;
  v_limit := coalesce(v_limit, 0);
  update public.stories
     set reports = reports + 1,
         is_hidden = is_hidden or (not report_locked and v_limit > 0 and reports + 1 >= v_limit)
   where id = p_story_id
  returning reports, is_hidden into v_reports, v_hidden;
  return json_build_object('ok', true, 'reports', v_reports, 'hidden', v_hidden);
end; $$;

-- 관리자: 신고된 글 목록 (숨김 글 포함)
create or replace function public.admin_reported_list() returns table (
  id bigint, author text, text text, image_url text, reports int, is_hidden boolean, report_locked boolean,
  created_at timestamptz, reasons text[])
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_admin() then return; end if;
  return query
    select s.id, s.author, s.text, s.image_url, s.reports, s.is_hidden, s.report_locked, s.created_at,
           array(select r.reason from public.story_reports r where r.story_id = s.id order by r.created_at)
      from public.stories s
     where s.reports > 0 or s.is_hidden
     order by s.is_hidden desc, s.reports desc, s.created_at desc
     limit 100;
end; $$;

-- 관리자: 글 복구 (다시 보이게 하고, 신고로 다시 숨겨지지 않게 잠금)
create or replace function public.admin_restore_story(p_story_id bigint) returns json
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then return json_build_object('ok', false, 'reason', 'not_admin'); end if;
  update public.stories set is_hidden = false, report_locked = true where id = p_story_id;
  return json_build_object('ok', found);
end; $$;

-- 관리자: 글 숨기기 (직접 판단해서 가릴 때)
create or replace function public.admin_hide_story(p_story_id bigint) returns json
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then return json_build_object('ok', false, 'reason', 'not_admin'); end if;
  update public.stories set is_hidden = true where id = p_story_id;
  return json_build_object('ok', found);
end; $$;

-- 댓글 쓰기 / 내 댓글 지우기
create or replace function public.add_comment(p_story_id bigint, p_body text) returns json
language plpgsql security definer set search_path = public as $$
declare v_uid uuid := auth.uid(); v_nick text; v_body text := trim(coalesce(p_body, ''));
begin
  if v_uid is null then return json_build_object('ok', false, 'reason', 'not_logged_in'); end if;
  select nickname into v_nick from public.profiles where id = v_uid;
  if v_nick is null then return json_build_object('ok', false, 'reason', 'no_nickname'); end if;
  if char_length(v_body) not between 1 and 200 then return json_build_object('ok', false, 'reason', 'bad_length'); end if;
  if not exists (select 1 from public.stories where id = p_story_id and not coalesce(is_hidden, false)) then
    return json_build_object('ok', false, 'reason', 'not_found');
  end if;
  insert into public.comments (story_id, user_id, author, body) values (p_story_id, v_uid, v_nick, v_body);
  return json_build_object('ok', true);
end; $$;

create or replace function public.my_comment_ids(p_story_id bigint) returns setof bigint
language sql stable security definer set search_path = public as $$
  select id from public.comments where story_id = p_story_id and user_id = auth.uid() and auth.uid() is not null;
$$;

create or replace function public.delete_comment(p_comment_id bigint) returns json
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then return json_build_object('ok', false, 'reason', 'not_logged_in'); end if;
  delete from public.comments where id = p_comment_id and (user_id = auth.uid() or public.is_admin());
  return json_build_object('ok', found);
end; $$;

-- 관리자 글 삭제 (관리자 계정으로 로그인했을 때만)
create or replace function public.admin_delete_story(p_story_id bigint) returns json
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then return json_build_object('ok', false, 'reason', 'not_admin'); end if;
  delete from public.votes where story_id = p_story_id;
  delete from public.story_reports where story_id = p_story_id;
  delete from public.stories where id = p_story_id;
  return json_build_object('ok', found);
end; $$;

-- 어제 1등 기록: 계정 정보도 같이 남김 (상품 줄 사람을 확실히 알 수 있게)
create or replace function public.sync_yesterday_winner() returns void
language plpgsql security definer set search_path = public as $$
declare v_yesterday date := (now() at time zone 'Asia/Seoul')::date - 1; v_winner record;
begin
  if exists (select 1 from public.hall_of_fame where win_date = v_yesterday) then return; end if;
  select id, author, text, (ups - downs) as score, image_url, user_id into v_winner
  from public.stories
  where (created_at at time zone 'Asia/Seoul')::date = v_yesterday and coalesce(is_hidden, false) = false
  order by (ups - downs) desc, created_at asc limit 1;
  if v_winner.id is not null then
    insert into public.hall_of_fame (win_date, story_id, author, text, score, image_url, user_id)
    values (v_yesterday, v_winner.id, v_winner.author, v_winner.text, v_winner.score, v_winner.image_url, v_winner.user_id)
    on conflict (win_date) do nothing;
  end if;
end; $$;

-- 함수 실행 권한: 새 함수는 로그인 여부를 함수 안에서 확인함
revoke execute on function public.set_nickname(text), public.submit_post(text, text, text), public.vote_story(bigint, text),
  public.report_post(bigint, text), public.add_comment(bigint, text), public.delete_comment(bigint),
  public.admin_delete_story(bigint), public.my_votes(), public.my_comment_ids(bigint),
  public.admin_reported_list(), public.admin_restore_story(bigint), public.admin_hide_story(bigint) from public, anon;
grant execute on function public.set_nickname(text), public.submit_post(text, text, text), public.vote_story(bigint, text),
  public.report_post(bigint, text), public.add_comment(bigint, text), public.delete_comment(bigint),
  public.admin_delete_story(bigint), public.my_votes(), public.my_comment_ids(bigint),
  public.admin_reported_list(), public.admin_restore_story(bigint), public.admin_hide_story(bigint) to authenticated;
grant execute on function public.my_status(), public.is_admin() to anon, authenticated;

notify pgrst, 'reload schema';
