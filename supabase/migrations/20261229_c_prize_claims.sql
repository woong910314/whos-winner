-- 원픽리그 3단계 (아직 적용 안 함): 1등 상품 받기 + 휴대폰 인증
-- 휴대폰 인증은 Supabase 로그인 기능의 "휴대폰 번호 등록"을 씁니다.
-- Supabase는 같은 휴대폰 번호를 두 계정에 등록할 수 없게 막기 때문에, 계정을 여러 개 만들어도 상품은 한 번호로만 받을 수 있어요.

create table if not exists public.prize_claims (
  win_date date primary key references public.hall_of_fame(win_date) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  recipient_name text not null check (char_length(recipient_name) between 1 and 30),
  address text not null check (char_length(address) between 5 and 200),
  phone text not null,
  status text not null default 'requested' check (status in ('requested', 'sent')),
  created_at timestamptz not null default now()
);
alter table public.prize_claims enable row level security;
revoke all on public.prize_claims from anon, authenticated;

-- 내가 받을 수 있는 상품 목록 (1등 날짜 중 아직 신청 안 한 것)
create or replace function public.my_prizes() returns table (win_date date, text text, score int, claimed boolean)
language sql stable security definer set search_path = public as $$
  select h.win_date, h.text, h.score, exists (select 1 from public.prize_claims c where c.win_date = h.win_date)
    from public.hall_of_fame h
   where h.user_id = auth.uid() and auth.uid() is not null
   order by h.win_date desc;
$$;

-- 상품 신청: 1등 본인 계정 + 휴대폰 인증을 마친 계정만
create or replace function public.claim_prize(p_win_date date, p_name text, p_address text) returns json
language plpgsql security definer set search_path = public, auth as $$
declare v_uid uuid := auth.uid(); v_phone text; v_confirmed timestamptz;
begin
  if v_uid is null then return json_build_object('ok', false, 'reason', 'not_logged_in'); end if;
  if not exists (select 1 from public.hall_of_fame where win_date = p_win_date and user_id = v_uid) then
    return json_build_object('ok', false, 'reason', 'not_winner');
  end if;
  select phone, phone_confirmed_at into v_phone, v_confirmed from auth.users where id = v_uid;
  if coalesce(v_phone, '') = '' or v_confirmed is null then
    return json_build_object('ok', false, 'reason', 'phone_not_verified');
  end if;
  begin
    insert into public.prize_claims (win_date, user_id, recipient_name, address, phone)
    values (p_win_date, v_uid, trim(p_name), trim(p_address), v_phone);
  exception
    when unique_violation then return json_build_object('ok', false, 'reason', 'already_claimed');
    when check_violation then return json_build_object('ok', false, 'reason', 'bad_input');
  end;
  return json_build_object('ok', true);
end; $$;

-- 관리자: 상품 신청 목록 보기 / 보냄 표시
create or replace function public.admin_prize_claims() returns table (
  win_date date, nickname text, recipient_name text, phone text, address text, status text, created_at timestamptz)
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_admin() then return; end if;
  return query select c.win_date, p.nickname, c.recipient_name, c.phone, c.address, c.status, c.created_at
    from public.prize_claims c left join public.profiles p on p.id = c.user_id order by c.win_date desc;
end; $$;

create or replace function public.admin_mark_prize_sent(p_win_date date) returns json
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then return json_build_object('ok', false, 'reason', 'not_admin'); end if;
  update public.prize_claims set status = 'sent' where win_date = p_win_date;
  return json_build_object('ok', found);
end; $$;

revoke execute on function public.my_prizes(), public.claim_prize(date, text, text),
  public.admin_prize_claims(), public.admin_mark_prize_sent(date) from public, anon;
grant execute on function public.my_prizes(), public.claim_prize(date, text, text),
  public.admin_prize_claims(), public.admin_mark_prize_sent(date) to authenticated;

notify pgrst, 'reload schema';
