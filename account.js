// 원픽리그: 계정 관리 · 회원 탈퇴 · 사용자 차단 · 댓글 신고 · 약관 동의
// index.html 본문 스크립트보다 먼저 읽히고, 함수는 그 스크립트의 db, me, showToast 등을 사용합니다.

const TERMS_VERSION = '2026-12-29';
const blockedUsers = new Set();
let _targetCommentId = null;

function isBlockedUser(uid) { return !!uid && blockedUsers.has(uid); }

async function loadBlocks() {
  blockedUsers.clear();
  if (!me.user) return;
  const { data, error } = await db.rpc('my_blocks');
  if (!error) (data || []).forEach(b => blockedUsers.add(b.user_id));
}

// ─── 처음 실행할 때 약관 동의 (건너뛸 수 없음) ───
function hasLocalConsent() {
  try { return localStorage.getItem('opl_terms_agreed') === TERMS_VERSION; } catch (e) { return false; }
}
function openConsentGate() {
  document.getElementById('consentAge').checked = false;
  document.getElementById('consentTerms').checked = false;
  updateConsentBtn();
  document.getElementById('consentModal').classList.add('open');
}
function updateConsentBtn() {
  const ok = document.getElementById('consentAge').checked && document.getElementById('consentTerms').checked;
  document.getElementById('consentGo').disabled = !ok;
}
function acceptConsent() {
  try { localStorage.setItem('opl_terms_agreed', TERMS_VERSION); } catch (e) {}
  document.getElementById('consentModal').classList.remove('open');
  if (me.user && me.nickname) syncTermsConsent();
}
// 로그인한 계정에는 동의한 시각을 서버에 남김 (한 번만)
async function syncTermsConsent() {
  if (!hasLocalConsent()) return openConsentGate();
  const { data, error } = await db.rpc('my_terms_status');
  if (error || (data && data.agreed_at)) return;
  await db.rpc('agree_terms');
}

// ─── 내 계정 창 ───
function openAccountModal() {
  document.getElementById('accNick').textContent = me.nickname || '';
  document.getElementById('accountModal').classList.add('open');
}
function closeAccountModal() { document.getElementById('accountModal').classList.remove('open'); }
function doLogout() { closeAccountModal(); db.auth.signOut(); showToast('로그아웃했어요.'); }

// ─── 차단 ───
async function blockStoryAuthor(storyId) {
  if (!requireLogin(false)) return;
  const s = stories.find(x => Number(x.id) === Number(storyId));
  if (!s || !s.user_id) return showToast('이 글은 차단할 수 없어요.');
  if (!confirm(`${s.author}님을 차단할까요?\n차단하면 이분의 글과 댓글이 나에게 보이지 않아요. 내 계정에서 언제든 풀 수 있어요.`)) return;
  const { data, error } = await db.rpc('block_user', { p_user_id: s.user_id });
  if (error || !data || !data.ok) return showToast('차단하지 못했어요.');
  blockedUsers.add(s.user_id);
  showToast('차단했어요.');
  render();
}
async function blockCommentAuthor(storyId, commentId) {
  if (!requireLogin(false)) return;
  if (!confirm('이 댓글을 쓴 사람을 차단할까요?\n차단하면 이분의 글과 댓글이 나에게 보이지 않아요.')) return;
  const { data, error } = await db.rpc('block_comment_author', { p_comment_id: commentId });
  if (error || !data || !data.ok) return showToast('차단하지 못했어요.');
  await loadBlocks();
  showToast('차단했어요.');
  await loadComments(storyId);
}
async function openBlockList() {
  const { data, error } = await db.rpc('my_blocks');
  const box = document.getElementById('blockList');
  if (error) { box.innerHTML = '<div class="empty">목록을 불러오지 못했어요.</div>'; }
  else {
    const rows = data || [];
    box.innerHTML = rows.length ? rows.map(r => `<div class="acc-row">
        <span>${escapeHtml(r.nickname)}</span>
        <button class="adm-act" style="flex:0 0 auto;" onclick="unblock('${escapeHtml(r.user_id)}')">차단 풀기</button>
      </div>`).join('') : '<div class="empty">차단한 사람이 없어요.</div>';
  }
  document.getElementById('blockModal').classList.add('open');
}
function closeBlockList() { document.getElementById('blockModal').classList.remove('open'); }
async function unblock(uid) {
  const { data, error } = await db.rpc('unblock_user', { p_user_id: uid });
  if (error || !data || !data.ok) return showToast('차단을 풀지 못했어요.');
  blockedUsers.delete(uid);
  showToast('차단을 풀었어요.');
  openBlockList(); fetchStories();
}

// ─── 댓글 신고 (글 신고와 같은 이유 선택 창을 씀) ───
function reportComment(commentId) {
  if (!requireLogin(false)) return;
  _targetCommentId = commentId;
  document.getElementById('reportModal').classList.add('open');
}
async function submitCommentReport(reason) {
  const id = _targetCommentId;
  _targetCommentId = null;
  closeReportModal();
  const { data, error } = await db.rpc('report_comment', { p_comment_id: id, p_reason: reason });
  if (error) return showToast('신고 오류: ' + error.message);
  if (!data || !data.ok) return showToast(data && data.reason === 'already_reported' ? '이미 신고하신 댓글이에요.' : '신고하지 못했어요.');
  showToast('신고가 접수되었습니다.');
}
// 관리자 창 아래에 신고된 댓글 목록을 붙임
async function appendReportedComments() {
  const { data, error } = await db.rpc('admin_reported_comments');
  if (error) return;
  const rows = data || [];
  const html = rows.length ? rows.map(r => `<div style="padding:12px; border:1px solid #e5e7eb; border-radius:12px;">
      <div style="font-size:12px; color:#6b7280; margin-bottom:4px;">댓글 · ${escapeHtml(r.author)} · 신고 ${Number(r.reports) || 0}번</div>
      <div style="font-size:14px; line-height:1.45; margin-bottom:4px;">${escapeHtml(r.body)}</div>
      <div style="font-size:12px; color:#9ca3af; margin-bottom:8px;">신고 이유: ${(r.reasons || []).map(escapeHtml).join(', ')}</div>
      <button class="adm-act adm-del" onclick="adminDeleteComment(${Number(r.id)})">댓글 삭제</button>
    </div>`).join('') : '<div class="empty">신고된 댓글이 없어요.</div>';
  document.getElementById('adminList').insertAdjacentHTML('beforeend',
    `<div style="font-size:14px; font-weight:800; margin:12px 0 4px;">신고된 댓글</div>${html}`);
}
async function adminDeleteComment(commentId) {
  if (!confirm('이 댓글을 삭제할까요?')) return;
  const { data, error } = await db.rpc('delete_comment', { p_comment_id: commentId });
  if (error || !data || !data.ok) return showToast('삭제하지 못했어요.');
  showToast('댓글을 삭제했어요.'); openAdminPanel(); fetchStories();
}

// ─── 회원 탈퇴 ───
function openDeleteAccount() {
  closeAccountModal();
  document.getElementById('delConfirmInput').value = '';
  document.getElementById('deleteModal').classList.add('open');
}
function closeDeleteAccount() { document.getElementById('deleteModal').classList.remove('open'); }
async function deleteMyAccount() {
  if (!me.user) return;
  if (document.getElementById('delConfirmInput').value.trim() !== '탈퇴') return showToast('확인 칸에 "탈퇴"라고 적어 주세요.');
  const btn = document.getElementById('delGo'); btn.disabled = true; btn.textContent = '지우는 중...';
  try {
    // 1) 내가 올린 사진 파일 지우기 (계정번호 폴더)
    const folder = me.user.id;
    const { data: files } = await db.storage.from('story-images').list(folder, { limit: 1000 });
    const paths = (files || []).map(f => `${folder}/${f.name}`);
    if (paths.length) await db.storage.from('story-images').remove(paths);
    // 2) 글·댓글·투표·닉네임·계정 지우기
    const { data, error } = await db.rpc('delete_my_account');
    if (error || !data || !data.ok) return showToast('탈퇴하지 못했어요. 잠시 뒤 다시 해 보시거나 문의해 주세요.');
    closeDeleteAccount();
    await db.auth.signOut({ scope: 'local' });
    showToast('탈퇴가 끝났어요. 그동안 고마웠어요.');
  } finally {
    btn.disabled = false; btn.textContent = '탈퇴하기';
  }
}

// ─── 창 HTML과 스타일 (페이지가 읽히면 붙임) ───
document.addEventListener('DOMContentLoaded', () => {
  const css = `
  .legal-foot { padding: 18px 16px 8px; text-align: center; font-size: 12px; color: #8b95a1; line-height: 1.9; }
  .legal-foot a { color: #6b7684; text-decoration: none; }
  .block-btn { margin-top: 2px; }
  .acc-box { background:#fff; width:100%; max-width:420px; border-radius:20px; padding:22px 20px; margin:auto; max-height:85vh; overflow-y:auto; }
  .acc-title { font-size:17px; font-weight:800; margin-bottom:6px; }
  .acc-sub { font-size:13px; color:#6b7280; margin-bottom:14px; line-height:1.55; }
  .acc-item { display:block; width:100%; text-align:left; padding:13px 14px; border:1px solid #e5e7eb; border-radius:12px; background:#fff; font-size:14px; font-weight:600; color:#191f28; text-decoration:none; cursor:pointer; margin-bottom:8px; font-family:inherit; }
  .acc-danger { color:#e11d48; border-color:#fecdd3; }
  .acc-close { width:100%; padding:11px; border:none; border-radius:12px; background:#f3f4f6; color:#4b5563; font-weight:600; font-size:14px; margin-top:4px; cursor:pointer; font-family:inherit; }
  .acc-row { display:flex; align-items:center; justify-content:space-between; gap:8px; padding:10px 12px; border:1px solid #e5e7eb; border-radius:12px; margin-bottom:8px; font-size:14px; }
  .consent-line { display:flex; gap:10px; align-items:flex-start; font-size:14px; line-height:1.5; margin-bottom:12px; }
  .consent-line input { width:20px; height:20px; margin-top:1px; flex:0 0 auto; }
  .consent-go { width:100%; padding:13px; border:none; border-radius:12px; background:#3182f6; color:#fff; font-weight:800; font-size:15px; cursor:pointer; font-family:inherit; }
  .consent-go:disabled { background:#c9d4e3; cursor:default; }`;
  const st = document.createElement('style'); st.textContent = css; document.head.appendChild(st);

  document.body.insertAdjacentHTML('beforeend', `
<div class="modal-bg" id="accountModal" onclick="if(event.target.id==='accountModal') closeAccountModal()" style="z-index:2100;">
  <div class="acc-box">
    <div class="acc-title">내 계정</div>
    <div class="acc-sub"><b id="accNick"></b>님으로 활동 중이에요.</div>
    <button class="acc-item" onclick="closeAccountModal(); openBlockList()">🚫 차단한 사람 관리</button>
    <a class="acc-item" href="/terms.html">📄 이용약관</a>
    <a class="acc-item" href="/privacy.html">🔒 개인정보처리방침</a>
    <a class="acc-item" href="/event-rules.html">🏆 이벤트(경품) 규칙</a>
    <button class="acc-item" onclick="doLogout()">로그아웃</button>
    <button class="acc-item acc-danger" onclick="openDeleteAccount()">회원 탈퇴</button>
    <button class="acc-close" onclick="closeAccountModal()">닫기</button>
  </div>
</div>
<div class="modal-bg" id="blockModal" onclick="if(event.target.id==='blockModal') closeBlockList()" style="z-index:2150;">
  <div class="acc-box">
    <div class="acc-title">차단한 사람</div>
    <div class="acc-sub">차단한 사람의 글과 댓글은 나에게 보이지 않아요.</div>
    <div id="blockList"></div>
    <button class="acc-close" onclick="closeBlockList()">닫기</button>
  </div>
</div>
<div class="modal-bg" id="deleteModal" onclick="if(event.target.id==='deleteModal') closeDeleteAccount()" style="z-index:2150;">
  <div class="acc-box">
    <div class="acc-title">회원 탈퇴</div>
    <div class="acc-sub">탈퇴하면 바로 지워지고 되돌릴 수 없어요.<br/>
      · 닉네임과 로그인 정보<br/>· 내가 쓴 글과 사진, 댓글<br/>· 내 투표·신고·차단 기록<br/>· 경품 신청 정보<br/>
      명예의 전당에 오른 기록은 날짜와 점수만 남고, 닉네임과 글은 "탈퇴한 회원"으로 바뀌어요.<br/>
      같은 닉네임은 다른 사람이 쓸 수 있게 돼요.</div>
    <input id="delConfirmInput" placeholder='확인을 위해 "탈퇴"라고 적어 주세요' style="width:100%; padding:12px; border:1px solid #d1d6db; border-radius:12px; font-size:15px; font-family:inherit; margin-bottom:10px;" />
    <button id="delGo" class="acc-item acc-danger" style="text-align:center;" onclick="deleteMyAccount()">탈퇴하기</button>
    <button class="acc-close" onclick="closeDeleteAccount()">취소</button>
  </div>
</div>
<div class="modal-bg" id="consentModal" style="z-index:3000;">
  <div class="acc-box">
    <div class="acc-title">원픽리그에 오신 걸 환영해요</div>
    <div class="acc-sub">시작하기 전에 아래 내용을 확인해 주세요.</div>
    <label class="consent-line"><input type="checkbox" id="consentAge" onchange="updateConsentBtn()" /> <span>만 14세 이상이에요.</span></label>
    <label class="consent-line"><input type="checkbox" id="consentTerms" onchange="updateConsentBtn()" />
      <span><a href="/terms.html" target="_blank" rel="noopener">이용약관</a>과 <a href="/privacy.html" target="_blank" rel="noopener">개인정보처리방침</a>, <a href="/event-rules.html" target="_blank" rel="noopener">이벤트 규칙</a>을 읽었고 동의해요.</span></label>
    <div class="acc-sub" style="font-size:12px;">욕설, 혐오, 음란물, 남의 개인정보를 올리면 글이 지워지고 이용이 제한될 수 있어요. 불편한 글은 신고하거나 쓴 사람을 차단할 수 있어요.</div>
    <button id="consentGo" class="consent-go" onclick="acceptConsent()" disabled>동의하고 시작하기</button>
  </div>
</div>`);

  if (!hasLocalConsent()) openConsentGate();
});
