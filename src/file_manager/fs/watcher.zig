//! Real-time Linux inotify directory watcher with Waker notification.
//! Watches the active local directory so external file changes refresh the view automatically.
const std = @import("std");
const linux = std.os.linux;

pub const WakeFn = *const fn (?*anyopaque) void;

const watch_mask: u32 = linux.IN.CREATE |
    linux.IN.DELETE |
    linux.IN.MOVED_FROM |
    linux.IN.MOVED_TO |
    linux.IN.CLOSE_WRITE |
    linux.IN.ATTRIB |
    linux.IN.DELETE_SELF |
    linux.IN.MOVE_SELF;

pub const Watcher = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    inotify_fd: i32,
    stop_pipe: [2]std.c.fd_t,
    wake_ctx: ?*anyopaque = null,
    wake_fn: ?WakeFn = null,
    mutex: std.Io.Mutex = .init,
    wd: i32 = -1,
    dirty: std.atomic.Value(bool) = .init(false),
    stopping: std.atomic.Value(bool) = .init(false),
    thread: ?std.Thread = null,

    pub fn create(
        gpa: std.mem.Allocator,
        io: std.Io,
        wake_ctx: ?*anyopaque,
        wake_fn: ?WakeFn,
    ) !*Watcher {
        const rc = linux.inotify_init1(linux.IN.NONBLOCK | linux.IN.CLOEXEC);
        if (linux.errno(rc) != .SUCCESS) return error.InotifyInitFailed;
        const ifd: i32 = @intCast(rc);
        errdefer _ = std.c.close(ifd);

        var pipe: [2]std.c.fd_t = undefined;
        if (std.c.pipe2(&pipe, .{ .NONBLOCK = true, .CLOEXEC = true }) != 0) {
            return error.StopPipeFailed;
        }
        errdefer {
            _ = std.c.close(pipe[0]);
            _ = std.c.close(pipe[1]);
        }

        const self = try gpa.create(Watcher);
        errdefer gpa.destroy(self);
        self.* = .{
            .gpa = gpa,
            .io = io,
            .inotify_fd = ifd,
            .stop_pipe = pipe,
            .wake_ctx = wake_ctx,
            .wake_fn = wake_fn,
        };
        self.thread = try std.Thread.spawn(.{}, threadMain, .{self});
        return self;
    }

    pub fn destroy(self: *Watcher) void {
        self.stopping.store(true, .release);
        const byte = [_]u8{1};
        _ = std.c.write(self.stop_pipe[1], &byte, 1);
        if (self.thread) |t| t.join();

        self.mutex.lockUncancelable(self.io);
        if (self.wd >= 0) {
            _ = linux.inotify_rm_watch(self.inotify_fd, self.wd);
            self.wd = -1;
        }
        self.mutex.unlock(self.io);

        _ = std.c.close(self.stop_pipe[0]);
        _ = std.c.close(self.stop_pipe[1]);
        _ = std.c.close(self.inotify_fd);
        self.gpa.destroy(self);
    }

    pub fn watchPath(self: *Watcher, path: ?[]const u8) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);

        if (self.wd >= 0) {
            _ = linux.inotify_rm_watch(self.inotify_fd, self.wd);
            self.wd = -1;
        }
        self.dirty.store(false, .release);

        const target = path orelse return;
        if (target.len == 0 or target.len >= 4096) return;
        var zbuf: [4096]u8 = undefined;
        @memcpy(zbuf[0..target.len], target);
        zbuf[target.len] = 0;

        const rc = linux.inotify_add_watch(self.inotify_fd, zbuf[0..target.len :0].ptr, watch_mask);
        if (linux.errno(rc) == .SUCCESS) {
            self.wd = @intCast(rc);
        }
    }

    pub fn takeDirty(self: *Watcher) bool {
        return self.dirty.swap(false, .acq_rel);
    }

    fn threadMain(self: *Watcher) void {
        var fds = [_]std.posix.pollfd{
            .{ .fd = self.inotify_fd, .events = std.posix.POLL.IN, .revents = 0 },
            .{ .fd = self.stop_pipe[0], .events = std.posix.POLL.IN, .revents = 0 },
        };
        var buf: [4096]u8 align(@alignOf(linux.inotify_event)) = undefined;

        while (!self.stopping.load(.acquire)) {
            fds[0].revents = 0;
            fds[1].revents = 0;
            const rc = linux.poll(&fds, fds.len, 250);
            if (linux.errno(rc) != .SUCCESS) continue;
            if (rc == 0) continue;

            if ((fds[1].revents & std.posix.POLL.IN) != 0) break;

            if ((fds[0].revents & std.posix.POLL.IN) != 0) {
                var saw_event = false;
                while (true) {
                    const n = std.c.read(self.inotify_fd, &buf, buf.len);
                    if (n <= 0) break;
                    saw_event = true;
                }
                if (saw_event and !self.stopping.load(.acquire)) {
                    self.dirty.store(true, .release);
                    if (self.wake_fn) |fn_ptr| fn_ptr(self.wake_ctx);
                }
            }
        }
    }
};

test "Watcher detects external file creation in watched directory" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir_path = try tmp.dir.realPathFileAlloc(io, ".", gpa);
    defer gpa.free(dir_path);

    const watcher = try Watcher.create(gpa, io, null, null);
    defer watcher.destroy();

    watcher.watchPath(dir_path);
    try std.testing.expect(!watcher.takeDirty());

    try tmp.dir.writeFile(io, .{ .sub_path = "created_externally.txt", .data = "hi" });

    var detected = false;
    var attempts: usize = 0;
    while (attempts < 40) : (attempts += 1) {
        if (watcher.takeDirty()) {
            detected = true;
            break;
        }
        io.sleep(.fromMilliseconds(15), .awake) catch {};
    }
    try std.testing.expect(detected);
}
