-- 원픽리그: 플레이스토어 준비 (회원 탈퇴 · 약관 동의 기록 · 사용자 차단 · 댓글 신고)
-- 추가만 하는 변경입니다. 지금 사이트는 이 파일이 적용되기 전에도 그대로 동작합니다.
-- 로그인 관련 함수(set_nickname, my_status 등)는 건드리지 않습니다.

-- 1) 약관 동의 기록 (계정별로 언제 동의했는지)
alter table public.profiles add column if not exists terms_agreed_at timestamptz;

create or replace function public.agree_terms() returns json
language plpgsql security definer set search_path = public as $$
declare v_uid uuid := auth.uid();
begin
  if v_uid is null then return json_build_object('ok', false, 'reason', 'not_logged_in'); end if;
  update public.profiles set terms_agreed_at = coalesce(terms_agreed_at, now()) where id = v_uid;
  return json_build_object('ok', found);
end; $$;

create or replace function public.my_terms_status() returns json
language sql stable security definer set search_path = public as $$
  select json_build_object('agreed_at', (select terms_agreed_at from public.profiles where id = auth.uid()));
$$;

-- 2) 사용자 차단 (차단한 사람의 글과 댓글이 나에게 안 보임)
create table if not exists public.user_blocks (
  blocker_id uuid not null references auth.users(id) on delete cascade,
  blocked_id uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (blocker_id, blocked_id),
  constraint user_blocks_not_self check (blocker_id <> blocked_id)
);
alter table public.user_blocks enable row level security;
revoke all on public.user_blocks from anon, authenticated;

create or replace function public.block_user(p_user_id uuid) returns json
language plpgsql security definer set search_path = public as $$
declare v_uid uuid := auth.uid();
begin
  if v_uid is null then return json_build_object('ok', false, 'reason', 'not_logged_in'); end if;
  if p_user_id is null or not exists (select 1 from auth.users where id = p_user_id) then
    return json_build_object('ok', false, 'reason', 'not_found');
  end if;
  if p_user_id = v_uid then return json_build_object('ok', false, 'reason', 'self'); end if;
  insert into public.user_blocks (blocker_id, blocked_id) values (v_uid, p_user_id) on conflict do nothing;
  return json_build_object('ok', true);
end; $$;

-- 댓글에서 차단: 댓글 쓴 사람의 계정 번호는 공개하지 않고 서버에서 찾음
create or replace function public.block_comment_author(p_comment_id bigint) returns json
language plpgsql security definer set search_path = public as $$
declare v_author uuid;
begin
  select user_id into v_author from public.comments where id = p_comment_id;
  if v_author is null then return json_build_object('ok', false, 'reason', 'not_found'); end if;
  return public.block_user(v_author);
end; $$;

create or replace function public.unblock_user(p_user_id uuid) returns json
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then return json_build_object('ok', false, 'reason', 'not_logged_in'); end if;
  delete from public.user_blocks where blocker_id = auth.uid() and blocked_id = p_user_id;
  return json_build_object('ok', found);
end; $$;

create or replace function public.my_blocks() returns table (user_id uuid, nickname text, created_at timestamptz)
language sql stable security definer set search_path = public as $$
  select b.blocked_id, coalesce(p.nickname, '(닉네임 없음)'), b.created_at
    from public.user_blocks b left join public.profiles p on p.id = b.blocked_id
   where b.blocker_id = auth.uid() and auth.uid() is not null
   order by b.created_at desc;
$$;

-- 댓글 목록: 차단한 사람 댓글은 빼고, 내 댓글인지 표시
create or replace function public.list_comments(p_story_id bigint)
returns table (id bigint, author text, body text, created_at timestamptz, is_mine boolean)
language sql stable security definer set search_path = public as $$
  select c.id, c.author, c.body, c.created_at, (auth.uid() is not null and c.user_id = auth.uid())
    from public.comments c
   where c.story_id = p_story_id and not c.is_hidden
     and not exists (select 1 from public.user_blocks b where b.blocker_id = auth.uid() and b.blocked_id = c.user_id)
   order by c.created_at asc;
$$;

-- 3) 댓글 신고
create table if not exists public.comment_reports (
  id bigint generated always as identity primary key,
  comment_id bigint not null references public.comments(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  reason text not null default '기타',
  created_at timestamptz not null default now(),
  unique (comment_id, user_id)
);
alter table public.comment_reports enable row level security;
revoke all on public.comment_reports from anon, authenticated;

create or replace function public.report_comment(p_comment_id bigint, p_reason text default '기타') returns json
language plpgsql security definer set search_path = public as $$
declare v_uid uuid := auth.uid();
begin
  if v_uid is null then return json_build_object('ok', false, 'reason', 'not_logged_in'); end if;
  if not exists (select 1 from public.comments where id = p_comment_id) then
    return json_build_object('ok', false, 'reason', 'not_found');
  end if;
  insert into public.comment_reports (comment_id, user_id, reason)
  values (p_comment_id, v_uid, left(coalesce(p_reason, '기타'), 40))
  on conflict (comment_id, user_id) do nothing;
  if not found then return json_build_object('ok', false, 'reason', 'already_reported'); end if;
  return json_build_object('ok', true);
end; $$;

create or replace function public.admin_reported_comments()
returns table (id bigint, story_id bigint, author text, body text, reports bigint, reasons text[])
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_admin() then return; end if;
  return query
    select c.id, c.story_id, c.author, c.body, count(r.id), array_agg(distinct r.reason)
      from public.comments c join public.comment_reports r on r.comment_id = c.id
     group by c.id order by count(r.id) desc, c.id desc;
end; $$;

-- 4) 회원 탈퇴: 내 글·댓글·투표·신고·닉네임·계정을 지움
--    사진 파일은 앱이 먼저 지우고(아래 5번 권한) 이 함수를 부름.
--    명예의 전당 기록은 날짜와 점수만 남기고 이름·글·사진은 지움.
create or replace function public.delete_my_account() returns json
language plpgsql security definer set search_path = public, auth as $$
declare v_uid uuid := auth.uid(); v_stories int; v_comments int;
begin
  if v_uid is null then return json_build_object('ok', false, 'reason', 'not_logged_in'); end if;

  update public.hall_of_fame
     set author = '탈퇴한 회원', text = '(탈퇴한 회원의 글이에요)', image_url = null, user_id = null
   where user_id = v_uid;

  select count(*) into v_comments from public.comments where user_id = v_uid;
  delete from public.comments where user_id = v_uid;

  select count(*) into v_stories from public.stories where user_id = v_uid;
  -- 내 글에 달린 투표·신고·댓글은 글과 함께 지워짐 (on delete cascade)
  delete from public.stories where user_id = v_uid;

  -- 계정 삭제: 닉네임, 내 투표·신고·차단 목록, 관리자 권한, (있다면) 경품 신청이 함께 지워짐
  delete from auth.users where id = v_uid;

  return json_build_object('ok', true, 'stories', v_stories, 'comments', v_comments);
end; $$;

-- 5) 사진: 로그인한 사람이 자기 폴더(계정번호/...)의 사진만 지울 수 있게
drop policy if exists "내 사진 지우기" on storage.objects;
create policy "내 사진 지우기" on storage.objects for delete to authenticated
  using (bucket_id = 'story-images' and (storage.foldername(name))[1] = auth.uid()::text);

-- 6) 실행 권한
revoke execute on function public.agree_terms(), public.my_terms_status(), public.block_user(uuid),
  public.block_comment_author(bigint), public.unblock_user(uuid), public.my_blocks(),
  public.report_comment(bigint, text), public.admin_reported_comments(), public.delete_my_account() from public, anon;
grant execute on function public.agree_terms(), public.my_terms_status(), public.block_user(uuid),
  public.block_comment_author(bigint), public.unblock_user(uuid), public.my_blocks(),
  public.report_comment(bigint, text), public.admin_reported_comments(), public.delete_my_account() to authenticated;
revoke execute on function public.list_comments(bigint) from public;
grant execute on function public.list_comments(bigint) to anon, authenticated;

notify pgrst, 'reload schema';
