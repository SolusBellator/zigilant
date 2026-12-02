"use strict";

// Only for this tab: closing it logs out.
const tab = {
  get() { try { return sessionStorage.getItem("zigilant.session"); } catch { return null; } },
  set(value) {
    try {
      if (value == null) sessionStorage.removeItem("zigilant.session");
      else sessionStorage.setItem("zigilant.session", value);
    } catch {}
  },
};

// Games used to be remembered in the browser; that list is gone for good.
store.set("admin", null);

let session = tab.get();
let account = null; // { super, name }
let games = [];
let admins = [];
let code = null; // the open game
let game = null;
let poller = null;
let etag = null; // of the last answer, to wait for the next change
let picking = false;
let showMurderers = false;
const selected = new Set();

function showError(error) {
  $("error").hidden = error == null;
  if (error != null) $("error").textContent = errorText(error);
}

/** Like `api`, but logged-out answers lead back to the login. */
async function call(method, path, body) {
  const res = await api(method, path, session, body);
  if (res.status === 401) {
    logout(false);
    showError("not_logged_in");
  }
  return res;
}

/** Shows the error, unless `call` already went back to the login. */
function failed(res) {
  if (res.ok) return false;
  if (res.status !== 401) showError(res.data.error);
  return true;
}

function render() {
  const loggedIn = session != null && account != null;
  $("login-view").hidden = session != null;
  $("account").hidden = !loggedIn;
  $("games-view").hidden = !loggedIn || code != null;
  $("game-view").hidden = !loggedIn || code == null || game == null;
  if (!loggedIn) return;
  $("logged-in-as").textContent = t().logged_in_as(account.super ? t().super_admin : account.name);
  if (code == null) renderGames(); else if (game != null) renderGame();
}

function renderGames() {
  $("no-games").hidden = games.length > 0;
  $("games").hidden = games.length === 0;
  $("games").replaceChildren(...games.map((g) => h("li", null,
    h("a", { class: "name", href: "#" + g.code }, g.title || formatCode(g.code)),
    h("span", { class: "seen" }, formatCode(g.code)),
    h("span", { class: "seen" }, g.drawn ? t().drawn_tag : t().players(g.players)),
    h("span", { class: "seen" }, t().deleted_on(formatDate(g.deleted_at))),
  )));

  $("admins-panel").hidden = !account.super;
  if (account.super) {
    $("no-admins").hidden = admins.length > 0;
    $("admins").hidden = admins.length === 0;
    $("admins").replaceChildren(...admins.map((a) => h("li", null,
      h("span", { class: "name" }, a.name),
      h("button", {
        class: "remove", type: "button", title: t().remove, "aria-label": t().remove + ": " + a.name,
        onclick: () => removeAdmin(a),
      }, "✕"),
    )));
  }
}

function renderGame() {
  const title = game.title || formatCode(game.code);
  $("game-title").textContent = game.round > 1 ? title + " · " + t().round(game.round) : title;
  $("code").textContent = formatCode(game.code);
  $("show-link").href = "show?code=" + game.code;

  const players = game.players;
  $("player-count").textContent = t().players(players.length);
  $("no-players").hidden = players.length > 0;
  $("players").hidden = players.length === 0;

  for (const id of [...selected]) if (!players.some((p) => p.id === id)) selected.delete(id);

  $("players").replaceChildren(...players.map((p) => {
    const item = h("li", null);
    if (!game.drawn && picking) {
      const box = h("input", { type: "checkbox", "aria-label": p.name, checked: selected.has(p.id) });
      box.onchange = () => { if (box.checked) selected.add(p.id); else selected.delete(p.id); updatePick(); };
      item.append(box);
    }
    item.append(h("span", { class: "name" }, p.name));
    if (p.personal) item.append(h("span", { class: "seen" }, t().without_phone + " · " + p.personal));
    if (game.drawn) {
      if (showMurderers && p.murderer) item.append(h("span", { class: "tag" }, t().murderer_tag));
      if (p.seen) item.append(h("span", { class: "seen" }, "✓ " + t().seen));
    } else {
      item.append(h("button", {
        class: "remove", type: "button", title: t().remove, "aria-label": t().remove + ": " + p.name,
        onclick: () => removePlayer(p),
      }, "✕"));
    }
    return item;
  }));

  $("access-panel").hidden = !account.super;
  if (account.super) {
    $("no-access").hidden = admins.length > 0;
    $("access").hidden = admins.length === 0;
    $("access").replaceChildren(...admins.map((a) => {
      const box = h("input", { type: "checkbox", "aria-label": a.name, checked: game.access.includes(a.id) });
      box.onchange = () => change("/api/game/access", { admin: a.id, allowed: box.checked });
      return h("li", null, h("label", { class: "check-row" }, box, h("span", { class: "name" }, a.name)));
    }));
  }

  $("add-form").hidden = game.drawn || picking;
  $("print-row").hidden = !players.some((p) => p.personal);

  $("draw-box").hidden = game.drawn || picking;
  $("pick-box").hidden = game.drawn || !picking;
  $("drawn-box").hidden = !game.drawn;
  $("count").max = Math.max(1, players.length - 1);
  if (game.drawn) {
    const seen = players.filter((p) => p.seen).length;
    $("seen-count").textContent = t().seen_count(seen, players.length);
    $("toggle-murderers").textContent = showMurderers ? t().hide_murderers : t().show_murderers;
  }
  updatePick();
}

function updatePick() {
  $("pick").disabled = selected.size === 0 || selected.size >= game.players.length;
}

/** wait: hold the request until something changes (see waitFor). */
async function refresh(wait = true) {
  if (session == null) return false;
  const asked = code;
  const res = await call("GET", waitFor(code == null ? "/api/games" : "/api/game?code=" + code, wait ? etag : null));
  // Another game (or the list) was opened meanwhile.
  if (code !== asked || session == null) return true;
  if (code != null && res.status === 404) {
    showError("no_such_game");
    closeGame();
    return true;
  }
  if (failed(res)) return false;
  etag = res.etag;
  if (code == null) games = res.data; else game = res.data;

  if (account.super) {
    const list = await call("GET", "/api/admins");
    if (list.ok) admins = list.data;
  }
  showError(null);
  render();
  return true;
}

/** For calls that return the new game state. */
async function change(path, body) {
  const res = await call("POST", path, { code, ...body });
  if (failed(res)) return refresh(false);
  showError(null);
  game = res.data;
  render();
}

function startPolling() {
  if (poller) poller.stop();
  etag = null;
  poller = poll(refresh);
}

function route() {
  const hash = location.hash.slice(1);
  const next = /^\d{6}$/.test(hash) ? hash : null;
  if (next !== code) {
    code = next;
    game = null;
    picking = false;
    showMurderers = false;
    selected.clear();
  }
  render();
  if (account != null) startPolling();
}

function closeGame() {
  history.replaceState(null, "", location.pathname);
  route();
}

async function start() {
  if (session == null) return render();
  const res = await call("GET", "/api/session");
  if (failed(res)) {
    // The server may just be unreachable for a moment.
    if (session != null) setTimeout(start, 3000);
    return render();
  }
  account = res.data;
  route();
}

function logout(tellServer) {
  if (tellServer && session) api("POST", "/api/logout", session);
  if (poller) poller.stop();
  session = null;
  account = null;
  games = [];
  admins = [];
  game = null;
  tab.set(null);
  $("new-password").hidden = true;
  render();
}

function removePlayer(p) {
  if (confirm(t().remove_confirm(p.name))) change("/api/game/remove", { id: p.id });
}

async function removeAdmin(a) {
  if (!confirm(t().remove_admin_confirm(a.name))) return;
  const res = await call("POST", "/api/admins/remove", { id: a.id });
  if (!failed(res)) refresh(false);
}

$("login-form").onsubmit = async (e) => {
  e.preventDefault();
  const button = e.submitter;
  button.disabled = true;
  const res = await api("POST", "/api/login", null, { password: $("password").value });
  button.disabled = false;
  if (!res.ok) return showError(res.data.error);
  showError(null);
  $("password").value = "";
  session = res.data.token;
  tab.set(session);
  account = { super: res.data.super, name: res.data.name };
  route();
};

$("logout").onclick = () => logout(true);

$("create-form").onsubmit = async (e) => {
  e.preventDefault();
  const button = e.submitter;
  button.disabled = true;
  const res = await call("POST", "/api/games", { title: $("title").value });
  button.disabled = false;
  if (failed(res)) return;
  showError(null);
  $("title").value = "";
  location.hash = res.data.code;
};

$("add-admin-form").onsubmit = async (e) => {
  e.preventDefault();
  const button = e.submitter;
  button.disabled = true;
  const res = await call("POST", "/api/admins", { name: $("admin-name").value });
  button.disabled = false;
  if (res.data.error === "name_taken") return showError("admin_name_taken");
  if (failed(res)) return;
  showError(null);
  $("admin-name").value = "";
  $("new-password-for").textContent = t().password_for(res.data.name);
  $("new-password-value").textContent = res.data.password;
  $("new-password").hidden = false;
  refresh(false);
};

$("add-form").onsubmit = async (e) => {
  e.preventDefault();
  const button = e.submitter;
  button.disabled = true;
  await change("/api/game/add", { name: $("add-name").value });
  button.disabled = false;
  if ($("error").hidden) $("add-name").value = "";
};

/** One card per person without a phone, to cut out and hand over folded. */
$("print").onclick = () => {
  const people = game.players.filter((p) => p.personal);
  $("cards").replaceChildren(...people.map((p) => h("div", { class: "card" },
    h("div", { class: "card-title" }, game.title || "Zigilant"),
    h("div", { class: "card-name" }, p.name),
    h("div", { class: "card-label" }, t().card_code),
    h("div", { class: "card-code" }, p.personal),
    h("p", null, t().card_text(location.host)),
  )));
  window.print();
};

$("draw-form").onsubmit = (e) => {
  e.preventDefault();
  const count = Number($("count").value);
  if (confirm(t().draw_confirm(count))) change("/api/game/draw", { count });
};

$("pick-mode").onclick = () => { picking = true; render(); };
$("pick-cancel").onclick = () => { picking = false; selected.clear(); render(); };
$("pick").onclick = () => {
  if (confirm(t().pick_confirm(selected.size))) change("/api/game/pick", { ids: [...selected] });
};

$("toggle-murderers").onclick = () => { showMurderers = !showMurderers; render(); };

$("new-round").onclick = () => {
  if (!confirm(t().round_confirm)) return;
  showMurderers = false;
  picking = false;
  selected.clear();
  change("/api/game/round", {});
};
$("back").onclick = closeGame;

$("delete").onclick = async () => {
  if (!confirm(t().delete_confirm)) return;
  const res = await call("POST", "/api/game/delete", { code });
  if (!failed(res)) closeGame();
};

window.addEventListener("hashchange", () => { $("new-password").hidden = true; route(); });
onLanguage = render;
start();
