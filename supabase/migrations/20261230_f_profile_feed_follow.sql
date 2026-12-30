-- 원픽리그: 프로필 한 줄 소개 · 팔로우 · 팔로잉 피드 (추가만 함)
-- 로그인 1단계(a_login_nickname_comments) 다음에 실행합니다. 기존 표와 데이터는 바꾸지 않아요.

-- 1) 프로필 한 줄 소개 (최대 60자, 비워 둬도 됨)
alter table public.profiles add column if not exists bio text not null default '';
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'profiles_bio_len') then
    alter table public.profiles add constraint profiles_bio_len check (char_length(bio) <= 60);
  end if;
end $$;

create or replace function public.set_bio(p_bio text) returns json
language plpgsql security definer set search_path = public as $$
declare v_uid uuid := auth.uid(); v_bio text := regexp_replace(trim(coalesce(p_bio, '')), '\s+', ' ', 'g');
begin
  if v_uid is null then return json_build_object('ok', false, 'reason', 'not_logged_in'); end if;
  if char_length(v_bio) > 60 then return json_build_object('ok', false, 'reason', 'bad_length'); end if;
  update public.profiles set bio = v_bio where id = v_uid;
  if not found then return json_build_object('ok', false, 'reason', 'no_nickname'); end if;
  return json_build_object('ok', true, 'bio', v_bio);
end; $$;

-- 2) 팔로우 (누가 누구를 팔로우하는지는 숨기고, 숫자만 공개)
create table if not exists public.follows (
  follower_id uuid not null references auth.users(id) on delete cascade,
  followee_id uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (follower_id, followee_id),
  constraint follows_not_self check (follower_id <> followee_id)
);
create index if not exists follows_followee_idx on public.follows (followee_id);
alter table public.follows enable row level security;
revoke all on public.follows from anon, authenticated;

-- 프로필 숫자: 팔로워 수, 팔로잉 수, 내가 이 사람을 팔로우하는지
create or replace function public.follow_info(p_user_id uuid) returns json
language sql stable security definer set search_path = public as $$
  select json_build_object(
    'followers', (select count(*) from public.follows where followee_id = p_user_id),
    'following', (select count(*) from public.follows where follower_id = p_user_id),
    'i_follow', auth.uid() is not null and exists (
      select 1 from public.follows where follower_id = auth.uid() and followee_id = p_user_id)
  );
$$;

create or replace function public.follow_user(p_user_id uuid) returns json
language plpgsql security definer set search_path = public as $$
declare v_uid uuid := auth.uid();
begin
  if v_uid is null then return json_build_object('ok', false, 'reason', 'not_logged_in'); end if;
  if not exists (select 1 from public.profiles where id = v_uid) then return json_build_object('ok', false, 'reason', 'no_nickname'); end if;
  if p_user_id is null or p_user_id = v_uid then return json_build_object('ok', false, 'reason', 'self'); end if;
  if not exists (select 1 from public.profiles where id = p_user_id) then return json_build_object('ok', false, 'reason', 'not_found'); end if;
  if (select count(*) from public.follows where follower_id = v_uid) >= 2000 then
    return json_build_object('ok', false, 'reason', 'too_many');
  end if;
  insert into public.follows (follower_id, followee_id) values (v_uid, p_user_id) on conflict do nothing;
  return json_build_object('ok', true);
end; $$;

create or replace function public.unfollow_user(p_user_id uuid) returns json
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then return json_build_object('ok', false, 'reason', 'not_logged_in'); end if;
  delete from public.follows where follower_id = auth.uid() and followee_id = p_user_id;
  return json_build_object('ok', true);
end; $$;

-- 3) 팔로잉 피드: 내가 팔로우한 사람들의 최신 사연 (숨김 글 제외), 20개씩
create or replace function public.following_feed(p_before timestamptz default null, p_limit int default 20)
returns table (id bigint, tag text, author text, text text, image_url text, ups int, downs int,
               created_at timestamptz, is_hidden boolean, user_id uuid)
language sql stable security definer set search_path = public as $$
  select s.id, s.tag, s.author, s.text, s.image_url, s.ups, s.downs, s.created_at, s.is_hidden, s.user_id
  from public.stories s
  join public.follows f on f.followee_id = s.user_id and f.follower_id = auth.uid()
  where coalesce(s.is_hidden, false) = false
    and (p_before is null or s.created_at < p_before)
  order by s.created_at desc
  limit least(greatest(coalesce(p_limit, 20), 1), 50);
$$;

-- 함수 실행 권한
revoke execute on function public.set_bio(text), public.follow_user(uuid), public.unfollow_user(uuid),
  public.following_feed(timestamptz, int) from public, anon;
grant execute on function public.set_bio(text), public.follow_user(uuid), public.unfollow_user(uuid),
  public.following_feed(timestamptz, int) to authenticated;
revoke execute on function public.follow_info(uuid) from public;
grant execute on function public.follow_info(uuid) to anon, authenticated;

notify pgrst, 'reload schema';
