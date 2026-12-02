"use strict";

const store = {
  works() {
    try {
      localStorage.setItem("zigilant.test", "1");
      localStorage.removeItem("zigilant.test");
      return true;
    } catch {
      return false;
    }
  },
  get(key) { try { return localStorage.getItem("zigilant." + key); } catch { return null; } },
  set(key, value) {
    try {
      if (value == null) localStorage.removeItem("zigilant." + key);
      else localStorage.setItem("zigilant." + key, value);
    } catch {}
  },
};

// Set before the first paint (this script is loaded in <head>).
let theme = store.get("theme");
if (theme !== "dark" && theme !== "light") {
  theme = window.matchMedia && matchMedia("(prefers-color-scheme: dark)").matches ? "dark" : "light";
}
document.documentElement.dataset.theme = theme;

let lang = store.get("lang") === "en" ? "en" : "de";

const T = {
  de: {
    theme_dark: "Dunkles Design", theme_light: "Helles Design",
    join_title: "Mitspielen", code: "Raumcode", name: "Dein Name", name_hint: "So erkennt dich die Spielleitung.",
    private_hint: "Benutze kein privates Fenster, sonst kommst du später nicht mehr ins Spiel zurück.",
    join: "Beitreten",
    storage_warning: "Dein Browser speichert nichts. Schließ diesen Tab nicht, sonst kommst du nicht mehr ins Spiel zurück.",
    use_code: "Code von der Spielleitung eingeben",
    faq_title: "Fragen und Antworten",
    code_title: "Code von der Spielleitung",
    code_hint: "Den Code von deiner Karte, wenn du kein eigenes Handy hast (dann wird auf diesem Gerät nichts gespeichert). Oder den Code, mit dem du wieder ins Spiel kommst.",
    personal_code: "Dein Code", code_next: "Weiter", cancel: "Abbrechen",
    borrowed_wait: "Es wurde noch nicht ausgelost. Komm danach mit deinem Code wieder.",
    borrow_done: "Fertig – Gerät zurückgeben",
    hello: (name) => `Hallo ${name}!`,
    players: (n) => n === 1 ? "1 Person ist dabei." : `${n} Personen sind dabei.`,
    wait: "Warte, bis die Spielleitung auslost. Lass diese Seite offen: Deine Rolle kannst du nur auf diesem Gerät sehen.",
    leave: "Austreten",
    leave_confirm: "Wirklich austreten?",
    drawn_title: "Es wurde ausgelost!",
    drawn_title_round: (n) => `Runde ${n}: Es wurde neu ausgelost!`,
    round_waiting: (n) => `Runde ${n}: Gleich wird neu ausgelost. Deine alte Rolle gilt nicht mehr.`,
    round: (n) => `Runde ${n}`,
    drawn_text: "Deine Rolle wird nur ein einziges Mal angezeigt, für 30 Sekunden. Schau sie dir an, wenn niemand auf deinen Bildschirm sehen kann.",
    show_role: "Meine Rolle anzeigen",
    you_are: "Du bist",
    murderer: "ein Mörder.", not_murderer: "kein Mörder.",
    role_once: "Merk es dir gut: Die Rolle wird nicht noch einmal angezeigt.",
    hidden_in: (s) => s === 1 ? "Wird in 1 Sekunde verborgen." : `Wird in ${s} Sekunden verborgen.`,
    show_others: "Andere Mörder anzeigen",
    other_murderers: (names) => `Die anderen Mörder: ${names.join(", ")}`,
    only_murderer: "Du bist der einzige Mörder.",
    hide: "Verbergen",
    seen_title: "Deine Rolle wurde schon angezeigt.",
    seen_text: "Sie kann nicht noch einmal angezeigt werden. Viel Spaß beim Spiel!",
    new_game: "Anderem Spiel beitreten",
    joined_title: "Deine Spiele",
    as_name: (name) => `als ${name}`, open_game: "Öffnen",
    state_waiting: "Auslosung steht noch aus",
    state_drawn: "Ausgelost · Rolle noch nicht angesehen",
    state_seen: "Rolle angesehen",
    gone: "Du bist nicht mehr in diesem Spiel.",

    show_title: "Mitspielen!", show_open: "Öffne", show_enter: "und gib diesen Code ein:",
    show_scan: "oder scanne diesen QR-Code",
    show_drawn: "Schaut euch eure Rolle an, wenn niemand auf euren Bildschirm sehen kann.",
    joining_closed_title: "Alle sind dabei!",
    show_closed: "Der Beitritt ist geschlossen. Gleich wird ausgelost.",
    open_show: "Beitrittsseite öffnen",
    open_show_hint: "Diese Seite kannst du allen zeigen, z. B. mit einem Beamer. Die Spielleitung hier bitte nie zeigen.",

    help: "Hilfe", help_back: "Zurück",
    login_title: "Spielleitung", password: "Passwort", login: "Anmelden", logout: "Abmelden",
    logged_in_as: (name) => `Angemeldet als ${name}`, super_admin: "Hauptadmin",
    games: "Spiele", no_games: "Noch keine Spiele.", drawn_tag: "ausgelost",
    by: (name) => `von ${name}`, invited_tag: "eingeladen",
    create_title: "Neues Spiel", game_title: "Name des Spiels", optional: "optional",
    create: "Spiel erstellen",
    admins_title: "Weitere Spielleitungen",
    admins_hint: "Jede Spielleitung kann eigene Spiele anlegen und darin alles tun. In fremde Spiele eingeladen, kann sie Personen hinzufügen und entfernen, den Beitritt öffnen und schließen und die Mörder sehen, aber nicht auslosen. Du kannst in allen Spielen alles.",
    access_title: "Eingeladene Spielleitungen",
    access_hint: "Sie können Personen hinzufügen und entfernen, den Beitritt öffnen und schließen und die Mörder sehen. Auslosen, eine neue Runde starten, andere einladen und das Spiel löschen können sie nicht.",
    no_admins: "Noch keine weiteren Spielleitungen.",
    admin_name: "Name", add_admin: "Hinzufügen",
    password_for: (name) => `Passwort für ${name}:`,
    password_once: "Es wird nur jetzt angezeigt. Gib es persönlich weiter.",
    remove_admin_confirm: (name) => `${name} entfernen? Wer mit diesem Passwort angemeldet ist, wird sofort abgemeldet.`,
    no_players: "Noch niemand ist beigetreten.",
    add_without_phone: "Person ohne Handy hinzufügen", add_person: "Hinzufügen", without_phone: "ohne Handy",
    print_cards: "Karten drucken",
    card_code: "Dein Code",
    card_text: (host) => `Nach der Auslosung: Öffne ${host} auf irgendeinem Handy, tippe auf „Code von der Spielleitung eingeben“ und gib den Code ein. Deine Rolle wird nur einmal angezeigt.`,
    remove: "Entfernen", remove_confirm: (name) => `${name} entfernen?`,
    reconnect: "Neu verbinden",
    reconnect_confirm: (name) => `Code für ${name} erstellen, um wieder ins Spiel zu kommen? Wo ${name} gerade angemeldet ist, wird ${name} abgemeldet.`,
    rejoin_code: (code) => `Code zum Zurückkommen: ${code}`,
    remove_mode: "Mehrere entfernen",
    remove_selected: (n) => n === 1 ? "1 Person entfernen" : `${n} Personen entfernen`,
    remove_selected_confirm: (n) => n === 1 ? "Diese Person entfernen?" : `Diese ${n} Personen entfernen?`,
    joining_open_state: "Beitritt ist offen.", joining_closed_state: "Beitritt ist geschlossen.",
    close_joining: "Beitritt schließen", open_joining: "Beitritt öffnen",
    draw_owner_only: "Auslosen kann nur, wer das Spiel angelegt hat, oder der Hauptadmin.",
    count: "Anzahl Mörder",
    draw: "Auslosen",
    draw_confirm: (n, fixed) => {
      const all = n === 1 ? "1 Mörder" : n + " Mörder";
      const how = fixed === 0 ? "auslosen" : fixed === n ? "festlegen" : `bestimmen (${fixed} festgelegt, ${n - fixed} ausgelost)`;
      return `${all} ${how}? Danach kann niemand mehr beitreten.`;
    },
    share_murderers: "Mörder dürfen sehen, wer die anderen Mörder sind (wenn sie wollen)",
    share_state: "Mörder können bei ihrer Rolle sehen, wer die anderen Mörder sind, wenn sie wollen.",
    pick_mode: "Einzelne Mörder festlegen",
    pick_done: "Fertig",
    pick_clear: "Alle Festlegungen aufheben",
    chosen_tag: "festgelegt",
    fixed_info: (fixed, n) => fixed === 0
      ? "Hake an, wer auf jeden Fall Mörder sein soll."
      : `${fixed} festgelegt, ${n - fixed} ${n - fixed === 1 ? "wird" : "werden"} dazu ausgelost.`,
    drawn_admin: "Ausgelost. Niemand kann mehr beitreten.",
    seen_count: (s, n) => `${s} von ${n} haben ihre Rolle angesehen.`,
    show_murderers: "Mörder anzeigen", hide_murderers: "Mörder verbergen",
    murderer_tag: "Mörder", seen: "angesehen",
    back: "Alle Spiele",
    delete: "Spiel löschen", delete_confirm: "Spiel endgültig löschen?",
    new_round: "Neue Runde",
    round_confirm: "Neue Runde starten? Alle Rollen werden zurückgesetzt und es kann wieder beigetreten werden. Danach lost du neu aus.",
    deleted_on: (date) => `wird am ${date} gelöscht`,

    errors: {
      network: "Keine Verbindung zum Server.",
      no_such_game: "Kein Spiel mit diesem Code.",
      name_taken: "Dieser Name ist schon vergeben. Hänge z. B. den ersten Buchstaben deines Nachnamens an. Bist du das selbst? Öffne die Seite auf dem Gerät, mit dem du beigetreten bist.",
      name_invalid: "Bitte gib einen Namen mit höchstens 40 Zeichen ein.",
      title_invalid: "Der Name des Spiels ist zu lang.",
      game_full: "Das Spiel ist voll.",
      already_drawn: "Es wurde schon ausgelost.",
      joining_closed: "Der Beitritt ist geschlossen. Sprich die Spielleitung an.",
      not_super_admin: "Das darf nur der Hauptadmin.",
      not_owner: "Das darf nur, wer das Spiel angelegt hat.",
      not_drawn: "Es wurde noch nicht ausgelost.",
      bad_count: "Es muss mindestens einen Mörder und mindestens eine andere Person geben.",
      wrong_password: "Falsches Passwort.",
      unknown_code: "Diesen Code gibt es nicht. Schau noch einmal auf deine Karte.",
      too_many_attempts: "Zu viele falsche Versuche. Warte eine Minute.",
      not_logged_in: "Bitte melde dich an.",
      admin_name_taken: "Diesen Namen gibt es schon.",
      too_many_admins: "Es gibt schon zu viele Spielleitungen.",
      too_many_games: "Auf dem Server gibt es schon zu viele Spiele.",
      unknown_token: "Du bist auf diesem Gerät nicht mehr in diesem Spiel.",
      other: "Etwas ist schiefgegangen.",
    },
  },
  en: {
    theme_dark: "Dark theme", theme_light: "Light theme",
    join_title: "Join the game", code: "Room code", name: "Your name", name_hint: "So the game master knows who you are.",
    private_hint: "Don't use a private window, or you won't get back into the game later.",
    join: "Join",
    storage_warning: "Your browser doesn't save anything. Don't close this tab, or you won't get back into the game.",
    use_code: "Enter a code from the game master",
    faq_title: "Questions and answers",
    code_title: "Code from the game master",
    code_hint: "The code from your card if you don't have a phone (then nothing is saved on this device). Or the code to get back into the game.",
    personal_code: "Your code", code_next: "Next", cancel: "Cancel",
    borrowed_wait: "The draw hasn't happened yet. Come back with your code afterwards.",
    borrow_done: "Done – hand the device back",
    hello: (name) => `Hi ${name}!`,
    players: (n) => n === 1 ? "1 person has joined." : `${n} people have joined.`,
    wait: "Wait until the game master starts the draw. Keep this page open: you can only see your role on this device.",
    leave: "Leave",
    leave_confirm: "Really leave the game?",
    drawn_title: "The draw is done!",
    drawn_title_round: (n) => `Round ${n}: a new draw is done!`,
    round_waiting: (n) => `Round ${n}: a new draw is coming up. Your old role no longer counts.`,
    round: (n) => `Round ${n}`,
    drawn_text: "Your role is shown only once, for 30 seconds. Look at it when nobody can see your screen.",
    show_role: "Show my role",
    you_are: "You are",
    murderer: "a murderer.", not_murderer: "not a murderer.",
    role_once: "Remember it well: your role will not be shown again.",
    hidden_in: (s) => s === 1 ? "Hidden in 1 second." : `Hidden in ${s} seconds.`,
    show_others: "Show other murderers",
    other_murderers: (names) => `The other murderers: ${names.join(", ")}`,
    only_murderer: "You are the only murderer.",
    hide: "Hide",
    seen_title: "Your role has already been shown.",
    seen_text: "It can't be shown again. Have fun playing!",
    new_game: "Join another game",
    joined_title: "Your games",
    as_name: (name) => `as ${name}`, open_game: "Open",
    state_waiting: "Draw still to come",
    state_drawn: "Drawn · role not seen yet",
    state_seen: "Role seen",
    gone: "You are no longer in this game.",

    show_title: "Join the game!", show_open: "Open", show_enter: "and enter this code:",
    show_scan: "or scan this QR code",
    show_drawn: "Look at your role when nobody can see your screen.",
    joining_closed_title: "Everyone's in!",
    show_closed: "Joining is closed. The draw is coming up.",
    open_show: "Open join page",
    open_show_hint: "You can show this page to everyone, e.g. on a projector. Never show this game master view.",

    help: "Help", help_back: "Back",
    login_title: "Game master", password: "Password", login: "Log in", logout: "Log out",
    logged_in_as: (name) => `Logged in as ${name}`, super_admin: "main admin",
    games: "Games", no_games: "No games yet.", drawn_tag: "drawn",
    by: (name) => `by ${name}`, invited_tag: "invited",
    create_title: "New game", game_title: "Name of the game", optional: "optional",
    create: "Create game",
    admins_title: "Other game masters",
    admins_hint: "Every game master can create games and do everything in them. Invited to someone else's game, they can add and remove people, open and close joining and see the murderers, but not draw. You can do everything in every game.",
    access_title: "Invited game masters",
    access_hint: "They can add and remove people, open and close joining and see the murderers. They can't draw, start a new round, invite others or delete the game.",
    no_admins: "No other game masters yet.",
    admin_name: "Name", add_admin: "Add",
    password_for: (name) => `Password for ${name}:`,
    password_once: "It is only shown now. Pass it on in person.",
    remove_admin_confirm: (name) => `Remove ${name}? Anyone logged in with this password is logged out right away.`,
    no_players: "Nobody has joined yet.",
    add_without_phone: "Add a person without a phone", add_person: "Add", without_phone: "no phone",
    print_cards: "Print cards",
    card_code: "Your code",
    card_text: (host) => `After the draw: open ${host} on any phone, tap "Enter a code from the game master" and enter the code. Your role is shown only once.`,
    remove: "Remove", remove_confirm: (name) => `Remove ${name}?`,
    reconnect: "Reconnect",
    reconnect_confirm: (name) => `Create a code for ${name} to get back into the game? Wherever ${name} is logged in now, ${name} is logged out.`,
    rejoin_code: (code) => `Code to come back: ${code}`,
    remove_mode: "Remove several",
    remove_selected: (n) => n === 1 ? "Remove 1 person" : `Remove ${n} people`,
    remove_selected_confirm: (n) => n === 1 ? "Remove this person?" : `Remove these ${n} people?`,
    joining_open_state: "Joining is open.", joining_closed_state: "Joining is closed.",
    close_joining: "Close joining", open_joining: "Open joining",
    draw_owner_only: "Only whoever created the game, or the main admin, can draw.",
    count: "Number of murderers",
    draw: "Draw",
    draw_confirm: (n, fixed) => {
      const all = n === 1 ? "1 murderer" : n + " murderers";
      const how = fixed === 0 ? "Draw" : fixed === n ? "Set" : `Settle (${fixed} chosen, ${n - fixed} drawn)`;
      return `${how} ${all}? Nobody can join afterwards.`;
    },
    share_murderers: "Murderers may see who the other murderers are (if they want to)",
    share_state: "Murderers can see who the other murderers are with their role, if they want to.",
    pick_mode: "Choose some murderers",
    pick_done: "Done",
    pick_clear: "Clear all choices",
    chosen_tag: "chosen",
    fixed_info: (fixed, n) => fixed === 0
      ? "Tick whoever must be a murderer."
      : `${fixed} chosen, ${n - fixed} more ${n - fixed === 1 ? "is" : "are"} drawn.`,
    drawn_admin: "Drawn. Nobody can join any more.",
    seen_count: (s, n) => `${s} of ${n} have looked at their role.`,
    show_murderers: "Show murderers", hide_murderers: "Hide murderers",
    murderer_tag: "Murderer", seen: "seen",
    back: "All games",
    delete: "Delete game", delete_confirm: "Delete this game for good?",
    new_round: "New round",
    round_confirm: "Start a new round? All roles are reset and people can join again. Then you draw again.",
    deleted_on: (date) => `deleted on ${date}`,

    errors: {
      network: "Can't reach the server.",
      no_such_game: "There is no game with this code.",
      name_taken: "This name is taken. Add the first letter of your last name, for example. Is it you? Open the site on the device you joined with.",
      name_invalid: "Please enter a name of at most 40 characters.",
      title_invalid: "The name of the game is too long.",
      game_full: "The game is full.",
      already_drawn: "The draw has already happened.",
      joining_closed: "Joining is closed. Talk to the game master.",
      not_super_admin: "Only the main admin can do this.",
      not_owner: "Only whoever created the game can do this.",
      not_drawn: "There hasn't been a draw yet.",
      bad_count: "There must be at least one murderer and at least one other person.",
      wrong_password: "Wrong password.",
      unknown_code: "This code doesn't exist. Take another look at your card.",
      too_many_attempts: "Too many wrong attempts. Wait a minute.",
      not_logged_in: "Please log in.",
      admin_name_taken: "This name already exists.",
      too_many_admins: "There are too many game masters already.",
      too_many_games: "There are too many games on the server.",
      unknown_token: "You are no longer in this game on this device.",
      other: "Something went wrong.",
    },
  },
};

const t = () => T[lang];
const $ = (id) => document.getElementById(id);

function h(tag, attrs, ...children) {
  const el = document.createElement(tag);
  for (const [k, v] of Object.entries(attrs || {})) {
    if (k === "class") el.className = v;
    else if (k.startsWith("on")) el.addEventListener(k.slice(2), v);
    else if (v !== false && v != null) el.setAttribute(k, v);
  }
  for (const c of children.flat(Infinity)) if (c != null && c !== false) el.append(c instanceof Node ? c : String(c));
  return el;
}

function errorText(code) {
  return t().errors[code] || t().errors.other;
}

/** Resolves to { ok, status, data, etag }; data.error holds the error code. */
async function api(method, path, token, body) {
  const headers = {};
  if (token) headers.Authorization = "Bearer " + token;
  if (body !== undefined) headers["Content-Type"] = "application/json";
  try {
    const res = await fetch(path, { method, headers, body: body === undefined ? undefined : JSON.stringify(body) });
    let data = {};
    try { data = await res.json(); } catch {}
    if (!res.ok && !data.error) data.error = "other";
    return { ok: res.ok, status: res.status, data, etag: res.headers.get("etag") };
  } catch {
    return { ok: false, status: 0, data: { error: "network" } };
  }
}

/**
 * Adds "wait" to a GET path: the server answers once the answer differs
 * from the one with this ETag, or after 25 seconds.
 */
function waitFor(path, etag) {
  if (!etag) return path;
  return path + (path.includes("?") ? "&" : "?") + "wait=" + encodeURIComponent(etag);
}

function formatCode(code) {
  return code.slice(0, 3) + " " + code.slice(3);
}

/** Unix seconds as a date in the page's language, e.g. "14.12.2026". */
function formatDate(seconds) {
  return new Date(seconds * 1000).toLocaleDateString(lang === "de" ? "de-DE" : "en-GB");
}

/**
 * Calls `fn` again as soon as it returns, while the page is visible. `fn`
 * makes a waiting request (see `waitFor`), so this only asks the server when
 * something changed or every 25 seconds. If `fn` returns false (an error),
 * it waits a few seconds before trying again.
 */
function poll(fn) {
  let stopped = false;
  let running = false;
  const loop = async () => {
    if (running) return;
    running = true;
    while (!stopped && !document.hidden) {
      const started = Date.now();
      const ok = (await fn()) !== false;
      if (stopped) break;
      // A busy server answers at once instead of holding the request; at
      // most one request a second keeps all pages from hammering it then.
      const pause = ok ? 1000 - (Date.now() - started) : 3000;
      if (pause > 0) await new Promise((done) => setTimeout(done, pause));
    }
    running = false;
  };
  const onVisible = () => { if (!document.hidden) loop(); };
  document.addEventListener("visibilitychange", onVisible);
  loop();
  return {
    stop() {
      stopped = true;
      document.removeEventListener("visibilitychange", onVisible);
    },
  };
}

let onLanguage = () => {};

function applyLanguage() {
  document.documentElement.lang = lang;
  for (const el of document.querySelectorAll("[data-i18n]")) el.textContent = t()[el.dataset.i18n];
  // Longer texts are written out once per language.
  for (const el of document.querySelectorAll("[data-lang]")) el.hidden = el.dataset.lang !== lang;
  $("lang-de").setAttribute("aria-pressed", lang === "de");
  $("lang-en").setAttribute("aria-pressed", lang === "en");
  applyTheme();
  onLanguage();
}

function applyTheme() {
  document.documentElement.dataset.theme = theme;
  const dark = theme === "dark";
  $("theme").title = dark ? t().theme_light : t().theme_dark;
  $("theme").setAttribute("aria-label", $("theme").title);
  $("theme-icon").innerHTML = dark
    ? '<circle cx="12" cy="12" r="4"/><path d="M12 2v2M12 20v2M4.9 4.9l1.4 1.4M17.7 17.7l1.4 1.4M2 12h2M20 12h2M4.9 19.1l1.4-1.4M17.7 6.3l1.4-1.4"/>'
    : '<path d="M21 12.8A9 9 0 1 1 11.2 3a7 7 0 0 0 9.8 9.8z"/>';
}

document.addEventListener("DOMContentLoaded", () => {
  $("lang-de").onclick = () => { lang = "de"; store.set("lang", lang); applyLanguage(); };
  $("lang-en").onclick = () => { lang = "en"; store.set("lang", lang); applyLanguage(); };
  $("theme").onclick = () => { theme = theme === "dark" ? "light" : "dark"; store.set("theme", theme); applyTheme(); };
  applyLanguage();
});
