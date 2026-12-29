-- 원픽리그 2단계: 로그인 버전 화면이 실제 사이트(main)에 올라간 다음에만 실행하세요.
-- 기기 ID로 글·투표·신고하던 예전 길을 막고, 사진 올리기도 로그인한 사람만 되게 합니다.

revoke execute on function public.submit_story(text, text, text, text, text) from public, anon, authenticated;
revoke execute on function public.cast_vote(bigint, text, text) from public, anon, authenticated;
revoke execute on function public.report_story(bigint, text) from public, anon, authenticated;
revoke execute on function public.report_story(bigint, text, text) from public, anon, authenticated;
-- 주소창 관리자 비밀번호 방식 끄기 (이제 관리자 계정으로 로그인해서 삭제)
revoke execute on function public.delete_story(bigint, text) from public, anon, authenticated;

-- 글 목록에서 기기 ID 칸은 안 보이게 (필요한 칸만 공개)
revoke select on public.stories from anon, authenticated;
grant select (id, tag, author, text, image_url, ups, downs, created_at, reports, is_hidden, report_locked, user_id)
  on public.stories to anon, authenticated;

-- 사진 올리기: 로그인한 사람만
drop policy if exists "누구나 사진 올리기" on storage.objects;
drop policy if exists story_images_auth_upload on storage.objects;
create policy story_images_auth_upload on storage.objects for insert to authenticated
  with check (bucket_id = 'story-images');

notify pgrst, 'reload schema';

-- 되돌리기 (필요할 때만):
-- grant execute on function public.submit_story(text, text, text, text, text), public.cast_vote(bigint, text, text),
--   public.report_story(bigint, text), public.report_story(bigint, text, text), public.delete_story(bigint, text) to anon, authenticated;
-- grant select on public.stories to anon, authenticated;
-- drop policy if exists story_images_auth_upload on storage.objects;
-- create policy "누구나 사진 올리기" on storage.objects for insert to public with check (bucket_id = 'story-images');
