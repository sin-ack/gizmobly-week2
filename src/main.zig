const std = @import("std");
const builtin = @import("builtin");

const response = "<html><body><h1>CORE CHALLENGE</h1></body></html>";
const sizeofResponse = std.fmt.comptimePrint("{}", .{response.len});

var counter: std.atomic.Value(usize) = .init(0);
const DEBUG_LOGS = false;

const HandlerState = enum {
    ReadingRequest,
    WritingResponse,
    FlushingResponse,
    Done,
};

const Handler = struct {
    id: if (DEBUG_LOGS) usize else void,
    stream: std.net.Stream,
    read_buffer: [8192]u8,
    write_buffer: [8192]u8,
    reader: std.net.Stream.Reader,
    writer: std.net.Stream.Writer,

    state: HandlerState,

    pub fn init(self: *Handler, client: std.posix.fd_t) void {
        const id: if (DEBUG_LOGS) usize else void = if (DEBUG_LOGS) counter.fetchAdd(1, .seq_cst) else {};
        if (DEBUG_LOGS) std.debug.print("{}: New handler created for fd={}\n", .{ id, client });

        self.* = .{
            .id = id,
            .stream = undefined,
            .read_buffer = undefined,
            .write_buffer = undefined,
            .reader = undefined,
            .writer = undefined,
            .state = .ReadingRequest,
        };

        self.stream = .{ .handle = client };
        self.reader = self.stream.reader(&self.read_buffer);
        self.writer = self.stream.writer(&self.write_buffer);
    }

    pub fn deinit(self: *Handler) void {
        if (DEBUG_LOGS) std.debug.print("{}: Deinitializing handler\n", .{self.id});
        self.stream.close();
    }

    pub fn canResume(self: *Handler, event: i16) bool {
        return switch (self.state) {
            .ReadingRequest => (event & std.posix.POLL.IN) != 0,
            .WritingResponse, .FlushingResponse => (event & std.posix.POLL.OUT) != 0,
            .Done => false,
        };
    }

    pub fn handle(self: *Handler) !void {
        handler: switch (self.state) {
            .ReadingRequest => {
                while (true) {
                    const line = self.reader.interface().takeDelimiterExclusive('\n') catch |err| switch (err) {
                        error.ReadFailed => switch (self.reader.getError().?) {
                            error.WouldBlock => return,
                            else => |e| return e,
                        },
                        else => return error.MalformedRequest,
                    };
                    if (line[line.len - 1] != '\r') return error.MalformedRequest;

                    const line_was_empty = line.len == 1;
                    if (DEBUG_LOGS) std.debug.print("{}: Header: '{s}'\n", .{ self.id, line[0 .. line.len - 1] });
                    if (line_was_empty) {
                        self.state = .WritingResponse;
                        continue :handler .WritingResponse;
                    }
                }
            },
            .WritingResponse => {
                if (DEBUG_LOGS) std.debug.print("{}: Sending response\n", .{self.id});
                self.writer.interface.writeAll(
                    "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nConnection: close\r\n" ++
                        "Content-Length: " ++ sizeofResponse ++ "\r\n\r\n" ++ response,
                ) catch switch (self.writer.err.?) {
                    error.WouldBlock => return,
                    else => |e| return e,
                };
                self.state = .FlushingResponse;
                continue :handler .FlushingResponse;
            },
            .FlushingResponse => {
                if (DEBUG_LOGS) std.debug.print("{}: Flushing response\n", .{self.id});
                self.writer.interface.flush() catch switch (self.writer.err.?) {
                    error.WouldBlock => return,
                    else => |e| return e,
                };
                self.state = .Done;
                continue :handler .Done;
            },
            .Done => {
                return;
            },
        }
    }
};

fn makeSocket() !std.posix.fd_t {
    const socket = try std.posix.socket(std.posix.AF.INET, std.posix.SOCK.STREAM, 0);
    errdefer std.posix.close(socket);

    try std.posix.setsockopt(socket, std.posix.SOL.SOCKET, std.posix.SO.REUSEADDR, &std.mem.toBytes(@as(i32, 1)));
    try std.posix.setsockopt(socket, std.posix.SOL.SOCKET, std.posix.SO.REUSEPORT, &std.mem.toBytes(@as(i32, 1)));
    try std.posix.setsockopt(socket, std.posix.IPPROTO.TCP, std.posix.TCP.FASTOPEN, &std.mem.toBytes(@as(i32, 1)));
    try std.posix.setsockopt(socket, std.posix.IPPROTO.TCP, std.posix.TCP.NODELAY, &std.mem.toBytes(@as(i32, 1)));

    var flags: usize = try std.posix.fcntl(socket, std.posix.F.GETFL, 0);
    flags |= @as(u32, @bitCast(@as(std.posix.O, .{ .NONBLOCK = true })));
    _ = try std.posix.fcntl(socket, std.posix.F.SETFL, flags);

    const address = try std.net.Ip4Address.parse("0.0.0.0", 8080);
    try std.posix.bind(socket, @ptrCast(&address.sa), @sizeOf(std.posix.sockaddr.in));
    try std.posix.listen(socket, 512);

    return socket;
}

const WORKER_MAX_HANDLERS = 1024;
fn worker(id: usize, allocator: std.mem.Allocator) void {
    const fd = makeSocket() catch |err| {
        std.debug.print("Worker {}: Failed to create socket: {}\n", .{ id, err });
        return;
    };
    defer std.posix.close(fd);
    std.debug.print("Worker {}: Listening on port 8080\n", .{id});

    var handlers = std.ArrayListUnmanaged(Handler).initCapacity(allocator, WORKER_MAX_HANDLERS) catch {
        std.debug.print("Worker {}: Failed to allocate handlers array\n", .{id});
        return;
    };
    // +1 for listening socket
    var fds = std.ArrayListUnmanaged(std.posix.pollfd).initCapacity(allocator, WORKER_MAX_HANDLERS + 1) catch {
        std.debug.print("Worker {}: Failed to allocate fds array\n", .{id});
        return;
    };

    defer handlers.deinit(allocator);
    defer fds.deinit(allocator);

    fds.appendAssumeCapacity(.{ .fd = fd, .events = std.posix.POLL.IN, .revents = 0 });

    while (true) {
        _ = std.posix.poll(fds.items, -1) catch |err| {
            std.debug.print("Worker {}: Poll failed: {}\n", .{ id, err });
            return; // TODO: Should gracefully shutdown, finishing all active handlers
        };
        if ((fds.items[0].revents & std.posix.POLL.IN) != 0) {
            // Accept as many connections as we can
            while (true) {
                // Can't accept any connections at the moment
                if (handlers.items.len == WORKER_MAX_HANDLERS) break;

                const client = std.posix.accept(fd, null, null, std.posix.SOCK.NONBLOCK | std.posix.SOCK.CLOEXEC) catch |err| switch (err) {
                    error.WouldBlock => break,
                    else => |e| {
                        std.debug.print("Worker {}: Accept failed: {}\n", .{ id, e });
                        return; // TODO: Should gracefully shutdown, finishing all active handlers
                    },
                };
                handlers.appendAssumeCapacity(undefined);
                handlers.items[handlers.items.len - 1].init(client);
                fds.appendAssumeCapacity(.{ .fd = client, .events = std.posix.POLL.IN | std.posix.POLL.OUT, .revents = std.posix.POLL.IN });
            }
        }

        var i: usize = 0;
        while (i < handlers.items.len) {
            const handler = &handlers.items[i];
            const fd_entry = &fds.items[i + 1];

            // If it was done, we should have removed it already
            std.debug.assert(handler.state != .Done);

            if (!handler.canResume(fd_entry.revents)) {
                if (DEBUG_LOGS) std.debug.print("Worker {}: Handler {} cannot resume (state: {}, revents: {}), skipping\n", .{ id, handler.id, handler.state, fd_entry.revents });
                i += 1;
                continue;
            }
            handler.handle() catch |err| {
                std.debug.print("Worker {}: Error handling request: {}\n", .{ id, err });
                handler.state = .Done;
            };

            if (handler.state == .Done) {
                if (DEBUG_LOGS) std.debug.print("Worker {}: Handler {} done, closing\n", .{ id, handler.id });
                handler.deinit();

                _ = handlers.swapRemove(i);
                _ = fds.swapRemove(i + 1);
            } else {
                i += 1;
            }
        }
    }
}

pub fn main() !void {
    const allocator = std.heap.smp_allocator;

    var pool: std.Thread.Pool = undefined;
    try pool.init(.{ .allocator = allocator });
    defer pool.deinit();

    for (0..pool.threads.len) |i| {
        try pool.spawn(worker, .{ i, allocator });
    }
}
