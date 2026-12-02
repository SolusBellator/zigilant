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
let mode = null; // "pick" or "remove" while players are being selected
let helping = false; // the help is open (#hilfe or #help)
let beforeHelp = ""; // where the help was opened from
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
  $("help-view").hidden = !helping;
  $("help-btn").setAttribute("aria-pressed", helping);
  $("help-btn").title = t().help;
  $("help-btn").setAttribute("aria-label", t().help);
  $("login-view").hidden = helping || session != null;
  $("account").hidden = helping || !loggedIn;
  $("games-view").hidden = helping || !loggedIn || code != null;
  $("game-view").hidden = helping || !loggedIn || code == null || game == null;
  if (helping || !loggedIn) return;
  $("logged-in-as").textContent = t().logged_in_as(account.super ? t().super_admin : account.name);
  if (code == null) renderGames(); else if (game != null) renderGame();
}

function renderGames() {
  $("no-games").hidden = games.length > 0;
  $("games").hidden = games.length === 0;
  $("games").replaceChildren(...games.map((g) => h("li", null,
    h("a", { class: "name", href: "#" + g.code }, g.title || formatCode(g.code)),
    // Whose game it is, unless it's mine.
    g.owner && g.owner !== account.name ? h("span", { class: "seen" }, t().by(g.owner)) : null,
    !g.own ? h("span", { class: "seen" }, t().invited_tag) : null,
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
    if (!game.drawn && mode === "remove") {
      const box = h("input", { type: "checkbox", "aria-label": p.name, checked: selected.has(p.id) });
      box.onchange = () => { if (box.checked) selected.add(p.id); else selected.delete(p.id); updateSelection(); };
      item.append(box);
    }
    // Chosen murderers are saved right away, so the choice survives leaving.
    if (!game.drawn && mode === "pick") {
      const box = h("input", { type: "checkbox", "aria-label": p.name, checked: p.chosen });
      box.onchange = () => {
        const ids = players.filter((q) => q.id === p.id ? box.checked : q.chosen).map((q) => q.id);
        change("/api/game/choose", { ids });
      };
      item.append(box);
    }
    item.append(h("span", { class: "name" }, p.name));
    if (!game.drawn && p.chosen) item.append(h("span", { class: "tag chosen" }, t().chosen_tag));
    if (p.personal) item.append(h("span", { class: "seen" }, t().without_phone + " · " + p.personal));
    if (p.rejoin) item.append(h("span", { class: "seen" }, t().rejoin_code(p.rejoin)));
    if (game.drawn) {
      if (showMurderers && p.murderer) item.append(h("span", { class: "tag" }, t().murderer_tag));
      if (p.seen) item.append(h("span", { class: "seen" }, "✓ " + t().seen));
    }
    // Only for when a phone forgot the game: cleared data, private window.
    if (!mode && !p.personal) {
      item.append(h("button", {
        class: "remove", type: "button", title: t().reconnect, "aria-label": t().reconnect + ": " + p.name,
        onclick: () => reconnectPlayer(p),
      }, "↻"));
    }
    if (!game.drawn && !mode) {
      item.append(h("button", {
        class: "remove", type: "button", title: t().remove, "aria-label": t().remove + ": " + p.name,
        onclick: () => removePlayer(p),
      }, "✕"));
    }
    return item;
  }));

  // Inviting others is up to whoever owns the game (or the super admin).
  $("access-panel").hidden = !game.own;
  if (game.own) {
    const others = admins.filter((a) => a.id !== game.owner);
    $("no-access").hidden = others.length > 0;
    $("access").hidden = others.length === 0;
    $("access").replaceChildren(...others.map((a) => {
      const box = h("input", { type: "checkbox", "aria-label": a.name, checked: game.access.includes(a.id) });
      box.onchange = () => change("/api/game/access", { admin: a.id, allowed: box.checked });
      return h("li", null, h("label", { class: "check-row" }, box, h("span", { class: "name" }, a.name)));
    }));
  }

  // Joining and the player list: for every game master with access.
  const open = !game.drawn && !mode;
  $("joining-row").hidden = !open;
  $("joining-state").textContent = game.closed ? t().joining_closed_state : t().joining_open_state;
  $("toggle-joining").textContent = game.closed ? t().open_joining : t().close_joining;
  $("remove-mode").hidden = players.length === 0;
  $("add-form").hidden = !open;
  $("print-row").hidden = !players.some((p) => p.personal);
  $("remove-box").hidden = game.drawn || mode !== "remove";

  // Drawing, new rounds and deleting: the super admin only.
  const drawing = !game.drawn && mode !== "remove";
  $("draw-box").hidden = !drawing || !game.own;
  $("draw-note").hidden = !drawing || game.own;
  $("share-murderers").checked = game.share_murderers;
  // Whoever can't change it (anymore) still sees that it's on.
  $("share-state").hidden = !game.share_murderers || (drawing && game.own);
  const chosen = players.filter((p) => p.chosen).length;
  $("pick-mode").hidden = mode === "pick";
  $("pick-done").hidden = mode !== "pick";
  $("pick-clear").hidden = mode !== "pick" || chosen === 0;
  $("fixed-info").hidden = mode !== "pick" && chosen === 0;
  $("drawn-box").hidden = !game.drawn;
  $("new-round").hidden = !game.own;
  $("delete-row").hidden = !game.own;
  $("count").max = Math.max(1, players.length - 1);
  if (game.drawn) {
    const seen = players.filter((p) => p.seen).length;
    $("seen-count").textContent = t().seen_count(seen, players.length);
    $("toggle-murderers").textContent = showMurderers ? t().hide_murderers : t().show_murderers;
  }
  updateSelection();
}

function updateSelection() {
  // Everyone chosen is a murderer, so the count can't be lower.
  const chosen = game.players.filter((p) => p.chosen).length;
  $("count").min = Math.max(1, chosen);
  if (Number($("count").value) < chosen) $("count").value = chosen;
  $("fixed-info").textContent = t().fixed_info(chosen, Number($("count").value));
  $("remove-selected").disabled = selected.size === 0;
  $("remove-selected").textContent = t().remove_selected(selected.size);
}

function setMode(next) {
  mode = next;
  selected.clear();
  render();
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

  // For managing game masters, and for inviting them to an own game.
  if (account.super || (code != null && game.own)) {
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
  helping = hash === "hilfe" || hash === "help";
  if (helping) {
    if (poller) poller.stop();
    render();
    window.scrollTo(0, 0);
    return;
  }
  const next = /^\d{6}$/.test(hash) ? hash : null;
  if (next !== code) {
    code = next;
    game = null;
    mode = null;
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
  // The help works without logging in.
  if (session == null) return route();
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

function reconnectPlayer(p) {
  if (confirm(t().reconnect_confirm(p.name))) change("/api/game/reconnect", { id: p.id });
}

function removePlayer(p) {
  if (confirm(t().remove_confirm(p.name))) change("/api/game/remove", { ids: [p.id] });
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

$("draw-form").onsubmit = async (e) => {
  e.preventDefault();
  const count = Number($("count").value);
  const chosen = game.players.filter((p) => p.chosen).length;
  if (!confirm(t().draw_confirm(count, chosen))) return;
  await change("/api/game/draw", { count });
  if (game.drawn) setMode(null);
};

$("count").oninput = updateSelection;
$("share-murderers").onchange = () => change("/api/game/share", { share: $("share-murderers").checked });
$("pick-mode").onclick = () => setMode("pick");
$("pick-done").onclick = () => setMode(null);
$("pick-clear").onclick = () => change("/api/game/choose", { ids: [] });

$("remove-mode").onclick = () => setMode("remove");
$("remove-cancel").onclick = () => setMode(null);
$("remove-selected").onclick = async () => {
  if (!confirm(t().remove_selected_confirm(selected.size))) return;
  await change("/api/game/remove", { ids: [...selected] });
  setMode(null);
};

$("toggle-joining").onclick = () => change("/api/game/joining", { open: game.closed });

$("toggle-murderers").onclick = () => { showMurderers = !showMurderers; render(); };

$("new-round").onclick = () => {
  if (!confirm(t().round_confirm)) return;
  showMurderers = false;
  mode = null;
  selected.clear();
  change("/api/game/round", {});
};
$("back").onclick = closeGame;

$("help-btn").onclick = () => {
  if (helping) return $("help-back").onclick();
  beforeHelp = location.hash;
  location.hash = lang === "de" ? "hilfe" : "help";
};
$("help-back").onclick = () => {
  if (beforeHelp) {
    location.hash = beforeHelp;
  } else {
    history.replaceState(null, "", location.pathname);
    route();
  }
};
// The address holds the open game, so the contents scroll instead.
for (const link of document.querySelectorAll("[data-goto]")) {
  link.onclick = (e) => {
    e.preventDefault();
    $(link.dataset.goto).scrollIntoView({ behavior: "smooth" });
  };
}

$("delete").onclick = async () => {
  if (!confirm(t().delete_confirm)) return;
  const res = await call("POST", "/api/game/delete", { code });
  if (!failed(res)) closeGame();
};

window.addEventListener("hashchange", () => { $("new-password").hidden = true; route(); });
onLanguage = render;
start();
