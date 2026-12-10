//! Two-channel async filesystem worker:
//! 1. Browse channel (scan, list_trash, stat) — never blocked by file copies.
//! 2. Operation channel (copy/move/rename/mkdir/create_file/trash/restore/delete/open/terminal).
const std = @import("std");
const Files = @import("file_operations");
const Launch = @import("desktop_launch");
const loc = @import("../model/location.zig");

pub const Text = Files.Text;
pub const WakeFn = *const fn (?*anyopaque) void;

pub const Kind = enum {
    scan,
    list_trash,
    stat,
    open,
    open_with,
    open_terminal,
    create_directory,
    create_file,
    rename,
    copy_batch,
    move_batch,
    trash_batch,
    restore_batch,
    delete_trash_batch,
    delete_permanent_batch,
    empty_trash,
};

pub const BatchTransfer = struct {
    sources: []Text,
    dest_dir: Text,
    cut: bool = false,
};

pub const BatchPaths = struct {
    paths: []Text,
};

pub const Task = union(Kind) {
    scan: Files.Scan,
    list_trash: void,
    stat: Text,
    open: Text,
    open_with: Files.OpenWith,
    open_terminal: Text,
    create_directory: Files.CreateDirectory,
    create_file: Files.CreateDirectory,
    rename: Files.Rename,
    copy_batch: BatchTransfer,
    move_batch: BatchTransfer,
    trash_batch: BatchPaths,
    restore_batch: BatchPaths,
    delete_trash_batch: BatchPaths,
    delete_permanent_batch: BatchPaths,
    empty_trash: void,

    pub fn deinit(self: *Task, gpa: std.mem.Allocator) void {
        switch (self.*) {
            .copy_batch, .move_batch => |v| gpa.free(v.sources),
            .trash_batch, .restore_batch, .delete_trash_batch, .delete_permanent_batch => |v| gpa.free(v.paths),
            else => {},
        }
    }
};

pub const Job = struct {
    id: u64,
    generation: u64 = 0,
    clipboard_revision: ?u64 = null,
    task: Task,
};

pub const Payload = union(enum) {
    done: void,
    listing: Files.Listing,
    trash_listing: Files.TrashListing,
    properties: Files.Properties,
    empty_report: Files.EmptyReport,
    batch_report: struct { succeeded: usize, failed: usize, last_error: ?anyerror = null },

    pub fn deinit(self: *Payload, gpa: std.mem.Allocator) void {
        switch (self.*) {
            .listing => |v| v.deinit(gpa),
            .trash_listing => |v| v.deinit(gpa),
            else => {},
        }
        self.* = .{ .done = {} };
    }
};

pub const Completion = struct {
    id: u64,
    kind: Kind,
    generation: u64 = 0,
    clipboard_revision: ?u64 = null,
    error_code: ?anyerror = null,
    payload: Payload = .{ .done = {} },

    pub fn deinit(self: *Completion, gpa: std.mem.Allocator) void {
        self.payload.deinit(gpa);
    }
};

pub const Worker = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    service: Files.Service,
    env: Files.Environment,
    wake_ctx: ?*anyopaque = null,
    wake_fn: ?WakeFn = null,

    mutex: std.Io.Mutex = .init,
    browse_cond: std.Io.Condition = .init,
    op_cond: std.Io.Condition = .init,
    stopping: bool = false,

    pending_browse: ?Job = null,
    op_queue: std.ArrayList(Job) = .empty,
    completions: std.ArrayList(Completion) = .empty,

    browse_busy: bool = false,
    op_busy: bool = false,

    browse_thread: ?std.Thread = null,
    op_thread: ?std.Thread = null,

    pub fn create(
        gpa: std.mem.Allocator,
        io: std.Io,
        env: Files.Environment,
        wake_ctx: ?*anyopaque,
        wake_fn: ?WakeFn,
    ) !*Worker {
        const home = if (env.home) |h| try gpa.dupe(u8, h) else null;
        errdefer if (home) |h| gpa.free(h);
        const xdg = if (env.xdg_data_home) |x| try gpa.dupe(u8, x) else null;
        errdefer if (xdg) |x| gpa.free(x);
        const locale = if (env.locale) |l| try gpa.dupe(u8, l) else null;
        errdefer if (locale) |l| gpa.free(l);
        const path = if (env.path) |p| try gpa.dupe(u8, p) else null;
        errdefer if (path) |p| gpa.free(p);
        const terminal = if (env.terminal) |t| try gpa.dupe(u8, t) else null;
        errdefer if (terminal) |t| gpa.free(t);

        const owned_env: Files.Environment = .{
            .home = home,
            .xdg_data_home = xdg,
            .locale = locale,
            .path = path,
            .terminal = terminal,
        };
        const service = try Files.Service.init(io, owned_env);

        const self = try gpa.create(Worker);
        errdefer gpa.destroy(self);
        self.* = .{
            .gpa = gpa,
            .io = io,
            .service = service,
            .env = owned_env,
            .wake_ctx = wake_ctx,
            .wake_fn = wake_fn,
        };
        self.browse_thread = try std.Thread.spawn(.{}, browseMain, .{self});
        errdefer {
            self.mutex.lockUncancelable(self.io);
            self.stopping = true;
            self.browse_cond.signal(self.io);
            self.mutex.unlock(self.io);
            if (self.browse_thread) |t| t.join();
        }
        self.op_thread = try std.Thread.spawn(.{}, opMain, .{self});
        return self;
    }

    pub fn destroy(self: *Worker) void {
        self.mutex.lockUncancelable(self.io);
        self.stopping = true;
        self.browse_cond.signal(self.io);
        self.op_cond.signal(self.io);
        self.mutex.unlock(self.io);

        if (self.browse_thread) |t| t.join();
        if (self.op_thread) |t| t.join();

        if (self.pending_browse) |*job| job.task.deinit(self.gpa);
        for (self.op_queue.items) |*job| job.task.deinit(self.gpa);
        self.op_queue.deinit(self.gpa);
        for (self.completions.items) |*comp| comp.deinit(self.gpa);
        self.completions.deinit(self.gpa);

        if (self.env.home) |h| self.gpa.free(h);
        if (self.env.xdg_data_home) |x| self.gpa.free(x);
        if (self.env.locale) |l| self.gpa.free(l);
        if (self.env.path) |p| self.gpa.free(p);
        if (self.env.terminal) |t| self.gpa.free(t);
        self.gpa.destroy(self);
    }

    pub fn submitBrowse(self: *Worker, job: Job) void {
        self.mutex.lockUncancelable(self.io);
        if (self.pending_browse) |*old| old.task.deinit(self.gpa);
        self.pending_browse = job;
        self.browse_cond.signal(self.io);
        self.mutex.unlock(self.io);
    }

    pub fn submitOp(self: *Worker, job: Job) !void {
        var owned_job = job;
        self.mutex.lockUncancelable(self.io);
        errdefer {
            self.mutex.unlock(self.io);
            owned_job.task.deinit(self.gpa);
        }
        try self.op_queue.append(self.gpa, owned_job);
        self.op_cond.signal(self.io);
        self.mutex.unlock(self.io);
    }

    pub fn takeCompletion(self: *Worker) ?Completion {
        if (!self.mutex.tryLock()) return null;
        defer self.mutex.unlock(self.io);
        if (self.completions.items.len == 0) return null;
        return self.completions.orderedRemove(0);
    }

    pub fn busy(self: *Worker) bool {
        if (!self.mutex.tryLock()) return true;
        defer self.mutex.unlock(self.io);
        return self.browse_busy or self.op_busy or self.pending_browse != null or self.op_queue.items.len != 0;
    }

    fn pushCompletion(self: *Worker, comp: Completion) void {
        self.mutex.lockUncancelable(self.io);
        self.completions.append(self.gpa, comp) catch {
            var mutable = comp;
            mutable.deinit(self.gpa);
        };
        const wake_fn = self.wake_fn;
        const wake_ctx = self.wake_ctx;
        self.mutex.unlock(self.io);
        if (wake_fn) |fn_ptr| fn_ptr(wake_ctx);
    }

    fn browseMain(self: *Worker) void {
        self.mutex.lockUncancelable(self.io);
        while (true) {
            while (self.pending_browse == null and !self.stopping) {
                self.browse_cond.waitUncancelable(self.io, &self.mutex);
            }
            if (self.stopping) {
                self.mutex.unlock(self.io);
                return;
            }
            var job = self.pending_browse.?;
            self.pending_browse = null;
            self.browse_busy = true;
            self.mutex.unlock(self.io);

            const comp = self.executeBrowse(job);
            job.task.deinit(self.gpa);
            self.pushCompletion(comp);

            self.mutex.lockUncancelable(self.io);
            self.browse_busy = false;
        }
    }

    fn opMain(self: *Worker) void {
        self.mutex.lockUncancelable(self.io);
        while (true) {
            while (self.op_queue.items.len == 0 and !self.stopping) {
                self.op_cond.waitUncancelable(self.io, &self.mutex);
            }
            if (self.stopping) {
                self.mutex.unlock(self.io);
                return;
            }
            var job = self.op_queue.orderedRemove(0);
            self.op_busy = true;
            self.mutex.unlock(self.io);

            const comp = self.executeOp(job);
            job.task.deinit(self.gpa);
            self.pushCompletion(comp);

            self.mutex.lockUncancelable(self.io);
            self.op_busy = false;
        }
    }

    fn executeBrowse(self: *Worker, job: Job) Completion {
        const kind: Kind = @as(Kind, job.task);
        var comp: Completion = .{
            .id = job.id,
            .kind = kind,
            .generation = job.generation,
        };
        const req: Files.Request = switch (job.task) {
            .scan => |s| .{ .scan = s },
            .list_trash => .{ .list_trash = {} },
            .stat => |p| .{ .stat = p },
            else => {
                comp.error_code = error.OperationUnsupported;
                return comp;
            },
        };
        const res = self.service.execute(self.gpa, req) catch |err| {
            comp.error_code = err;
            return comp;
        };
        comp.payload = switch (res) {
            .listing => |l| .{ .listing = l },
            .trash_listing => |l| .{ .trash_listing = l },
            .properties => |p| .{ .properties = p },
            else => .{ .done = {} },
        };
        return comp;
    }

    fn executeOp(self: *Worker, job: Job) Completion {
        const kind: Kind = @as(Kind, job.task);
        var comp: Completion = .{
            .id = job.id,
            .kind = kind,
            .generation = job.generation,
            .clipboard_revision = job.clipboard_revision,
        };
        switch (job.task) {
            .open => |p| {
                _ = self.service.execute(self.gpa, .{ .open = p }) catch |err| {
                    comp.error_code = err;
                };
            },
            .open_with => |ow| {
                _ = self.service.execute(self.gpa, .{ .open_with = ow }) catch |err| {
                    comp.error_code = err;
                };
            },
            .open_terminal => |dir_path| {
                self.openTerminal(dir_path.slice()) catch |err| {
                    comp.error_code = err;
                };
            },
            .create_directory => |cd| {
                _ = self.service.execute(self.gpa, .{ .create_directory = cd }) catch |err| {
                    comp.error_code = err;
                };
            },
            .create_file => |cf| {
                self.createEmptyFile(cf.parent.slice(), cf.name.slice()) catch |err| {
                    comp.error_code = err;
                };
            },
            .rename => |r| {
                _ = self.service.execute(self.gpa, .{ .rename = r }) catch |err| {
                    comp.error_code = err;
                };
            },
            .copy_batch => |batch| {
                comp.payload = .{ .batch_report = self.runTransferBatch(batch.sources, batch.dest_dir.slice(), false) };
            },
            .move_batch => |batch| {
                comp.payload = .{ .batch_report = self.runTransferBatch(batch.sources, batch.dest_dir.slice(), true) };
            },
            .trash_batch => |batch| {
                comp.payload = .{ .batch_report = self.runSimpleBatch(batch.paths, .trash) };
            },
            .restore_batch => |batch| {
                comp.payload = .{ .batch_report = self.runSimpleBatch(batch.paths, .restore) };
            },
            .delete_trash_batch => |batch| {
                comp.payload = .{ .batch_report = self.runSimpleBatch(batch.paths, .delete_trash) };
            },
            .delete_permanent_batch => |batch| {
                comp.payload = .{ .batch_report = self.runDeletePermanentBatch(batch.paths) };
            },
            .empty_trash => {
                const res = self.service.execute(self.gpa, .{ .empty_trash = .{ .confirmed = true } }) catch |err| {
                    comp.error_code = err;
                    return comp;
                };
                comp.payload = switch (res) {
                    .empty_report => |r| .{ .empty_report = r },
                    else => .{ .done = {} },
                };
            },
            else => {
                comp.error_code = error.OperationUnsupported;
            },
        }
        return comp;
    }

    fn createEmptyFile(self: *Worker, parent: []const u8, name: []const u8) !void {
        const parent_text = try Text.init(parent);
        try Launch.validatePath(&parent_text, true);
        const name_text = try Text.init(name);
        try Launch.validateName(&name_text);

        var buf: [4096]u8 = undefined;
        const target = try loc.joinPath(&buf, parent, name);
        const target_text = try Text.init(target);
        try Launch.validatePath(&target_text, true);

        var file = try std.Io.Dir.cwd().createFile(self.io, target, .{ .exclusive = true });
        file.close(self.io);
    }

    fn runTransferBatch(self: *Worker, sources: []const Text, dest_dir: []const u8, is_move: bool) @FieldType(Payload, "batch_report") {
        var succeeded: usize = 0;
        var failed: usize = 0;
        var last_error: ?anyerror = null;
        var buf: [4096]u8 = undefined;
        for (sources) |src| {
            const base = std.fs.path.basename(src.slice());
            const dest_path = loc.joinPath(&buf, dest_dir, base) catch |err| {
                failed += 1;
                last_error = err;
                continue;
            };
            const dest = Text.init(dest_path) catch |err| {
                failed += 1;
                last_error = err;
                continue;
            };
            const req: Files.Request = if (is_move)
                .{ .move = .{ .source = src, .destination = dest } }
            else
                .{ .copy = .{ .source = src, .destination = dest } };
            _ = self.service.execute(self.gpa, req) catch |err| {
                failed += 1;
                last_error = err;
                continue;
            };
            succeeded += 1;
        }
        return .{ .succeeded = succeeded, .failed = failed, .last_error = last_error };
    }

    const BatchAction = enum { trash, restore, delete_trash };

    fn runSimpleBatch(self: *Worker, items: []const Text, action: BatchAction) @FieldType(Payload, "batch_report") {
        var succeeded: usize = 0;
        var failed: usize = 0;
        var last_error: ?anyerror = null;
        for (items) |item| {
            const req: Files.Request = switch (action) {
                .trash => .{ .trash = item },
                .restore => .{ .restore = .{ .id = item } },
                .delete_trash => .{ .delete_trash = .{ .id = item, .confirmed = true } },
            };
            var res = self.service.execute(self.gpa, req) catch |err| {
                failed += 1;
                last_error = err;
                continue;
            };
            res.deinit(self.gpa);
            succeeded += 1;
        }
        return .{ .succeeded = succeeded, .failed = failed, .last_error = last_error };
    }

    fn runDeletePermanentBatch(self: *Worker, paths: []const Text) @FieldType(Payload, "batch_report") {
        var succeeded: usize = 0;
        var failed: usize = 0;
        var last_error: ?anyerror = null;
        for (paths) |p| {
            Launch.validatePath(&p, true) catch |err| {
                failed += 1;
                last_error = err;
                continue;
            };
            const path = p.slice();
            if (std.mem.eql(u8, path, "/")) {
                failed += 1;
                last_error = error.InvalidPath;
                continue;
            }
            const stat = std.Io.Dir.cwd().statFile(self.io, path, .{ .follow_symlinks = false }) catch |err| {
                failed += 1;
                last_error = err;
                continue;
            };
            const del_res = if (stat.kind == .directory)
                std.Io.Dir.cwd().deleteTree(self.io, path)
            else
                std.Io.Dir.cwd().deleteFile(self.io, path);
            del_res catch |err| {
                failed += 1;
                last_error = err;
                continue;
            };
            succeeded += 1;
        }
        return .{ .succeeded = succeeded, .failed = failed, .last_error = last_error };
    }

    fn openTerminal(self: *Worker, dir_path: []const u8) !void {
        const dir_text = try Text.init(dir_path);
        try Launch.validatePath(&dir_text, true);

        const candidates = [_]?[]const u8{
            self.env.terminal,
            "xdg-terminal-exec",
            "foot",
            "alacritty",
            "kitty",
            "wezterm",
            "gnome-terminal",
            "konsole",
            "xterm",
        };
        var dir = try std.Io.Dir.cwd().openDir(self.io, dir_path, .{});
        defer dir.close(self.io);

        for (candidates) |maybe_term| {
            const term = maybe_term orelse continue;
            if (term.len == 0) continue;
            var child = std.process.spawn(self.io, .{
                .argv = &.{term},
                .cwd = .{ .dir = dir },
                .stdin = .ignore,
                .stdout = .ignore,
                .stderr = .ignore,
            }) catch continue;
            // Reap in a detached waiter or let child run; double-fork style is handled by spawn + wait?
            // Wait on a short detached thread or simply don't leak zombie: spawn reaper thread if needed,
            // or use Launch.Service? Let's spawn a tiny detached thread to wait() so no zombie!
            const t = std.Thread.spawn(.{}, struct {
                fn reap(c: std.process.Child, io: std.Io) void {
                    var mutable = c;
                    _ = mutable.wait(io) catch {};
                }
            }.reap, .{ child, self.io }) catch {
                _ = child.wait(self.io) catch {};
                return;
            };
            t.detach();
            return;
        }
        return error.TerminalUnavailable;
    }
};
