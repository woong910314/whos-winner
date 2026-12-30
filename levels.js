// 원픽리그: 활동 레벨 (글 · 댓글 · 업다운 투표를 많이 하면 레벨이 올라감)
// index.html 본문 스크립트 다음에 읽힙니다. 그 스크립트의 db, me, stories, render 등을 사용합니다.
// 서버에 레벨 함수가 아직 없으면 아무것도 표시하지 않고 조용히 넘어갑니다.

const levelMap = {};          // 소문자 닉네임 -> { level, name }
const levelRequested = new Set();
let levelsAvailable = true;
let myLevelInfo = null;

function levelBadge(nickname) {
  if (!nickname) return '';
  const lv = levelMap[String(nickname).toLowerCase()];
  if (!lv) return '';
  const n = Math.max(1, Math.min(10, Number(lv.level) || 1));
  return `<span class="lv-badge lv-${n}" title="활동 레벨">Lv.${n} ${escapeHtml(lv.name || '')}</span>`;
}

// 화면에 보이는 닉네임 중 아직 레벨을 모르는 것만 서버에 물어봄
function visibleNicknames() {
  const names = new Set();
  (stories || []).forEach(s => { if (s.user_id && s.author) names.add(s.author); });
  Object.keys(commentsCache || {}).forEach(id => (commentsCache[id] || []).forEach(c => { if (c.author) names.add(c.author); }));
  if (me && me.nickname) names.add(me.nickname);
  return [...names];
}

let levelFetchTimer = null;
function queueLevelFetch() {
  if (!levelsAvailable) return;
  const missing = visibleNicknames().filter(n => !levelRequested.has(n.toLowerCase()));
  if (!missing.length) return;
  clearTimeout(levelFetchTimer);
  levelFetchTimer = setTimeout(() => fetchLevels(missing), 50);
}

async function fetchLevels(names) {
  const batch = names.slice(0, 200);
  batch.forEach(n => levelRequested.add(n.toLowerCase()));
  const { data, error } = await db.rpc('levels_for', { p_nicknames: batch });
  if (error) {
    // 함수가 아직 데이터베이스에 없으면 레벨 기능을 끔 (사이트는 그대로 동작)
    if (error.code === 'PGRST202' || error.code === '42883') levelsAvailable = false;
    batch.forEach(n => levelRequested.delete(n.toLowerCase()));
    return;
  }
  let changed = false;
  (data || []).forEach(r => {
    const k = String(r.nickname).toLowerCase();
    const prev = levelMap[k];
    if (!prev || prev.level !== r.level) changed = true;
    levelMap[k] = { level: r.level, name: r.level_name };
    if (me.nickname && k === me.nickname.toLowerCase() && !myLevelInfo) myLevelInfo = { level: r.level, level_name: r.level_name };
  });
  if (changed) render();
}

// 다시 그릴 때마다 새로 보이는 닉네임의 레벨을 가져옴
(function wrapRender() {
  const orig = window.render;
  if (typeof orig !== 'function') return;
  window.render = function () { orig.apply(this, arguments); queueLevelFetch(); };
})();

// ─── 내 레벨 ───
async function loadMyLevel() {
  if (!levelsAvailable || !me.user || !me.nickname) return null;
  const { data, error } = await db.rpc('my_level');
  if (error) { if (error.code === 'PGRST202' || error.code === '42883') levelsAvailable = false; return null; }
  if (!data || !data.ok) return null;
  myLevelInfo = data;
  levelMap[me.nickname.toLowerCase()] = { level: data.level, name: data.level_name };
  levelRequested.add(me.nickname.toLowerCase());
  return data;
}

// 글 · 댓글 · 투표 뒤에 레벨이 올랐으면 알려줌
async function checkLevelUp() {
  if (!me.user || !me.nickname) return;
  const before = myLevelInfo ? myLevelInfo.level : null;
  const d = await loadMyLevel();
  if (!d) return;
  if (before !== null && d.level > before) {
    showToast(`🎉 레벨 업! Lv.${d.level} ${d.level_name}이(가) 되었어요.`);
  }
  render();
}

['castVote', 'submitStory', 'submitComment', 'removeComment'].forEach(name => {
  const orig = window[name];
  if (typeof orig !== 'function') return;
  window[name] = async function () {
    const r = await orig.apply(this, arguments);
    checkLevelUp();
    return r;
  };
});

// 로그인 상태가 바뀌면 내 레벨도 다시 읽음 (처음 레벨 기준점으로 씀)
(function wrapRefreshMe() {
  const orig = window.refreshMe;
  if (typeof orig !== 'function') return;
  window.refreshMe = async function () {
    const r = await orig.apply(this, arguments);
    myLevelInfo = null;
    if (me.user && me.nickname) await loadMyLevel();
    return r;
  };
})();

function levelBoxHtml(d) {
  if (!d) return '<div class="lv-box-sub">레벨 정보를 불러오지 못했어요.</div>';
  const cur = Number(d.points) || 0;
  const lo = Number(d.level_min) || 0;
  const hi = d.next_min == null ? null : Number(d.next_min);
  const pct = hi == null ? 100 : Math.max(0, Math.min(100, Math.round((cur - lo) * 100 / Math.max(1, hi - lo))));
  const r = d.rules || {};
  return `
    <div class="lv-box-top"><span class="lv-badge lv-${Number(d.level) || 1}">Lv.${Number(d.level) || 1} ${escapeHtml(d.level_name || '')}</span>
      <span class="lv-box-pts">${cur}점</span></div>
    <div class="lv-bar"><div class="lv-bar-fill" style="width:${pct}%"></div></div>
    <div class="lv-box-sub">${hi == null ? '가장 높은 레벨이에요!' : `다음 레벨 Lv.${Number(d.next_level)} ${escapeHtml(d.next_name || '')}까지 ${hi - cur}점 남았어요.`}</div>
    <div class="lv-box-today">오늘 점수 받은 댓글 ${Number(d.today_comments) || 0}/${Number(d.comment_daily_cap) || 0}개 · 투표 ${Number(d.today_votes) || 0}/${Number(d.vote_daily_cap) || 0}번</div>
    <details class="lv-rules"><summary>점수는 이렇게 쌓여요</summary>
      <div>· 글 쓰기 ${Number(r.post) || 0}점 (하루 1개)</div>
      <div>· 댓글 ${Number(r.comment) || 0}점, 하루 ${Number(d.comment_daily_cap) || 0}개까지</div>
      <div>· 업다운 투표 ${Number(r.vote) || 0}점, 하루 ${Number(d.vote_daily_cap) || 0}번까지</div>
      <div>· ${Number(r.comment_min_len) || 0}글자 미만 댓글, 같은 글에 단 두 번째 댓글부터, 내 글에 단 댓글은 점수가 없어요.</div>
      <div>· 지워진 글과 댓글은 점수도 같이 빠져요. 레벨은 1등 순위와 상품에는 영향이 없어요.</div>
    </details>`;
}

(function wrapAccountModal() {
  const orig = window.openAccountModal;
  if (typeof orig !== 'function') return;
  window.openAccountModal = async function () {
    orig.apply(this, arguments);
    if (!levelsAvailable) return;
    let box = document.getElementById('accLevel');
    if (!box) {
      const sub = document.querySelector('#accountModal .acc-sub');
      if (!sub) return;
      sub.insertAdjacentHTML('afterend', '<div id="accLevel" class="lv-box"></div>');
      box = document.getElementById('accLevel');
    }
    box.innerHTML = '<div class="lv-box-sub">레벨을 불러오는 중…</div>';
    const d = await loadMyLevel();
    if (!levelsAvailable) { box.remove(); return; }
    box.innerHTML = levelBoxHtml(d);
  };
})();

(function addLevelCss() {
  const css = `
  .lv-badge { display:inline-block; font-size:10px; font-weight:800; padding:2px 6px; border-radius:999px; margin-left:4px; white-space:nowrap; vertical-align:middle; background:#eef2f7; color:#4b5563; }
  .lv-badge.lv-2, .lv-badge.lv-3 { background:#e8f7ee; color:#15803d; }
  .lv-badge.lv-4, .lv-badge.lv-5 { background:#e8f1ff; color:#1d4ed8; }
  .lv-badge.lv-6, .lv-badge.lv-7 { background:#f3e8ff; color:#7e22ce; }
  .lv-badge.lv-8, .lv-badge.lv-9 { background:#fff1e6; color:#c2410c; }
  .lv-badge.lv-10 { background:linear-gradient(90deg,#fde68a,#fca5a5); color:#7c2d12; }
  .cm-author .lv-badge { margin-left:2px; margin-right:2px; }
  .lv-box { border:1px solid #e5e7eb; border-radius:14px; padding:12px; margin-bottom:12px; }
  .lv-box-top { display:flex; align-items:center; justify-content:space-between; margin-bottom:8px; }
  .lv-box-top .lv-badge { font-size:13px; margin-left:0; padding:4px 10px; }
  .lv-box-pts { font-weight:800; font-size:15px; }
  .lv-bar { height:8px; background:#f1f3f5; border-radius:999px; overflow:hidden; margin-bottom:6px; }
  .lv-bar-fill { height:100%; background:#3182f6; border-radius:999px; }
  .lv-box-sub { font-size:13px; color:#4b5563; }
  .lv-box-today { font-size:12px; color:#6b7280; margin-top:4px; }
  .lv-rules { font-size:12px; color:#6b7280; margin-top:8px; line-height:1.6; }
  .lv-rules summary { cursor:pointer; font-weight:700; color:#4b5563; }`;
  const st = document.createElement('style'); st.textContent = css; document.head.appendChild(st);
})();
