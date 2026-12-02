//! All games. Not thread-safe: the server holds a lock around every call.

const std = @import("std");
const Allocator = std.mem.Allocator;

const Store = @This();

pub const max_games = 50;
pub const max_players = 300;
pub const max_name_len = 40;
pub const max_title_len = 60;
pub const code_len = 6;
/// How long a role can be shown again after it was first shown, in case
/// the screen locks or the browser reloads the page.
pub const show_seconds = 30;

pub const Code = [code_len]u8;
pub const Token = [32]u8;

pub const Player = struct {
    id: u32,
    name: []u8,
    token: Token,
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
    admin: Token,
    title: []u8,
    drawn: bool = false,
    next_id: u32 = 1,
    players: std.ArrayList(Player) = .empty,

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
};

gpa: Allocator,
random: std.Random,
games: std.ArrayList(*Game) = .empty,

pub fn init(gpa: Allocator, random: std.Random) Store {
    return .{ .gpa = gpa, .random = random };
}

pub fn deinit(store: *Store) void {
    for (store.games.items) |game| store.freeGame(game);
    store.games.deinit(store.gpa);
    store.* = undefined;
}

fn freeGame(store: *Store, game: *Game) void {
    for (game.players.items) |p| store.gpa.free(p.name);
    game.players.deinit(store.gpa);
    store.gpa.free(game.title);
    store.gpa.destroy(game);
}

pub fn createGame(store: *Store, title: []const u8) Error!*Game {
    if (store.games.items.len >= max_games) return error.TooManyGames;
    const clean = cleanText(title, max_title_len, true) orelse return error.TitleInvalid;

    const game = try store.gpa.create(Game);
    errdefer store.gpa.destroy(game);
    game.* = .{
        .code = store.newCode(),
        .admin = store.newToken(),
        .title = try store.gpa.dupe(u8, clean),
    };
    errdefer store.gpa.free(game.title);
    try store.games.append(store.gpa, game);
    return game;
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

pub fn gameByCode(store: *Store, code: []const u8) ?*Game {
    for (store.games.items) |game| {
        if (std.mem.eql(u8, &game.code, code)) return game;
    }
    return null;
}

pub fn gameByAdmin(store: *Store, token: []const u8) ?*Game {
    if (token.len != @sizeOf(Token)) return null;
    for (store.games.items) |game| {
        if (std.crypto.timing_safe.eql(Token, game.admin, token[0..@sizeOf(Token)].*)) return game;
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
    });
    game.next_id += 1;
    return &game.players.items[game.players.items.len - 1];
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

/// There must be at least one murderer and at least one other player.
fn checkCount(game: *const Game, count: usize) Error!void {
    if (count < 1 or count >= game.players.items.len) return error.BadCount;
}

pub fn draw(store: *Store, game: *Game, count: usize) Error!void {
    if (game.drawn) return error.AlreadyDrawn;
    try checkCount(game, count);

    const players = game.players.items;
    const order = try store.gpa.alloc(u32, players.len);
    defer store.gpa.free(order);
    for (order, 0..) |*o, i| o.* = @intCast(i);
    // The first `count` steps of a Fisher-Yates shuffle.
    for (0..count) |i| {
        const j = i + store.random.uintLessThan(usize, players.len - i);
        std.mem.swap(u32, &order[i], &order[j]);
    }

    for (players) |*p| p.murderer = false;
    for (order[0..count]) |i| players[i].murderer = true;
    game.drawn = true;
}

pub fn pick(store: *Store, game: *Game, ids: []const u32) Error!void {
    _ = store;
    if (game.drawn) return error.AlreadyDrawn;
    try checkCount(game, ids.len);
    for (ids, 0..) |id, i| {
        if (game.player(id) == null) return error.NoSuchPlayer;
        if (std.mem.findScalar(u32, ids[0..i], id) != null) return error.BadCount;
    }

    for (game.players.items) |*p| {
        p.murderer = std.mem.findScalar(u32, ids, p.id) != null;
    }
    game.drawn = true;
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

fn newToken(store: *Store) Token {
    var bytes: [@sizeOf(Token) / 2]u8 = undefined;
    store.random.bytes(&bytes);
    return std.fmt.bytesToHex(bytes, .lower);
}

fn newCode(store: *Store) Code {
    while (true) {
        var code: Code = undefined;
        for (&code) |*c| c.* = '0' + store.random.uintLessThan(u8, 10);
        if (store.gameByCode(&code) == null) return code;
    }
}

/// Trims spaces and rejects control characters and invalid UTF-8.
fn cleanText(text: []const u8, max_len: usize, allow_empty: bool) ?[]const u8 {
    const trimmed = std.mem.trim(u8, text, " \t");
    if (trimmed.len == 0 and !allow_empty) return null;
    if (trimmed.len > max_len) return null;
    if (!std.unicode.utf8ValidateSlice(trimmed)) return null;
    for (trimmed) |c| {
        if (c < 0x20 or c == 0x7f) return null;
    }
    return trimmed;
}

// Saved form

const SavedPlayer = struct {
    id: u32,
    name: []const u8,
    token: []const u8,
    murderer: bool,
    seen: bool,
    seen_at: i64 = 0,
};

const SavedGame = struct {
    code: []const u8,
    admin: []const u8,
    title: []const u8,
    drawn: bool,
    next_id: u32,
    players: []const SavedPlayer,
};

const Saved = struct {
    games: []const SavedGame,
};

pub fn toJson(store: *const Store, arena: Allocator) Allocator.Error![]u8 {
    const games = try arena.alloc(SavedGame, store.games.items.len);
    for (games, store.games.items) |*s, game| {
        const players = try arena.alloc(SavedPlayer, game.players.items.len);
        for (players, game.players.items) |*sp, *p| {
            sp.* = .{ .id = p.id, .name = p.name, .token = &p.token, .murderer = p.murderer, .seen = p.seen, .seen_at = p.seen_at };
        }
        s.* = .{
            .code = &game.code,
            .admin = &game.admin,
            .title = game.title,
            .drawn = game.drawn,
            .next_id = game.next_id,
            .players = players,
        };
    }
    return std.json.Stringify.valueAlloc(arena, Saved{ .games = games }, .{ .whitespace = .indent_1 });
}

pub const LoadError = Allocator.Error || error{InvalidSaveFile};

/// Replaces the store's games with the ones in `json`.
pub fn loadJson(store: *Store, json: []const u8) LoadError!void {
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
        if (s.code.len != code_len or s.admin.len != @sizeOf(Token)) return error.InvalidSaveFile;
        const game = try store.gpa.create(Game);
        game.* = .{
            .code = s.code[0..code_len].*,
            .admin = s.admin[0..@sizeOf(Token)].*,
            .title = store.gpa.dupe(u8, s.title) catch |e| {
                store.gpa.destroy(game);
                return e;
            },
            .drawn = s.drawn,
            .next_id = s.next_id,
        };
        loaded.games.append(store.gpa, game) catch |e| {
            loaded.freeGame(game);
            return e;
        };
        for (s.players) |sp| {
            if (sp.token.len != @sizeOf(Token) or sp.id >= s.next_id) return error.InvalidSaveFile;
            const name = try store.gpa.dupe(u8, sp.name);
            game.players.append(store.gpa, .{
                .id = sp.id,
                .name = name,
                .token = sp.token[0..@sizeOf(Token)].*,
                .murderer = sp.murderer,
                .seen = sp.seen,
                .seen_at = sp.seen_at,
            }) catch |e| {
                store.gpa.free(name);
                return e;
            };
        }
    }

    for (store.games.items) |game| store.freeGame(game);
    store.games.deinit(store.gpa);
    store.games = loaded.games;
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
    const game = try store.createGame("Sommerfreizeit");

    const anna = try store.join(game, "  Anna ");
    try testing.expectEqualStrings("Anna", anna.name);
    try testing.expectError(error.NameTaken, store.join(game, "anna"));
    try testing.expectError(error.NameInvalid, store.join(game, "   "));
    try testing.expectError(error.NameInvalid, store.join(game, "a\nb"));
    try testing.expectError(error.NameInvalid, store.join(game, &@as([max_name_len + 1]u8, @splat('x'))));
    _ = try store.join(game, "Jörg");
    try testing.expectEqual(2, game.players.items.len);
}

test "codes and tokens find their game" {
    var prng: std.Random.DefaultPrng = undefined;
    var store = testStore(&prng);
    defer store.deinit();
    const a = try store.createGame("");
    const b = try store.createGame("B");
    try testing.expect(!std.mem.eql(u8, &a.code, &b.code));
    try testing.expectEqual(b, store.gameByCode(&b.code).?);
    try testing.expectEqual(a, store.gameByAdmin(&a.admin).?);
    try testing.expectEqual(null, store.gameByAdmin("nope"));

    const p = try store.join(b, "Ben");
    const seat = store.seatByToken(&p.token).?;
    try testing.expectEqual(b, seat.game);
    try testing.expectEqual(null, store.gameByAdmin(&p.token));
    try testing.expectEqual(null, store.seatByToken(&a.admin));
}

test "draw picks exactly count murderers" {
    var prng: std.Random.DefaultPrng = undefined;
    var store = testStore(&prng);
    defer store.deinit();
    const game = try store.createGame("");
    try addPlayers(&store, game, &.{ "A", "B", "C", "D", "E", "F" });

    try testing.expectError(error.BadCount, store.draw(game, 0));
    try testing.expectError(error.BadCount, store.draw(game, 6));
    try store.draw(game, 2);
    var murderers: usize = 0;
    for (game.players.items) |p| murderers += @intFromBool(p.murderer);
    try testing.expectEqual(2, murderers);

    try testing.expectError(error.AlreadyDrawn, store.draw(game, 2));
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
        const game = try store.createGame("");
        try addPlayers(&store, game, &.{ "A", "B", "C", "D", "E" });
        try store.draw(game, 1);
        for (game.players.items, 0..) |p, i| hits[i] += @intFromBool(p.murderer);
        store.deleteGame(game);
    }
    for (hits) |h| try testing.expect(h > rounds / 5 * 8 / 10 and h < rounds / 5 * 12 / 10);
}

test "pick sets the chosen players" {
    var prng: std.Random.DefaultPrng = undefined;
    var store = testStore(&prng);
    defer store.deinit();
    const game = try store.createGame("");
    try addPlayers(&store, game, &.{ "A", "B", "C" });

    try testing.expectError(error.NoSuchPlayer, store.pick(game, &.{9}));
    try testing.expectError(error.BadCount, store.pick(game, &.{ 2, 2 }));
    try testing.expectError(error.BadCount, store.pick(game, &.{ 1, 2, 3 }));
    try store.pick(game, &.{2});
    try testing.expect(!game.player(1).?.murderer);
    try testing.expect(game.player(2).?.murderer);
    try testing.expect(game.drawn);
}

test "a role is shown only once" {
    var prng: std.Random.DefaultPrng = undefined;
    var store = testStore(&prng);
    defer store.deinit();
    const game = try store.createGame("");
    try addPlayers(&store, game, &.{ "A", "B" });
    const a = game.player(1).?;

    const t0 = 1_800_000_000;
    try testing.expectError(error.NotDrawn, reveal(game, a, t0));
    try store.pick(game, &.{1});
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
    const game = try store.createGame("");
    try addPlayers(&store, game, &.{ "A", "B" });
    try store.draw(game, 1);
    const a = game.player(1).?;

    const t0 = 1_800_000_000;
    _ = try reveal(game, a, t0);
    hide(a);
    try testing.expect(a.seen);
    try testing.expectError(error.AlreadySeen, reveal(game, a, t0 + 1));
}

test "removing a player keeps the other ids" {
    var prng: std.Random.DefaultPrng = undefined;
    var store = testStore(&prng);
    defer store.deinit();
    const game = try store.createGame("");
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
    const game = try store.createGame("Camp \"2026\"");
    try addPlayers(&store, game, &.{ "Anna", "Ben", "Clara" });
    try store.removePlayer(game, 1);
    try store.draw(game, 1);
    _ = try reveal(game, game.player(2).?, 1_800_000_000);
    _ = try store.createGame("");

    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const json = try store.toJson(arena.allocator());

    var loaded = testStore(&prng);
    defer loaded.deinit();
    _ = try loaded.createGame("replaced");
    try loaded.loadJson(json);
    try testing.expectEqualStrings(json, try loaded.toJson(arena.allocator()));
    try testing.expectEqual(2, loaded.games.items.len);
    const g = loaded.gameByCode(&game.code).?;
    try testing.expectEqual(4, g.next_id);
    try testing.expect(g.player(2).?.seen);
    try testing.expectEqual(1_800_000_000, g.player(2).?.seen_at);

    try testing.expectError(error.InvalidSaveFile, loaded.loadJson("{"));
    try testing.expectError(error.InvalidSaveFile, loaded.loadJson(
        \\{"games":[{"code":"1","admin":"x","title":"","drawn":false,"next_id":1,"players":[]}]}
    ));
    try testing.expectEqual(2, loaded.games.items.len);
}
