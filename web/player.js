"use strict";

let token = store.get("player");
let me = null;
let role = null; // only set while the role is on screen
let poller = null;

const views = ["join-view", "wait-view", "drawn-view", "role-view", "seen-view"];

function show(view) {
  for (const v of views) $(v).hidden = v !== view;
}

function showError(code) {
  $("error").hidden = code == null;
  if (code != null) $("error").textContent = errorText(code);
}

function render() {
  if (role !== null) {
    $("role").textContent = role ? t().murderer : t().not_murderer;
    return show("role-view");
  }
  if (!token || !me) return show(token ? null : "join-view");
  switch (me.state) {
    case "waiting":
      $("hello").textContent = t().hello(me.name);
      $("game-title").textContent = me.title;
      $("game-title").hidden = !me.title;
      $("player-count").textContent = t().players(me.players);
      return show("wait-view");
    case "drawn": return show("drawn-view");
    default: return show("seen-view");
  }
}

function forget() {
  token = null;
  me = null;
  role = null;
  store.set("player", null);
  if (poller) poller.stop();
  render();
}

async function refresh() {
  if (!token) return;
  const res = await api("GET", "/api/me", token);
  if (res.status === 401) {
    forget();
    return showError("unknown_token");
  }
  if (!res.ok) return showError(res.data.error);
  showError(null);
  me = res.data;
  if (me.state !== "waiting") poller.stop();
  render();
}

function startPolling() {
  if (poller) poller.stop();
  poller = poll(refresh, 3000);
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

$("leave").onclick = async () => {
  if (!confirm(t().leave_confirm)) return;
  const res = await api("POST", "/api/me/leave", token);
  if (!res.ok && res.status !== 401) return showError(res.data.error);
  forget();
};

$("show-role").onclick = async () => {
  const res = await api("POST", "/api/me/reveal", token);
  if (!res.ok) {
    if (res.data.error === "already_seen") me.state = "seen";
    else showError(res.data.error);
    return render();
  }
  role = res.data.murderer;
  me.state = "seen";
  render();
};

$("hide-role").onclick = () => {
  role = null;
  render();
};

$("new-game").onclick = forget;

const params = new URLSearchParams(location.search);
if (params.get("code")) $("code").value = params.get("code");

onLanguage = render;
render();
if (token) startPolling();
