"use strict";

let config = { password: false };
let token = null;
let game = null;
let poller = null;
let picking = false;
let showMurderers = false;
const selected = new Set();

function savedGames() {
  try { return JSON.parse(store.get("admin")) || []; } catch { return []; }
}

function saveGames(games) {
  store.set("admin", JSON.stringify(games));
}

function remember(admin, code, title) {
  const games = savedGames().filter((g) => g.admin !== admin);
  games.unshift({ admin, code, title });
  saveGames(games);
}

function forgetGame(admin) {
  saveGames(savedGames().filter((g) => g.admin !== admin));
}

function showError(code) {
  $("error").hidden = code == null;
  if (code != null) $("error").textContent = errorText(code);
}

function render() {
  $("start-view").hidden = token != null;
  $("game-view").hidden = token == null || game == null;
  if (token == null) return renderStart();
  if (game != null) renderGame();
}

function renderStart() {
  const games = savedGames();
  $("no-games").hidden = games.length > 0;
  $("games").hidden = games.length === 0;
  $("games").replaceChildren(...games.map((g) => h("li", null,
    h("a", { class: "name", href: "#" + g.admin }, g.title || formatCode(g.code)),
    h("span", { class: "seen" }, formatCode(g.code)),
    h("button", { class: "secondary", type: "button", onclick: () => { forgetGame(g.admin); render(); } }, t().forget),
  )));
  $("password-label").hidden = !config.password;
}

function renderGame() {
  $("game-title").textContent = game.title || formatCode(game.code);
  $("code").textContent = formatCode(game.code);
  $("show-link").href = "show?code=" + game.code;
  $("admin-link").href = location.href;
  $("admin-link").textContent = location.href;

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

async function refresh() {
  if (token == null) return;
  const res = await api("GET", "/api/game", token);
  if (res.status === 401) {
    forgetGame(token);
    showError("unknown_token");
    return close();
  }
  if (!res.ok) return showError(res.data.error);
  showError(null);
  game = res.data;
  remember(token, game.code, game.title);
  render();
}

/** For calls that return the new game state. */
async function change(path, body) {
  const res = await api("POST", path, token, body);
  if (!res.ok) {
    showError(res.data.error);
    return refresh();
  }
  showError(null);
  game = res.data;
  render();
}

function open(admin) {
  if (poller) poller.stop();
  token = admin;
  game = null;
  picking = false;
  showMurderers = false;
  selected.clear();
  render();
  poller = poll(refresh, 3000);
}

function close() {
  if (poller) poller.stop();
  token = null;
  game = null;
  if (location.hash) history.replaceState(null, "", location.pathname);
  render();
}

function route() {
  const admin = location.hash.slice(1);
  if (admin) open(admin); else close();
}

function removePlayer(p) {
  if (confirm(t().remove_confirm(p.name))) change("/api/game/remove", { id: p.id });
}

$("create-form").onsubmit = async (e) => {
  e.preventDefault();
  const button = e.submitter;
  button.disabled = true;
  const res = await api("POST", "/api/games", null, { title: $("title").value, password: $("password").value });
  button.disabled = false;
  if (!res.ok) return showError(res.data.error);
  showError(null);
  $("title").value = "";
  remember(res.data.admin, res.data.code, "");
  location.hash = res.data.admin;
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
$("back").onclick = () => { location.hash = ""; };

$("delete").onclick = async () => {
  if (!confirm(t().delete_confirm)) return;
  const res = await api("POST", "/api/game/delete", token);
  if (!res.ok && res.status !== 401) return showError(res.data.error);
  forgetGame(token);
  close();
};

window.addEventListener("hashchange", route);
onLanguage = render;

api("GET", "/api/config").then((res) => {
  if (res.ok) config = res.data;
  render();
});
route();
