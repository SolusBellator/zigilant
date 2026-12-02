const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const zigilant = @import("zigilant");
const Store = zigilant.Store;
const api = zigilant.api;

const log = std.log.scoped(.zigilant);

const usage =
    \\Usage: zigilant [--version]
    \\
    \\Serves the murder game draw over HTTP. Settings come from the environment:
    \\
    \\  ZIGILANT_PORT      port to listen on (default 8080)
    \\  ZIGILANT_DATA      where games are saved (default data/games.json)
    \\  ZIGILANT_WEB       folder with the web pages (default web)
    \\  ZIGILANT_PASSWORD  the admin password (required)
    \\
;

const App = struct {
    gpa: Allocator,
    io: Io,
    mutex: Io.Mutex = .init,
    store: Store,
    config: api.Config,
    data_path: []const u8,
    web: Io.Dir,

    fn serve(app: *App, stream: Io.net.Stream) void {
        const io = app.io;
        defer stream.close(io);

        var in_buffer: [8 * 1024]u8 = undefined;
        var out_buffer: [8 * 1024]u8 = undefined;
        var reader = stream.reader(io, &in_buffer);
        var writer = stream.writer(io, &out_buffer);
        var server: std.http.Server = .init(&reader.interface, &writer.interface);
        var request = server.receiveHead() catch return;

        var arena: std.heap.ArenaAllocator = .init(app.gpa);
        defer arena.deinit();
        app.respond(arena.allocator(), &request) catch |e| log.debug("request failed: {t}", .{e});
    }

    fn respond(app: *App, arena: Allocator, request: *std.http.Server.Request) !void {
        const target = request.head.target;
        const q = std.mem.findScalar(u8, target, '?');
        const path = target[0 .. q orelse target.len];
        if (std.mem.startsWith(u8, path, "/api/")) {
            const query = if (q) |i| target[i + 1 ..] else "";
            try app.respondApi(arena, request, try arena.dupe(u8, path), try arena.dupe(u8, query));
        } else {
            try app.respondFile(arena, request, path);
        }
    }

    fn respondApi(app: *App, arena: Allocator, request: *std.http.Server.Request, path: []const u8, query: []const u8) !void {
        // The head's strings are gone once the body is read.
        var token: ?[]const u8 = null;
        var headers = request.iterateHeaders();
        while (headers.next()) |header| {
            if (!std.ascii.eqlIgnoreCase(header.name, "authorization")) continue;
            if (std.mem.startsWith(u8, header.value, "Bearer ")) {
                token = try arena.dupe(u8, std.mem.trim(u8, header.value["Bearer ".len..], " "));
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

        const response = response: {
            app.mutex.lockUncancelable(app.io);
            defer app.mutex.unlock(app.io);
            const response = try api.handle(arena, &app.store, app.config, .{
                .method = method,
                .path = path,
                .query = query,
                .token = token,
                .body = body,
                .now = Io.Clock.real.now(app.io).toSeconds(),
            });
            if (response.changed) app.save(arena);
            break :response response;
        };
        try send(request, response.status, response.content_type, response.body);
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

fn send(request: *std.http.Server.Request, status: std.http.Status, content_type: []const u8, body: []const u8) !void {
    try request.respond(body, .{
        .status = status,
        .keep_alive = false,
        .extra_headers = &.{
            .{ .name = "content-type", .value = content_type },
            .{ .name = "cache-control", .value = "no-store" },
            .{ .name = "x-content-type-options", .value = "nosniff" },
            .{ .name = "referrer-policy", .value = "no-referrer" },
            .{ .name = "content-security-policy", .value = "default-src 'self'; img-src 'self' data:; frame-ancestors 'none'" },
        },
    });
}

fn sendJson(request: *std.http.Server.Request, status: std.http.Status, body: []const u8) !void {
    try send(request, status, "application/json; charset=utf-8", body);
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
        if (std.mem.eql(u8, args[1], "--version")) {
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
    const password = env(init, "ZIGILANT_PASSWORD") orelse {
        log.err("ZIGILANT_PASSWORD is not set; without it nobody could run a game", .{});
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
    while (true) {
        const stream = listener.accept(io) catch |e| switch (e) {
            error.Canceled => return,
            else => {
                log.warn("accept failed: {t}", .{e});
                continue;
            },
        };
        connections.async(io, App.serve, .{ &app, stream });
    }
}
