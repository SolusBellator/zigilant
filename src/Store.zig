//! All games and admins. Not thread-safe: the server holds a lock around
//! every call.

const std = @import("std");
const Allocator = std.mem.Allocator;
pub const Attempts = @import("Attempts.zig");

const Store = @This();

pub const max_games = 50;
pub const max_players = 300;
pub const max_name_len = 40;
pub const max_title_len = 60;
pub const code_len = 6;
/// How long a role can be shown again after it was first shown, in case
/// the screen locks or the browser reloads the page.
pub const show_seconds = 30;
pub const max_admins = 20;
pub const session_seconds = 12 * 60 * 60;
/// Games nobody used for this long are deleted, names and all.
pub const keep_seconds = 12 * 24 * 60 * 60;

pub const Code = [code_len]u8;
pub const Token = [32]u8;
pub const Hash = [std.crypto.hash.sha2.Sha256.digest_length]u8;
/// Four groups of four, e.g. "k7mq-x2pa-9tfe-wn4h".
pub const Password = [19]u8;
/// For players without a phone, e.g. "K7MQ-X2PA".
pub const PersonalCode = [9]u8;

/// The admin with the password from the environment.
pub const super_admin: u32 = 0;

pub const Admin = struct {
    id: u32,
    name: []u8,
    hash: Hash,
};

pub const Session = struct {
    token: Token,
    admin: u32,
    expires: i64,
};

pub const Player = struct {
    id: u32,
    name: []u8,
    token: Token,
    /// Players without a phone look at their role on any device with this.
    personal: ?PersonalCode = null,
    /// One-time code from the game master, for a player whose device
    /// forgot the game (cleared data, private window).
    rejoin: ?PersonalCode = null,
    /// Chosen by hand to be a murderer in the next draw. Cleared by the
    /// draw, so nobody can tell afterwards who was chosen.
    chosen: bool = false,
    murderer: bool = false,
    seen: bool = false,
    /// When the role was first shown, in seconds; 0 once it was hidden.
    seen_at: i64 = 0,

    pub fn showing(p: Player, now: i64) bool {
        return p.seen and p.seen_at != 0 and now >= p.seen_at and now - p.seen_at < show_seconds;
    }

    /// Seconds left until the role is hidden for good.
    pub fn secondsLeft(p: Player, now: i64) i64 {
        return if (p.showing(now)) show_seconds - (now - p.seen_at) else 0;
    }
};

pub const Game = struct {
    code: Code,
    title: []u8,
    /// Counts up with every new draw for the same players.
    round: u32 = 1,
    /// Unix time; the game is deleted `keep_seconds` after this.
    last_active: i64,
    /// Once everyone is in, so nobody can add names until the draw.
    closed: bool = false,
    /// Murderers may look up who the other murderers are (if they want to).
    share_murderers: bool = false,
    drawn: bool = false,
    next_id: u32 = 1,
    players: std.ArrayList(Player) = .empty,
    /// Who created the game; they and the super admin may do everything.
    owner: u32,
    /// Further admins invited to help: everything but drawing, new rounds,
    /// deleting the game and inviting others.
    access: std.ArrayList(u32) = .empty,

    pub fn ownedBy(game: *const Game, admin: u32) bool {
        return admin == super_admin or admin == game.owner;
    }

    /// Rounded down to the day, so it doesn't change with every request
    /// (pages wait until what they show is out of date).
    pub fn deletedAt(game: *const Game) i64 {
        const day = 24 * 60 * 60;
        return @divFloor(game.last_active, day) * day + keep_seconds;
    }

    pub fn allows(game: *const Game, admin: u32) bool {
        return game.ownedBy(admin) or std.mem.findScalar(u32, game.access.items, admin) != null;
    }

    pub fn player(game: *Game, id: u32) ?*Player {
        for (game.players.items) |*p| {
            if (p.id == id) return p;
        }
        return null;
    }
};

pub const Error = Allocator.Error || error{
    TooManyGames,
    TitleInvalid,
    NameInvalid,
    NameTaken,
    GameFull,
    AlreadyDrawn,
    NotDrawn,
    AlreadySeen,
    BadCount,
    NoSuchPlayer,
    TooManyAdmins,
    NoSuchAdmin,
    JoiningClosed,
    NotShared,
    HasPersonalCode,
};

gpa: Allocator,
random: std.Random,
games: std.ArrayList(*Game) = .empty,
admins: std.ArrayList(Admin) = .empty,
next_admin_id: u32 = super_admin + 1,
// Not saved: a restart logs everyone out.
sessions: std.ArrayList(Session) = .empty,
// Separate, so players mistyping codes on the camp Wi-Fi can't lock the
// game master out.
wrong_passwords: Attempts = .{},
wrong_personal_codes: Attempts = .{},
wrong_room_codes: Attempts = .{},

pub fn init(gpa: Allocator, random: std.Random) Store {
    return .{ .gpa = gpa, .random = random };
}

pub fn deinit(store: *Store) void {
    for (store.games.items) |game| store.freeGame(game);
    store.games.deinit(store.gpa);
    for (store.admins.items) |a| store.gpa.free(a.name);
    store.admins.deinit(store.gpa);
    store.sessions.deinit(store.gpa);
    store.wrong_passwords.deinit(store.gpa);
    store.wrong_personal_codes.deinit(store.gpa);
    store.wrong_room_codes.deinit(store.gpa);
    store.* = undefined;
}

fn freeGame(store: *Store, game: *Game) void {
    for (game.players.items) |p| store.gpa.free(p.name);
    game.players.deinit(store.gpa);
    game.access.deinit(store.gpa);
    store.gpa.free(game.title);
    store.gpa.destroy(game);
}

pub fn createGame(store: *Store, title: []const u8, owner: u32, now: i64) Error!*Game {
    if (store.games.items.len >= max_games) return error.TooManyGames;
    const clean = cleanText(title, max_title_len, true) orelse return error.TitleInvalid;

    const game = try store.gpa.create(Game);
    errdefer store.gpa.destroy(game);
    game.* = .{
        .code = store.newCode(),
        .title = try store.gpa.dupe(u8, clean),
        .owner = owner,
        .last_active = now,
    };
    errdefer store.gpa.free(game.title);
    try store.games.append(store.gpa, game);
    return game;
}

pub fn setAccess(store: *Store, game: *Game, admin: u32, allowed: bool) Error!void {
    if (store.adminName(admin) == null or admin == game.owner) return error.NoSuchAdmin;
    const index = std.mem.findScalar(u32, game.access.items, admin);
    if (allowed and index == null) try game.access.append(store.gpa, admin);
    if (!allowed and index != null) _ = game.access.swapRemove(index.?);
}

pub fn deleteGame(store: *Store, game: *Game) void {
    for (store.games.items, 0..) |g, i| {
        if (g == game) {
            _ = store.games.orderedRemove(i);
            store.freeGame(game);
            return;
        }
    }
}

/// Returns whether any game was deleted.
pub fn deleteUnusedGames(store: *Store, now: i64) bool {
    var deleted = false;
    var i: usize = 0;
    while (i < store.games.items.len) {
        const game = store.games.items[i];
        if (now - game.last_active >= keep_seconds) {
            _ = store.games.orderedRemove(i);
            store.freeGame(game);
            deleted = true;
        } else {
            i += 1;
        }
    }
    return deleted;
}

/// Same players, new roles: joining opens again until the next draw.
pub fn newRound(game: *Game) Error!void {
    if (!game.drawn) return error.NotDrawn;
    for (game.players.items) |*p| {
        p.murderer = false;
        p.seen = false;
        p.seen_at = 0;
    }
    game.drawn = false;
    game.closed = false;
    game.round += 1;
}

pub fn setJoining(game: *Game, open: bool) Error!void {
    if (game.drawn) return error.AlreadyDrawn;
    game.closed = !open;
}

/// Fixed once drawn: some may already have looked at their role.
pub fn setShareMurderers(game: *Game, share: bool) Error!void {
    if (game.drawn) return error.AlreadyDrawn;
    game.share_murderers = share;
}

/// The other murderers, for a murderer while their role is shown. Only if
/// the game allows it; whoever doesn't want to know just doesn't ask.
pub fn otherMurderers(game: *Game, p: *const Player, now: i64, out: []*const Player) Error![]*const Player {
    if (!game.drawn) return error.NotDrawn;
    if (!game.share_murderers or !p.murderer) return error.NotShared;
    if (!p.showing(now)) return error.AlreadySeen;
    var n: usize = 0;
    for (game.players.items) |*other| {
        if (!other.murderer or other == p) continue;
        out[n] = other;
        n += 1;
    }
    return out[0..n];
}

pub fn gameByCode(store: *Store, code: []const u8) ?*Game {
    for (store.games.items) |game| {
        if (std.mem.eql(u8, &game.code, code)) return game;
    }
    return null;
}

pub const Seat = struct { game: *Game, player: *Player };

/// The pointer is valid until the game's player list changes.
pub fn seatByToken(store: *Store, token: []const u8) ?Seat {
    if (token.len != @sizeOf(Token)) return null;
    for (store.games.items) |game| {
        for (game.players.items) |*p| {
            if (std.crypto.timing_safe.eql(Token, p.token, token[0..@sizeOf(Token)].*)) {
                return .{ .game = game, .player = p };
            }
        }
    }
    return null;
}

pub fn join(store: *Store, game: *Game, name: []const u8) Error!*Player {
    if (game.closed) return error.JoiningClosed;
    return store.addPlayer(game, name, null);
}

/// For someone without a phone, added by the game master (also while
/// joining is closed).
pub fn addWithoutPhone(store: *Store, game: *Game, name: []const u8) Error!*Player {
    return store.addPlayer(game, name, store.newPersonalCode());
}

fn addPlayer(store: *Store, game: *Game, name: []const u8, personal: ?PersonalCode) Error!*Player {
    if (game.drawn) return error.AlreadyDrawn;
    if (game.players.items.len >= max_players) return error.GameFull;
    const clean = cleanText(name, max_name_len, false) orelse return error.NameInvalid;
    for (game.players.items) |p| {
        if (std.ascii.eqlIgnoreCase(p.name, clean)) return error.NameTaken;
    }

    const owned = try store.gpa.dupe(u8, clean);
    errdefer store.gpa.free(owned);
    try game.players.append(store.gpa, .{
        .id = game.next_id,
        .name = owned,
        .token = store.newToken(),
        .personal = personal,
    });
    game.next_id += 1;
    return &game.players.items[game.players.items.len - 1];
}

pub const CodeError = Allocator.Error || error{ UnknownCode, TooManyAttempts };

pub const CodeSeat = struct {
    seat: Seat,
    /// It was a rejoin code: the device takes the player's place for good,
    /// and the code is used up.
    rejoined: bool,
};

/// Finds a player by a personal or rejoin code. Dashes, spaces and case
/// don't matter. `device` is the guesser's address.
pub fn seatByPersonalCode(store: *Store, given: []const u8, device: []const u8, now: i64) CodeError!CodeSeat {
    if (store.wrong_personal_codes.blocked(device, now)) return error.TooManyAttempts;
    var typed: [8]u8 = undefined;
    var n: usize = 0;
    for (given) |c| {
        if (c == '-' or c == ' ') continue;
        if (n < typed.len) typed[n] = std.ascii.toUpper(c);
        n += 1;
    }
    if (n == typed.len) {
        for (store.games.items) |game| {
            for (game.players.items) |*p| {
                const seat: Seat = .{ .game = game, .player = p };
                if (codeMatches(p.personal, typed)) return .{ .seat = seat, .rejoined = false };
                if (codeMatches(p.rejoin, typed)) {
                    p.rejoin = null;
                    return .{ .seat = seat, .rejoined = true };
                }
            }
        }
    }
    try store.wrong_personal_codes.fail(store.gpa, device, now);
    return error.UnknownCode;
}

fn codeMatches(code: ?PersonalCode, typed: [8]u8) bool {
    const c = code orelse return false;
    return std.crypto.timing_safe.eql([8]u8, c[0..4].* ++ c[5..9].*, typed);
}

/// A one-time code to bring the player back on a device that forgot the
/// game. Whatever device had them before is logged out, so a player is
/// never on two devices; their role stays seen if it was.
pub fn reconnect(store: *Store, p: *Player) Error!void {
    if (p.personal != null) return error.HasPersonalCode;
    p.token = store.newToken();
    p.rejoin = store.newPersonalCode();
}

pub const RoomCodeError = Allocator.Error || error{ NoSuchGame, TooManyAttempts };

/// For people who type a room code, as opposed to admins choosing a game.
pub fn gameByRoomCode(store: *Store, code: []const u8, device: []const u8, now: i64) RoomCodeError!*Game {
    if (store.wrong_room_codes.blocked(device, now)) return error.TooManyAttempts;
    if (store.gameByCode(code)) |game| return game;
    try store.wrong_room_codes.fail(store.gpa, device, now);
    return error.NoSuchGame;
}

pub fn removePlayer(store: *Store, game: *Game, id: u32) Error!void {
    if (game.drawn) return error.AlreadyDrawn;
    for (game.players.items, 0..) |p, i| {
        if (p.id == id) {
            store.gpa.free(p.name);
            _ = game.players.orderedRemove(i);
            return;
        }
    }
    return error.NoSuchPlayer;
}

/// All or none: if one of them doesn't exist, nobody is removed.
pub fn removePlayers(store: *Store, game: *Game, ids: []const u32) Error!void {
    if (game.drawn) return error.AlreadyDrawn;
    for (ids) |id| {
        if (game.player(id) == null) return error.NoSuchPlayer;
    }
    for (ids) |id| store.removePlayer(game, id) catch {};
}

/// There must be at least one murderer and at least one other player.
fn checkCount(game: *const Game, count: usize) Error!void {
    if (count < 1 or count >= game.players.items.len) return error.BadCount;
}

/// Makes `count` murderers: the players in `fixed` for sure, the rest drawn
/// among the others. Players can't tell how they became murderers.
pub fn draw(store: *Store, game: *Game, count: usize, fixed: []const u32) Error!void {
    if (game.drawn) return error.AlreadyDrawn;
    try checkCount(game, count);
    if (fixed.len > count) return error.BadCount;
    for (fixed, 0..) |id, i| {
        if (game.player(id) == null) return error.NoSuchPlayer;
        if (std.mem.findScalar(u32, fixed[0..i], id) != null) return error.BadCount;
    }

    const players = game.players.items;
    // The players not fixed, to draw the rest from.
    const order = try store.gpa.alloc(u32, players.len - fixed.len);
    defer store.gpa.free(order);
    var n: usize = 0;
    for (players, 0..) |p, i| {
        if (std.mem.findScalar(u32, fixed, p.id) != null) continue;
        order[n] = @intCast(i);
        n += 1;
    }
    // The first steps of a Fisher-Yates shuffle.
    const rest = count - fixed.len;
    for (0..rest) |i| {
        const j = i + store.random.uintLessThan(usize, order.len - i);
        std.mem.swap(u32, &order[i], &order[j]);
    }

    for (players) |*p| {
        p.murderer = std.mem.findScalar(u32, fixed, p.id) != null;
        p.chosen = false;
    }
    for (order[0..rest]) |i| players[i].murderer = true;
    game.drawn = true;
}

/// Replaces the players chosen for the next draw.
pub fn choose(game: *Game, ids: []const u32) Error!void {
    if (game.drawn) return error.AlreadyDrawn;
    if (ids.len > 0 and ids.len >= game.players.items.len) return error.BadCount;
    for (ids, 0..) |id, i| {
        if (game.player(id) == null) return error.NoSuchPlayer;
        if (std.mem.findScalar(u32, ids[0..i], id) != null) return error.BadCount;
    }
    for (game.players.items) |*p| p.chosen = std.mem.findScalar(u32, ids, p.id) != null;
}

/// The ids of the chosen players, for `draw`.
pub fn chosenIds(game: *const Game, out: []u32) []u32 {
    var n: usize = 0;
    for (game.players.items) |p| {
        if (!p.chosen) continue;
        out[n] = p.id;
        n += 1;
    }
    return out[0..n];
}

/// A role is shown only once, so nobody can prove their innocence later.
pub fn reveal(game: *Game, p: *Player, now: i64) Error!bool {
    if (!game.drawn) return error.NotDrawn;
    if (!p.seen) {
        p.seen = true;
        p.seen_at = now;
    } else if (!p.showing(now)) {
        return error.AlreadySeen;
    }
    return p.murderer;
}

pub fn hide(p: *Player) void {
    p.seen_at = 0;
}

/// Passwords are generated, so they are long enough for a plain hash.
/// Dashes, spaces and case don't matter when logging in.
fn hashPassword(password: []const u8) Hash {
    var sha: std.crypto.hash.sha2.Sha256 = .init(.{});
    for (password) |c| {
        if (c == '-' or c == ' ') continue;
        sha.update(&.{std.ascii.toLower(c)});
    }
    return sha.finalResult();
}

pub fn addAdmin(store: *Store, name: []const u8) Error!struct { admin: *Admin, password: Password } {
    if (store.admins.items.len >= max_admins) return error.TooManyAdmins;
    const clean = cleanText(name, max_name_len, false) orelse return error.NameInvalid;
    for (store.admins.items) |a| {
        if (std.ascii.eqlIgnoreCase(a.name, clean)) return error.NameTaken;
    }

    // No 0/o, 1/l/i: easy to read out and type.
    const alphabet = "abcdefghjkmnpqrstuvwxyz23456789";
    var password: Password = undefined;
    for (&password, 0..) |*c, i| {
        c.* = if (i % 5 == 4) '-' else alphabet[store.random.uintLessThan(usize, alphabet.len)];
    }

    const owned = try store.gpa.dupe(u8, clean);
    errdefer store.gpa.free(owned);
    try store.admins.append(store.gpa, .{
        .id = store.next_admin_id,
        .name = owned,
        .hash = hashPassword(&password),
    });
    store.next_admin_id += 1;
    return .{ .admin = &store.admins.items[store.admins.items.len - 1], .password = password };
}

/// Also ends the admin's sessions and takes away their access to games.
/// Their own games go to the super admin.
pub fn removeAdmin(store: *Store, id: u32) Error!void {
    for (store.admins.items, 0..) |a, i| {
        if (a.id != id) continue;
        store.gpa.free(a.name);
        _ = store.admins.orderedRemove(i);
        for (store.games.items) |game| {
            if (std.mem.findScalar(u32, game.access.items, id)) |k| _ = game.access.swapRemove(k);
            if (game.owner == id) game.owner = super_admin;
        }
        var k: usize = 0;
        while (k < store.sessions.items.len) {
            if (store.sessions.items[k].admin == id) {
                _ = store.sessions.swapRemove(k);
            } else {
                k += 1;
            }
        }
        return;
    }
    return error.NoSuchAdmin;
}

pub fn adminName(store: *const Store, id: u32) ?[]const u8 {
    for (store.admins.items) |a| {
        if (a.id == id) return a.name;
    }
    return null;
}

pub const LoginError = Allocator.Error || error{ WrongPassword, TooManyAttempts };

/// `device` is the address the login comes from.
pub fn login(store: *Store, super_password: []const u8, given: []const u8, device: []const u8, now: i64) LoginError!Session {
    if (store.wrong_passwords.blocked(device, now)) return error.TooManyAttempts;

    const admin = admin: {
        if (passwordsMatch(super_password, given)) break :admin super_admin;
        const hash = hashPassword(given);
        for (store.admins.items) |a| {
            if (std.crypto.timing_safe.eql(Hash, a.hash, hash)) break :admin a.id;
        }
        try store.wrong_passwords.fail(store.gpa, device, now);
        return error.WrongPassword;
    };

    store.dropExpiredSessions(now);
    const new: Session = .{ .token = store.newToken(), .admin = admin, .expires = now + session_seconds };
    try store.sessions.append(store.gpa, new);
    return new;
}

fn passwordsMatch(expected: []const u8, given: []const u8) bool {
    const Sha256 = std.crypto.hash.sha2.Sha256;
    var a: Hash = undefined;
    var b: Hash = undefined;
    Sha256.hash(expected, &a, .{});
    Sha256.hash(given, &b, .{});
    return std.crypto.timing_safe.eql(Hash, a, b);
}

pub fn sessionByToken(store: *Store, token: []const u8, now: i64) ?Session {
    if (token.len != @sizeOf(Token)) return null;
    for (store.sessions.items) |s| {
        if (std.crypto.timing_safe.eql(Token, s.token, token[0..@sizeOf(Token)].*) and now < s.expires) return s;
    }
    return null;
}

pub fn logout(store: *Store, token: []const u8) void {
    for (store.sessions.items, 0..) |s, i| {
        if (std.mem.eql(u8, &s.token, token)) {
            _ = store.sessions.swapRemove(i);
            return;
        }
    }
}

fn dropExpiredSessions(store: *Store, now: i64) void {
    var i: usize = 0;
    while (i < store.sessions.items.len) {
        if (now >= store.sessions.items[i].expires) {
            _ = store.sessions.swapRemove(i);
        } else {
            i += 1;
        }
    }
}

fn newToken(store: *Store) Token {
    var bytes: [@sizeOf(Token) / 2]u8 = undefined;
    store.random.bytes(&bytes);
    return std.fmt.bytesToHex(bytes, .lower);
}

fn newPersonalCode(store: *Store) PersonalCode {
    // No 0/O, 1/I/L: easy to read off a card.
    const alphabet = "ABCDEFGHJKMNPQRSTUVWXYZ23456789";
    while (true) {
        var code: PersonalCode = undefined;
        for (&code, 0..) |*c, i| {
            c.* = if (i == 4) '-' else alphabet[store.random.uintLessThan(usize, alphabet.len)];
        }
        if (!store.personalCodeExists(code)) return code;
    }
}

fn personalCodeExists(store: *const Store, code: PersonalCode) bool {
    for (store.games.items) |game| {
        for (game.players.items) |p| {
            if (p.personal != null and std.mem.eql(u8, &p.personal.?, &code)) return true;
            if (p.rejoin != null and std.mem.eql(u8, &p.rejoin.?, &code)) return true;
        }
    }
    return false;
}

fn newCode(store: *Store) Code {
    while (true) {
        var code: Code = undefined;
        for (&code) |*c| c.* = '0' + store.random.uintLessThan(u8, 10);
        if (store.gameByCode(&code) == null) return code;
    }
}

/// Trims spaces and rejects control and invisible characters and invalid UTF-8.
fn cleanText(text: []const u8, max_len: usize, allow_empty: bool) ?[]const u8 {
    const trimmed = std.mem.trim(u8, text, " \t");
    if (trimmed.len == 0 and !allow_empty) return null;
    if (trimmed.len > max_len) return null;
    if (!std.unicode.utf8ValidateSlice(trimmed)) return null;
    var it: std.unicode.Utf8Iterator = .{ .bytes = trimmed, .i = 0 };
    while (it.nextCodepoint()) |c| {
        if (c < 0x20 or c == 0x7f or invisible(c)) return null;
    }
    return trimmed;
}

/// Characters that show nothing, so "Anna" and "Anna" with one of them
/// would look like the same person.
fn invisible(c: u21) bool {
    return switch (c) {
        0x80...0x9f, 0xad, 0x34f, 0x61c, 0x115f, 0x1160, 0x17b4, 0x17b5, 0x180b...0x180f => true,
        0x200b...0x200f, 0x202a...0x202e, 0x2060...0x206f, 0x3164, 0xfe00...0xfe0f, 0xfeff, 0xffa0 => true,
        0xfff0...0xfff8, 0xe0000...0xe0fff => true,
        else => false,
    };
}

// Saved form

const SavedPlayer = struct {
    id: u32,
    name: []const u8,
    token: []const u8,
    personal: ?[]const u8 = null,
    rejoin: ?[]const u8 = null,
    chosen: bool = false,
    murderer: bool,
    seen: bool,
    seen_at: i64 = 0,
};

const SavedGame = struct {
    code: []const u8,
    title: []const u8,
    round: u32 = 1,
    /// Missing in files from before games were deleted automatically.
    last_active: ?i64 = null,
    closed: bool = false,
    share_murderers: bool = false,
    drawn: bool,
    next_id: u32,
    players: []const SavedPlayer,
    owner: u32 = super_admin,
    access: []const u32 = &.{},
};

const SavedAdmin = struct {
    id: u32,
    name: []const u8,
    /// SHA-256 of the password, in hex.
    hash: []const u8,
};

const Saved = struct {
    games: []const SavedGame,
    admins: []const SavedAdmin = &.{},
    next_admin_id: u32 = super_admin + 1,
};

pub fn toJson(store: *const Store, arena: Allocator) Allocator.Error![]u8 {
    const games = try arena.alloc(SavedGame, store.games.items.len);
    for (games, store.games.items) |*s, game| {
        const players = try arena.alloc(SavedPlayer, game.players.items.len);
        for (players, game.players.items) |*sp, *p| {
            sp.* = .{
                .id = p.id,
                .name = p.name,
                .token = &p.token,
                .personal = if (p.personal) |*code| code else null,
                .rejoin = if (p.rejoin) |*code| code else null,
                .chosen = p.chosen,
                .murderer = p.murderer,
                .seen = p.seen,
                .seen_at = p.seen_at,
            };
        }
        s.* = .{
            .code = &game.code,
            .title = game.title,
            .round = game.round,
            .last_active = game.last_active,
            .closed = game.closed,
            .share_murderers = game.share_murderers,
            .drawn = game.drawn,
            .next_id = game.next_id,
            .players = players,
            .owner = game.owner,
            .access = game.access.items,
        };
    }
    const admins = try arena.alloc(SavedAdmin, store.admins.items.len);
    for (admins, store.admins.items) |*s, a| {
        s.* = .{ .id = a.id, .name = a.name, .hash = try arena.dupe(u8, &std.fmt.bytesToHex(a.hash, .lower)) };
    }
    return std.json.Stringify.valueAlloc(arena, Saved{
        .games = games,
        .admins = admins,
        .next_admin_id = store.next_admin_id,
    }, .{ .whitespace = .indent_1 });
}

pub const LoadError = Allocator.Error || error{InvalidSaveFile};

fn savedCode(text: ?[]const u8) LoadError!?PersonalCode {
    const code = text orelse return null;
    if (code.len != @sizeOf(PersonalCode)) return error.InvalidSaveFile;
    return code[0..@sizeOf(PersonalCode)].*;
}

/// Replaces the store's games and admins with the ones in `json`.
pub fn loadJson(store: *Store, json: []const u8, now: i64) LoadError!void {
    var arena_state: std.heap.ArenaAllocator = .init(store.gpa);
    defer arena_state.deinit();
    const saved = std.json.parseFromSliceLeaky(Saved, arena_state.allocator(), json, .{
        .ignore_unknown_fields = true,
    }) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.InvalidSaveFile,
    };

    var loaded: Store = .init(store.gpa, store.random);
    errdefer loaded.deinit();
    for (saved.games) |s| {
        if (s.code.len != code_len) return error.InvalidSaveFile;
        const game = try store.gpa.create(Game);
        game.* = .{
            .code = s.code[0..code_len].*,
            .title = store.gpa.dupe(u8, s.title) catch |e| {
                store.gpa.destroy(game);
                return e;
            },
            .round = s.round,
            .last_active = s.last_active orelse now,
            .owner = s.owner,
            .closed = s.closed,
            .share_murderers = s.share_murderers,
            .drawn = s.drawn,
            .next_id = s.next_id,
        };
        loaded.games.append(store.gpa, game) catch |e| {
            loaded.freeGame(game);
            return e;
        };
        try game.access.appendSlice(store.gpa, s.access);
        for (s.players) |sp| {
            if (sp.token.len != @sizeOf(Token) or sp.id >= s.next_id) return error.InvalidSaveFile;
            const personal = try savedCode(sp.personal);
            const rejoin = try savedCode(sp.rejoin);
            const name = try store.gpa.dupe(u8, sp.name);
            game.players.append(store.gpa, .{
                .id = sp.id,
                .name = name,
                .token = sp.token[0..@sizeOf(Token)].*,
                .personal = personal,
                .rejoin = rejoin,
                .chosen = sp.chosen,
                .murderer = sp.murderer,
                .seen = sp.seen,
                .seen_at = sp.seen_at,
            }) catch |e| {
                store.gpa.free(name);
                return e;
            };
        }
    }

    for (saved.admins) |s| {
        var hash: Hash = undefined;
        const decoded = std.fmt.hexToBytes(&hash, s.hash) catch return error.InvalidSaveFile;
        if (decoded.len != hash.len or s.id <= super_admin or s.id >= saved.next_admin_id) return error.InvalidSaveFile;
        const name = try store.gpa.dupe(u8, s.name);
        loaded.admins.append(store.gpa, .{ .id = s.id, .name = name, .hash = hash }) catch |e| {
            store.gpa.free(name);
            return e;
        };
    }
    loaded.next_admin_id = saved.next_admin_id;

    // Sessions and failed logins stay as they are.
    for (store.games.items) |game| store.freeGame(game);
    store.games.deinit(store.gpa);
    for (store.admins.items) |a| store.gpa.free(a.name);
    store.admins.deinit(store.gpa);
    store.games = loaded.games;
    store.admins = loaded.admins;
    store.next_admin_id = loaded.next_admin_id;
}

// Tests

const testing = std.testing;

fn testStore(prng: *std.Random.DefaultPrng) Store {
    prng.* = .init(42);
    return .init(testing.allocator, prng.random());
}

fn addPlayers(store: *Store, game: *Game, names: []const []const u8) !void {
    for (names) |name| _ = try store.join(game, name);
}

test "join checks names" {
    var prng: std.Random.DefaultPrng = undefined;
    var store = testStore(&prng);
    defer store.deinit();
    const game = try store.createGame("Sommerfreizeit", super_admin, t0);

    const anna = try store.join(game, "  Anna ");
    try testing.expectEqualStrings("Anna", anna.name);
    try testing.expectError(error.NameTaken, store.join(game, "anna"));
    try testing.expectError(error.NameInvalid, store.join(game, "   "));
    try testing.expectError(error.NameInvalid, store.join(game, "a\nb"));
    try testing.expectError(error.NameInvalid, store.join(game, "Anna\u{200b}"));
    try testing.expectError(error.NameInvalid, store.join(game, "\u{202e}annA"));
    try testing.expectError(error.NameInvalid, store.join(game, &@as([max_name_len + 1]u8, @splat('x'))));
    _ = try store.join(game, "Jörg");
    try testing.expectEqual(2, game.players.items.len);
}

test "codes and tokens find their game" {
    var prng: std.Random.DefaultPrng = undefined;
    var store = testStore(&prng);
    defer store.deinit();
    const a = try store.createGame("", super_admin, t0);
    const b = try store.createGame("B", super_admin, t0);
    try testing.expect(!std.mem.eql(u8, &a.code, &b.code));
    try testing.expectEqual(b, store.gameByCode(&b.code).?);
    try testing.expectEqual(null, store.gameByCode("nope"));

    const p = try store.join(b, "Ben");
    const seat = store.seatByToken(&p.token).?;
    try testing.expectEqual(b, seat.game);
    try testing.expectEqual(null, store.seatByToken("nope"));
}

const t0 = 1_800_000_000;

test "logging in" {
    var prng: std.Random.DefaultPrng = undefined;
    var store = testStore(&prng);
    defer store.deinit();

    const s = try store.login("geheim", "geheim", "10.0.0.1", t0);
    try testing.expectEqual(super_admin, s.admin);
    try testing.expectEqual(s, store.sessionByToken(&s.token, t0 + 1).?);
    try testing.expectEqual(null, store.sessionByToken(&s.token, t0 + session_seconds));
    try testing.expectError(error.WrongPassword, store.login("geheim", "Geheim", "10.0.0.1", t0));
    try testing.expectError(error.WrongPassword, store.login("geheim", "", "10.0.0.1", t0));

    store.logout(&s.token);
    try testing.expectEqual(null, store.sessionByToken(&s.token, t0 + 1));
}

test "admins get generated passwords and can be removed" {
    var prng: std.Random.DefaultPrng = undefined;
    var store = testStore(&prng);
    defer store.deinit();

    const added = try store.addAdmin("Lena");
    const password = added.password;
    const id = added.admin.id;
    try testing.expect(id != super_admin);
    try testing.expectEqual('-', password[4]);
    try testing.expectError(error.NameTaken, store.addAdmin("lena"));

    // Typed without dashes or in capitals is fine.
    var typed: [16]u8 = undefined;
    var n: usize = 0;
    for (password) |c| {
        if (c == '-') continue;
        typed[n] = std.ascii.toUpper(c);
        n += 1;
    }
    const s = try store.login("geheim", &typed, "10.0.0.1", t0);
    try testing.expectEqual(id, s.admin);
    try testing.expectEqualStrings("Lena", store.adminName(id).?);

    // Removing an admin also ends their sessions.
    try store.removeAdmin(id);
    try testing.expectEqual(null, store.sessionByToken(&s.token, t0 + 1));
    try testing.expectError(error.WrongPassword, store.login("geheim", &password, "10.0.0.1", t0));
    try testing.expectError(error.NoSuchAdmin, store.removeAdmin(id));
}

test "access to games" {
    var prng: std.Random.DefaultPrng = undefined;
    var store = testStore(&prng);
    defer store.deinit();

    const lena = (try store.addAdmin("Lena")).admin.id;
    const max = (try store.addAdmin("Max")).admin.id;
    const y = try store.createGame("Y", super_admin, t0);
    const z = try store.createGame("Z", lena, t0);

    // Lena owns Z; the super admin owns everything.
    try testing.expect(z.ownedBy(lena) and z.ownedBy(super_admin) and !y.ownedBy(lena));
    try testing.expect(z.allows(lena) and !y.allows(lena));

    // Max is invited to Y: allowed, but not an owner.
    try store.setAccess(y, max, true);
    try store.setAccess(y, max, true);
    try testing.expectEqual(1, y.access.items.len);
    try testing.expect(y.allows(max) and !y.ownedBy(max) and !z.allows(max));
    try store.setAccess(y, max, false);
    try testing.expect(!y.allows(max));
    try testing.expectError(error.NoSuchAdmin, store.setAccess(y, 99, true));
    try testing.expectError(error.NoSuchAdmin, store.setAccess(z, lena, true));

    // Removing Lena hands her game to the super admin.
    try store.setAccess(z, max, true);
    try store.removeAdmin(lena);
    try testing.expectEqual(super_admin, z.owner);
    try testing.expect(z.allows(max));
    try store.removeAdmin(max);
    try testing.expectEqual(0, z.access.items.len);
}

test "players without a phone use their personal code" {
    var prng: std.Random.DefaultPrng = undefined;
    var store = testStore(&prng);
    defer store.deinit();
    const game = try store.createGame("", super_admin, t0);
    _ = try store.join(game, "Anna");
    const ben = try store.addWithoutPhone(game, "Ben");
    const code = ben.personal.?;
    try testing.expectEqual('-', code[4]);
    try testing.expectEqual(null, game.player(1).?.personal);
    try testing.expectError(error.NameTaken, store.addWithoutPhone(game, "anna"));

    // As typed on a phone: lower case, no dash.
    var typed: [8]u8 = undefined;
    for (typed[0..4], code[0..4]) |*t, c| t.* = std.ascii.toLower(c);
    for (typed[4..], code[5..]) |*t, c| t.* = std.ascii.toLower(c);
    const found = try store.seatByPersonalCode(&typed, "10.0.0.1", t0);
    try testing.expectEqual(game, found.seat.game);
    try testing.expectEqualStrings("Ben", found.seat.player.name);
    try testing.expect(!found.rejoined);
    try testing.expectEqual(ben, (try store.seatByPersonalCode(&code, "10.0.0.1", t0)).seat.player);

    try testing.expectError(error.UnknownCode, store.seatByPersonalCode("AAAA-AAAA", "10.0.0.1", t0));
    try testing.expectError(error.UnknownCode, store.seatByPersonalCode("", "10.0.0.1", t0));
    try testing.expectError(error.UnknownCode, store.seatByPersonalCode(&(code ++ "X".*), "10.0.0.1", t0));
}

test "a player whose device forgot the game comes back with a code" {
    var prng: std.Random.DefaultPrng = undefined;
    var store = testStore(&prng);
    defer store.deinit();
    const game = try store.createGame("", super_admin, t0);
    _ = try store.join(game, "Anna");
    _ = try store.join(game, "Ben");
    _ = try store.addWithoutPhone(game, "Clara");
    try store.draw(game, 1, &.{});
    const anna = game.player(1).?;
    _ = try reveal(game, anna, t0);
    const old_token = anna.token;

    try store.reconnect(anna);
    const code = anna.rejoin.?;
    // The old device is logged out right away.
    try testing.expectEqual(null, store.seatByToken(&old_token));

    const found = try store.seatByPersonalCode(&code, "10.0.0.1", t0 + 100);
    try testing.expect(found.rejoined);
    try testing.expectEqual(anna, found.seat.player);
    try testing.expect(store.seatByToken(&anna.token) != null);
    // Used up, and the role stays seen.
    try testing.expectEqual(null, anna.rejoin);
    try testing.expectError(error.UnknownCode, store.seatByPersonalCode(&code, "10.0.0.1", t0 + 100));
    try testing.expectError(error.AlreadySeen, reveal(game, anna, t0 + 100));

    // Players without a phone have their code already.
    try testing.expectError(error.HasPersonalCode, store.reconnect(game.player(3).?));
}

test "guessing personal codes is limited" {
    var prng: std.Random.DefaultPrng = undefined;
    var store = testStore(&prng);
    defer store.deinit();
    const game = try store.createGame("", super_admin, t0);
    const code = (try store.addWithoutPhone(game, "Ben")).personal.?;

    for (0..Attempts.max_per_minute) |_| try testing.expectError(error.UnknownCode, store.seatByPersonalCode("AAAA-AAAA", "10.0.0.1", t0));
    try testing.expectError(error.TooManyAttempts, store.seatByPersonalCode(&code, "10.0.0.1", t0 + 59));
    // Other devices aren't affected.
    _ = try store.seatByPersonalCode(&code, "10.0.0.2", t0 + 59);
    _ = try store.seatByPersonalCode(&code, "10.0.0.1", t0 + 60);
}

test "too many wrong passwords block logging in from that device for a minute" {
    var prng: std.Random.DefaultPrng = undefined;
    var store = testStore(&prng);
    defer store.deinit();

    for (0..Attempts.max_per_minute) |_| try testing.expectError(error.WrongPassword, store.login("geheim", "rate", "10.0.0.1", t0));
    try testing.expectError(error.TooManyAttempts, store.login("geheim", "geheim", "10.0.0.1", t0 + 59));
    _ = try store.login("geheim", "geheim", "10.0.0.2", t0 + 59);
    _ = try store.login("geheim", "geheim", "10.0.0.1", t0 + 60);
}

test "wrong room codes are limited separately" {
    var prng: std.Random.DefaultPrng = undefined;
    var store = testStore(&prng);
    defer store.deinit();
    const game = try store.createGame("", super_admin, t0);

    for (0..Attempts.max_per_minute) |_| try testing.expectError(error.NoSuchGame, store.gameByRoomCode("000000", "10.0.0.1", t0));
    try testing.expectError(error.TooManyAttempts, store.gameByRoomCode(&game.code, "10.0.0.1", t0));
    try testing.expectEqual(game, try store.gameByRoomCode(&game.code, "10.0.0.2", t0));
    // Players mistyping codes don't lock the game master out.
    _ = try store.login("geheim", "geheim", "10.0.0.1", t0);
}

test "draw picks exactly count murderers" {
    var prng: std.Random.DefaultPrng = undefined;
    var store = testStore(&prng);
    defer store.deinit();
    const game = try store.createGame("", super_admin, t0);
    try addPlayers(&store, game, &.{ "A", "B", "C", "D", "E", "F" });

    try testing.expectError(error.BadCount, store.draw(game, 0, &.{}));
    try testing.expectError(error.BadCount, store.draw(game, 6, &.{}));
    try store.draw(game, 2, &.{});
    var murderers: usize = 0;
    for (game.players.items) |p| murderers += @intFromBool(p.murderer);
    try testing.expectEqual(2, murderers);

    try testing.expectError(error.AlreadyDrawn, store.draw(game, 2, &.{}));
    try testing.expectError(error.AlreadyDrawn, store.join(game, "Late"));
    try testing.expectError(error.AlreadyDrawn, store.removePlayer(game, 1));
}

test "draw gives everyone a fair chance" {
    var prng: std.Random.DefaultPrng = undefined;
    var store = testStore(&prng);
    defer store.deinit();

    var hits: [5]u32 = @splat(0);
    const rounds = 5000;
    for (0..rounds) |_| {
        const game = try store.createGame("", super_admin, t0);
        try addPlayers(&store, game, &.{ "A", "B", "C", "D", "E" });
        try store.draw(game, 1, &.{});
        for (game.players.items, 0..) |p, i| hits[i] += @intFromBool(p.murderer);
        store.deleteGame(game);
    }
    for (hits) |h| try testing.expect(h > rounds / 5 * 8 / 10 and h < rounds / 5 * 12 / 10);
}

test "chosen players are murderers for sure" {
    var prng: std.Random.DefaultPrng = undefined;
    var store = testStore(&prng);
    defer store.deinit();
    const game = try store.createGame("", super_admin, t0);
    try addPlayers(&store, game, &.{ "A", "B", "C" });

    try testing.expectError(error.NoSuchPlayer, store.draw(game, 1, &.{9}));
    try testing.expectError(error.BadCount, store.draw(game, 2, &.{ 2, 2 }));
    try testing.expectError(error.BadCount, store.draw(game, 1, &.{ 1, 2 }));
    try testing.expectError(error.BadCount, store.draw(game, 3, &.{ 1, 2, 3 }));
    try store.draw(game, 1, &.{2});
    try testing.expect(!game.player(1).?.murderer);
    try testing.expect(game.player(2).?.murderer);
    try testing.expect(!game.player(3).?.murderer);
    try testing.expect(game.drawn);
}

test "a choice is kept until the draw, then forgotten" {
    var prng: std.Random.DefaultPrng = undefined;
    var store = testStore(&prng);
    defer store.deinit();
    const game = try store.createGame("", super_admin, t0);
    try addPlayers(&store, game, &.{ "A", "B", "C", "D" });

    try choose(game, &.{ 2, 3 });
    try testing.expect(game.player(2).?.chosen and game.player(3).?.chosen and !game.player(1).?.chosen);
    try choose(game, &.{3});
    try testing.expect(!game.player(2).?.chosen);
    try testing.expectError(error.BadCount, choose(game, &.{ 1, 2, 3, 4 }));
    try testing.expectError(error.NoSuchPlayer, choose(game, &.{9}));

    var buf: [max_players]u32 = undefined;
    try store.draw(game, 2, chosenIds(game, &buf));
    try testing.expect(game.player(3).?.murderer);
    for (game.players.items) |p| try testing.expect(!p.chosen);
    try testing.expectError(error.AlreadyDrawn, choose(game, &.{1}));
}

test "the rest is drawn fairly among the others" {
    var prng: std.Random.DefaultPrng = undefined;
    var store = testStore(&prng);
    defer store.deinit();

    // A is chosen; one more of B to E is drawn.
    var hits: [5]u32 = @splat(0);
    const rounds = 4000;
    for (0..rounds) |_| {
        const game = try store.createGame("", super_admin, t0);
        try addPlayers(&store, game, &.{ "A", "B", "C", "D", "E" });
        try store.draw(game, 2, &.{1});
        for (game.players.items, 0..) |p, i| hits[i] += @intFromBool(p.murderer);
        store.deleteGame(game);
    }
    try testing.expectEqual(rounds, hits[0]);
    for (hits[1..]) |h| try testing.expect(h > rounds / 4 * 8 / 10 and h < rounds / 4 * 12 / 10);
}

test "a role is shown only once" {
    var prng: std.Random.DefaultPrng = undefined;
    var store = testStore(&prng);
    defer store.deinit();
    const game = try store.createGame("", super_admin, t0);
    try addPlayers(&store, game, &.{ "A", "B" });
    const a = game.player(1).?;

    try testing.expectError(error.NotDrawn, reveal(game, a, t0));
    try store.draw(game, 1, &.{1});
    try testing.expect(try reveal(game, a, t0));
    // Again within the window, e.g. after the browser reloaded the page.
    try testing.expect(try reveal(game, a, t0 + show_seconds - 1));
    try testing.expectEqual(1, a.secondsLeft(t0 + show_seconds - 1));
    try testing.expectError(error.AlreadySeen, reveal(game, a, t0 + show_seconds));
}

test "hiding a role ends the window" {
    var prng: std.Random.DefaultPrng = undefined;
    var store = testStore(&prng);
    defer store.deinit();
    const game = try store.createGame("", super_admin, t0);
    try addPlayers(&store, game, &.{ "A", "B" });
    try store.draw(game, 1, &.{});
    const a = game.player(1).?;

    _ = try reveal(game, a, t0);
    hide(a);
    try testing.expect(a.seen);
    try testing.expectError(error.AlreadySeen, reveal(game, a, t0 + 1));
}

test "removing a player keeps the other ids" {
    var prng: std.Random.DefaultPrng = undefined;
    var store = testStore(&prng);
    defer store.deinit();
    const game = try store.createGame("", super_admin, t0);
    try addPlayers(&store, game, &.{ "A", "B", "C" });
    try store.removePlayer(game, 2);
    try testing.expectError(error.NoSuchPlayer, store.removePlayer(game, 2));
    const d = try store.join(game, "D");
    try testing.expectEqual(4, d.id);
    try testing.expectEqualStrings("C", game.player(3).?.name);
}

test "save and load" {
    var prng: std.Random.DefaultPrng = undefined;
    var store = testStore(&prng);
    defer store.deinit();
    const game = try store.createGame("Camp \"2026\"", super_admin, t0);
    try addPlayers(&store, game, &.{ "Anna", "Ben", "Clara" });
    const dora = (try store.addWithoutPhone(game, "Dora")).personal.?;
    try store.removePlayer(game, 1);
    try store.draw(game, 1, &.{});
    _ = try reveal(game, game.player(2).?, t0);
    _ = try store.createGame("", super_admin, t0);
    const kept = try store.addAdmin("Kept");
    const kept_password = kept.password;
    try store.setAccess(game, kept.admin.id, true);
    try store.removeAdmin((try store.addAdmin("Removed")).admin.id);

    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const json = try store.toJson(arena.allocator());

    var loaded = testStore(&prng);
    defer loaded.deinit();
    _ = try loaded.createGame("replaced", super_admin, t0);
    try loaded.loadJson(json, t0);
    try testing.expectEqualStrings(json, try loaded.toJson(arena.allocator()));
    try testing.expectEqual(2, loaded.games.items.len);
    const g = loaded.gameByCode(&game.code).?;
    try testing.expectEqual(5, g.next_id);
    try testing.expectEqualStrings("Dora", (try loaded.seatByPersonalCode(&dora, "10.0.0.1", t0)).seat.player.name);
    try testing.expect(g.player(2).?.seen);
    try testing.expectEqual(t0, g.player(2).?.seen_at);
    try testing.expect(g.allows(1));

    // The password still works, and ids of removed admins aren't reused.
    try testing.expectEqual(1, loaded.admins.items.len);
    _ = try loaded.login("geheim", &kept_password, "10.0.0.1", t0);
    try testing.expectEqual(3, (try loaded.addAdmin("New")).admin.id);

    try testing.expectError(error.InvalidSaveFile, loaded.loadJson("{", t0));
    try testing.expectError(error.InvalidSaveFile, loaded.loadJson(
        \\{"games":[{"code":"1","title":"","drawn":false,"next_id":1,"players":[]}]}
    , t0));
    try testing.expectError(error.InvalidSaveFile, loaded.loadJson(
        \\{"games":[],"admins":[{"id":1,"name":"A","hash":"00"}],"next_admin_id":2}
    , t0));
    try testing.expectEqual(2, loaded.games.items.len);

    // Files from before games were deleted automatically count as used now.
    try loaded.loadJson(
        \\{"games":[{"code":"123456","title":"","drawn":false,"next_id":1,"players":[]}]}
    , t0 + 5);
    try testing.expectEqual(t0 + 5, loaded.games.items[0].last_active);
    try testing.expectEqual(1, loaded.games.items[0].round);
}

test "a new round keeps the players" {
    var prng: std.Random.DefaultPrng = undefined;
    var store = testStore(&prng);
    defer store.deinit();
    const game = try store.createGame("", super_admin, t0);
    try addPlayers(&store, game, &.{ "A", "B", "C" });

    try testing.expectError(error.NotDrawn, newRound(game));
    try store.draw(game, 1, &.{});
    _ = try reveal(game, game.player(1).?, t0);
    try newRound(game);

    try testing.expectEqual(2, game.round);
    try testing.expect(!game.drawn);
    try testing.expectEqual(3, game.players.items.len);
    for (game.players.items) |p| try testing.expect(!p.murderer and !p.seen and p.seen_at == 0);

    // Latecomers can join again, and everyone can look at the new role.
    _ = try store.join(game, "D");
    try store.draw(game, 2, &.{});
    _ = try reveal(game, game.player(1).?, t0 + 100);
}

test "closing joining" {
    var prng: std.Random.DefaultPrng = undefined;
    var store = testStore(&prng);
    defer store.deinit();
    const game = try store.createGame("", super_admin, t0);
    _ = try store.join(game, "A");

    try setJoining(game, false);
    try testing.expectError(error.JoiningClosed, store.join(game, "B"));
    // The game master can still add someone without a phone.
    _ = try store.addWithoutPhone(game, "C");
    try setJoining(game, true);
    _ = try store.join(game, "B");

    try setJoining(game, false);
    try store.draw(game, 1, &.{});
    try testing.expectError(error.AlreadyDrawn, setJoining(game, true));
    try newRound(game);
    try testing.expect(!game.closed);
}

test "murderers may look up each other if the game allows it" {
    var prng: std.Random.DefaultPrng = undefined;
    var store = testStore(&prng);
    defer store.deinit();
    const game = try store.createGame("", super_admin, t0);
    try addPlayers(&store, game, &.{ "A", "B", "C", "D" });
    var out: [max_players]*const Player = undefined;

    try setShareMurderers(game, true);
    try store.draw(game, 2, &.{ 1, 3 });
    try testing.expectError(error.AlreadyDrawn, setShareMurderers(game, false));
    const a = game.player(1).?;

    // Only while the role is shown.
    try testing.expectError(error.AlreadySeen, otherMurderers(game, a, t0, &out));
    _ = try reveal(game, a, t0);
    const others = try otherMurderers(game, a, t0 + 5, &out);
    try testing.expectEqual(1, others.len);
    try testing.expectEqualStrings("C", others[0].name);
    try testing.expectError(error.AlreadySeen, otherMurderers(game, a, t0 + show_seconds, &out));

    // Never for someone who isn't a murderer.
    const b = game.player(2).?;
    _ = try reveal(game, b, t0);
    try testing.expectError(error.NotShared, otherMurderers(game, b, t0 + 1, &out));

    // Nor when the game doesn't allow it.
    try newRound(game);
    try setShareMurderers(game, false);
    try store.draw(game, 2, &.{ 1, 3 });
    _ = try reveal(game, a, t0 + 100);
    try testing.expectError(error.NotShared, otherMurderers(game, a, t0 + 101, &out));
}

test "removing several players" {
    var prng: std.Random.DefaultPrng = undefined;
    var store = testStore(&prng);
    defer store.deinit();
    const game = try store.createGame("", super_admin, t0);
    try addPlayers(&store, game, &.{ "A", "Fake 1", "Fake 2", "B" });

    try testing.expectError(error.NoSuchPlayer, store.removePlayers(game, &.{ 2, 9 }));
    try testing.expectEqual(4, game.players.items.len);
    try store.removePlayers(game, &.{ 2, 3 });
    try testing.expectEqual(2, game.players.items.len);
    try testing.expectEqualStrings("B", game.player(4).?.name);
}

test "unused games are deleted" {
    var prng: std.Random.DefaultPrng = undefined;
    var store = testStore(&prng);
    defer store.deinit();
    const old = try store.createGame("old", super_admin, t0);
    _ = try store.join(old, "Anna");
    _ = try store.createGame("new", super_admin, t0 + 1);

    try testing.expect(!store.deleteUnusedGames(t0 + keep_seconds - 1));
    try testing.expect(store.deleteUnusedGames(t0 + keep_seconds));
    try testing.expectEqual(1, store.games.items.len);
    try testing.expectEqualStrings("new", store.games.items[0].title);
}
