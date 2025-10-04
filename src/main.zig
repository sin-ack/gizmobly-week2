const std = @import("std");
const builtin = @import("builtin");

const response = "<html><body><h1>CORE CHALLENGE</h1></body></html>";
const sizeofResponse = std.fmt.comptimePrint("{}", .{response.len});

var counter: std.atomic.Value(usize) = .init(0);
const DEBUG_LOGS = false;

fn handleClientCore(client: std.posix.fd_t) !void {
    const id: if (DEBUG_LOGS) i32 else void = if (DEBUG_LOGS) counter.fetchAdd(1, .seq_cst) else {};

    defer {
        std.posix.close(client);
        if (DEBUG_LOGS) std.debug.print("{}: Closed fd={}\n", .{ id, client });
    }

    if (DEBUG_LOGS) std.debug.print("{}: Handling new client connection, fd={}\n", .{ id, client });
    var read_buffer: [8192]u8 = undefined;
    var write_buffer: [8192]u8 = undefined;
    const stream: std.net.Stream = .{ .handle = client };
    var stream_reader = stream.reader(&read_buffer);
    const reader: *std.Io.Reader = stream_reader.interface();
    var stream_writer = stream.writer(&write_buffer);
    const writer: *std.Io.Writer = &stream_writer.interface;

    errdefer {
        writer.writeAll("HTTP/1.1 500 Internal Server Error\r\nConnection: close\r\n\r\n") catch {};
        writer.flush() catch {};
    }

    const first_line = try reader.takeDelimiterExclusive('\r');
    if (try reader.takeByte() != '\n') return error.MalformedRequest;
    var words_it = std.mem.splitScalar(u8, first_line, ' ');

    if (DEBUG_LOGS) std.debug.print("{}: Reading request\n", .{id});
    const method = words_it.next() orelse return error.MalformedRequest;
    if (DEBUG_LOGS) std.debug.print("{}: Method: '{s}'\n", .{ id, method });
    if (!std.mem.eql(u8, method, "GET")) return error.UnknownMethod;
    const path = words_it.next() orelse return error.MalformedRequest;
    if (DEBUG_LOGS) std.debug.print("{}: Path: '{s}'\n", .{ id, path });
    if (!std.mem.eql(u8, path, "/")) return error.UnknownPath;
    const version = words_it.next() orelse return error.MalformedRequest;
    if (DEBUG_LOGS) std.debug.print("{}: Version: '{s}'\n", .{ id, version });
    if (!std.mem.eql(u8, version, "HTTP/1.1") and !std.mem.eql(u8, version, "HTTP/1.0")) return error.UnknownVersion;
    if (DEBUG_LOGS) std.debug.print("{}: Request line parsed successfully: '{s} {s} {s}'\n", .{ id, method, path, version });

    while (true) {
        const line = try reader.takeDelimiterExclusive('\r');
        const line_was_empty = line.len == 0;
        if (DEBUG_LOGS) std.debug.print("{}: Header: '{s}'\n", .{ id, line });
        if (try reader.takeByte() != '\n') return error.MalformedRequest;
        if (line_was_empty) break;
    }

    if (DEBUG_LOGS) std.debug.print("{}: Request parsed successfully, sending response\n", .{id});
    try writer.writeAll(
        "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nConnection: close\r\n" ++
            "Content-Length: " ++ sizeofResponse ++ "\r\n\r\n" ++ response,
    );
    try writer.flush();
    if (DEBUG_LOGS) std.debug.print("{}: Response sent successfully\n", .{id});
}

fn handleClient(client: std.posix.fd_t) void {
    handleClientCore(client) catch |err| {
        std.debug.print("Error handling client: {}\n", .{err});
    };
}

pub fn main() !void {
    const allocator = std.heap.smp_allocator;

    var pool: std.Thread.Pool = undefined;
    try pool.init(.{
        .allocator = allocator,
        .n_jobs = 64,
    });
    defer pool.deinit();

    const socket = try std.posix.socket(std.posix.AF.INET, std.posix.SOCK.STREAM, 0);
    defer std.posix.close(socket);

    try std.posix.setsockopt(socket, std.posix.SOL.SOCKET, std.posix.SO.REUSEADDR, &std.mem.toBytes(@as(i32, 1)));

    const address = try std.net.Ip4Address.parse("0.0.0.0", 8080);
    try std.posix.bind(socket, @ptrCast(&address.sa), @sizeOf(std.posix.sockaddr.in));
    try std.posix.listen(socket, 8192);
    std.debug.print("Server listening on port 8080\n", .{});

    while (true) {
        // TODO: Make the pool async
        const client = try std.posix.accept(socket, null, null, std.posix.SOCK.CLOEXEC);
        try pool.spawn(handleClient, .{client});
    }
}
