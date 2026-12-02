"use strict";

let token = store.get("player");
// Someone without a phone is using a personal code on this device. Their
// token is kept only here, never saved.
let borrowed = false;
let enteringCode = false;
let me = null;
let role = null; // only set while the role is on screen
let hideAt = 0;
let countdown = null;
let poller = null;
let etag = null; // of the last answer, to wait for the next change

const views = ["join-view", "code-view", "wait-view", "drawn-view", "role-view", "seen-view"];

function show(view) {
  for (const v of views) $(v).hidden = v !== view;
}

function showError(code) {
  $("error").hidden = code == null;
  if (code != null) $("error").textContent = errorText(code);
}

function render() {
  $("storage-warning").hidden = borrowed || !token || store.works();
  $("use-code-row").hidden = borrowed || enteringCode || role !== null;
  $("borrow-done-row").hidden = !borrowed || role !== null;
  $("leave").hidden = borrowed;
  $("new-game").hidden = borrowed;
  // Nothing else on screen while a role is shown.
  $("faq").hidden = role !== null;

  if (role !== null) {
    $("role").textContent = role ? t().murderer : t().not_murderer;
    $("countdown").textContent = t().hidden_in(Math.max(0, Math.ceil((hideAt - Date.now()) / 1000)));
    return show("role-view");
  }
  if (enteringCode) return show("code-view");
  if (!token || !me) return show(token ? null : "join-view");
  switch (me.state) {
    case "waiting":
      $("hello").textContent = t().hello(me.name);
      $("game-title").textContent = me.title;
      $("game-title").hidden = !me.title;
      $("player-count").textContent = t().players(me.players);
      $("round-info").textContent = t().round_waiting(me.round);
      $("round-info").hidden = me.round === 1;
      $("wait-text").textContent = borrowed ? t().borrowed_wait : t().wait;
      return show("wait-view");
    case "drawn":
      $("drawn-title").textContent = me.round === 1 ? t().drawn_title : t().drawn_title_round(me.round);
      return show("drawn-view");
    case "showing": return show(null); // reveal() is on its way
    default: return show("seen-view");
  }
}

/** Back to this device's own game, if it has one. */
function endBorrowing() {
  borrowed = false;
  enteringCode = false;
  token = store.get("player");
  me = null;
  stopRole();
  if (poller) poller.stop();
  if (token) startPolling();
  render();
}

function forget() {
  if (borrowed) return endBorrowing();
  token = null;
  me = null;
  stopRole();
  store.set("player", null);
  if (poller) poller.stop();
  render();
}

async function refresh() {
  if (!token) return false;
  const asked = token;
  const res = await api("GET", waitFor("/api/me", etag), token);
  // Someone else's code was entered (or the game left) meanwhile.
  if (token !== asked) return true;
  if (res.status === 401) {
    forget();
    showError("unknown_token");
    return false;
  }
  if (!res.ok) {
    showError(res.data.error);
    return false;
  }
  etag = res.etag;
  showError(null);
  // A new round: the role on screen is no longer valid.
  if (me && res.data.round !== me.round) stopRole();
  me = res.data;
  // Someone with a personal code checks once; everyone else keeps watching
  // for the draw and for new rounds.
  if (borrowed && poller) poller.stop();
  if (me.state === "showing" && role === null) return reveal();
  render();
}

function startPolling() {
  if (poller) poller.stop();
  etag = null;
  poller = poll(refresh);
}

async function reveal() {
  const res = await api("POST", "/api/me/reveal", token);
  if (!res.ok) {
    if (res.data.error === "already_seen") me.state = "seen";
    else showError(res.data.error);
    return render();
  }
  me.state = "seen";
  role = res.data.murderer;
  // Counted on this device's clock, so a wrong clock doesn't matter.
  hideAt = Date.now() + res.data.seconds * 1000;
  clearInterval(countdown);
  countdown = setInterval(() => {
    if (Date.now() >= hideAt) stopRole();
    render();
  }, 250);
  render();
}

function stopRole() {
  clearInterval(countdown);
  countdown = null;
  role = null;
}

$("join-form").onsubmit = async (e) => {
  e.preventDefault();
  const button = e.submitter;
  button.disabled = true;
  const res = await api("POST", "/api/join", null, { code: $("code").value, name: $("name").value });
  button.disabled = false;
  if (!res.ok) return showError(res.data.error);
  showError(null);
  token = res.data.token;
  store.set("player", token);
  startPolling();
};

$("use-code").onclick = () => {
  showError(null);
  enteringCode = true;
  $("personal-code").value = "";
  render();
  $("personal-code").focus();
};

$("code-cancel").onclick = () => {
  showError(null);
  enteringCode = false;
  render();
};

$("code-form").onsubmit = async (e) => {
  e.preventDefault();
  const button = e.submitter;
  button.disabled = true;
  const res = await api("POST", "/api/code", null, { code: $("personal-code").value });
  button.disabled = false;
  if (!res.ok) return showError(res.data.error);
  showError(null);
  $("personal-code").value = "";
  if (poller) poller.stop();
  enteringCode = false;
  borrowed = true;
  token = res.data.token;
  me = null;
  stopRole();
  etag = null;
  refresh();
};

$("borrow-done").onclick = endBorrowing;

$("leave").onclick = async () => {
  if (!confirm(t().leave_confirm)) return;
  const res = await api("POST", "/api/me/leave", token);
  if (!res.ok && res.status !== 401) return showError(res.data.error);
  forget();
};

$("show-role").onclick = reveal;

$("hide-role").onclick = () => {
  stopRole();
  render();
  api("POST", "/api/me/hide", token);
};

$("new-game").onclick = forget;

const params = new URLSearchParams(location.search);
if (params.get("code")) {
  $("code").value = params.get("code");
  if (!token) $("name").focus();
}

onLanguage = render;
render();
if (token) startPolling();
