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
    /// The client's IP address, for limiting wrong guesses.
    device: []const u8 = "",
    /// From the Host header, as the browser sent it.
    host: []const u8 = "",
};

pub const Response = struct {
    status: Status = .ok,
    content_type: []const u8 = "application/json; charset=utf-8",
    body: []const u8,
    /// The store was modified and should be saved.
    changed: bool = false,
};

pub const Config = struct {
    /// The super admin's password.
    password: []const u8,
    version: []const u8,
};

const Route = enum {
    config,
    public,
    qr,
    login,
    logout,
    session,
    games,
    create,
    game,
    add,
    remove,
    reconnect,
    joining,
    share,
    choose,
    draw,
    round,
    delete,
    access,
    admins,
    add_admin,
    remove_admin,
    join,
    personal_code,
    me,
    reveal,
    murderers,
    hide,
    leave,
};

/// Who may use a route:
/// - `admin`: any logged-in game master; for a game, one invited to it.
/// - `owner`: whoever created the game, or the super admin.
/// - `super_admin`: managing game masters.
const Access = enum { anyone, admin, owner, super_admin, player };

const routes = std.StaticStringMap(struct { Route, Access }).initComptime(.{
    .{ "GET /api/config", .{ .config, .anyone } },
    .{ "GET /api/public", .{ .public, .anyone } },
    .{ "GET /api/qr", .{ .qr, .anyone } },
    .{ "POST /api/login", .{ .login, .anyone } },
    .{ "POST /api/logout", .{ .logout, .admin } },
    .{ "GET /api/session", .{ .session, .admin } },
    .{ "GET /api/games", .{ .games, .admin } },
    .{ "POST /api/games", .{ .create, .admin } },
    .{ "GET /api/game", .{ .game, .admin } },
    .{ "POST /api/game/add", .{ .add, .admin } },
    .{ "POST /api/game/remove", .{ .remove, .admin } },
    .{ "POST /api/game/reconnect", .{ .reconnect, .admin } },
    .{ "POST /api/game/joining", .{ .joining, .admin } },
    .{ "POST /api/game/share", .{ .share, .owner } },
    .{ "POST /api/game/choose", .{ .choose, .owner } },
    .{ "POST /api/game/draw", .{ .draw, .owner } },
    .{ "POST /api/game/round", .{ .round, .owner } },
    .{ "POST /api/game/delete", .{ .delete, .owner } },
    .{ "POST /api/game/access", .{ .access, .owner } },
    // Names only, so owners can invite others to their games.
    .{ "GET /api/admins", .{ .admins, .admin } },
    .{ "POST /api/admins", .{ .add_admin, .super_admin } },
    .{ "POST /api/admins/remove", .{ .remove_admin, .super_admin } },
    .{ "POST /api/join", .{ .join, .anyone } },
    .{ "POST /api/code", .{ .personal_code, .anyone } },
    .{ "GET /api/me", .{ .me, .player } },
    .{ "POST /api/me/reveal", .{ .reveal, .player } },
    .{ "POST /api/me/murderers", .{ .murderers, .player } },
    .{ "POST /api/me/hide", .{ .hide, .player } },
    .{ "POST /api/me/leave", .{ .leave, .player } },
});

pub fn handle(arena: Allocator, store: *Store, config: Config, req: Request) Allocator.Error!Response {
    const deleted = store.deleteUnusedGames(req.now);
    var ctx: Context = .{ .arena = arena, .store = store, .config = config, .req = req };
    var response = try dispatch(&ctx);
    if (deleted or ctx.save) response.changed = true;
    return response;
}

fn dispatch(ctx: *Context) Allocator.Error!Response {
    const arena = ctx.arena;
    const store = ctx.store;
    const req = ctx.req;
    const key = try std.fmt.allocPrint(arena, "{t} {s}", .{ req.method, req.path });
    const route, const access = routes.get(key) orelse return fail(arena, .not_found, "not_found");
    const token = req.token orelse "";

    switch (access) {
        .anyone => {},
        .admin, .owner, .super_admin => {
            const session = store.sessionByToken(token, req.now) orelse return fail(arena, .unauthorized, "not_logged_in");
            if (access == .super_admin and session.admin != Store.super_admin) return fail(arena, .forbidden, "not_super_admin");
            ctx.session = session;
        },
        .player => {
            ctx.seat = store.seatByToken(token) orelse return fail(arena, .unauthorized, "unknown_token");
            ctx.touch(ctx.seat.game);
        },
    }

    return switch (route) {
        .config => ok(arena, .{ .version = ctx.config.version }, false),
        .public => ctx.publicState(),
        .qr => ctx.qrCode(),
        .login => ctx.login(),
        .logout => ctx.logout(),
        .session => ctx.sessionInfo(),
        .games => ctx.listGames(),
        .create => ctx.createGame(),
        .game, .add, .remove, .reconnect, .joining, .share, .choose, .draw, .round, .delete, .access => {
            const code = try ctx.gameCode() orelse return badRequest(arena);
            const game = store.gameByCode(code) orelse return fail(arena, .not_found, "no_such_game");
            // Games without access look like games that don't exist.
            if (!game.allows(ctx.session.admin)) return fail(arena, .not_found, "no_such_game");
            if (access == .owner and !game.ownedBy(ctx.session.admin)) return fail(arena, .forbidden, "not_owner");
            if (route == .delete) return ctx.deleteGame(game);
            ctx.touch(game);
            return switch (route) {
                .game => ctx.gameState(game),
                .add => ctx.addWithoutPhone(game),
                .remove => ctx.removePlayers(game),
                .reconnect => ctx.reconnect(game),
                .joining => ctx.setJoining(game),
                .share => ctx.setShareMurderers(game),
                .choose => ctx.choose(game),
                .draw => ctx.draw(game),
                .round => ctx.newRound(game),
                .access => ctx.setAccess(game),
                else => unreachable,
            };
        },
        .admins => ctx.listAdmins(),
        .add_admin => ctx.addAdmin(),
        .remove_admin => ctx.removeAdmin(),
        .join => ctx.join(),
        .personal_code => ctx.usePersonalCode(),
        .me => ctx.me(),
        .reveal => ctx.reveal(),
        .murderers => ctx.otherMurderers(),
        .hide => ctx.hide(),
        .leave => ctx.leave(),
    };
}

const Context = struct {
    arena: Allocator,
    store: *Store,
    config: Config,
    req: Request,
    session: Store.Session = undefined,
    seat: Store.Seat = undefined,
    /// Save even if nothing else changed.
    save: bool = false,

    /// Any use keeps a game from being deleted. Saved at most once an hour
    /// if that is all that happened.
    fn touch(ctx: *Context, game: *Store.Game) void {
        if (ctx.req.now - game.last_active >= 60 * 60) ctx.save = true;
        game.last_active = ctx.req.now;
    }

    fn parse(ctx: *Context, comptime T: type) ?T {
        return std.json.parseFromSliceLeaky(T, ctx.arena, ctx.req.body, .{
            .ignore_unknown_fields = true,
        }) catch null;
    }

    /// From the query for GET, from the body otherwise.
    fn gameCode(ctx: *Context) !?[]const u8 {
        if (ctx.req.method == .GET) return queryParam(ctx.arena, ctx.req.query, "code");
        const body = ctx.parse(struct { code: []const u8 }) orelse return null;
        return body.code;
    }

    /// For the join page on the projector: nothing secret, not even names.
    fn publicState(ctx: *Context) !Response {
        const code = try queryParam(ctx.arena, ctx.req.query, "code") orelse return badRequest(ctx.arena);
        const game = ctx.store.gameByRoomCode(code, ctx.req.device, ctx.req.now) catch |e| return roomCodeError(ctx.arena, e);
        ctx.touch(game);
        return ok(ctx.arena, .{
            .code = &game.code,
            .title = game.title,
            .round = game.round,
            .players = game.players.items.len,
            .closed = game.closed,
            .drawn = game.drawn,
        }, false);
    }

    fn qrCode(ctx: *Context) !Response {
        const text = try queryParam(ctx.arena, ctx.req.query, "text") orelse return badRequest(ctx.arena);
        // Only links to a game on this site, or anyone could hand out QR
        // codes that point elsewhere, with this site's name on them.
        if (!joinLink(text, ctx.req.host)) return badRequest(ctx.arena);
        const code = qr.encodeBest(text) catch return badRequest(ctx.arena);
        var out: std.Io.Writer.Allocating = .init(ctx.arena);
        code.writeSvg(&out.writer) catch return error.OutOfMemory;
        return .{ .content_type = "image/svg+xml", .body = out.written() };
    }

    fn login(ctx: *Context) !Response {
        const body = ctx.parse(struct { password: []const u8 }) orelse return badRequest(ctx.arena);
        const session = ctx.store.login(ctx.config.password, body.password, ctx.req.device, ctx.req.now) catch |e| return switch (e) {
            error.OutOfMemory => error.OutOfMemory,
            error.WrongPassword => fail(ctx.arena, .forbidden, "wrong_password"),
            error.TooManyAttempts => fail(ctx.arena, .too_many_requests, "too_many_attempts"),
        };
        ctx.session = session;
        var response = try ctx.sessionInfo();
        response.body = try std.fmt.allocPrint(ctx.arena, "{{\"token\":\"{s}\",{s}", .{ &session.token, response.body[1..] });
        return response;
    }

    fn logout(ctx: *Context) !Response {
        ctx.store.logout(&ctx.session.token);
        return .{ .body = "{}" };
    }

    fn sessionInfo(ctx: *Context) !Response {
        const id = ctx.session.admin;
        return ok(ctx.arena, .{
            .super = id == Store.super_admin,
            .name = if (id == Store.super_admin) null else ctx.store.adminName(id),
        }, false);
    }

    fn listGames(ctx: *Context) !Response {
        const Entry = struct {
            code: []const u8,
            title: []const u8,
            /// Created by another game master; null for the super admin.
            owner: ?[]const u8,
            own: bool,
            round: u32,
            players: usize,
            drawn: bool,
            deleted_at: i64,
        };
        const viewer = ctx.session.admin;
        var games: std.ArrayList(Entry) = .empty;
        for (ctx.store.games.items) |g| {
            if (!g.allows(viewer)) continue;
            try games.append(ctx.arena, .{
                .code = &g.code,
                .title = g.title,
                .owner = ctx.store.adminName(g.owner),
                .own = g.ownedBy(viewer),
                .round = g.round,
                .players = g.players.items.len,
                .drawn = g.drawn,
                .deleted_at = g.deletedAt(),
            });
        }
        return ok(ctx.arena, games.items, false);
    }

    fn createGame(ctx: *Context) !Response {
        const body = ctx.parse(struct { title: []const u8 = "" }) orelse return badRequest(ctx.arena);
        const game = ctx.store.createGame(body.title, ctx.session.admin, ctx.req.now) catch |e| return storeError(ctx.arena, e);
        return ctx.changed(game);
    }

    fn gameState(ctx: *Context, game: *Store.Game) !Response {
        // Owners may do everything, including inviting others; invited game
        // masters help with joining.
        const own = game.ownedBy(ctx.session.admin);
        const Entry = struct { id: u32, name: []const u8, personal: ?[]const u8, rejoin: ?[]const u8, chosen: bool, murderer: bool, seen: bool };
        const players = try ctx.arena.alloc(Entry, game.players.items.len);
        for (players, game.players.items) |*e, *p| {
            e.* = .{
                .id = p.id,
                .name = p.name,
                .personal = if (p.personal) |*code| code else null,
                .rejoin = if (p.rejoin) |*code| code else null,
                // A choice is up to the owner; invited game masters don't see it.
                .chosen = own and p.chosen,
                .murderer = p.murderer,
                .seen = p.seen,
            };
        }
        return ok(ctx.arena, .{
            .code = &game.code,
            .title = game.title,
            .round = game.round,
            .closed = game.closed,
            .share_murderers = game.share_murderers,
            .drawn = game.drawn,
            .deleted_at = game.deletedAt(),
            .players = players,
            .own = own,
            .owner = game.owner,
            .access = if (own) game.access.items else null,
        }, false);
    }

    fn setAccess(ctx: *Context, game: *Store.Game) !Response {
        const body = ctx.parse(struct { admin: u32, allowed: bool }) orelse return badRequest(ctx.arena);
        ctx.store.setAccess(game, body.admin, body.allowed) catch |e| return storeError(ctx.arena, e);
        return ctx.changed(game);
    }

    fn addWithoutPhone(ctx: *Context, game: *Store.Game) !Response {
        const body = ctx.parse(struct { name: []const u8 }) orelse return badRequest(ctx.arena);
        _ = ctx.store.addWithoutPhone(game, body.name) catch |e| return storeError(ctx.arena, e);
        return ctx.changed(game);
    }

    fn removePlayers(ctx: *Context, game: *Store.Game) !Response {
        const body = ctx.parse(struct { ids: []const u32 }) orelse return badRequest(ctx.arena);
        ctx.store.removePlayers(game, body.ids) catch |e| return storeError(ctx.arena, e);
        return ctx.changed(game);
    }

    fn setShareMurderers(ctx: *Context, game: *Store.Game) !Response {
        const body = ctx.parse(struct { share: bool }) orelse return badRequest(ctx.arena);
        Store.setShareMurderers(game, body.share) catch |e| return storeError(ctx.arena, e);
        return ctx.changed(game);
    }

    fn setJoining(ctx: *Context, game: *Store.Game) !Response {
        const body = ctx.parse(struct { open: bool }) orelse return badRequest(ctx.arena);
        Store.setJoining(game, body.open) catch |e| return storeError(ctx.arena, e);
        return ctx.changed(game);
    }

    /// `ids`: players chosen by hand; the rest of `count` is drawn.
    /// `ids`: players to make murderers for sure; kept until the draw.
    fn choose(ctx: *Context, game: *Store.Game) !Response {
        const body = ctx.parse(struct { ids: []const u32 }) orelse return badRequest(ctx.arena);
        Store.choose(game, body.ids) catch |e| return storeError(ctx.arena, e);
        return ctx.changed(game);
    }

    /// The chosen players become murderers; the rest of `count` is drawn.
    fn draw(ctx: *Context, game: *Store.Game) !Response {
        const body = ctx.parse(struct { count: u32 }) orelse return badRequest(ctx.arena);
        const buffer = try ctx.arena.alloc(u32, game.players.items.len);
        ctx.store.draw(game, body.count, Store.chosenIds(game, buffer)) catch |e| return storeError(ctx.arena, e);
        return ctx.changed(game);
    }

    fn newRound(ctx: *Context, game: *Store.Game) !Response {
        Store.newRound(game) catch |e| return storeError(ctx.arena, e);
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

    fn listAdmins(ctx: *Context) !Response {
        const Entry = struct { id: u32, name: []const u8 };
        const admins = try ctx.arena.alloc(Entry, ctx.store.admins.items.len);
        for (admins, ctx.store.admins.items) |*e, a| e.* = .{ .id = a.id, .name = a.name };
        return ok(ctx.arena, admins, false);
    }

    /// The only time the password is shown.
    fn addAdmin(ctx: *Context) !Response {
        const body = ctx.parse(struct { name: []const u8 }) orelse return badRequest(ctx.arena);
        const added = ctx.store.addAdmin(body.name) catch |e| return storeError(ctx.arena, e);
        return ok(ctx.arena, .{
            .id = added.admin.id,
            .name = added.admin.name,
            .password = &added.password,
        }, true);
    }

    fn removeAdmin(ctx: *Context) !Response {
        const body = ctx.parse(struct { id: u32 }) orelse return badRequest(ctx.arena);
        ctx.store.removeAdmin(body.id) catch |e| return storeError(ctx.arena, e);
        return .{ .body = "{}", .changed = true };
    }

    fn join(ctx: *Context) !Response {
        const body = ctx.parse(struct { code: []const u8, name: []const u8 }) orelse return badRequest(ctx.arena);
        var code: std.ArrayList(u8) = .empty;
        for (body.code) |c| {
            if (c != ' ') try code.append(ctx.arena, c);
        }
        const game = ctx.store.gameByRoomCode(code.items, ctx.req.device, ctx.req.now) catch |e| return roomCodeError(ctx.arena, e);
        ctx.touch(game);
        const p = ctx.store.join(game, body.name) catch |e| return storeError(ctx.arena, e);
        return ok(ctx.arena, .{ .token = &p.token }, true);
    }

    /// `keep`: a rejoin code, so the page remembers the token. For a
    /// personal code it keeps the token only in memory, so nothing stays on
    /// a borrowed device.
    fn usePersonalCode(ctx: *Context) !Response {
        const body = ctx.parse(struct { code: []const u8 }) orelse return badRequest(ctx.arena);
        const found = ctx.store.seatByPersonalCode(body.code, ctx.req.device, ctx.req.now) catch |e| return switch (e) {
            error.OutOfMemory => error.OutOfMemory,
            error.UnknownCode => fail(ctx.arena, .not_found, "unknown_code"),
            error.TooManyAttempts => fail(ctx.arena, .too_many_requests, "too_many_attempts"),
        };
        ctx.touch(found.seat.game);
        return ok(ctx.arena, .{ .token = &found.seat.player.token, .keep = found.rejoined }, found.rejoined);
    }

    fn reconnect(ctx: *Context, game: *Store.Game) !Response {
        const body = ctx.parse(struct { id: u32 }) orelse return badRequest(ctx.arena);
        const p = game.player(body.id) orelse return storeError(ctx.arena, error.NoSuchPlayer);
        ctx.store.reconnect(p) catch |e| return storeError(ctx.arena, e);
        return ctx.changed(game);
    }

    fn me(ctx: *Context) !Response {
        const game = ctx.seat.game;
        const p = ctx.seat.player;
        const state = if (!game.drawn)
            "waiting"
        else if (!p.seen)
            "drawn"
        else if (p.showing(ctx.req.now))
            "showing"
        else
            "seen";
        return ok(ctx.arena, .{
            .name = p.name,
            .title = game.title,
            .round = game.round,
            .code = &game.code,
            .players = game.players.items.len,
            .state = state,
            .share_murderers = game.share_murderers,
        }, false);
    }

    fn reveal(ctx: *Context) !Response {
        const p = ctx.seat.player;
        const now = ctx.req.now;
        const first = !p.seen;
        const murderer = Store.reveal(ctx.seat.game, p, now) catch |e| return storeError(ctx.arena, e);
        // Both answers have the same length: HTTPS hides the content, not
        // the size, so true/false would tell the role to anyone on the Wi-Fi.
        return ok(ctx.arena, .{
            .role = if (murderer) "murderer" else "innocent",
            .seconds = p.secondsLeft(now),
        }, first);
    }

    fn otherMurderers(ctx: *Context) !Response {
        const out = try ctx.arena.alloc(*const Store.Player, ctx.seat.game.players.items.len);
        const others = Store.otherMurderers(ctx.seat.game, ctx.seat.player, ctx.req.now, out) catch |e| return storeError(ctx.arena, e);
        const names = try ctx.arena.alloc([]const u8, others.len);
        for (names, others) |*name, p| name.* = p.name;
        return ok(ctx.arena, .{ .names = names }, false);
    }

    fn hide(ctx: *Context) !Response {
        const was_open = ctx.seat.player.seen_at != 0;
        Store.hide(ctx.seat.player);
        return .{ .body = "{}", .changed = was_open };
    }

    fn leave(ctx: *Context) !Response {
        ctx.store.removePlayer(ctx.seat.game, ctx.seat.player.id) catch |e| return storeError(ctx.arena, e);
        return .{ .body = "{}", .changed = true };
    }
};

/// Whether `text` is the join link of a game on `host`: http(s)://<host>/?code=<six digits>.
fn joinLink(text: []const u8, host: []const u8) bool {
    if (host.len == 0) return false;
    const rest = if (std.mem.startsWith(u8, text, "https://"))
        text["https://".len..]
    else if (std.mem.startsWith(u8, text, "http://"))
        text["http://".len..]
    else
        return false;
    if (!std.mem.startsWith(u8, rest, host)) return false;
    const path = rest[host.len..];
    if (!std.mem.startsWith(u8, path, "/?code=")) return false;
    const code = path["/?code=".len..];
    if (code.len != 6) return false;
    for (code) |c| if (!std.ascii.isDigit(c)) return false;
    return true;
}

pub fn queryParam(arena: Allocator, query: []const u8, name: []const u8) Allocator.Error!?[]u8 {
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

fn roomCodeError(arena: Allocator, err: Store.RoomCodeError) Allocator.Error!Response {
    return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.NoSuchGame => fail(arena, .not_found, "no_such_game"),
        error.TooManyAttempts => fail(arena, .too_many_requests, "too_many_attempts"),
    };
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
        error.TooManyAdmins => .{ .conflict, "too_many_admins" },
        error.NoSuchAdmin => .{ .not_found, "no_such_admin" },
        error.JoiningClosed => .{ .conflict, "joining_closed" },
        error.NotShared => .{ .forbidden, "not_shared" },
        error.HasPersonalCode => .{ .conflict, "has_personal_code" },
    };
    return fail(arena, status, code);
}

// Tests

const testing = std.testing;

const TestApi = struct {
    arena: std.heap.ArenaAllocator,
    prng: std.Random.DefaultPrng,
    store: Store,
    config: Config = .{ .password = "geheim", .version = "0.1" },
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

    fn print(t: *TestApi, comptime fmt: []const u8, args: anytype) ![]const u8 {
        return std.fmt.allocPrint(t.arena.allocator(), fmt, args);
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
            .host = "example.org",
        });
    }

    fn field(t: *TestApi, response: Response, comptime name: []const u8) ![]const u8 {
        const parsed = try std.json.parseFromSliceLeaky(std.json.Value, t.arena.allocator(), response.body, .{});
        return parsed.object.get(name).?.string;
    }

    fn login(t: *TestApi, password: []const u8) ![]const u8 {
        const r = try t.call(.POST, "/api/login", null, try t.print("{{\"password\":\"{s}\"}}", .{password}));
        try testing.expectEqual(Status.ok, r.status);
        return t.field(r, "token");
    }

    fn createGame(t: *TestApi, admin: []const u8, title: []const u8) ![]const u8 {
        const r = try t.call(.POST, "/api/games", admin, try t.print("{{\"title\":\"{s}\"}}", .{title}));
        try testing.expectEqual(Status.ok, r.status);
        try testing.expect(r.changed);
        return t.field(r, "code");
    }

    fn join(t: *TestApi, code: []const u8, name: []const u8) ![]const u8 {
        const r = try t.call(.POST, "/api/join", null, try t.print("{{\"code\":\"{s}\",\"name\":\"{s}\"}}", .{ code, name }));
        try testing.expectEqual(Status.ok, r.status);
        return t.field(r, "token");
    }
};

test "a whole game" {
    var t: TestApi = undefined;
    t.init();
    defer t.deinit();

    const admin = try t.login("geheim");
    const code = try t.createGame(admin, "Camp");

    const anna = try t.join(try t.print("{s} {s}", .{ code[0..3], code[3..] }), "Anna");
    _ = try t.join(code, "Ben");
    _ = try t.join(code, "Clara");
    const taken = try t.call(.POST, "/api/join", null, try t.print("{{\"code\":\"{s}\",\"name\":\"ben\"}}", .{code}));
    try testing.expectEqual(Status.conflict, taken.status);

    const waiting = try t.call(.GET, "/api/me", anna, "");
    try testing.expectEqualStrings("waiting", try t.field(waiting, "state"));
    try testing.expectEqual(Status.conflict, (try t.call(.POST, "/api/me/reveal", anna, "")).status);

    // Players can't use admin calls.
    const draw_one = try t.print("{{\"code\":\"{s}\",\"count\":1}}", .{code});
    try testing.expectEqual(Status.unauthorized, (try t.call(.POST, "/api/game/draw", anna, draw_one)).status);
    const draw_all = try t.print("{{\"code\":\"{s}\",\"count\":3}}", .{code});
    try testing.expectEqual(Status.bad_request, (try t.call(.POST, "/api/game/draw", admin, draw_all)).status);
    const drawn = try t.call(.POST, "/api/game/draw", admin, draw_one);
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
    const late = try t.call(.POST, "/api/join", null, try t.print("{{\"code\":\"{s}\",\"name\":\"Dora\"}}", .{code}));
    try testing.expectEqual(Status.conflict, late.status);

    const delete = try t.print("{{\"code\":\"{s}\"}}", .{code});
    try testing.expectEqual(Status.ok, (try t.call(.POST, "/api/game/delete", admin, delete)).status);
    try testing.expectEqual(Status.unauthorized, (try t.call(.GET, "/api/me", anna, "")).status);
}

test "players only learn their own role" {
    var t: TestApi = undefined;
    t.init();
    defer t.deinit();

    const admin = try t.login("geheim");
    const code = try t.createGame(admin, "");
    const anna = try t.join(code, "Anna");
    _ = try t.join(code, "Ben");
    _ = try t.call(.POST, "/api/game/choose", admin, try t.print("{{\"code\":\"{s}\",\"ids\":[2]}}", .{code}));
    _ = try t.call(.POST, "/api/game/draw", admin, try t.print("{{\"code\":\"{s}\",\"count\":1}}", .{code}));

    const me = try t.call(.GET, "/api/me", anna, "");
    try testing.expect(std.mem.find(u8, me.body, "\"murderer\":") == null);
    try testing.expect(std.mem.find(u8, me.body, "Ben") == null);
    try testing.expectEqualStrings("{\"role\":\"innocent\",\"seconds\":30}", (try t.call(.POST, "/api/me/reveal", anna, "")).body);

    t.now += Store.show_seconds;
    try testing.expectEqualStrings("seen", try t.field(try t.call(.GET, "/api/me", anna, ""), "state"));
    try testing.expectEqual(Status.conflict, (try t.call(.POST, "/api/me/reveal", anna, "")).status);
}

test "nothing about games without logging in" {
    var t: TestApi = undefined;
    t.init();
    defer t.deinit();

    const admin = try t.login("geheim");
    const code = try t.createGame(admin, "Camp");
    const anna = try t.join(code, "Anna");
    const query = try t.print("/api/game?code={s}", .{code});

    for ([_]?[]const u8{ null, "nope", anna }) |token| {
        try testing.expectEqual(Status.unauthorized, (try t.call(.GET, "/api/games", token, "")).status);
        try testing.expectEqual(Status.unauthorized, (try t.call(.GET, query, token, "")).status);
        try testing.expectEqual(Status.unauthorized, (try t.call(.POST, "/api/games", token, "{}")).status);
    }
    try testing.expectEqual(Status.ok, (try t.call(.GET, query, admin, "")).status);

    try testing.expectEqual(Status.ok, (try t.call(.POST, "/api/logout", admin, "")).status);
    try testing.expectEqual(Status.unauthorized, (try t.call(.GET, query, admin, "")).status);

    // Sessions end after a while.
    const later = try t.login("geheim");
    t.now += Store.session_seconds;
    try testing.expectEqual(Status.unauthorized, (try t.call(.GET, "/api/games", later, "")).status);
}

test "only the super admin manages admins" {
    var t: TestApi = undefined;
    t.init();
    defer t.deinit();

    const super = try t.login("geheim");
    try testing.expectEqualStrings("{\"super\":true,\"name\":null}", (try t.call(.GET, "/api/session", super, "")).body);

    const added = try t.call(.POST, "/api/admins", super, "{\"name\":\"Lena\"}");
    try testing.expect(added.changed);
    const lena = try t.login(try t.field(added, "password"));
    try testing.expectEqualStrings("{\"super\":false,\"name\":\"Lena\"}", (try t.call(.GET, "/api/session", lena, "")).body);

    // Lena can see the names of game masters, but not add or remove any.
    try testing.expectEqualStrings("[{\"id\":1,\"name\":\"Lena\"}]", (try t.call(.GET, "/api/admins", lena, "")).body);
    try testing.expectEqual(Status.forbidden, (try t.call(.POST, "/api/admins", lena, "{\"name\":\"Max\"}")).status);
    try testing.expectEqual(Status.forbidden, (try t.call(.POST, "/api/admins/remove", lena, "{\"id\":1}")).status);

    // The list never contains passwords.
    const list = try t.call(.GET, "/api/admins", super, "");
    try testing.expectEqualStrings("[{\"id\":1,\"name\":\"Lena\"}]", list.body);

    try testing.expectEqual(Status.ok, (try t.call(.POST, "/api/admins/remove", super, "{\"id\":1}")).status);
    try testing.expectEqual(Status.unauthorized, (try t.call(.GET, "/api/games", lena, "")).status);
}

test "game masters only see the games they were given" {
    var t: TestApi = undefined;
    t.init();
    defer t.deinit();

    const super = try t.login("geheim");
    const added = try t.call(.POST, "/api/admins", super, "{\"name\":\"Lena\"}");
    const lena = try t.login(try t.field(added, "password"));
    const y = try t.createGame(super, "Y");
    const z = try t.createGame(super, "Z");

    const game_y = try t.print("/api/game?code={s}", .{y});
    const game_z = try t.print("/api/game?code={s}", .{z});
    const add_z = try t.print("{{\"code\":\"{s}\",\"name\":\"X\"}}", .{z});

    // Without access, a game looks like it doesn't exist.
    try testing.expectEqual(Status.not_found, (try t.call(.GET, game_y, lena, "")).status);
    try testing.expectEqual(Status.not_found, (try t.call(.POST, "/api/game/add", lena, add_z)).status);
    try testing.expectEqualStrings("[]", (try t.call(.GET, "/api/games", lena, "")).body);

    const grant = try t.print("{{\"code\":\"{s}\",\"admin\":1,\"allowed\":true}}", .{y});
    try testing.expectEqual(Status.not_found, (try t.call(.POST, "/api/game/access", lena, grant)).status);
    const granted = try t.call(.POST, "/api/game/access", super, grant);
    try testing.expectEqual(Status.ok, granted.status);
    try testing.expect(granted.changed);
    try testing.expect(std.mem.find(u8, granted.body, "\"access\":[1]") != null);

    const seen_by_lena = try t.call(.GET, game_y, lena, "");
    try testing.expectEqual(Status.ok, seen_by_lena.status);
    try testing.expect(std.mem.find(u8, seen_by_lena.body, "\"access\":null") != null);
    try testing.expectEqual(Status.not_found, (try t.call(.GET, game_z, lena, "")).status);
    try testing.expectEqual(1, std.mem.count(u8, (try t.call(.GET, "/api/games", lena, "")).body, "\"code\""));
    try testing.expectEqual(2, std.mem.count(u8, (try t.call(.GET, "/api/games", super, "")).body, "\"code\""));

    const revoke = try t.print("{{\"code\":\"{s}\",\"admin\":1,\"allowed\":false}}", .{y});
    _ = try t.call(.POST, "/api/game/access", super, revoke);
    try testing.expectEqual(Status.not_found, (try t.call(.GET, game_y, lena, "")).status);
    const unknown = try t.print("{{\"code\":\"{s}\",\"admin\":7,\"allowed\":true}}", .{y});
    try testing.expectEqual(Status.not_found, (try t.call(.POST, "/api/game/access", super, unknown)).status);
}

/// Runs every game action as `token` and expects `ok` for the ones invited
/// game masters may use, and `others` for the rest.
fn expectActions(t: *TestApi, token: []const u8, code: []const u8, others: Status) !void {
    // Fresh players for each run, so removing and drawing always work.
    _ = try t.join(code, try t.print("P{d}", .{t.now}));
    _ = try t.join(code, try t.print("Q{d}", .{t.now}));
    const game = try std.json.parseFromSliceLeaky(std.json.Value, t.arena.allocator(), (try t.call(.GET, try t.print("/api/game?code={s}", .{code}), token, "")).body, .{});
    const players = game.object.get("players").?.array.items;
    const last_id = players[players.len - 1].object.get("id").?.integer;
    t.now += 1;

    const Case = struct { path: []const u8, body: []const u8, invited: bool };
    const cases = [_]Case{
        .{ .path = "/api/game/add", .body = try t.print("\"name\":\"X{d}\"", .{t.now}), .invited = true },
        .{ .path = "/api/game/remove", .body = try t.print("\"ids\":[{d}]", .{last_id}), .invited = true },
        .{ .path = "/api/game/joining", .body = "\"open\":false", .invited = true },
        .{ .path = "/api/game/joining", .body = "\"open\":true", .invited = true },
        .{ .path = "/api/game/access", .body = "\"admin\":2,\"allowed\":true", .invited = false },
        .{ .path = "/api/game/choose", .body = "\"ids\":[]", .invited = false },
        .{ .path = "/api/game/draw", .body = "\"count\":1", .invited = false },
        .{ .path = "/api/game/round", .body = "", .invited = false },
    };
    for (cases) |case| {
        const comma = if (case.body.len > 0) "," else "";
        const body = try t.print("{{\"code\":\"{s}\"{s}{s}}}", .{ code, comma, case.body });
        const expected: Status = if (case.invited) .ok else others;
        try testing.expectEqual(expected, (try t.call(.POST, case.path, token, body)).status);
    }
}

test "what game masters and the super admin may do" {
    var t: TestApi = undefined;
    t.init();
    defer t.deinit();

    const super = try t.login("geheim");
    const lena = try t.login(try t.field(try t.call(.POST, "/api/admins", super, "{\"name\":\"Lena\"}"), "password"));
    _ = try t.call(.POST, "/api/admins", super, "{\"name\":\"Max\"}");

    // Invited to someone else's game: helping with joining only.
    const camp = try t.createGame(super, "Camp");
    _ = try t.call(.POST, "/api/game/access", super, try t.print("{{\"code\":\"{s}\",\"admin\":1,\"allowed\":true}}", .{camp}));
    try expectActions(&t, lena, camp, .forbidden);
    try testing.expectEqual(Status.forbidden, (try t.call(.POST, "/api/game/delete", lena, try t.print("{{\"code\":\"{s}\"}}", .{camp}))).status);

    // In her own game, Lena may do everything, and so may the super admin.
    const own = try t.createGame(lena, "Lenas Spiel");
    try expectActions(&t, lena, own, .ok);
    try expectActions(&t, super, own, .ok);
    try expectActions(&t, super, camp, .ok);

    // Game masters see the murderers, to hand out the coin.
    _ = try t.call(.POST, "/api/game/draw", super, try t.print("{{\"code\":\"{s}\",\"count\":1}}", .{camp}));
    const game_path = try t.print("/api/game?code={s}", .{camp});
    try testing.expect(std.mem.find(u8, (try t.call(.GET, game_path, lena, "")).body, "\"murderer\":true") != null);

    try testing.expectEqual(Status.ok, (try t.call(.POST, "/api/game/delete", lena, try t.print("{{\"code\":\"{s}\"}}", .{own}))).status);
}

test "murderers see each other only if the owner allows it, and only if they ask" {
    var t: TestApi = undefined;
    t.init();
    defer t.deinit();

    const super = try t.login("geheim");
    const lena = try t.login(try t.field(try t.call(.POST, "/api/admins", super, "{\"name\":\"Lena\"}"), "password"));
    const code = try t.createGame(super, "Camp");
    _ = try t.call(.POST, "/api/game/access", super, try t.print("{{\"code\":\"{s}\",\"admin\":1,\"allowed\":true}}", .{code}));
    const anna = try t.join(code, "Anna");
    const ben = try t.join(code, "Ben");
    _ = try t.join(code, "Clara");

    const share = try t.print("{{\"code\":\"{s}\",\"share\":true}}", .{code});
    try testing.expectEqual(Status.forbidden, (try t.call(.POST, "/api/game/share", lena, share)).status);
    try testing.expectEqual(Status.ok, (try t.call(.POST, "/api/game/share", super, share)).status);
    _ = try t.call(.POST, "/api/game/choose", super, try t.print("{{\"code\":\"{s}\",\"ids\":[1,2]}}", .{code}));
    _ = try t.call(.POST, "/api/game/draw", super, try t.print("{{\"code\":\"{s}\",\"count\":2}}", .{code}));
    try testing.expectEqual(Status.conflict, (try t.call(.POST, "/api/game/share", super, share)).status);

    // Everyone learns that the button exists; the role itself says nothing more.
    try testing.expect(std.mem.find(u8, (try t.call(.GET, "/api/me", anna, "")).body, "\"share_murderers\":true") != null);
    try testing.expectEqualStrings("{\"role\":\"murderer\",\"seconds\":30}", (try t.call(.POST, "/api/me/reveal", anna, "")).body);
    try testing.expectEqualStrings("{\"names\":[\"Ben\"]}", (try t.call(.POST, "/api/me/murderers", anna, "")).body);

    // Not after the window, and never before looking at the own role.
    t.now += Store.show_seconds;
    try testing.expectEqual(Status.conflict, (try t.call(.POST, "/api/me/murderers", anna, "")).status);
    try testing.expectEqual(Status.conflict, (try t.call(.POST, "/api/me/murderers", ben, "")).status);
}

test "a choice of murderers stays with the owner" {
    var t: TestApi = undefined;
    t.init();
    defer t.deinit();

    const super = try t.login("geheim");
    const lena = try t.login(try t.field(try t.call(.POST, "/api/admins", super, "{\"name\":\"Lena\"}"), "password"));
    const code = try t.createGame(super, "Camp");
    _ = try t.call(.POST, "/api/game/access", super, try t.print("{{\"code\":\"{s}\",\"admin\":1,\"allowed\":true}}", .{code}));
    _ = try t.join(code, "Anna");
    _ = try t.join(code, "Ben");
    _ = try t.join(code, "Clara");

    const chosen = try t.call(.POST, "/api/game/choose", super, try t.print("{{\"code\":\"{s}\",\"ids\":[2]}}", .{code}));
    try testing.expect(chosen.changed);
    const game_path = try t.print("/api/game?code={s}", .{code});
    try testing.expect(std.mem.find(u8, (try t.call(.GET, game_path, super, "")).body, "\"chosen\":true") != null);
    try testing.expect(std.mem.find(u8, (try t.call(.GET, game_path, lena, "")).body, "\"chosen\":true") == null);

    // The draw keeps Ben and forgets that he was chosen.
    const drawn = try t.call(.POST, "/api/game/draw", super, try t.print("{{\"code\":\"{s}\",\"count\":1}}", .{code}));
    try testing.expect(std.mem.find(u8, drawn.body, "\"name\":\"Ben\",\"personal\":null,\"rejoin\":null,\"chosen\":false,\"murderer\":true") != null);
}

test "a reconnect code brings a player back on a new device" {
    var t: TestApi = undefined;
    t.init();
    defer t.deinit();

    const super = try t.login("geheim");
    const lena = try t.login(try t.field(try t.call(.POST, "/api/admins", super, "{\"name\":\"Lena\"}"), "password"));
    const code = try t.createGame(super, "Camp");
    _ = try t.call(.POST, "/api/game/access", super, try t.print("{{\"code\":\"{s}\",\"admin\":1,\"allowed\":true}}", .{code}));
    const old = try t.join(code, "Anna");
    _ = try t.join(code, "Ben");

    // Invited game masters may help with this, too.
    const r = try t.call(.POST, "/api/game/reconnect", lena, try t.print("{{\"code\":\"{s}\",\"id\":1}}", .{code}));
    try testing.expectEqual(Status.ok, r.status);
    try testing.expect(r.changed);
    const game = try std.json.parseFromSliceLeaky(std.json.Value, t.arena.allocator(), r.body, .{});
    const rejoin = game.object.get("players").?.array.items[0].object.get("rejoin").?.string;
    try testing.expectEqual(Status.unauthorized, (try t.call(.GET, "/api/me", old, "")).status);

    const used = try t.call(.POST, "/api/code", null, try t.print("{{\"code\":\"{s}\"}}", .{rejoin}));
    try testing.expect(used.changed);
    try testing.expect(std.mem.find(u8, used.body, "\"keep\":true") != null);
    try testing.expectEqualStrings("Anna", try t.field(try t.call(.GET, "/api/me", try t.field(used, "token"), ""), "name"));
    try testing.expectEqual(Status.not_found, (try t.call(.POST, "/api/code", null, try t.print("{{\"code\":\"{s}\"}}", .{rejoin}))).status);

    // Players never get one.
    try testing.expectEqual(Status.unauthorized, (try t.call(.POST, "/api/game/reconnect", old, try t.print("{{\"code\":\"{s}\",\"id\":2}}", .{code}))).status);
}

test "closed joining" {
    var t: TestApi = undefined;
    t.init();
    defer t.deinit();

    const admin = try t.login("geheim");
    const code = try t.createGame(admin, "Camp");
    _ = try t.call(.POST, "/api/game/joining", admin, try t.print("{{\"code\":\"{s}\",\"open\":false}}", .{code}));
    const late = try t.call(.POST, "/api/join", null, try t.print("{{\"code\":\"{s}\",\"name\":\"Late\"}}", .{code}));
    try testing.expectEqual(Status.conflict, late.status);
    try testing.expectEqualStrings("{\"error\":\"joining_closed\"}", late.body);
    try testing.expect(std.mem.find(u8, (try t.call(.GET, try t.print("/api/public?code={s}", .{code}), null, "")).body, "\"closed\":true") != null);
}

test "a player without a phone" {
    var t: TestApi = undefined;
    t.init();
    defer t.deinit();

    const admin = try t.login("geheim");
    const code = try t.createGame(admin, "Camp");
    _ = try t.join(code, "Anna");
    const added = try t.call(.POST, "/api/game/add", admin, try t.print("{{\"code\":\"{s}\",\"name\":\"Ben\"}}", .{code}));
    try testing.expectEqual(Status.ok, added.status);
    try testing.expect(added.changed);

    // The game master sees the code to hand it over.
    const parsed = try std.json.parseFromSliceLeaky(std.json.Value, t.arena.allocator(), added.body, .{});
    const players = parsed.object.get("players").?.array.items;
    try testing.expect(players[0].object.get("personal").? == .null);
    const personal = players[1].object.get("personal").?.string;

    // Players can't add anyone this way.
    const clara = try t.join(code, "Clara");
    try testing.expectEqual(Status.unauthorized, (try t.call(.POST, "/api/game/add", clara, try t.print("{{\"code\":\"{s}\",\"name\":\"X\"}}", .{code}))).status);

    _ = try t.call(.POST, "/api/game/draw", admin, try t.print("{{\"code\":\"{s}\",\"count\":1}}", .{code}));
    const used = try t.call(.POST, "/api/code", null, try t.print("{{\"code\":\"{s}\"}}", .{personal}));
    try testing.expectEqual(Status.ok, used.status);
    const ben = try t.field(used, "token");
    try testing.expectEqualStrings("Ben", try t.field(try t.call(.GET, "/api/me", ben, ""), "name"));
    try testing.expectEqual(Status.ok, (try t.call(.POST, "/api/me/reveal", ben, "")).status);

    try testing.expectEqual(Status.not_found, (try t.call(.POST, "/api/code", null, "{\"code\":\"AAAA-AAAA\"}")).status);
}

test "a new round" {
    var t: TestApi = undefined;
    t.init();
    defer t.deinit();

    const admin = try t.login("geheim");
    const code = try t.createGame(admin, "Camp");
    const anna = try t.join(code, "Anna");
    _ = try t.join(code, "Ben");
    const body = try t.print("{{\"code\":\"{s}\"}}", .{code});

    try testing.expectEqual(Status.conflict, (try t.call(.POST, "/api/game/round", admin, body)).status);
    _ = try t.call(.POST, "/api/game/draw", admin, try t.print("{{\"code\":\"{s}\",\"count\":1}}", .{code}));
    _ = try t.call(.POST, "/api/me/reveal", anna, "");
    t.now += Store.show_seconds;
    try testing.expectEqualStrings("seen", try t.field(try t.call(.GET, "/api/me", anna, ""), "state"));

    const round = try t.call(.POST, "/api/game/round", admin, body);
    try testing.expectEqual(Status.ok, round.status);
    try testing.expect(round.changed);
    const me = try t.call(.GET, "/api/me", anna, "");
    try testing.expectEqualStrings("waiting", try t.field(me, "state"));
    try testing.expect(std.mem.find(u8, me.body, "\"round\":2") != null);

    _ = try t.join(code, "Late");
    _ = try t.call(.POST, "/api/game/draw", admin, try t.print("{{\"code\":\"{s}\",\"count\":1}}", .{code}));
    try testing.expectEqual(Status.ok, (try t.call(.POST, "/api/me/reveal", anna, "")).status);
}

test "games nobody uses are deleted" {
    var t: TestApi = undefined;
    t.init();
    defer t.deinit();

    const admin = try t.login("geheim");
    const used = try t.createGame(admin, "used");
    const unused = try t.createGame(admin, "unused");
    const anna = try t.join(used, "Anna");

    // A player's page keeps the game alive.
    t.now += Store.keep_seconds - 10;
    _ = try t.call(.GET, "/api/me", anna, "");
    t.now += 10;
    // Any request deletes old games, and the deletion is saved.
    try testing.expect((try t.call(.GET, try t.print("/api/public?code={s}", .{used}), null, "")).changed);
    const list = try t.call(.GET, "/api/games", try t.login("geheim"), "");
    try testing.expect(std.mem.find(u8, list.body, used) != null);
    try testing.expect(std.mem.find(u8, list.body, unused) == null);
}

test "wrong passwords" {
    var t: TestApi = undefined;
    t.init();
    defer t.deinit();

    try testing.expectEqual(Status.forbidden, (try t.call(.POST, "/api/login", null, "{\"password\":\"falsch\"}")).status);
    try testing.expectEqual(Status.forbidden, (try t.call(.POST, "/api/login", null, "{\"password\":\"\"}")).status);
    for (2..Store.Attempts.max_per_minute) |_| _ = try t.call(.POST, "/api/login", null, "{\"password\":\"falsch\"}");
    try testing.expectEqual(Status.too_many_requests, (try t.call(.POST, "/api/login", null, "{\"password\":\"geheim\"}")).status);
}

test "guessing room codes is limited" {
    var t: TestApi = undefined;
    t.init();
    defer t.deinit();
    const code = try t.createGame(try t.login("geheim"), "Camp");

    for (0..Store.Attempts.max_per_minute) |_| {
        try testing.expectEqual(Status.not_found, (try t.call(.GET, "/api/public?code=000000", null, "")).status);
    }
    const join = try t.print("{{\"code\":\"{s}\",\"name\":\"Anna\"}}", .{code});
    try testing.expectEqual(Status.too_many_requests, (try t.call(.POST, "/api/join", null, join)).status);
}

test "the public view shows no names" {
    var t: TestApi = undefined;
    t.init();
    defer t.deinit();

    const code = try t.createGame(try t.login("geheim"), "Camp");
    _ = try t.join(code, "Anna");

    const public = try t.call(.GET, try t.print("/api/public?code={s}", .{code}), null, "");
    try testing.expectEqualStrings(
        try t.print("{{\"code\":\"{s}\",\"title\":\"Camp\",\"round\":1,\"players\":1,\"closed\":false,\"drawn\":false}}", .{code}),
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

    // Only join links for this site.
    for ([_][]const u8{
        "https%3A%2F%2Fevil.example%2F%3Fcode%3D123456",
        "https%3A%2F%2Fexample.org.evil.example%2F%3Fcode%3D123456",
        "https%3A%2F%2Fexample.org%2Flogin",
        "https%3A%2F%2Fexample.org%2F%3Fcode%3D12345",
        "https%3A%2F%2Fexample.org%2F%3Fcode%3D123456%26x%3D1",
        "javascript%3Aalert(1)",
    }) |text| {
        const target = try std.fmt.allocPrint(t.arena.allocator(), "/api/qr?text={s}", .{text});
        try testing.expectEqual(Status.bad_request, (try t.call(.GET, target, null, "")).status);
    }
}

test "query parameters" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectEqualStrings("a b/c", (try queryParam(a, "x=1&text=a+b%2Fc", "text")).?);
    try testing.expectEqual(null, try queryParam(a, "texts=1&text", "text"));
}

test "bad requests" {
    var t: TestApi = undefined;
    t.init();
    defer t.deinit();
    const admin = try t.login("geheim");

    try testing.expectEqual(Status.not_found, (try t.call(.GET, "/api/nope", null, "")).status);
    try testing.expectEqual(Status.not_found, (try t.call(.DELETE, "/api/games", admin, "")).status);
    try testing.expectEqual(Status.bad_request, (try t.call(.POST, "/api/games", admin, "not json")).status);
    try testing.expectEqual(Status.bad_request, (try t.call(.GET, "/api/game", admin, "")).status);
    try testing.expectEqual(Status.not_found, (try t.call(.GET, "/api/game?code=000000", admin, "")).status);
    try testing.expectEqual(Status.not_found, (try t.call(.POST, "/api/join", null, "{\"code\":\"000000\",\"name\":\"A\"}")).status);
    try testing.expectEqualStrings("{\"version\":\"0.1\"}", (try t.call(.GET, "/api/config", null, "")).body);
}
