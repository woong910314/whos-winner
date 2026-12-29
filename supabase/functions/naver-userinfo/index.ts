// 네이버 로그인용 도우미 (Supabase Edge Function, 이름: naver-userinfo)
// 네이버는 사용자 정보를 { response: { id, ... } } 처럼 한 겹 감싸서 돌려줘서
// Supabase 로그인이 바로 읽지 못합니다. 이 함수가 네이버에 물어본 뒤 표준 모양(sub, name...)으로 바꿔 줍니다.
// 배포할 때 "JWT 확인(Verify JWT)"은 꺼야 합니다. Supabase 로그인 서버가 네이버 토큰을 들고 부르기 때문입니다.

const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json" } });

Deno.serve(async (req) => {
  const auth = req.headers.get("Authorization") ?? "";
  if (!/^Bearer\s+[A-Za-z0-9._~+/=-]+$/.test(auth)) return json({ error: "missing_token" }, 401);

  const r = await fetch("https://openapi.naver.com/v1/nid/me", { headers: { Authorization: auth } });
  const data = await r.json().catch(() => null);
  const u = data?.response;
  if (!r.ok || data?.resultcode !== "00" || !u?.id) return json({ error: "naver_userinfo_failed" }, 401);

  // 이메일은 넘기지 않습니다 (다른 로그인 계정과 이메일로 자동 연결되는 일을 막기 위해).
  return json({
    sub: String(u.id),
    id: String(u.id),
    name: u.nickname ?? u.name ?? null,
    nickname: u.nickname ?? null,
    picture: u.profile_image ?? null,
  });
});
