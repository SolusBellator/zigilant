//! JSON API. Errors are short codes that the pages translate.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Status = std.http.Status;
const Store = @import("Store.zig");
const qr = @import("qr.zig");

pub const max_body = 8 * 1024;

pub const Request = struct {
    method: std.http.Method,
    path: []const u8,
    /// The part after "?", still percent-encoded.
    query: []const u8 = "",
    /// From "Authorization: Bearer <token>".
    token: ?[]const u8 = null,
    body: []const u8 = "",
    /// Unix time in seconds.
    now: i64,
};

pub const Response = struct {
    status: Status = .ok,
    content_type: []const u8 = "application/json; charset=utf-8",
    body: []const u8,
    /// The store was modified and should be saved.
    changed: bool = false,
};

pub const Config = struct {
    /// Needed to create a game, if set.
    password: ?[]const u8 = null,
    version: []const u8,
};

pub fn handle(arena: Allocator, store: *Store, config: Config, req: Request) Allocator.Error!Response {
    const Route = enum { config, public, qr, create, game, remove, draw, pick, delete, join, me, reveal, hide, leave };
    const routes = std.StaticStringMap(struct { std.http.Method, Route }).initComptime(.{
        .{ "/api/config", .{ .GET, .config } },
        .{ "/api/public", .{ .GET, .public } },
        .{ "/api/qr", .{ .GET, .qr } },
        .{ "/api/games", .{ .POST, .create } },
        .{ "/api/game", .{ .GET, .game } },
        .{ "/api/game/remove", .{ .POST, .remove } },
        .{ "/api/game/draw", .{ .POST, .draw } },
        .{ "/api/game/pick", .{ .POST, .pick } },
        .{ "/api/game/delete", .{ .POST, .delete } },
        .{ "/api/join", .{ .POST, .join } },
        .{ "/api/me", .{ .GET, .me } },
        .{ "/api/me/reveal", .{ .POST, .reveal } },
        .{ "/api/me/hide", .{ .POST, .hide } },
        .{ "/api/me/leave", .{ .POST, .leave } },
    });
    const method, const route = routes.get(req.path) orelse return fail(arena, .not_found, "not_found");
    if (req.method != method) return fail(arena, .method_not_allowed, "method_not_allowed");

    var ctx: Context = .{ .arena = arena, .store = store, .config = config, .req = req };
    return switch (route) {
        .config => ctx.getConfig(),
        .public => ctx.publicState(),
        .qr => ctx.qrCode(),
        .create => ctx.createGame(),
        .game, .remove, .draw, .pick, .delete => {
            const game = store.gameByAdmin(req.token orelse "") orelse return fail(arena, .unauthorized, "unknown_token");
            return switch (route) {
                .game => ctx.gameState(game),
                .remove => ctx.removePlayer(game),
                .draw => ctx.draw(game),
                .pick => ctx.pick(game),
                .delete => ctx.deleteGame(game),
                else => unreachable,
            };
        },
        .join => ctx.join(),
        .me, .reveal, .hide, .leave => {
            const seat = store.seatByToken(req.token orelse "") orelse return fail(arena, .unauthorized, "unknown_token");
            return switch (route) {
                .me => ctx.me(seat),
                .reveal => ctx.reveal(seat),
                .hide => ctx.hide(seat),
                .leave => ctx.leave(seat),
                else => unreachable,
            };
        },
    };
}

const Context = struct {
    arena: Allocator,
    store: *Store,
    config: Config,
    req: Request,

    fn parse(ctx: *Context, comptime T: type) ?T {
        return std.json.parseFromSliceLeaky(T, ctx.arena, ctx.req.body, .{
            .ignore_unknown_fields = true,
        }) catch null;
    }

    fn getConfig(ctx: *Context) !Response {
        return ok(ctx.arena, .{
            .version = ctx.config.version,
            .password = ctx.config.password != null,
        }, false);
    }

    /// For the join page on the projector: nothing secret, not even names.
    fn publicState(ctx: *Context) !Response {
        const code = try queryParam(ctx.arena, ctx.req.query, "code") orelse return badRequest(ctx.arena);
        const game = ctx.store.gameByCode(code) orelse return fail(ctx.arena, .not_found, "no_such_game");
        return ok(ctx.arena, .{
            .code = &game.code,
            .title = game.title,
            .players = game.players.items.len,
            .drawn = game.drawn,
        }, false);
    }

    fn qrCode(ctx: *Context) !Response {
        const text = try queryParam(ctx.arena, ctx.req.query, "text") orelse return badRequest(ctx.arena);
        const code = qr.encode(text) catch return badRequest(ctx.arena);
        var out: std.Io.Writer.Allocating = .init(ctx.arena);
        code.writeSvg(&out.writer) catch return error.OutOfMemory;
        return .{ .content_type = "image/svg+xml", .body = out.written() };
    }

    fn createGame(ctx: *Context) !Response {
        const body = ctx.parse(struct { title: []const u8 = "", password: []const u8 = "" }) orelse return badRequest(ctx.arena);
        if (ctx.config.password) |password| {
            if (!passwordMatches(password, body.password)) return fail(ctx.arena, .forbidden, "wrong_password");
        }
        const game = ctx.store.createGame(body.title) catch |e| return storeError(ctx.arena, e);
        return ok(ctx.arena, .{ .code = &game.code, .admin = &game.admin }, true);
    }

    fn gameState(ctx: *Context, game: *Store.Game) !Response {
        const Entry = struct { id: u32, name: []const u8, murderer: bool, seen: bool };
        const players = try ctx.arena.alloc(Entry, game.players.items.len);
        for (players, game.players.items) |*e, p| {
            e.* = .{ .id = p.id, .name = p.name, .murderer = p.murderer, .seen = p.seen };
        }
        return ok(ctx.arena, .{
            .code = &game.code,
            .title = game.title,
            .drawn = game.drawn,
            .players = players,
        }, false);
    }

    fn removePlayer(ctx: *Context, game: *Store.Game) !Response {
        const body = ctx.parse(struct { id: u32 }) orelse return badRequest(ctx.arena);
        ctx.store.removePlayer(game, body.id) catch |e| return storeError(ctx.arena, e);
        return ctx.changed(game);
    }

    fn draw(ctx: *Context, game: *Store.Game) !Response {
        const body = ctx.parse(struct { count: u32 }) orelse return badRequest(ctx.arena);
        ctx.store.draw(game, body.count) catch |e| return storeError(ctx.arena, e);
        return ctx.changed(game);
    }

    fn pick(ctx: *Context, game: *Store.Game) !Response {
        const body = ctx.parse(struct { ids: []const u32 }) orelse return badRequest(ctx.arena);
        ctx.store.pick(game, body.ids) catch |e| return storeError(ctx.arena, e);
        return ctx.changed(game);
    }

    fn deleteGame(ctx: *Context, game: *Store.Game) !Response {
        ctx.store.deleteGame(game);
        return .{ .body = "{}", .changed = true };
    }

    fn changed(ctx: *Context, game: *Store.Game) !Response {
        var response = try ctx.gameState(game);
        response.changed = true;
        return response;
    }

    fn join(ctx: *Context) !Response {
        const body = ctx.parse(struct { code: []const u8, name: []const u8 }) orelse return badRequest(ctx.arena);
        var code: std.ArrayList(u8) = .empty;
        for (body.code) |c| {
            if (c != ' ') try code.append(ctx.arena, c);
        }
        const game = ctx.store.gameByCode(code.items) orelse return fail(ctx.arena, .not_found, "no_such_game");
        const p = ctx.store.join(game, body.name) catch |e| return storeError(ctx.arena, e);
        return ok(ctx.arena, .{ .token = &p.token }, true);
    }

    fn me(ctx: *Context, seat: Store.Seat) !Response {
        const p = seat.player;
        const state = if (!seat.game.drawn)
            "waiting"
        else if (!p.seen)
            "drawn"
        else if (p.showing(ctx.req.now))
            "showing"
        else
            "seen";
        return ok(ctx.arena, .{
            .name = p.name,
            .title = seat.game.title,
            .code = &seat.game.code,
            .players = seat.game.players.items.len,
            .state = state,
        }, false);
    }

    fn reveal(ctx: *Context, seat: Store.Seat) !Response {
        const now = ctx.req.now;
        const first = !seat.player.seen;
        const murderer = Store.reveal(seat.game, seat.player, now) catch |e| return storeError(ctx.arena, e);
        return ok(ctx.arena, .{
            .murderer = murderer,
            .seconds = seat.player.secondsLeft(now),
        }, first);
    }

    fn hide(_: *Context, seat: Store.Seat) !Response {
        const was_open = seat.player.seen_at != 0;
        Store.hide(seat.player);
        return .{ .body = "{}", .changed = was_open };
    }

    fn leave(ctx: *Context, seat: Store.Seat) !Response {
        ctx.store.removePlayer(seat.game, seat.player.id) catch |e| return storeError(ctx.arena, e);
        return .{ .body = "{}", .changed = true };
    }
};

fn queryParam(arena: Allocator, query: []const u8, name: []const u8) Allocator.Error!?[]u8 {
    var pairs = std.mem.splitScalar(u8, query, '&');
    while (pairs.next()) |pair| {
        const eq = std.mem.findScalar(u8, pair, '=') orelse continue;
        if (!std.mem.eql(u8, pair[0..eq], name)) continue;
        const value = try arena.dupe(u8, pair[eq + 1 ..]);
        std.mem.replaceScalar(u8, value, '+', ' ');
        return std.Uri.percentDecodeInPlace(value);
    }
    return null;
}

fn passwordMatches(expected: []const u8, given: []const u8) bool {
    const Sha256 = std.crypto.hash.sha2.Sha256;
    var a: [Sha256.digest_length]u8 = undefined;
    var b: [Sha256.digest_length]u8 = undefined;
    Sha256.hash(expected, &a, .{});
    Sha256.hash(given, &b, .{});
    return std.crypto.timing_safe.eql([Sha256.digest_length]u8, a, b);
}

fn ok(arena: Allocator, value: anytype, changed: bool) Allocator.Error!Response {
    return .{
        .body = try std.json.Stringify.valueAlloc(arena, value, .{}),
        .changed = changed,
    };
}

fn fail(arena: Allocator, status: Status, code: []const u8) Allocator.Error!Response {
    return .{
        .status = status,
        .body = try std.json.Stringify.valueAlloc(arena, .{ .@"error" = code }, .{}),
    };
}

fn badRequest(arena: Allocator) Allocator.Error!Response {
    return fail(arena, .bad_request, "bad_request");
}

fn storeError(arena: Allocator, err: Store.Error) Allocator.Error!Response {
    const status: Status, const code = switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.TooManyGames => .{ .service_unavailable, "too_many_games" },
        error.TitleInvalid => .{ .bad_request, "title_invalid" },
        error.NameInvalid => .{ .bad_request, "name_invalid" },
        error.NameTaken => .{ .conflict, "name_taken" },
        error.GameFull => .{ .conflict, "game_full" },
        error.AlreadyDrawn => .{ .conflict, "already_drawn" },
        error.NotDrawn => .{ .conflict, "not_drawn" },
        error.AlreadySeen => .{ .conflict, "already_seen" },
        error.BadCount => .{ .bad_request, "bad_count" },
        error.NoSuchPlayer => .{ .not_found, "no_such_player" },
    };
    return fail(arena, status, code);
}

// Tests

const testing = std.testing;

const TestApi = struct {
    arena: std.heap.ArenaAllocator,
    prng: std.Random.DefaultPrng,
    store: Store,
    config: Config = .{ .version = "0.1" },
    now: i64 = 1_800_000_000,

    fn init(t: *TestApi) void {
        t.* = .{
            .arena = .init(testing.allocator),
            .prng = .init(7),
            .store = undefined,
        };
        t.store = .init(testing.allocator, t.prng.random());
    }

    fn deinit(t: *TestApi) void {
        t.store.deinit();
        t.arena.deinit();
    }

    fn call(t: *TestApi, method: std.http.Method, target: []const u8, token: ?[]const u8, body: []const u8) !Response {
        const q = std.mem.findScalar(u8, target, '?');
        return handle(t.arena.allocator(), &t.store, t.config, .{
            .method = method,
            .path = target[0 .. q orelse target.len],
            .query = if (q) |i| target[i + 1 ..] else "",
            .token = token,
            .body = body,
            .now = t.now,
        });
    }

    fn field(t: *TestApi, response: Response, comptime name: []const u8) ![]const u8 {
        const parsed = try std.json.parseFromSliceLeaky(std.json.Value, t.arena.allocator(), response.body, .{});
        return parsed.object.get(name).?.string;
    }

    fn join(t: *TestApi, code: []const u8, name: []const u8) ![]const u8 {
        const body = try std.fmt.allocPrint(t.arena.allocator(), "{{\"code\":\"{s}\",\"name\":\"{s}\"}}", .{ code, name });
        const r = try t.call(.POST, "/api/join", null, body);
        try testing.expectEqual(Status.ok, r.status);
        return t.field(r, "token");
    }
};

test "a whole game" {
    var t: TestApi = undefined;
    t.init();
    defer t.deinit();

    const created = try t.call(.POST, "/api/games", null, "{\"title\":\"Camp\"}");
    try testing.expect(created.changed);
    const code = try t.field(created, "code");
    const admin = try t.field(created, "admin");

    const spaced = try std.fmt.allocPrint(t.arena.allocator(), "{s} {s}", .{ code[0..3], code[3..] });
    const anna = try t.join(spaced, "Anna");
    _ = try t.join(code, "Ben");
    _ = try t.join(code, "Clara");
    const taken = try t.call(.POST, "/api/join", null, try std.fmt.allocPrint(t.arena.allocator(), "{{\"code\":\"{s}\",\"name\":\"ben\"}}", .{code}));
    try testing.expectEqual(Status.conflict, taken.status);

    const waiting = try t.call(.GET, "/api/me", anna, "");
    try testing.expectEqualStrings("waiting", try t.field(waiting, "state"));
    try testing.expectEqual(Status.conflict, (try t.call(.POST, "/api/me/reveal", anna, "")).status);

    // Players can't use admin calls.
    try testing.expectEqual(Status.unauthorized, (try t.call(.POST, "/api/game/draw", anna, "{\"count\":1}")).status);
    try testing.expectEqual(Status.bad_request, (try t.call(.POST, "/api/game/draw", admin, "{\"count\":3}")).status);
    const drawn = try t.call(.POST, "/api/game/draw", admin, "{\"count\":1}");
    try testing.expectEqual(Status.ok, drawn.status);
    try testing.expect(drawn.changed);

    try testing.expectEqualStrings("drawn", try t.field(try t.call(.GET, "/api/me", anna, ""), "state"));
    const first = try t.call(.POST, "/api/me/reveal", anna, "");
    try testing.expectEqual(Status.ok, first.status);
    try testing.expect(first.changed);
    try testing.expect(std.mem.find(u8, first.body, "\"seconds\":30") != null);

    // The page was reloaded while the role was shown.
    t.now += 10;
    try testing.expectEqualStrings("showing", try t.field(try t.call(.GET, "/api/me", anna, ""), "state"));
    const again = try t.call(.POST, "/api/me/reveal", anna, "");
    try testing.expectEqualStrings(first.body[0..std.mem.findScalar(u8, first.body, ',').?], again.body[0..std.mem.findScalar(u8, again.body, ',').?]);
    try testing.expect(std.mem.find(u8, again.body, "\"seconds\":20") != null);
    try testing.expect(!again.changed);

    try testing.expect((try t.call(.POST, "/api/me/hide", anna, "")).changed);
    try testing.expectEqual(Status.conflict, (try t.call(.POST, "/api/me/reveal", anna, "")).status);
    try testing.expectEqualStrings("seen", try t.field(try t.call(.GET, "/api/me", anna, ""), "state"));

    try testing.expectEqual(Status.conflict, (try t.call(.POST, "/api/me/leave", anna, "")).status);
    const late = try t.call(.POST, "/api/join", null, try std.fmt.allocPrint(t.arena.allocator(), "{{\"code\":\"{s}\",\"name\":\"Dora\"}}", .{code}));
    try testing.expectEqual(Status.conflict, late.status);

    try testing.expectEqual(Status.ok, (try t.call(.POST, "/api/game/delete", admin, "")).status);
    try testing.expectEqual(Status.unauthorized, (try t.call(.GET, "/api/me", anna, "")).status);
}

test "players only learn their own role" {
    var t: TestApi = undefined;
    t.init();
    defer t.deinit();

    const created = try t.call(.POST, "/api/games", null, "{}");
    const code = try t.field(created, "code");
    const admin = try t.field(created, "admin");
    const anna = try t.join(code, "Anna");
    _ = try t.join(code, "Ben");
    _ = try t.call(.POST, "/api/game/pick", admin, "{\"ids\":[2]}");

    const me = try t.call(.GET, "/api/me", anna, "");
    try testing.expect(std.mem.find(u8, me.body, "murderer") == null);
    try testing.expect(std.mem.find(u8, me.body, "Ben") == null);
    try testing.expectEqualStrings("{\"murderer\":false,\"seconds\":30}", (try t.call(.POST, "/api/me/reveal", anna, "")).body);

    t.now += Store.show_seconds;
    try testing.expectEqualStrings("seen", try t.field(try t.call(.GET, "/api/me", anna, ""), "state"));
    try testing.expectEqual(Status.conflict, (try t.call(.POST, "/api/me/reveal", anna, "")).status);
}

test "the public view shows no names" {
    var t: TestApi = undefined;
    t.init();
    defer t.deinit();

    const created = try t.call(.POST, "/api/games", null, "{\"title\":\"Camp\"}");
    const code = try t.field(created, "code");
    _ = try t.join(code, "Anna");

    const public = try t.call(.GET, try std.fmt.allocPrint(t.arena.allocator(), "/api/public?code={s}", .{code}), null, "");
    try testing.expectEqualStrings(
        try std.fmt.allocPrint(t.arena.allocator(), "{{\"code\":\"{s}\",\"title\":\"Camp\",\"players\":1,\"drawn\":false}}", .{code}),
        public.body,
    );
    try testing.expectEqual(Status.not_found, (try t.call(.GET, "/api/public?code=000000", null, "")).status);
    try testing.expectEqual(Status.bad_request, (try t.call(.GET, "/api/public", null, "")).status);
}

test "qr codes" {
    var t: TestApi = undefined;
    t.init();
    defer t.deinit();

    const r = try t.call(.GET, "/api/qr?text=https%3A%2F%2Fexample.org%2F%3Fcode%3D123456", null, "");
    try testing.expectEqual(Status.ok, r.status);
    try testing.expectEqualStrings("image/svg+xml", r.content_type);
    try testing.expect(std.mem.startsWith(u8, r.body, "<svg"));

    const long = "/api/qr?text=" ++ @as([qr.max_len + 1]u8, @splat('a'));
    try testing.expectEqual(Status.bad_request, (try t.call(.GET, long, null, "")).status);
}

test "query parameters" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectEqualStrings("a b/c", (try queryParam(a, "x=1&text=a+b%2Fc", "text")).?);
    try testing.expectEqual(null, try queryParam(a, "texts=1&text", "text"));
}

test "password protects creating games" {
    var t: TestApi = undefined;
    t.init();
    defer t.deinit();
    t.config.password = "geheim";

    try testing.expectEqual(Status.forbidden, (try t.call(.POST, "/api/games", null, "{}")).status);
    try testing.expectEqual(Status.forbidden, (try t.call(.POST, "/api/games", null, "{\"password\":\"falsch\"}")).status);
    try testing.expectEqual(Status.ok, (try t.call(.POST, "/api/games", null, "{\"password\":\"geheim\"}")).status);
    try testing.expectEqualStrings("{\"version\":\"0.1\",\"password\":true}", (try t.call(.GET, "/api/config", null, "")).body);
}

test "bad requests" {
    var t: TestApi = undefined;
    t.init();
    defer t.deinit();

    try testing.expectEqual(Status.not_found, (try t.call(.GET, "/api/nope", null, "")).status);
    try testing.expectEqual(Status.method_not_allowed, (try t.call(.GET, "/api/games", null, "")).status);
    try testing.expectEqual(Status.bad_request, (try t.call(.POST, "/api/games", null, "not json")).status);
    try testing.expectEqual(Status.unauthorized, (try t.call(.GET, "/api/game", null, "")).status);
    try testing.expectEqual(Status.not_found, (try t.call(.POST, "/api/join", null, "{\"code\":\"000000\",\"name\":\"A\"}")).status);
}
