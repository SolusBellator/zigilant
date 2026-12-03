const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const zigilant = @import("zigilant");
const Store = zigilant.Store;
const api = zigilant.api;

const log = std.log.scoped(.zigilant);

const usage =
    \\Usage: zigilant [--version | --health]
    \\
    \\Serves the murder game draw over HTTP. With --health, asks the server
    \\running on ZIGILANT_PORT whether it answers, and exits with 0 if it does.
    \\Settings come from the environment:
    \\
    \\  ZIGILANT_SUPER_ADMIN_PASSWORD  the super admin's password (required)
    \\  ZIGILANT_PORT                  port to listen on (default 8080)
    \\  ZIGILANT_DATA                  where games are saved (default data/games.json)
    \\  ZIGILANT_WEB                   folder with the web pages (default web)
    \\
;

const first_year = 2026;

/// For the copyright: "2026", or "2026-2028" in later years.
fn copyrightYears(buffer: *[16]u8, now: i64) []const u8 {
    const year = if (now < 0) first_year else (std.time.epoch.EpochSeconds{ .secs = @intCast(now) }).getEpochDay().calculateYearDay().year;
    if (year <= first_year) return std.fmt.bufPrint(buffer, "{d}", .{first_year}) catch unreachable;
    return std.fmt.bufPrint(buffer, "{d}-{d}", .{ first_year, year }) catch unreachable;
}

/// How long a page's "wait" request is held open before the server answers
/// that nothing changed. Below the usual proxy timeout of 60 seconds.
const wait_seconds = 25;
/// Above this, requests are answered right away instead of being held.
const max_waiting = 2000;
/// Each connection has a thread; beyond this, new ones are closed at once.
const max_connections = 3000;
/// Time a client gets to send its whole request. Without it, a client that
/// never finishes would keep a thread forever.
const request_seconds = 10;

const Connection = struct {
    stream: ?Io.net.Stream = null,
    /// When the connection was accepted; 0 once the request is complete.
    since: i64 = 0,
};

const App = struct {
    gpa: Allocator,
    io: Io,
    connections_mutex: Io.Mutex = .init,
    connections: [max_connections]Connection = @splat(.{}),
    mutex: Io.Mutex = .init,
    /// Broadcast after every change, to answer waiting requests.
    changed: Io.Condition = .init,
    /// Counts changes, so waiting requests notice one that happened while
    /// they were not looking.
    version: u64 = 0,
    waiting: usize = 0,
    store: Store,
    config: api.Config,
    data_path: []const u8,
    web: Io.Dir,

    fn serve(app: *App, stream: Io.net.Stream) void {
        const io = app.io;
        defer stream.close(io);
        const connection = app.addConnection(stream) orelse return;
        defer app.removeConnection(connection);

        var in_buffer: [8 * 1024]u8 = undefined;
        var out_buffer: [8 * 1024]u8 = undefined;
        var reader = stream.reader(io, &in_buffer);
        var writer = stream.writer(io, &out_buffer);
        var server: std.http.Server = .init(&reader.interface, &writer.interface);
        var request = server.receiveHead() catch return;

        var arena: std.heap.ArenaAllocator = .init(app.gpa);
        defer arena.deinit();
        app.respond(arena.allocator(), &request, connection) catch |e| log.debug("request failed: {t}", .{e});
    }

    fn addConnection(app: *App, stream: Io.net.Stream) ?*Connection {
        app.connections_mutex.lockUncancelable(app.io);
        defer app.connections_mutex.unlock(app.io);
        for (&app.connections) |*c| {
            if (c.stream != null) continue;
            c.* = .{ .stream = stream, .since = Io.Clock.awake.now(app.io).toSeconds() };
            return c;
        }
        log.warn("too many connections; closing a new one", .{});
        return null;
    }

    fn removeConnection(app: *App, c: *Connection) void {
        app.connections_mutex.lockUncancelable(app.io);
        defer app.connections_mutex.unlock(app.io);
        c.* = .{};
    }

    fn requestComplete(app: *App, c: *Connection) void {
        app.connections_mutex.lockUncancelable(app.io);
        defer app.connections_mutex.unlock(app.io);
        c.since = 0;
    }

    /// Closes connections whose request takes longer than `request_seconds`.
    fn closeSlowConnections(app: *App) Io.Cancelable!void {
        const io = app.io;
        while (true) {
            try io.sleep(.fromSeconds(1), .awake);
            const now = Io.Clock.awake.now(io).toSeconds();
            app.connections_mutex.lockUncancelable(io);
            defer app.connections_mutex.unlock(io);
            for (&app.connections) |*c| {
                const stream = c.stream orelse continue;
                if (c.since == 0 or now - c.since < request_seconds) continue;
                // The waiting read ends, and so does the connection.
                stream.shutdown(io, .both) catch {};
                c.since = 0;
            }
        }
    }

    fn respond(app: *App, arena: Allocator, request: *std.http.Server.Request, connection: *Connection) !void {
        const target = request.head.target;
        const q = std.mem.findScalar(u8, target, '?');
        const path = target[0 .. q orelse target.len];
        if (std.mem.startsWith(u8, path, "/api/")) {
            const query = if (q) |i| target[i + 1 ..] else "";
            try app.respondApi(arena, request, connection, try arena.dupe(u8, path), try arena.dupe(u8, query));
        } else {
            app.requestComplete(connection);
            try app.respondFile(arena, request, path);
        }
    }

    fn respondApi(
        app: *App,
        arena: Allocator,
        request: *std.http.Server.Request,
        connection: *Connection,
        path: []const u8,
        query: []const u8,
    ) !void {
        // The head's strings are gone once the body is read.
        var token: ?[]const u8 = null;
        // Caddy replaces whatever the client sent here with its address.
        var device: []const u8 = "direct";
        var host: []const u8 = "";
        var headers = request.iterateHeaders();
        while (headers.next()) |header| {
            if (std.ascii.eqlIgnoreCase(header.name, "authorization")) {
                if (std.mem.startsWith(u8, header.value, "Bearer ")) {
                    token = try arena.dupe(u8, std.mem.trim(u8, header.value["Bearer ".len..], " "));
                }
            } else if (std.ascii.eqlIgnoreCase(header.name, "x-forwarded-for")) {
                var addresses = std.mem.splitScalar(u8, header.value, ',');
                var buffer: [Store.Attempts.max_device_len]u8 = undefined;
                device = try arena.dupe(u8, Store.Attempts.deviceOf(&buffer, std.mem.trim(u8, addresses.first(), " ")));
            } else if (std.ascii.eqlIgnoreCase(header.name, "host")) {
                host = try arena.dupe(u8, header.value);
            }
        }
        const method = request.head.method;

        var body: []const u8 = "";
        const has_body = request.head.content_length != null or request.head.transfer_encoding == .chunked;
        if (method == .POST and has_body) {
            if ((request.head.content_length orelse 0) > api.max_body) {
                return sendJson(request, .payload_too_large, "{\"error\":\"too_large\"}");
            }
            var buffer: [1024]u8 = undefined;
            const reader = try request.readerExpectContinue(&buffer);
            body = reader.allocRemaining(arena, .limited(api.max_body)) catch |e| switch (e) {
                error.StreamTooLong => return sendJson(request, .payload_too_large, "{\"error\":\"too_large\"}"),
                else => return e,
            };
        }
        app.requestComplete(connection);

        // "wait" holds the ETag of what the page already shows: answer once
        // that is out of date, or after `wait_seconds` at the latest.
        const wait = if (method == .GET) try api.queryParam(arena, query, "wait") else null;
        const deadline: Io.Timeout = .{ .deadline = .fromNow(app.io, .{
            .raw = .fromSeconds(wait_seconds),
            .clock = .awake,
        }) };

        app.mutex.lockUncancelable(app.io);
        const response, const etag = response: {
            defer app.mutex.unlock(app.io);
            const holding = wait != null and app.waiting < max_waiting;
            if (holding) app.waiting += 1;
            defer if (holding) {
                app.waiting -= 1;
            };

            while (true) {
                const response = try api.handle(arena, &app.store, app.config, .{
                    .method = method,
                    .path = path,
                    .query = query,
                    .token = token,
                    .body = body,
                    .now = Io.Clock.real.now(app.io).toSeconds(),
                    .device = device,
                    .host = host,
                });
                if (response.changed) {
                    app.save(arena);
                    app.version += 1;
                    app.changed.broadcast(app.io);
                }
                const etag = try std.fmt.allocPrint(arena, "{x:0>16}", .{std.hash.Wyhash.hash(0, response.body)});
                if (!holding or response.status != .ok or !std.mem.eql(u8, etag, wait.?)) {
                    break :response .{ response, etag };
                }

                const seen = app.version;
                while (app.version == seen) {
                    app.changed.waitTimeout(app.io, &app.mutex, deadline) catch {
                        break :response .{ response, etag };
                    };
                }
            }
        };
        try request.respond(response.body, .{
            .status = response.status,
            .keep_alive = false,
            .extra_headers = &(headersFor(response.content_type) ++ [_]std.http.Header{
                .{ .name = "etag", .value = etag },
            }),
        });
    }

    fn respondFile(app: *App, arena: Allocator, request: *std.http.Server.Request, path: []const u8) !void {
        const pages = std.StaticStringMap([]const u8).initComptime(.{
            .{ "/", "index.html" },
            .{ "/admin", "admin.html" },
            .{ "/show", "show.html" },
            .{ "/show.js", "show.js" },
            .{ "/style.css", "style.css" },
            .{ "/common.js", "common.js" },
            .{ "/player.js", "player.js" },
            .{ "/admin.js", "admin.js" },
            .{ "/icon.svg", "icon.svg" },
        });
        const name = pages.get(path) orelse return send(request, .not_found, "text/plain; charset=utf-8", "Not found\n");
        if (request.head.method != .GET and request.head.method != .HEAD) {
            return send(request, .method_not_allowed, "text/plain; charset=utf-8", "Method not allowed\n");
        }

        var content = app.web.readFileAlloc(app.io, name, arena, .limited(1024 * 1024)) catch |e| {
            log.err("cannot read web/{s}: {t}", .{ name, e });
            return send(request, .internal_server_error, "text/plain; charset=utf-8", "Internal error\n");
        };
        const extension = std.fs.path.extension(name);
        if (std.mem.eql(u8, extension, ".html")) {
            content = try std.mem.replaceOwned(u8, arena, content, "__VERSION__", app.config.version);
            var years: [16]u8 = undefined;
            const now = Io.Clock.real.now(app.io).toSeconds();
            content = try std.mem.replaceOwned(u8, arena, content, "__YEARS__", copyrightYears(&years, now));
        }
        const content_type = if (std.mem.eql(u8, extension, ".html"))
            "text/html; charset=utf-8"
        else if (std.mem.eql(u8, extension, ".css"))
            "text/css; charset=utf-8"
        else if (std.mem.eql(u8, extension, ".js"))
            "text/javascript; charset=utf-8"
        else
            "image/svg+xml";
        try send(request, .ok, content_type, content);
    }

    /// Saved after every change. A failed save is logged; the game goes on.
    fn save(app: *App, arena: Allocator) void {
        const json = app.store.toJson(arena) catch |e| {
            log.err("cannot save games: {t}", .{e});
            return;
        };
        writeAtomic(app.io, app.data_path, json) catch |e| {
            log.err("cannot save games to {s}: {t}", .{ app.data_path, e });
        };
    }
};

fn writeAtomic(io: Io, path: []const u8, data: []const u8) !void {
    var file = try Io.Dir.cwd().createFileAtomic(io, path, .{ .replace = true, .make_path = true });
    defer file.deinit(io);
    try file.file.writeStreamingAll(io, data);
    try file.replace(io);
}

fn headersFor(content_type: []const u8) [5]std.http.Header {
    return .{
        .{ .name = "content-type", .value = content_type },
        .{ .name = "cache-control", .value = "no-store" },
        .{ .name = "x-content-type-options", .value = "nosniff" },
        .{ .name = "referrer-policy", .value = "no-referrer" },
        .{ .name = "content-security-policy", .value = "default-src 'self'; img-src 'self' data:; base-uri 'none'; form-action 'self'; frame-ancestors 'none'" },
    };
}

fn send(request: *std.http.Server.Request, status: std.http.Status, content_type: []const u8, body: []const u8) !void {
    try request.respond(body, .{
        .status = status,
        .keep_alive = false,
        .extra_headers = &headersFor(content_type),
    });
}

fn sendJson(request: *std.http.Server.Request, status: std.http.Status, body: []const u8) !void {
    try send(request, status, "application/json; charset=utf-8", body);
}

/// For Docker's health check, as the image has no curl. A server that hangs
/// is caught by Docker's own timeout.
fn healthy(io: Io, init: std.process.Init) bool {
    const port = std.fmt.parseInt(u16, env(init, "ZIGILANT_PORT") orelse "8080", 10) catch return false;
    const address = Io.net.IpAddress.parse("127.0.0.1", port) catch return false;
    const stream = address.connect(io, .{ .mode = .stream }) catch return false;
    defer stream.close(io);

    var write_buffer: [128]u8 = undefined;
    var writer = stream.writer(io, &write_buffer);
    writer.interface.writeAll("GET /api/config HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n") catch return false;
    writer.interface.flush() catch return false;

    var read_buffer: [256]u8 = undefined;
    var reader = stream.reader(io, &read_buffer);
    const status = reader.interface.peek("HTTP/1.1 200".len) catch return false;
    return std.mem.eql(u8, status, "HTTP/1.1 200");
}

fn env(init: std.process.Init, name: []const u8) ?[]const u8 {
    const value = init.environ_map.get(name) orelse return null;
    return if (value.len == 0) null else value;
}

/// Docker stops containers with SIGTERM, which PID 1 ignores by default.
/// Games are saved after every change, so exiting right away loses nothing.
fn onSignal(_: std.posix.SIG) callconv(.c) void {
    std.process.exit(0);
}

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;

    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len > 1) {
        var buffer: [1024]u8 = undefined;
        var stdout: Io.File.Writer = .init(.stdout(), io, &buffer);
        if (std.mem.eql(u8, args[1], "--health")) {
            std.process.exit(if (healthy(io, init)) 0 else 1);
        } else if (std.mem.eql(u8, args[1], "--version")) {
            try stdout.interface.print("zigilant {s}\n", .{zigilant.version});
        } else {
            try stdout.interface.writeAll(usage);
        }
        try stdout.interface.flush();
        return;
    }

    const port_text = env(init, "ZIGILANT_PORT") orelse "8080";
    const port = std.fmt.parseInt(u16, port_text, 10) catch {
        log.err("ZIGILANT_PORT is not a port number: {s}", .{port_text});
        std.process.exit(1);
    };
    const password = env(init, "ZIGILANT_SUPER_ADMIN_PASSWORD") orelse {
        if (env(init, "ZIGILANT_PASSWORD") != null) {
            log.err("ZIGILANT_PASSWORD is now called ZIGILANT_SUPER_ADMIN_PASSWORD; please rename it", .{});
        } else {
            log.err("ZIGILANT_SUPER_ADMIN_PASSWORD is not set; without it nobody could run a game", .{});
        }
        std.process.exit(1);
    };
    const data_path = env(init, "ZIGILANT_DATA") orelse "data/games.json";
    const web_path = env(init, "ZIGILANT_WEB") orelse "web";

    var seed: [std.Random.DefaultCsprng.secret_seed_length]u8 = undefined;
    try io.randomSecure(&seed);
    var csprng: std.Random.DefaultCsprng = .init(seed);

    var app: App = .{
        .gpa = gpa,
        .io = io,
        .store = .init(gpa, csprng.random()),
        .config = .{ .password = password, .version = zigilant.version },
        .data_path = data_path,
        .web = Io.Dir.cwd().openDir(io, web_path, .{}) catch |e| {
            log.err("cannot open web folder {s}: {t}", .{ web_path, e });
            std.process.exit(1);
        },
    };
    defer app.store.deinit();

    if (Io.Dir.cwd().readFileAlloc(io, data_path, gpa, .limited(64 * 1024 * 1024))) |saved| {
        defer gpa.free(saved);
        const now = Io.Clock.real.now(io).toSeconds();
        app.store.loadJson(saved, now) catch |e| {
            log.err("cannot load {s}: {t}", .{ data_path, e });
            std.process.exit(1);
        };
        if (app.store.deleteUnusedGames(now)) {
            var arena: std.heap.ArenaAllocator = .init(gpa);
            defer arena.deinit();
            app.save(arena.allocator());
        }
    } else |e| switch (e) {
        error.FileNotFound => {},
        else => {
            log.err("cannot read {s}: {t}", .{ data_path, e });
            std.process.exit(1);
        },
    }

    if (builtin.os.tag == .linux) {
        const action: std.posix.Sigaction = .{
            .handler = .{ .handler = onSignal },
            .mask = std.posix.sigemptyset(),
            .flags = 0,
        };
        std.posix.sigaction(.TERM, &action, null);
        std.posix.sigaction(.INT, &action, null);
    }

    const address = try Io.net.IpAddress.parse("0.0.0.0", port);
    var listener = address.listen(io, .{ .reuse_address = true }) catch |e| {
        log.err("cannot listen on port {d}: {t}", .{ port, e });
        std.process.exit(1);
    };
    defer listener.deinit(io);
    log.info("zigilant {s} listening on port {d} (saved games: {d})", .{ zigilant.version, port, app.store.games.items.len });

    var connections: Io.Group = .init;
    defer connections.cancel(io);
    try connections.concurrent(io, App.closeSlowConnections, .{&app});
    while (true) {
        const stream = listener.accept(io) catch |e| switch (e) {
            error.Canceled => return,
            else => {
                log.warn("accept failed: {t}", .{e});
                continue;
            },
        };
        // A thread of its own: waiting requests are held for up to
        // `wait_seconds` and must not hold up accepting new connections.
        connections.concurrent(io, App.serve, .{ &app, stream }) catch {
            log.warn("no thread for a new connection; closing it", .{});
            stream.close(io);
        };
    }
}

test "copyright years run up to the current year" {
    var buffer: [16]u8 = undefined;
    try std.testing.expectEqualStrings("2026", copyrightYears(&buffer, 1_780_000_000)); // June 2026
    try std.testing.expectEqualStrings("2026", copyrightYears(&buffer, 1_798_761_599)); // 31.12.2026, 23:59:59
    try std.testing.expectEqualStrings("2026-2027", copyrightYears(&buffer, 1_798_761_600)); // 1.1.2027
    try std.testing.expectEqualStrings("2026-2030", copyrightYears(&buffer, 1_900_000_000));
    try std.testing.expectEqualStrings("2026", copyrightYears(&buffer, -1));
}
