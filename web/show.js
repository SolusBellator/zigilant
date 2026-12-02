"use strict";

const code = (new URLSearchParams(location.search).get("code") || "").replace(/\s/g, "");
let game = null;
let etag = null;

function render() {
  $("join-info").hidden = !game || game.drawn;
  $("drawn-info").hidden = !game || !game.drawn;
  if (!game) return;
  const name = game.title || t().show_title;
  const title = game.round > 1 ? name + " · " + t().round(game.round) : name;
  $("title").textContent = title;
  $("drawn-title").textContent = title;
  $("host").textContent = location.host;
  $("code").textContent = formatCode(game.code);
  $("count").textContent = t().players(game.players);
}

async function refresh() {
  if (!/^\d{6}$/.test(code)) {
    showError("no_such_game");
    return false;
  }
  const res = await api("GET", waitFor("/api/public?code=" + code, etag));
  if (!res.ok) {
    game = null;
    etag = null;
    showError(res.data.error);
    render();
    return false;
  }
  etag = res.etag;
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
poll(refresh);
