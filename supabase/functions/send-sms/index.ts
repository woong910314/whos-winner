// 원픽리그 문자 인증 보내기 (Supabase "Send SMS Hook"으로 연결)
// Supabase가 인증번호를 만들면 이 함수를 부르고, 이 함수가 문자 회사로 보냅니다.
// 문자 회사를 바꾸려면 SMS_PROVIDER 값과 아래 send 함수 하나만 바꾸면 됩니다. 상품 신청 흐름은 그대로예요.
//
// 필요한 비밀값 (Supabase > Edge Functions > Secrets 에만 넣기, 채팅·코드에 쓰지 않기)
//   SEND_SMS_HOOK_SECRET : Supabase Auth Hooks 화면에서 만든 비밀값 (v1,whsec_... 형태)
//   SMS_PROVIDER         : solapi (기본값)
//   SOLAPI_API_KEY, SOLAPI_API_SECRET : 솔라피 API 키
//   SMS_FROM             : 솔라피에 등록한 보내는 번호 (예: 01012345678)
// 배포할 때 "Verify JWT"는 꺼야 합니다. 대신 아래에서 Supabase 서명을 확인합니다.

import { Webhook } from "https://esm.sh/standardwebhooks@1.0.0";

const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json" } });

// +821012345678 / 821012345678 -> 01012345678
function toKoreanLocal(phone: string): string {
  const digits = phone.replace(/\D/g, "");
  return digits.startsWith("82") ? "0" + digits.slice(2) : digits;
}

async function hmacHex(secret: string, data: string): Promise<string> {
  const key = await crypto.subtle.importKey("raw", new TextEncoder().encode(secret), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const sig = await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(data));
  return [...new Uint8Array(sig)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

async function sendSolapi(to: string, text: string): Promise<{ ok: boolean; detail?: string }> {
  const apiKey = Deno.env.get("SOLAPI_API_KEY"), apiSecret = Deno.env.get("SOLAPI_API_SECRET"), from = Deno.env.get("SMS_FROM");
  if (!apiKey || !apiSecret || !from) return { ok: false, detail: "solapi_not_configured" };
  const date = new Date().toISOString();
  const salt = crypto.randomUUID().replace(/-/g, "");
  const signature = await hmacHex(apiSecret, date + salt);
  const r = await fetch("https://api.solapi.com/messages/v4/send", {
    method: "POST",
    headers: {
      "Content-Type": "application/json",
      Authorization: `HMAC-SHA256 apiKey=${apiKey}, date=${date}, salt=${salt}, signature=${signature}`,
    },
    body: JSON.stringify({ message: { to: toKoreanLocal(to), from: from.replace(/\D/g, ""), text } }),
  });
  if (!r.ok) return { ok: false, detail: `solapi_http_${r.status}` };
  return { ok: true };
}

const providers: Record<string, (to: string, text: string) => Promise<{ ok: boolean; detail?: string }>> = {
  solapi: sendSolapi,
};

Deno.serve(async (req) => {
  const secret = (Deno.env.get("SEND_SMS_HOOK_SECRET") ?? "").replace("v1,whsec_", "");
  if (!secret) return json({ error: { http_code: 500, message: "hook secret missing" } }, 500);
  const payload = await req.text();
  let event: { user: { phone: string }; sms: { otp: string } };
  try {
    event = new Webhook(secret).verify(payload, Object.fromEntries(req.headers)) as typeof event;
  } catch (_e) {
    return json({ error: { http_code: 401, message: "invalid signature" } }, 401);
  }
  const send = providers[Deno.env.get("SMS_PROVIDER") ?? "solapi"];
  if (!send) return json({ error: { http_code: 500, message: "unknown provider" } }, 500);
  const res = await send(event.user.phone, `[원픽리그] 인증번호 ${event.sms.otp} (상품 신청 본인 확인용)`);
  if (!res.ok) return json({ error: { http_code: 502, message: `sms send failed: ${res.detail}` } }, 502);
  return json({});
});
