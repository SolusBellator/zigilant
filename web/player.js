"use strict";

/**
 * Every game this device has joined, by room code: { token, name, title }.
 * Scanning the QR code again, or entering the room code, leads back in.
 */
const joined = {
  all() {
    try { return JSON.parse(store.get("games")) || {}; } catch { return {}; }
  },
  put(code, entry) {
    const all = joined.all();
    all[code] = entry;
    store.set("games", JSON.stringify(all));
  },
  /** The game is gone, or this player left or was removed. */
  drop(gone) {
    const all = joined.all();
    for (const code of Object.keys(all)) if (all[code].token === gone) delete all[code];
    store.set("games", JSON.stringify(all));
  },
};

let token = store.get("player"); // the game on screen
// Someone without a phone is using a personal code on this device. Their
// token is kept only here, never saved.
let borrowed = false;
let enteringCode = false;
let me = null;
let role = null; // only set while the role is on screen
let others = null; // what "show other murderers" found, while the role is shown
let hideAt = 0;
let countdown = null;
let away = false; // the page is off screen, so the role is covered
let poller = null;
let etag = null; // of the last answer, to wait for the next change

const views = ["join-view", "code-view", "wait-view", "drawn-view", "role-view", "seen-view"];

function show(view) {
  for (const v of views) $(v).hidden = v !== view;
  if (view !== "join-view") $("joined-panel").hidden = true;
}

/** Where each remembered game stands, by room code, as the server said. */
let joinedStates = {};

function renderJoinedGames() {
  const all = joined.all();
  const codes = Object.keys(all);
  $("joined-panel").hidden = codes.length === 0;
  $("joined").replaceChildren(...codes.map((code) => {
    const details = [t().as_name(all[code].name)];
    if (joinedStates[code]) details.push(gameState(joinedStates[code]));
    return h("li", null,
      h("div", { class: "name" },
        h("div", null, all[code].title || formatCode(code)),
        h("div", { class: "seen" }, details.join(" · ")),
      ),
      h("button", { class: "secondary", type: "button", onclick: () => openGame(all[code].token) }, t().open_game),
    );
  }));
}

function gameState(state) {
  const text = state.state === "waiting" ? t().state_waiting
    : state.state === "drawn" ? t().state_drawn
    : t().state_seen;
  return state.round > 1 ? t().round(state.round) + " · " + text : text;
}

/** Asks the server about every remembered game; forgets the ones that are gone. */
async function refreshJoinedGames() {
  const all = joined.all();
  await Promise.all(Object.keys(all).map(async (code) => {
    const res = await api("GET", "/api/me", all[code].token);
    if (res.status === 401) return joined.drop(all[code].token);
    if (!res.ok) return;
    joinedStates[code] = res.data;
    joined.put(code, { token: all[code].token, name: res.data.name, title: res.data.title });
  }));
  render();
}

/** Shows one of this device's games. */
function openGame(gameToken) {
  showError(null);
  token = gameToken;
  store.set("player", token);
  me = null;
  stopRole();
  startPolling();
  render();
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
    if (away) return show(null);
    $("role").textContent = role ? t().murderer : t().not_murderer;
    $("show-others").hidden = !role || !me.share_murderers || others !== null;
    $("other-murderers").hidden = others === null;
    if (others !== null) $("other-murderers").textContent = others;
    $("countdown").textContent = t().hidden_in(Math.max(0, Math.ceil((hideAt - Date.now()) / 1000)));
    return show("role-view");
  }
  if (enteringCode) return show("code-view");
  if (!token) {
    renderJoinedGames();
    return show("join-view");
  }
  if (!me) return show(null);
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

/** Away from the game on screen; it stays remembered (see `joined`). */
function close() {
  if (borrowed) return endBorrowing();
  token = null;
  me = null;
  stopRole();
  store.set("player", null);
  if (poller) poller.stop();
  render();
  refreshJoinedGames();
}

/** The game is over for this device: left, removed or deleted. */
function forget() {
  if (!borrowed) joined.drop(token);
  close();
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
  if (!borrowed) joined.put(me.code, { token, name: me.name, title: me.title });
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
  role = res.data.role === "murderer";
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
  others = null;
  // The server only notices the end of the 30 seconds on the next request.
  if (me && me.state === "showing") me.state = "seen";
}

$("join-form").onsubmit = async (e) => {
  e.preventDefault();
  // Already in this game on this device: back in, under the same name.
  const code = $("code").value.replace(/\s/g, "");
  const known = joined.all()[code];
  if (known) return openGame(known.token);

  const button = e.submitter;
  button.disabled = true;
  const res = await api("POST", "/api/join", null, { code, name: $("name").value });
  button.disabled = false;
  if (!res.ok) return showError(res.data.error);
  openGame(res.data.token);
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
  enteringCode = false;
  // A code to come back: this device is in the game again for good.
  if (res.data.keep) return openGame(res.data.token);
  if (poller) poller.stop();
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

$("show-others").onclick = async () => {
  const res = await api("POST", "/api/me/murderers", token);
  if (!res.ok) return showError(res.data.error);
  const names = res.data.names;
  others = names.length === 0 ? t().only_murderer : t().other_murderers(names);
  render();
};

$("hide-role").onclick = () => {
  stopRole();
  render();
  api("POST", "/api/me/hide", token);
};

$("new-game").onclick = close;

// The app switcher keeps a picture of the page, and the back button can bring
// an old one back. So the role is covered whenever the page is off screen;
// back within the 30 seconds, it shows again.
function cover() {
  away = true;
  render();
}
function uncover() {
  away = false;
  if (role !== null && Date.now() >= hideAt) stopRole();
  render();
}
document.addEventListener("visibilitychange", () => (document.hidden ? cover() : uncover()));
window.addEventListener("pagehide", cover);
window.addEventListener("pageshow", uncover);

// A QR code (or link) for a game this device is already in leads straight back.
const params = new URLSearchParams(location.search);
const linked = (params.get("code") || "").replace(/\s/g, "");
const known = joined.all()[linked];
if (known) {
  token = known.token;
  store.set("player", token);
} else if (linked) {
  // A new game: its join form, while the others stay remembered.
  token = null;
  store.set("player", null);
  $("code").value = linked;
  $("name").focus();
}

onLanguage = render;
render();
if (token) startPolling(); else refreshJoinedGames();
