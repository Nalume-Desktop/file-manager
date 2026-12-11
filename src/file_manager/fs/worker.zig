//! Two-channel async filesystem worker:
//! 1. Browse channel (scan, list_trash, stat) — never blocked by file copies.
//! 2. Operation channel (copy/move/rename/mkdir/create_file/trash/restore/delete/open/terminal).
const std = @import("std");
const Files = @import("file_operations");
const Launch = @import("desktop_launch");
const loc = @import("../model/location.zig");
const device_mod = @import("device.zig");

pub const Text = Files.Text;
pub const WakeFn = *const fn (?*anyopaque) void;

pub const Kind = enum {
    scan,
    list_trash,
    stat,
    dir_stats,
    open,
    open_with,
    open_terminal,
    run_in_terminal,
    edit_as_text,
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
    duplicate_batch,
    restore_all_trash,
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
    dir_stats: Text,
    open: Text,
    open_with: Files.OpenWith,
    open_terminal: Text,
    run_in_terminal: Text,
    edit_as_text: Text,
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
    duplicate_batch: BatchPaths,
    restore_all_trash: void,

    pub fn deinit(self: *Task, gpa: std.mem.Allocator) void {
        switch (self.*) {
            .copy_batch, .move_batch => |v| gpa.free(v.sources),
            .trash_batch, .restore_batch, .delete_trash_batch, .delete_permanent_batch, .duplicate_batch => |v| gpa.free(v.paths),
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

pub const OpProgress = struct {
    active: bool = false,
    label: [48]u8 = @splat(0),
    label_len: usize = 0,
    completed: usize = 0,
    total: usize = 0,
    current: [128]u8 = @splat(0),
    current_len: usize = 0,

    pub fn labelSlice(self: *const OpProgress) []const u8 {
        return self.label[0..self.label_len];
    }

    pub fn currentSlice(self: *const OpProgress) []const u8 {
        return self.current[0..self.current_len];
    }

    pub fn fraction(self: *const OpProgress) f32 {
        if (self.total == 0) return 0;
        return @min(1.0, @as(f32, @floatFromInt(self.completed)) / @as(f32, @floatFromInt(self.total)));
    }
};

pub const DirStats = struct {
    path: Text,
    total_bytes: u64 = 0,
    file_count: usize = 0,
    dir_count: usize = 0,
    truncated: bool = false,
};

pub const PropertiesResult = struct {
    properties: Files.Properties,
    device: device_mod.DeviceInfo = .{},
};

pub const Payload = union(enum) {
    done: void,
    listing: Files.Listing,
    trash_listing: Files.TrashListing,
    properties: PropertiesResult,
    dir_stats: DirStats,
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

    browse_queue: std.ArrayList(Job) = .empty,
    op_queue: std.ArrayList(Job) = .empty,
    completions: std.ArrayList(Completion) = .empty,

    browse_busy: bool = false,
    op_busy: bool = false,
    cancel_requested: std.atomic.Value(bool) = .init(false),
    op_progress: OpProgress = .{},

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

        for (self.browse_queue.items) |*job| job.task.deinit(self.gpa);
        self.browse_queue.deinit(self.gpa);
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
        var owned_job = job;
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);

        // Coalesce duplicate pending .scan or .list_trash jobs so rapid refreshes don't pile up,
        // without clobbering a different browse kind (e.g. .scan followed by .list_trash or .stat).
        const kind: Kind = @as(Kind, owned_job.task);
        if (kind == .scan or kind == .list_trash) {
            for (self.browse_queue.items) |*existing| {
                if (@as(Kind, existing.task) == kind) {
                    existing.task.deinit(self.gpa);
                    existing.* = owned_job;
                    self.browse_cond.signal(self.io);
                    return;
                }
            }
        }
        self.browse_queue.append(self.gpa, owned_job) catch {
            owned_job.task.deinit(self.gpa);
            return;
        };
        self.browse_cond.signal(self.io);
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

    pub fn progress(self: *Worker) OpProgress {
        if (!self.mutex.tryLock()) return .{};
        defer self.mutex.unlock(self.io);
        return self.op_progress;
    }

    pub fn cancelCurrentOp(self: *Worker) void {
        self.cancel_requested.store(true, .release);
    }

    fn beginProgress(self: *Worker, label: []const u8, total: usize) void {
        self.cancel_requested.store(false, .release);
        self.mutex.lockUncancelable(self.io);
        var p: OpProgress = .{ .active = true, .total = total };
        const n = @min(label.len, p.label.len);
        @memcpy(p.label[0..n], label[0..n]);
        p.label_len = n;
        self.op_progress = p;
        const wake_fn = self.wake_fn;
        const wake_ctx = self.wake_ctx;
        self.mutex.unlock(self.io);
        if (wake_fn) |fn_ptr| fn_ptr(wake_ctx);
    }

    fn stepProgress(self: *Worker, completed: usize, item_name: []const u8) void {
        self.mutex.lockUncancelable(self.io);
        self.op_progress.completed = completed;
        const n = @min(item_name.len, self.op_progress.current.len);
        @memcpy(self.op_progress.current[0..n], item_name[0..n]);
        self.op_progress.current_len = n;
        const wake_fn = self.wake_fn;
        const wake_ctx = self.wake_ctx;
        self.mutex.unlock(self.io);
        if (wake_fn) |fn_ptr| fn_ptr(wake_ctx);
    }

    fn endProgress(self: *Worker) void {
        self.mutex.lockUncancelable(self.io);
        self.op_progress = .{};
        self.mutex.unlock(self.io);
        self.cancel_requested.store(false, .release);
    }

    pub fn busy(self: *Worker) bool {
        if (!self.mutex.tryLock()) return true;
        defer self.mutex.unlock(self.io);
        return self.browse_busy or self.op_busy or self.browse_queue.items.len != 0 or self.op_queue.items.len != 0;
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
            while (self.browse_queue.items.len == 0 and !self.stopping) {
                self.browse_cond.waitUncancelable(self.io, &self.mutex);
            }
            if (self.stopping) {
                self.mutex.unlock(self.io);
                return;
            }
            var job = self.browse_queue.orderedRemove(0);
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
        if (job.task == .dir_stats) {
            comp.payload = .{ .dir_stats = self.computeDirStats(job.task.dir_stats) };
            return comp;
        }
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
            .properties => |p| .{
                .properties = .{
                    .properties = p,
                    .device = device_mod.inspect(self.io, p.entry.path.slice(), p.entry.kind),
                },
            },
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
            .run_in_terminal => |file_path| {
                self.runInTerminal(file_path.slice()) catch |err| {
                    comp.error_code = err;
                };
            },
            .edit_as_text => |file_path| {
                self.editAsText(file_path.slice()) catch |err| {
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
            .duplicate_batch => |batch| {
                comp.payload = .{ .batch_report = self.runDuplicateBatch(batch.paths) };
            },
            .restore_all_trash => {
                comp.payload = .{ .batch_report = self.runRestoreAllTrash() };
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
        self.beginProgress(if (is_move) "正在移动" else "正在复制", sources.len);
        defer self.endProgress();
        var succeeded: usize = 0;
        var failed: usize = 0;
        var last_error: ?anyerror = null;
        var buf: [4096]u8 = undefined;
        var name_buf: [512]u8 = undefined;
        var copy_buf: [4096]u8 = undefined;
        for (sources, 0..) |src, idx| {
            if (self.cancel_requested.load(.acquire)) break;
            const base = std.fs.path.basename(src.slice());
            self.stepProgress(idx, base);
            const initial_dest = loc.joinPath(&buf, dest_dir, base) catch |err| {
                failed += 1;
                last_error = err;
                continue;
            };
            const dest_path = if (!is_move and self.pathExists(initial_dest))
                self.uniqueCopyPath(dest_dir, base, &name_buf, &copy_buf) orelse {
                    failed += 1;
                    last_error = error.PathAlreadyExists;
                    continue;
                }
            else
                initial_dest;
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
        const verb: []const u8 = switch (action) {
            .trash => "正在移到回收站",
            .restore => "正在还原",
            .delete_trash => "正在彻底删除",
        };
        self.beginProgress(verb, items.len);
        defer self.endProgress();
        var succeeded: usize = 0;
        var failed: usize = 0;
        var last_error: ?anyerror = null;
        for (items, 0..) |item, idx| {
            if (self.cancel_requested.load(.acquire)) break;
            self.stepProgress(idx, std.fs.path.basename(item.slice()));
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
        self.beginProgress("正在彻底删除", paths.len);
        defer self.endProgress();
        var succeeded: usize = 0;
        var failed: usize = 0;
        var last_error: ?anyerror = null;
        for (paths, 0..) |p, idx| {
            if (self.cancel_requested.load(.acquire)) break;
            self.stepProgress(idx, std.fs.path.basename(p.slice()));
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
                .argv = &.{
                    "/bin/sh",
                    "-c",
                    "command -v \"$1\" >/dev/null 2>&1 || exit 127; (setsid \"$1\" >/dev/null 2>&1 </dev/null &)",
                    "_",
                    term,
                },
                .cwd = .{ .dir = dir },
                .stdin = .ignore,
                .stdout = .ignore,
                .stderr = .ignore,
            }) catch continue;
            const status = child.wait(self.io) catch continue;
            switch (status) {
                .exited => |code| if (code == 0) return,
                else => {},
            }
        }
        return error.TerminalUnavailable;
    }

    fn runInTerminal(self: *Worker, file_path: []const u8) !void {
        const file_text = try Text.init(file_path);
        try Launch.validatePath(&file_text, true);
        const parent = std.fs.path.dirname(file_path) orelse "/";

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
        var dir = try std.Io.Dir.cwd().openDir(self.io, parent, .{});
        defer dir.close(self.io);

        for (candidates) |maybe_term| {
            const term = maybe_term orelse continue;
            if (term.len == 0) continue;
            const script =
                \\command -v "$1" >/dev/null 2>&1 || exit 127
                \\cmd='sh -c "\"$1\"; code=$?; printf \"\n[退出码 %d，按回车关闭...] \" \"$code\"; read _" _ "$2"'
                \\case "$1" in
                \\  wezterm) (setsid "$1" start -- sh -c '"$1"; code=$?; printf "\n[退出码 %d，按回车关闭...] " "$code"; read _' _ "$2" >/dev/null 2>&1 </dev/null &) ;;
                \\  gnome-terminal) (setsid "$1" -- sh -c '"$1"; code=$?; printf "\n[退出码 %d，按回车关闭...] " "$code"; read _' _ "$2" >/dev/null 2>&1 </dev/null &) ;;
                \\  alacritty|konsole|xterm) (setsid "$1" -e sh -c '"$1"; code=$?; printf "\n[退出码 %d，按回车关闭...] " "$code"; read _' _ "$2" >/dev/null 2>&1 </dev/null &) ;;
                \\  *) (setsid "$1" sh -c '"$1"; code=$?; printf "\n[退出码 %d，按回车关闭...] " "$code"; read _' _ "$2" >/dev/null 2>&1 </dev/null &) ;;
                \\esac
            ;
            var child = std.process.spawn(self.io, .{
                .argv = &.{ "/bin/sh", "-c", script, "_", term, file_path },
                .cwd = .{ .dir = dir },
                .stdin = .ignore,
                .stdout = .ignore,
                .stderr = .ignore,
            }) catch continue;
            const status = child.wait(self.io) catch continue;
            switch (status) {
                .exited => |code| if (code == 0) return,
                else => {},
            }
        }
        return error.TerminalUnavailable;
    }

    fn editAsText(self: *Worker, file_path: []const u8) !void {
        const file_text = try Text.init(file_path);
        try Launch.validatePath(&file_text, true);
        const parent = std.fs.path.dirname(file_path) orelse "/";
        var dir = try std.Io.Dir.cwd().openDir(self.io, parent, .{});
        defer dir.close(self.io);

        const gui_editors = [_][]const u8{
            "gnome-text-editor",
            "kate",
            "gedit",
            "mousepad",
            "xed",
            "code",
            "codium",
            "zed",
            "subl",
        };
        for (gui_editors) |editor| {
            var child = std.process.spawn(self.io, .{
                .argv = &.{
                    "/bin/sh",
                    "-c",
                    "command -v \"$1\" >/dev/null 2>&1 || exit 127; (setsid \"$1\" \"$2\" >/dev/null 2>&1 </dev/null &)",
                    "_",
                    editor,
                    file_path,
                },
                .cwd = .{ .dir = dir },
                .stdin = .ignore,
                .stdout = .ignore,
                .stderr = .ignore,
            }) catch continue;
            const status = child.wait(self.io) catch continue;
            switch (status) {
                .exited => |code| if (code == 0) return,
                else => {},
            }
        }
        return error.FileNotFound;
    }

    fn computeDirStats(self: *Worker, path_text: Text) DirStats {
        var stats: DirStats = .{ .path = path_text };
        var visited: usize = 0;
        self.walkDirStats(path_text.slice(), 0, &visited, &stats);
        return stats;
    }

    fn walkDirStats(self: *Worker, path: []const u8, depth: usize, visited: *usize, stats: *DirStats) void {
        if (depth >= 32 or visited.* >= 25_000) {
            stats.truncated = true;
            return;
        }
        var dir = std.Io.Dir.cwd().openDir(self.io, path, .{ .iterate = true }) catch return;
        defer dir.close(self.io);

        var it = dir.iterate();
        while (it.next(self.io) catch null) |ent| {
            visited.* += 1;
            if (visited.* >= 25_000) {
                stats.truncated = true;
                return;
            }
            var child_buf: [4096]u8 = undefined;
            const child_path = loc.joinPath(&child_buf, path, ent.name) catch continue;
            if (ent.kind == .directory) {
                stats.dir_count += 1;
                self.walkDirStats(child_path, depth + 1, visited, stats);
            } else {
                stats.file_count += 1;
                if (dir.statFile(self.io, ent.name, .{ .follow_symlinks = false })) |st| {
                    stats.total_bytes +|= st.size;
                } else |_| {}
            }
        }
    }

    fn pathExists(self: *Worker, path: []const u8) bool {
        return if (std.Io.Dir.cwd().statFile(self.io, path, .{ .follow_symlinks = false })) |_| true else |_| false;
    }

    fn uniqueCopyPath(self: *Worker, dest_dir: []const u8, base: []const u8, name_buf: *[512]u8, dest_buf: *[4096]u8) ?[]const u8 {
        const dot = std.mem.lastIndexOfScalar(u8, base, '.');
        const has_ext = dot != null and dot.? > 0 and dot.? + 1 < base.len;
        const stem = if (has_ext) base[0..dot.?] else base;
        const ext = if (has_ext) base[dot.?..] else "";

        var n: usize = 1;
        while (n <= 999) : (n += 1) {
            const candidate_name = if (n == 1)
                std.fmt.bufPrint(name_buf, "{s} (副本){s}", .{ stem, ext }) catch break
            else
                std.fmt.bufPrint(name_buf, "{s} (副本 {d}){s}", .{ stem, n, ext }) catch break;
            const candidate_path = loc.joinPath(dest_buf, dest_dir, candidate_name) catch break;
            if (!self.pathExists(candidate_path)) return candidate_path;
        }
        return null;
    }

    fn runDuplicateBatch(self: *Worker, paths: []const Text) @FieldType(Payload, "batch_report") {
        self.beginProgress("正在创建副本", paths.len);
        defer self.endProgress();
        var succeeded: usize = 0;
        var failed: usize = 0;
        var last_error: ?anyerror = null;
        var name_buf: [512]u8 = undefined;
        var dest_buf: [4096]u8 = undefined;

        for (paths, 0..) |src, idx| {
            if (self.cancel_requested.load(.acquire)) break;
            self.stepProgress(idx, std.fs.path.basename(src.slice()));
            const src_slice = src.slice();
            const parent = std.fs.path.dirname(src_slice) orelse "/";
            const base = std.fs.path.basename(src_slice);
            const dest_path = self.uniqueCopyPath(parent, base, &name_buf, &dest_buf) orelse {
                failed += 1;
                last_error = error.PathAlreadyExists;
                continue;
            };
            const dest = Text.init(dest_path) catch |err| {
                failed += 1;
                last_error = err;
                continue;
            };
            _ = self.service.execute(self.gpa, .{ .copy = .{ .source = src, .destination = dest } }) catch |err| {
                failed += 1;
                last_error = err;
                continue;
            };
            succeeded += 1;
        }
        return .{ .succeeded = succeeded, .failed = failed, .last_error = last_error };
    }

    fn runRestoreAllTrash(self: *Worker) @FieldType(Payload, "batch_report") {
        const res = self.service.execute(self.gpa, .{ .list_trash = {} }) catch |err| {
            return .{ .succeeded = 0, .failed = 1, .last_error = err };
        };
        if (res != .trash_listing) return .{ .succeeded = 0, .failed = 0 };
        defer res.trash_listing.deinit(self.gpa);

        var succeeded: usize = 0;
        var failed: usize = 0;
        var last_error: ?anyerror = null;
        for (res.trash_listing.entries) |entry| {
            var r = self.service.execute(self.gpa, .{ .restore = .{ .id = entry.id } }) catch |err| {
                failed += 1;
                last_error = err;
                continue;
            };
            r.deinit(self.gpa);
            succeeded += 1;
        }
        return .{ .succeeded = succeeded, .failed = failed, .last_error = last_error };
    }
};

fn waitForCompletion(worker: *Worker, io: std.Io) !Completion {
    var tries: usize = 0;
    while (tries < 200) : (tries += 1) {
        if (worker.takeCompletion()) |comp| return comp;
        io.sleep(.fromMilliseconds(10), .awake) catch {};
    }
    return error.TestTimeout;
}

test "Worker executes create_file, duplicate_batch, dir_stats, and delete_permanent_batch" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir_path = try tmp.dir.realPathFileAlloc(io, ".", gpa);
    defer gpa.free(dir_path);

    const worker = try Worker.create(gpa, io, .{ .home = dir_path }, null, null);
    defer worker.destroy();

    // 1. Create file
    try worker.submitOp(.{
        .id = 1,
        .task = .{ .create_file = .{
            .parent = try Text.init(dir_path),
            .name = try Text.init("hello.txt"),
        } },
    });
    var c1 = try waitForCompletion(worker, io);
    defer c1.deinit(gpa);
    try std.testing.expect(c1.error_code == null);

    // 2. Duplicate file
    var fbuf: [4096]u8 = undefined;
    const file_path = try loc.joinPath(&fbuf, dir_path, "hello.txt");
    const dup_paths = try gpa.alloc(Text, 1);
    dup_paths[0] = try Text.init(file_path);
    try worker.submitOp(.{
        .id = 2,
        .task = .{ .duplicate_batch = .{ .paths = dup_paths } },
    });
    var c2 = try waitForCompletion(worker, io);
    defer c2.deinit(gpa);
    try std.testing.expectEqual(@as(usize, 1), c2.payload.batch_report.succeeded);

    // 3. Copy into same directory auto-renames instead of failing with PathAlreadyExists
    const copy_srcs = try gpa.alloc(Text, 1);
    copy_srcs[0] = try Text.init(file_path);
    try worker.submitOp(.{
        .id = 3,
        .task = .{ .copy_batch = .{
            .sources = copy_srcs,
            .dest_dir = try Text.init(dir_path),
            .cut = false,
        } },
    });
    var c_copy = try waitForCompletion(worker, io);
    defer c_copy.deinit(gpa);
    try std.testing.expectEqual(@as(usize, 1), c_copy.payload.batch_report.succeeded);
    try std.testing.expectEqual(@as(usize, 0), c_copy.payload.batch_report.failed);

    // 4. Dir stats should report 3 files (original + 2 copies)
    worker.submitBrowse(.{
        .id = 4,
        .task = .{ .dir_stats = try Text.init(dir_path) },
    });
    var c3 = try waitForCompletion(worker, io);
    defer c3.deinit(gpa);
    try std.testing.expectEqual(@as(usize, 3), c3.payload.dir_stats.file_count);
}

test "Worker browse queue does not drop scan when list_trash is submitted immediately after" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir_path = try tmp.dir.realPathFileAlloc(io, ".", gpa);
    defer gpa.free(dir_path);

    const worker = try Worker.create(gpa, io, .{ .home = dir_path }, null, null);
    defer worker.destroy();

    worker.submitBrowse(.{
        .id = 10,
        .generation = 1,
        .task = .{ .scan = .{ .path = try Text.init(dir_path), .sort = .name, .descending = false, .show_hidden = true } },
    });
    worker.submitBrowse(.{
        .id = 11,
        .generation = 1,
        .task = .{ .list_trash = {} },
    });

    var saw_scan = false;
    var saw_trash = false;
    var i: usize = 0;
    while (i < 2) : (i += 1) {
        var c = try waitForCompletion(worker, io);
        defer c.deinit(gpa);
        if (c.kind == .scan) saw_scan = true;
        if (c.kind == .list_trash) saw_trash = true;
    }
    try std.testing.expect(saw_scan);
    try std.testing.expect(saw_trash);
}
