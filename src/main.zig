const std = @import("std");
const builtin = @import("builtin");

const qr = @import("qr.zig");
const net_ifaces = @import("net_ifaces.zig");

const Io = std.Io;
const Allocator = std.mem.Allocator;

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;
    const arena = init.arena.allocator();

    // Ask the OS for an ephemeral port on the loopback interface.
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var server = try address.listen(io, .{ .reuse_address = true });
    defer server.deinit(io);

    const port = server.socket.address.getPort();
    const url = try std.fmt.allocPrint(arena, "http://localhost:{d}", .{port});

    try Io.File.stdout().writeStreamingAll(io, "Listening on ");
    try Io.File.stdout().writeStreamingAll(io, url);
    try Io.File.stdout().writeStreamingAll(io, "\n");

    openBrowser(io, url);

    var context: Context = .{ .gpa = gpa, .io = io };

    var group: Io.Group = .init;
    defer group.cancel(io);

    while (true) {
        const stream = server.accept(io) catch |err| {
            std.log.err("accept failed: {t}", .{err});
            continue;
        };
        group.async(io, handleLoopbackConnection, .{ &context, stream });
    }
}

const Context = struct {
    gpa: Allocator,
    io: Io,

    mutex: Io.Mutex = .init,
    served_text: ?[]u8 = null,
    public_port: ?u16 = null,
    public_server: ?*Io.net.Server = null,

    fn updateServedText(ctx: *Context, text: []const u8) !void {
        const copy = try ctx.gpa.dupe(u8, text);
        errdefer ctx.gpa.free(copy);

        try ctx.mutex.lock(ctx.io);
        defer ctx.mutex.unlock(ctx.io);
        if (ctx.served_text) |old| ctx.gpa.free(old);
        ctx.served_text = copy;
    }

    fn snapshotText(ctx: *Context) ![]u8 {
        try ctx.mutex.lock(ctx.io);
        defer ctx.mutex.unlock(ctx.io);
        const text = ctx.served_text orelse return ctx.gpa.alloc(u8, 0);
        return ctx.gpa.dupe(u8, text);
    }

    /// Starts the all-interfaces listener on first use and returns its port.
    fn ensurePublicServer(ctx: *Context) !u16 {
        try ctx.mutex.lock(ctx.io);
        defer ctx.mutex.unlock(ctx.io);
        if (ctx.public_port) |p| return p;

        const address: Io.net.IpAddress = .{ .ip4 = .unspecified(0) };
        var server = try address.listen(ctx.io, .{ .reuse_address = true });
        const port = server.socket.address.getPort();

        const held = ctx.gpa.create(Io.net.Server) catch |err| {
            server.deinit(ctx.io);
            return err;
        };
        held.* = server;

        const future = ctx.io.concurrent(publicAcceptLoop, .{ ctx, held }) catch |err| {
            held.deinit(ctx.io);
            ctx.gpa.destroy(held);
            return err;
        };
        _ = future;

        ctx.public_server = held;
        ctx.public_port = port;
        return port;
    }
};

fn openBrowser(io: Io, url: []const u8) void {
    // Leaking the future is intentional: the browser process may outlive this
    // one, and we do not want to block the accept loop waiting for it.
    _ = io.concurrent(openBrowserTask, .{ io, url }) catch {
        std.log.err("unable to open browser", .{});
        return;
    };
}

fn openBrowserTask(io: Io, url: []const u8) !void {
    const launcher = switch (builtin.os.tag) {
        .windows => "explorer",
        .macos => "open",
        else => "xdg-open",
    };
    var child = try std.process.spawn(io, .{
        .argv = &.{ launcher, url },
        .stdin = .ignore,
        .stdout = .ignore,
        .stderr = .ignore,
    });
    _ = try child.wait(io);
}

// ---------------------------------------------------------------------------
// Loopback server: form and POST /serve
// ---------------------------------------------------------------------------

fn handleLoopbackConnection(context: *Context, stream: Io.net.Stream) void {
    const io = context.io;
    defer stream.close(io);

    var recv_buffer: [4096]u8 = undefined;
    var send_buffer: [4096]u8 = undefined;
    var conn_reader = stream.reader(io, &recv_buffer);
    var conn_writer = stream.writer(io, &send_buffer);
    var server = std.http.Server.init(&conn_reader.interface, &conn_writer.interface);

    while (server.reader.state == .ready) {
        var request = server.receiveHead() catch return;
        handleLoopbackRequest(context, &request) catch return;
    }
}

fn handleLoopbackRequest(context: *Context, request: *std.http.Server.Request) !void {
    const target = request.head.target;

    if (std.mem.eql(u8, target, "/")) {
        switch (request.head.method) {
            .GET, .HEAD => {
                const html = try renderFormPage(context.gpa);
                defer context.gpa.free(html);
                try respondHtml(request, html);
            },
            else => try methodNotAllowed(request, "GET, HEAD"),
        }
        return;
    }

    if (std.mem.eql(u8, target, "/serve")) {
        switch (request.head.method) {
            .POST => try handleServe(context, request),
            else => try methodNotAllowed(request, "POST"),
        }
        return;
    }

    try request.respond("Not Found\n", .{ .status = .not_found });
}

fn handleServe(context: *Context, request: *std.http.Server.Request) !void {
    const gpa = context.gpa;

    // Reading the body invalidates `request.head.target`, so it must happen
    // only after routing.
    var body_buffer: [4096]u8 = undefined;
    const body_reader = request.readerExpectNone(&body_buffer);
    const body = body_reader.allocRemaining(gpa, .limited(256 * 1024)) catch {
        try request.respond("Request body too large\n", .{ .status = .payload_too_large });
        return;
    };
    defer gpa.free(body);

    // `application/x-www-form-urlencoded` encodes the textarea as `text=<value>`.
    var value = body;
    if (std.mem.startsWith(u8, value, "text=")) value = value["text=".len..];
    if (std.mem.indexOfScalar(u8, value, '&')) |end| value = value[0..end];

    const text = try urlDecode(gpa, value);
    defer gpa.free(text);

    try context.updateServedText(text);

    const port = context.ensurePublicServer() catch |err| {
        std.log.err("unable to start public server: {t}", .{err});
        try request.respond("Unable to start public server\n", .{ .status = .internal_server_error });
        return;
    };

    const addresses = net_ifaces.collect(gpa) catch |err| blk: {
        std.log.err("unable to enumerate network interfaces: {t}", .{err});
        break :blk try gpa.alloc(net_ifaces.Ipv4, 0);
    };
    defer gpa.free(addresses);

    for (addresses) |addr| {
        const served_url = try std.fmt.allocPrint(
            gpa,
            "http://{d}.{d}.{d}.{d}:{d}/",
            .{ addr[0], addr[1], addr[2], addr[3], port },
        );
        defer gpa.free(served_url);
        try Io.File.stdout().writeStreamingAll(context.io, "Serving at ");
        try Io.File.stdout().writeStreamingAll(context.io, served_url);
        try Io.File.stdout().writeStreamingAll(context.io, "\n");
    }

    const html = try renderServePage(gpa, text, addresses, port);
    defer gpa.free(html);
    try respondHtml(request, html);
}

fn respondHtml(request: *std.http.Server.Request, html: []const u8) !void {
    try request.respond(html, .{
        .extra_headers = &.{
            .{ .name = "content-type", .value = "text/html; charset=utf-8" },
            .{ .name = "cache-control", .value = "no-store" },
        },
    });
}

fn methodNotAllowed(request: *std.http.Server.Request, allow: []const u8) !void {
    try request.respond("Method Not Allowed\n", .{
        .status = .method_not_allowed,
        .extra_headers = &.{.{ .name = "allow", .value = allow }},
    });
}

// ---------------------------------------------------------------------------
// Public server: serves the stored text on all interfaces
// ---------------------------------------------------------------------------

fn publicAcceptLoop(context: *Context, server: *Io.net.Server) void {
    const io = context.io;
    var group: Io.Group = .init;
    defer group.cancel(io);

    while (true) {
        const stream = server.accept(io) catch |err| {
            std.log.err("public accept failed: {t}", .{err});
            continue;
        };
        group.async(io, handlePublicConnection, .{ context, stream });
    }
}

fn handlePublicConnection(context: *Context, stream: Io.net.Stream) void {
    const io = context.io;
    defer stream.close(io);

    var recv_buffer: [4096]u8 = undefined;
    var send_buffer: [4096]u8 = undefined;
    var conn_reader = stream.reader(io, &recv_buffer);
    var conn_writer = stream.writer(io, &send_buffer);
    var server = std.http.Server.init(&conn_reader.interface, &conn_writer.interface);

    while (server.reader.state == .ready) {
        var request = server.receiveHead() catch return;
        handlePublicRequest(context, &request) catch return;
    }
}

fn handlePublicRequest(context: *Context, request: *std.http.Server.Request) !void {
    switch (request.head.method) {
        .GET, .HEAD => {
            const text = try context.snapshotText();
            defer context.gpa.free(text);
            try request.respond(text, .{
                .extra_headers = &.{
                    .{ .name = "content-type", .value = "text/plain; charset=utf-8" },
                    .{ .name = "cache-control", .value = "no-store" },
                },
            });
        },
        else => try methodNotAllowed(request, "GET, HEAD"),
    }
}

// ---------------------------------------------------------------------------
// HTML pages
// ---------------------------------------------------------------------------

fn renderFormPage(gpa: Allocator) ![]u8 {
    return gpa.dupe(u8,
        \\<!doctype html>
        \\<html lang="en">
        \\<head>
        \\<meta charset="utf-8">
        \\<meta name="viewport" content="width=device-width, initial-scale=1">
        \\<title>http_box</title>
        \\<style>
        \\  body { font-family: system-ui, sans-serif; max-width: 46rem; margin: 2rem auto; padding: 0 1rem; }
        \\  textarea { width: 100%; height: 12rem; box-sizing: border-box; font: inherit; padding: .5rem; }
        \\  button { margin-top: .5rem; padding: .4rem 1.4rem; font: inherit; }
        \\</style>
        \\</head>
        \\<body>
        \\<h1>http_box</h1>
        \\<form id="serve-form" method="post" action="/serve">
        \\  <textarea id="serve-text" name="text" placeholder="Type something..."></textarea>
        \\  <br>
        \\  <button type="submit">serve</button>
        \\</form>
        \\<script>
        \\  document.getElementById("serve-text").addEventListener("keydown", function (event) {
        \\    if (event.key === "Enter" && event.ctrlKey) {
        \\      event.preventDefault();
        \\      document.getElementById("serve-form").requestSubmit();
        \\    }
        \\  });
        \\</script>
        \\</body>
        \\</html>
        \\
    );
}

fn renderServePage(
    gpa: Allocator,
    text: []const u8,
    addresses: []const net_ifaces.Ipv4,
    port: u16,
) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);

    try out.appendSlice(gpa,
        \\<!doctype html>
        \\<html lang="en">
        \\<head>
        \\<meta charset="utf-8">
        \\<meta name="viewport" content="width=device-width, initial-scale=1">
        \\<title>http_box - serving</title>
        \\<style>
        \\  body { font-family: system-ui, sans-serif; max-width: 46rem; margin: 2rem auto; padding: 0 1rem; }
        \\  textarea { width: 100%; height: 12rem; box-sizing: border-box; font: inherit; padding: .5rem; }
        \\  button { margin-top: .5rem; padding: .4rem 1.4rem; font: inherit; }
        \\  blockquote { border-left: 4px solid #ccc; margin: 1rem 0; padding: .25rem 1rem; white-space: pre-wrap; word-break: break-word; }
        \\  ul.served { list-style: none; padding: 0; }
        \\  ul.served li { margin: 3rem 0; }
        \\  ul.served code { display: inline-block; margin-bottom: .5rem; }
        \\  svg { background: #fff; }
        \\</style>
        \\</head>
        \\<body>
        \\<h1>Serving following text:</h1>
        \\<blockquote>
    );

    try appendHtmlEscaped(&out, gpa, text);

    try out.appendSlice(gpa, "</blockquote>\n<h2>Available at:</h2>\n");

    if (addresses.len == 0) {
        try out.appendSlice(gpa, "<p>No non-loopback IPv4 interfaces were detected.</p>\n");
    } else {
        try out.appendSlice(gpa, "<ul class=\"served\">\n");
        for (addresses) |addr| {
            const url = try std.fmt.allocPrint(
                gpa,
                "http://{d}.{d}.{d}.{d}:{d}/",
                .{ addr[0], addr[1], addr[2], addr[3], port },
            );
            defer gpa.free(url);

            try out.appendSlice(gpa, "<li><a href=\"");
            try appendHtmlEscaped(&out, gpa, url);
            try out.appendSlice(gpa, "\">");
            try appendHtmlEscaped(&out, gpa, url);
            try out.appendSlice(gpa, "</a><br>");

            var code = qr.encode(gpa, url) catch |err| {
                std.log.err("unable to generate QR code: {t}", .{err});
                try out.appendSlice(gpa, "<p>QR code unavailable</p></li>\n");
                continue;
            };
            defer code.deinit(gpa);

            const svg = try qr.renderSvg(gpa, &code, 200);
            defer gpa.free(svg);
            try out.appendSlice(gpa, svg);

            try out.appendSlice(gpa, "</li>\n");
        }
        try out.appendSlice(gpa, "</ul>\n");
    }

    try out.appendSlice(gpa, "<p><a href=\"/\">Back to form</a></p>\n</body>\n</html>\n");
    return out.toOwnedSlice(gpa);
}

fn appendHtmlEscaped(out: *std.ArrayList(u8), gpa: Allocator, text: []const u8) !void {
    for (text) |c| {
        const replacement: ?[]const u8 = switch (c) {
            '&' => "&amp;",
            '<' => "&lt;",
            '>' => "&gt;",
            '"' => "&quot;",
            '\'' => "&#39;",
            else => null,
        };
        if (replacement) |escaped| {
            try out.appendSlice(gpa, escaped);
        } else {
            try out.append(gpa, c);
        }
    }
}

fn urlDecode(gpa: Allocator, input: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);

    var i: usize = 0;
    while (i < input.len) : (i += 1) {
        const c = input[i];
        if (c == '+') {
            try out.append(gpa, ' ');
        } else if (c == '%' and i + 2 < input.len) {
            const byte = std.fmt.parseInt(u8, input[i + 1 ..][0..2], 16) catch {
                try out.append(gpa, c);
                continue;
            };
            try out.append(gpa, byte);
            i += 2;
        } else {
            try out.append(gpa, c);
        }
    }
    return out.toOwnedSlice(gpa);
}
