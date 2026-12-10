//! Asynchronous volume/disk capacity worker with Waker notification.
const std = @import("std");
const mounts = @import("mounts.zig");
const Volume = @import("../model/volumes.zig").Volume;

pub const WakeFn = *const fn (?*anyopaque) void;

pub const Worker = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    wake_ctx: ?*anyopaque = null,
    wake_fn: ?WakeFn = null,
    thread: ?std.Thread = null,
    mutex: std.Io.Mutex = .init,
    cond: std.Io.Condition = .init,
    stopping: bool = false,
    pending: bool = false,
    outstanding: bool = false,
    result: ?[]Volume = null,

    pub fn create(gpa: std.mem.Allocator, io: std.Io, wake_ctx: ?*anyopaque, wake_fn: ?WakeFn) !*Worker {
        const self = try gpa.create(Worker);
        errdefer gpa.destroy(self);
        self.* = .{
            .gpa = gpa,
            .io = io,
            .wake_ctx = wake_ctx,
            .wake_fn = wake_fn,
        };
        self.thread = try std.Thread.spawn(.{}, workerMain, .{self});
        return self;
    }

    pub fn destroy(self: *Worker) void {
        self.mutex.lockUncancelable(self.io);
        self.stopping = true;
        self.cond.signal(self.io);
        self.mutex.unlock(self.io);
        if (self.thread) |t| t.join();
        if (self.result) |vols| mounts.freeVolumes(self.gpa, vols);
        self.gpa.destroy(self);
    }

    pub fn requestRefresh(self: *Worker) void {
        if (!self.mutex.tryLock()) return;
        defer self.mutex.unlock(self.io);
        if (self.stopping or self.outstanding) return;
        self.outstanding = true;
        self.pending = true;
        self.cond.signal(self.io);
    }

    pub fn takeResult(self: *Worker) ?[]Volume {
        if (!self.mutex.tryLock()) return null;
        defer self.mutex.unlock(self.io);
        const vols = self.result orelse return null;
        self.result = null;
        self.outstanding = false;
        return vols;
    }

    fn workerMain(self: *Worker) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        while (true) {
            while (!self.pending and !self.stopping) {
                self.cond.waitUncancelable(self.io, &self.mutex);
            }
            if (self.stopping) return;
            self.pending = false;
            self.mutex.unlock(self.io);

            const vols = mounts.discover(self.gpa, self.io) catch null;

            self.mutex.lockUncancelable(self.io);
            if (self.stopping) {
                if (vols) |v| mounts.freeVolumes(self.gpa, v);
                return;
            }
            if (self.result) |old| mounts.freeVolumes(self.gpa, old);
            self.result = vols;
            if (vols == null) self.outstanding = false;
            if (self.wake_fn) |fn_ptr| fn_ptr(self.wake_ctx);
        }
    }
};
