"use strict";

const code = (new URLSearchParams(location.search).get("code") || "").replace(/\s/g, "");
let game = null;

function render() {
  $("join-info").hidden = !game || game.drawn;
  $("drawn-info").hidden = !game || !game.drawn;
  if (!game) return;
  const title = game.title || t().show_title;
  $("title").textContent = title;
  $("drawn-title").textContent = title;
  $("host").textContent = location.host;
  $("code").textContent = formatCode(game.code);
  $("count").textContent = t().players(game.players);
}

async function refresh() {
  if (!/^\d{6}$/.test(code)) return showError("no_such_game");
  const res = await api("GET", "/api/public?code=" + code);
  if (!res.ok) {
    game = null;
    showError(res.data.error);
    return render();
  }
  showError(null);
  if (!game) {
    const link = location.origin + "/?code=" + code;
    $("qr").src = "/api/qr?text=" + encodeURIComponent(link);
    $("qr").alt = link;
  }
  game = res.data;
  render();
}

function showError(code) {
  $("error").hidden = code == null;
  if (code != null) $("error").textContent = errorText(code);
}

onLanguage = render;
poll(refresh, 3000);
