//! File manager application: Wayland window lifecycle, shared theme/font/appearance bus,
//! persistent preferences, inotify directory watcher, async filesystem & mount workers, and action dispatch.
const std = @import("std");
const dvui = @import("dvui");
const views = @import("views");
const Files = @import("file_operations");
const icons = @import("system_icons");
const ui = @import("nalume_ui");
const Theme = ui.theme;
const ThemeStore = ui.theme_store;
const Fonts = ui.fonts.Fonts;
const Subscriber = @import("appearance_bus").Subscriber;

const browser = @import("model/state.zig");
const loc = @import("model/location.zig");
const settings_mod = @import("model/settings.zig");
const mounts = @import("fs/mounts.zig");
const apps_mod = @import("fs/apps.zig");
const device_mod = @import("fs/device.zig");
const worker_mod = @import("fs/worker.zig");
const vol_worker_mod = @import("fs/volume_worker.zig");
const watcher_mod = @import("fs/watcher.zig");
const ui_root = @import("ui/root.zig");
const layout = @import("ui/layout.zig");

pub fn run(init: std.process.Init) !void {
    const app = try App.create(init.gpa, init);
    defer app.destroy();
    try app.loop();
}

const Appearance = struct {
    theme: Theme.Appearance = .{},
    metrics: ThemeStore.Metrics = .{},

    fn load(self: *Appearance, gpa: std.mem.Allocator, io: std.Io, path: []const u8, mode: enum { startup, reload }) !void {
        const cwd = std.Io.Dir.cwd();
        const dir = switch (mode) {
            .startup => try cwd.createDirPathOpen(io, path, .{}),
            .reload => try cwd.openDir(io, path, .{}),
        };
        defer dir.close(io);
        if (mode == .startup) try ThemeStore.initialize(io, dir);
        var catalog = try ThemeStore.load(gpa, io, dir);
        defer catalog.deinit();
        if (try catalog.resolvedAppearance(mode == .startup)) |palette| self.theme = palette;
        self.metrics = catalog.settings.metrics;
    }
};

const App = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    manager: views.Manager,
    waker: views.Waker,
    view: *views.View = undefined,
    fonts: *Fonts = undefined,
    icon_service: *icons.Service = undefined,
    worker: *worker_mod.Worker = undefined,
    vol_worker: *vol_worker_mod.Worker = undefined,
    watcher: ?*watcher_mod.Watcher = null,
    subscriber: ?*Subscriber = null,
    appearance_path: ?[]u8 = null,
    config_dir: ?[]u8 = null,
    xdg_data_home: ?[]u8 = null,
    xdg_data_dirs: ?[]u8 = null,
    locale: ?[]u8 = null,
    app_catalog: apps_mod.AppCatalog,
    apps_loaded: bool = false,
    appearance: Appearance = .{},
    listing_scroll: dvui.ScrollInfo = .{ .vertical = .auto, .horizontal = .none },
    watcher_dirty_since: ?u64 = null,
    last_volume_refresh_ms: u64 = 0,
    state: browser.State,
    listing_generation: u64 = 0,
    next_id: u64 = 1,
    quit: bool = false,

    fn create(gpa: std.mem.Allocator, init: std.process.Init) !*App {
        const app = try gpa.create(App);
        errdefer gpa.destroy(app);

        app.* = .{
            .gpa = gpa,
            .io = init.io,
            .manager = try views.Manager.connect(gpa, init.io, null),
            .waker = undefined,
            .app_catalog = apps_mod.AppCatalog.init(gpa),
            .state = browser.State.init(gpa),
        };
        errdefer app.manager.deinit();
        errdefer app.app_catalog.deinit();
        errdefer app.state.deinit();

        app.waker = app.manager.waker();

        app.appearance_path = try ui.config_paths.rootPath(gpa, init.environ_map);
        errdefer if (app.appearance_path) |p| gpa.free(p);
        if (app.appearance_path) |path| {
            app.appearance.load(gpa, init.io, path, .startup) catch |err| {
                std.log.warn("Could not load appearance: {s}", .{@errorName(err)});
            };
        }

        app.config_dir = try ui.config_paths.appPath(gpa, init.environ_map, "file-manager");
        errdefer if (app.config_dir) |p| gpa.free(p);
        app.state.config_dir = app.config_dir;

        app.fonts = try Fonts.createInConfigDirectory(gpa, init.io, app.config_dir);
        errdefer app.fonts.destroy();
        app.manager.font_hooks = app.fonts.hooks();

        if (app.appearance_path != null) {
            app.subscriber = Subscriber.create(gpa, init.io, .{ .context = &app.waker, .notify = wakeAppearance }) catch null;
        }
        errdefer if (app.subscriber) |sub| sub.destroy();

        app.icon_service = try icons.Service.create(gpa, init.io, .{});
        errdefer app.icon_service.destroy();

        const home = init.environ_map.get("HOME") orelse return error.HomeUnavailable;
        try app.state.home.set(home);
        if (init.environ_map.get("XDG_DATA_HOME")) |v| app.xdg_data_home = try gpa.dupe(u8, v);
        errdefer if (app.xdg_data_home) |p| gpa.free(p);
        if (init.environ_map.get("XDG_DATA_DIRS")) |v| app.xdg_data_dirs = try gpa.dupe(u8, v);
        errdefer if (app.xdg_data_dirs) |p| gpa.free(p);
        if (init.environ_map.get("LC_ALL") orelse init.environ_map.get("LC_MESSAGES") orelse init.environ_map.get("LANG")) |v| {
            app.locale = try gpa.dupe(u8, v);
        }
        errdefer if (app.locale) |p| gpa.free(p);

        app.worker = try worker_mod.Worker.create(gpa, init.io, .{
            .home = home,
            .xdg_data_home = init.environ_map.get("XDG_DATA_HOME"),
            .locale = init.environ_map.get("LC_ALL") orelse init.environ_map.get("LANG"),
            .path = init.environ_map.get("PATH"),
            .terminal = init.environ_map.get("TERMINAL"),
        }, &app.waker, wakeFromBg);
        errdefer app.worker.destroy();

        app.vol_worker = try vol_worker_mod.Worker.create(gpa, init.io, &app.waker, wakeFromBg);
        errdefer app.vol_worker.destroy();

        app.watcher = watcher_mod.Watcher.create(gpa, init.io, &app.waker, wakeFromBg) catch null;
        errdefer if (app.watcher) |w| w.destroy();

        // Restore UI preferences.
        if (app.config_dir) |dir| {
            if (settings_mod.Preferences.loadFromDir(gpa, init.io, dir)) |prefs| {
                app.state.view_mode = prefs.view_mode;
                app.state.sort = prefs.sort;
                app.state.descending = prefs.descending;
                app.state.show_hidden = prefs.show_hidden;
            } else |_| {}
        }

        // Load saved bookmarks or populate defaults on first run.
        var loaded_bookmarks = false;
        if (app.config_dir) |dir| {
            loaded_bookmarks = app.state.bookmarks.loadFromDir(init.io, dir) catch false;
        }
        if (!loaded_bookmarks) {
            app.state.bookmarks.populateDefaults(init.io, home) catch {};
            app.persistBookmarks();
        }

        app.view = try app.manager.createWindow(.{
            .title = "文件管理器",
            .app_id = "dev.nalume.file-manager",
            .width = 1120,
            .height = 740,
        });
        errdefer app.view.deinit();

        var start_owned = try loc.OwnedLocation.fromLocal(home);
        const args = init.minimal.args.toSlice(init.arena.allocator()) catch &.{};
        if (args.len >= 2) {
            var parse_buf: [std.fs.max_path_bytes]u8 = undefined;
            if (loc.parseUserInput(args[1], start_owned.asLocation(), home, &parse_buf)) |parsed| {
                start_owned = parsed;
            } else |_| {}
        }
        const start_loc = start_owned.asLocation();

        try app.state.location.set(start_loc);
        app.state.history.push(gpa, start_loc) catch {};
        _ = app.state.tabs.open(gpa, start_loc, true) catch {};
        app.updateWatcher();
        app.requestScan();
        app.vol_worker.requestRefresh();
        return app;
    }

    fn destroy(self: *App) void {
        self.manager.deinit();
        if (self.subscriber) |sub| sub.destroy();
        if (self.watcher) |w| w.destroy();
        self.fonts.destroy();
        self.icon_service.destroy();
        self.vol_worker.destroy();
        self.worker.destroy();
        self.state.deinit();
        self.app_catalog.deinit();
        if (self.xdg_data_home) |p| self.gpa.free(p);
        if (self.xdg_data_dirs) |p| self.gpa.free(p);
        if (self.locale) |p| self.gpa.free(p);
        if (self.config_dir) |p| self.gpa.free(p);
        if (self.appearance_path) |p| self.gpa.free(p);
        self.gpa.destroy(self);
    }

    fn loop(self: *App) !void {
        while (!self.quit and self.view.isOpen()) {
            const busy = self.icon_service.busy() or self.fonts.busy() or self.state.loading or self.worker.busy();
            const base_timeout: i32 = if (busy) 16 else if (self.watcher_dirty_since != null) 40 else 120;
            const timeout = @min(base_timeout, self.view.nextRenderTimeoutMs());
            try self.manager.dispatchWithTimeout(timeout);
            if (!self.view.isOpen()) break;

            if (self.subscriber) |sub| {
                if (sub.takeChanged()) {
                    if (self.appearance.load(self.gpa, self.io, self.appearance_path.?, .reload)) |_| {
                        self.view.requestRedraw();
                    } else |err| std.log.warn("Could not reload appearance: {s}", .{@errorName(err)});
                }
            }

            if (self.watcher) |w| {
                if (w.takeDirty() and !self.state.isTrash()) {
                    const now = self.nowMs();
                    if (self.watcher_dirty_since == null) self.watcher_dirty_since = now;
                }
            }
            if (self.watcher_dirty_since) |since| {
                const now = self.nowMs();
                if (now >= since + 120) {
                    self.watcher_dirty_since = null;
                    if (!self.state.isTrash()) {
                        self.requestScan();
                        if (now >= self.last_volume_refresh_ms + 3000) {
                            self.last_volume_refresh_ms = now;
                            self.vol_worker.requestRefresh();
                        }
                        self.view.requestRedraw();
                    }
                }
            }

            if (self.fonts.poll()) self.view.requestRedraw();
            if (self.pumpWorker()) self.view.requestRedraw();
            if (self.pumpVolumes()) self.view.requestRedraw();

            if (self.view.renderReady()) try self.renderFrame();
        }
    }

    fn renderFrame(self: *App) !void {
        const now = self.nowMs();
        const icons_changed = self.icon_service.poll(now);

        try self.view.begin();
        Theme.setAppearance(self.appearance.theme);
        Theme.install(self.appearance.metrics.themeConfig(), !self.appearance.metrics.animation_enabled);
        self.fonts.applyTheme();

        if (self.state.dialog.kind == .open_with and !self.apps_loaded) {
            self.app_catalog.scanSystem(self.io, self.state.home.slice(), self.xdg_data_home, self.xdg_data_dirs, self.locale orelse "");
            self.apps_loaded = true;
        }

        const action = ui_root.render(&self.state, .{
            .icons = self.icon_service,
            .listing_scroll = &self.listing_scroll,
            .scale = iconScale(self.view.scale()),
            .now_ms = now,
            .font_message = self.fonts.status(),
            .op_progress = self.worker.progress(),
            .apps = self.app_catalog.items.items,
        });
        try self.view.end();

        if (icons_changed) self.view.requestRedraw();
        if (action) |act| {
            self.apply(act);
            self.view.requestRedraw();
        }
    }

    fn pumpWorker(self: *App) bool {
        var changed = false;
        while (self.worker.takeCompletion()) |comp_val| {
            var comp = comp_val;
            defer comp.deinit(self.gpa);
            changed = true;
            self.handleCompletion(&comp);
        }
        return changed;
    }

    fn pumpVolumes(self: *App) bool {
        if (self.vol_worker.takeResult()) |vols| {
            defer mounts.freeVolumes(self.gpa, vols);
            self.state.volumes.replaceFrom(vols) catch {};
            return true;
        }
        return false;
    }

    fn handleCompletion(self: *App, comp: *worker_mod.Completion) void {
        if (comp.error_code) |err| {
            self.state.loading = false;
            self.notifyError(err);
            return;
        }

        switch (comp.kind) {
            .scan => {
                if (comp.generation != self.listing_generation) return;
                if (comp.payload == .listing) {
                    self.state.applyListing(&comp.payload.listing);
                    self.warmIcons();
                }
            },
            .list_trash => {
                if (comp.payload == .trash_listing) {
                    self.state.trash_count = comp.payload.trash_listing.entries.len;
                    if (self.state.isTrash() and comp.generation == self.listing_generation) {
                        self.state.applyTrashListing(&comp.payload.trash_listing);
                        self.warmIcons();
                    }
                }
            },
            .stat => {
                if (comp.payload == .properties) {
                    const res = comp.payload.properties;
                    const props = res.properties;
                    const name = std.fs.path.basename(props.entry.path.slice());
                    self.state.applyProperties(props, res.device, name);
                    if (props.entry.kind == .directory) {
                        self.worker.submitBrowse(.{
                            .id = self.nextId(),
                            .generation = self.listing_generation,
                            .task = .{ .dir_stats = props.entry.path },
                        });
                    }
                }
            },
            .dir_stats => {
                if (comp.payload == .dir_stats) {
                    const ds = comp.payload.dir_stats;
                    self.state.applyDirStats(ds.path.slice(), ds.total_bytes, ds.file_count, ds.dir_count, ds.truncated);
                }
            },
            .create_directory, .create_file, .rename => {
                self.requestScan();
            },
            .copy_batch, .move_batch, .duplicate_batch => {
                if (comp.payload == .batch_report) {
                    const rep = comp.payload.batch_report;
                    if (comp.kind == .move_batch and rep.failed == 0) {
                        if (comp.clipboard_revision) |rev| {
                            if (rev == self.state.clipboard.revision) self.state.clipboard.clear();
                        }
                    }
                    const verb: []const u8 = switch (comp.kind) {
                        .duplicate_batch => "已创建副本",
                        .move_batch => "已移动",
                        else => "已复制",
                    };
                    self.notifyBatch(verb, rep.succeeded, rep.failed, rep.last_error);
                }
                self.requestScan();
                self.vol_worker.requestRefresh();
            },
            .trash_batch => {
                if (comp.payload == .batch_report) {
                    const rep = comp.payload.batch_report;
                    self.notifyBatch("已移到回收站", rep.succeeded, rep.failed, rep.last_error);
                }
                self.requestScan();
                self.requestTrashCount();
            },
            .restore_batch, .restore_all_trash => {
                if (comp.payload == .batch_report) {
                    const rep = comp.payload.batch_report;
                    self.notifyBatch("已还原", rep.succeeded, rep.failed, rep.last_error);
                }
                self.requestScan();
                self.requestTrashCount();
            },
            .delete_trash_batch, .delete_permanent_batch => {
                if (comp.payload == .batch_report) {
                    const rep = comp.payload.batch_report;
                    self.notifyBatch("已彻底删除", rep.succeeded, rep.failed, rep.last_error);
                }
                self.requestScan();
                self.requestTrashCount();
                self.vol_worker.requestRefresh();
            },
            .empty_trash => {
                self.state.trash_count = 0;
                self.state.notify(self.nowMs(), "已清空回收站");
                if (self.state.isTrash()) self.requestScan();
            },
            .open, .open_with, .open_terminal, .run_in_terminal, .edit_as_text => {},
        }
    }

    fn apply(self: *App, act: layout.Action) void {
        switch (act) {
            .navigate => |path| self.navigateTo(loc.Location.local(path.slice()), true),
            .navigate_input => |raw| {
                var parse_buf: [std.fs.max_path_bytes]u8 = undefined;
                const parsed = loc.parseUserInput(raw, self.state.currentLocation(), self.state.home.slice(), &parse_buf) catch |err| {
                    self.notifyError(err);
                    return;
                };
                self.state.address_edit.cancel();
                self.navigateTo(parsed.asLocation(), true);
            },
            .open => |idx| self.openEntry(idx),
            .open_with => |ow| {
                self.submitOpOrNotify(.{ .id = self.nextId(), .task = .{ .open_with = ow } });
            },
            .open_trash => self.navigateTo(loc.Location.trash(), true),
            .back => {
                if (self.state.history.back()) |prev| self.navigateTo(prev, false);
            },
            .forward => {
                if (self.state.history.forward()) |next| self.navigateTo(next, false);
            },
            .up => {
                if (self.state.isTrash()) return;
                const parent = std.fs.path.dirname(self.state.location.path.slice()) orelse "/";
                self.navigateTo(loc.Location.local(parent), true);
            },
            .refresh => {
                self.requestScan();
                self.vol_worker.requestRefresh();
            },
            .set_view_mode => |mode| {
                self.state.view_mode = mode;
                self.listing_scroll.viewport.y = 0;
                self.persistPreferences();
                self.warmIcons();
            },
            .set_sort => |sort| {
                self.state.sort = sort;
                self.state.reconcileVisibility();
                self.persistPreferences();
            },
            .toggle_descending => {
                self.state.descending = !self.state.descending;
                self.state.reconcileVisibility();
                self.persistPreferences();
            },
            .toggle_hidden => {
                self.state.show_hidden = !self.state.show_hidden;
                self.state.reconcileVisibility();
                self.persistPreferences();
            },
            .create_directory => |req| {
                self.submitOpOrNotify(.{ .id = self.nextId(), .task = .{ .create_directory = req } });
            },
            .create_file => |req| {
                self.submitOpOrNotify(.{ .id = self.nextId(), .task = .{ .create_file = req } });
            },
            .rename => |req| {
                self.submitOpOrNotify(.{ .id = self.nextId(), .task = .{ .rename = req } });
            },
            .trash_selected => self.enqueueSelectedPaths(.trash_batch),
            .delete_permanent_selected => self.enqueueSelectedPaths(.delete_permanent_batch),
            .duplicate_selected => self.enqueueSelectedPaths(.duplicate_batch),
            .restore_selected => self.enqueueSelectedTrashIds(.restore_batch),
            .delete_trash_selected => self.enqueueSelectedTrashIds(.delete_trash_batch),
            .restore_all_trash => {
                self.submitOpOrNotify(.{ .id = self.nextId(), .task = .{ .restore_all_trash = {} } });
            },
            .empty_trash => {
                self.submitOpOrNotify(.{ .id = self.nextId(), .task = .{ .empty_trash = {} } });
            },
            .copy_selected => {
                const count = self.state.stashSelection(false);
                if (count > 0) {
                    var buf: [48]u8 = undefined;
                    const msg = std.fmt.bufPrint(&buf, "已复制 {d} 个项目", .{count}) catch "";
                    self.state.notify(self.nowMs(), msg);
                } else if (self.state.selection.count() > 0) {
                    self.state.notify(self.nowMs(), "无法复制设备或特殊文件");
                }
            },
            .cut_selected => {
                if (self.state.isReadOnlyVirtualFs()) {
                    self.state.notify(self.nowMs(), "内核虚拟文件系统不支持剪切操作");
                    return;
                }
                const count = self.state.stashSelection(true);
                if (count > 0) {
                    var buf: [48]u8 = undefined;
                    const msg = std.fmt.bufPrint(&buf, "已剪切 {d} 个项目", .{count}) catch "";
                    self.state.notify(self.nowMs(), msg);
                } else if (self.state.selection.count() > 0) {
                    self.state.notify(self.nowMs(), "无法剪切设备或特殊文件");
                }
            },
            .paste => self.pasteClipboard(),
            .drop_to_folder => |dest| self.dropSelectionToFolder(dest, false),
            .drop_copy_to_folder => |dest| self.dropSelectionToFolder(dest, true),
            .drop_to_trash => self.enqueueSelectedPaths(.trash_batch),
            .add_bookmark => |path| {
                const label = std.fs.path.basename(path.slice());
                const final_label = if (label.len == 0) "/" else label;
                if (self.state.bookmarks.add(path.slice(), final_label, .folder)) |_| {
                    self.persistBookmarks();
                    self.state.notify(self.nowMs(), "已添加到收藏夹");
                } else |err| self.notifyError(err);
            },
            .rename_bookmark => |rb| {
                if (self.state.bookmarks.rename(rb.id, rb.label.slice())) |renamed| {
                    if (renamed) {
                        self.persistBookmarks();
                        self.state.notify(self.nowMs(), "已重命名收藏");
                    }
                } else |err| self.notifyError(err);
            },
            .remove_bookmark => |id| {
                if (self.state.bookmarks.remove(id)) {
                    self.persistBookmarks();
                    self.state.notify(self.nowMs(), "已从收藏夹移除");
                }
            },
            .move_bookmark => |mv| {
                if (self.state.bookmarks.move(mv.id, mv.to_index)) {
                    self.persistBookmarks();
                }
            },
            .properties => |idx| {
                if (idx < self.state.entries.items.items.len) {
                    const p = Files.Text.init(self.state.entries.items.items[idx].path) catch return;
                    self.worker.submitBrowse(.{
                        .id = self.nextId(),
                        .generation = self.listing_generation,
                        .task = .{ .stat = p },
                    });
                }
            },
            .open_terminal => {
                if (!self.state.isTrash()) {
                    self.submitOpOrNotify(.{ .id = self.nextId(), .task = .{ .open_terminal = self.state.location.path } });
                }
            },
            .run_in_terminal => |idx| {
                if (!self.state.isTrash() and idx < self.state.entries.items.items.len) {
                    const p = Files.Text.init(self.state.entries.items.items[idx].path) catch return;
                    self.submitOpOrNotify(.{ .id = self.nextId(), .task = .{ .run_in_terminal = p } });
                }
            },
            .edit_as_text => |idx| {
                if (!self.state.isTrash() and idx < self.state.entries.items.items.len) {
                    const p = Files.Text.init(self.state.entries.items.items[idx].path) catch return;
                    self.submitOpOrNotify(.{ .id = self.nextId(), .task = .{ .edit_as_text = p } });
                }
            },
            .jump_to_link_target => |idx| {
                if (!self.state.isTrash() and idx < self.state.entries.items.items.len) {
                    const item = self.state.entries.items.items[idx];
                    var tbuf: [std.fs.max_path_bytes]u8 = undefined;
                    if (device_mod.resolveSymlinkTargetPath(item.path, &tbuf)) |resolved| {
                        if (device_mod.isTargetDirectory(resolved)) {
                            self.navigateTo(loc.Location.local(resolved), true);
                        } else {
                            const parent = std.fs.path.dirname(resolved) orelse "/";
                            self.navigateTo(loc.Location.local(parent), true);
                        }
                    } else {
                        self.state.notify(self.nowMs(), "无法解析符号链接目标");
                    }
                }
            },
            .copy_path => |idx| {
                if (idx < self.state.entries.items.items.len) {
                    dvui.clipboardTextSet(self.state.entries.items.items[idx].path);
                    self.state.notify(self.nowMs(), "已复制路径");
                }
            },
            .new_tab => {
                self.state.tabs.syncActive(self.gpa, &self.state.location, &self.state.history);
                _ = self.state.tabs.open(self.gpa, self.state.currentLocation(), true) catch return;
                self.activateCurrentTab();
            },
            .open_in_new_tab => |path| {
                self.state.tabs.syncActive(self.gpa, &self.state.location, &self.state.history);
                _ = self.state.tabs.open(self.gpa, loc.Location.local(path.slice()), true) catch return;
                self.activateCurrentTab();
            },
            .switch_tab => |idx| {
                self.state.tabs.syncActive(self.gpa, &self.state.location, &self.state.history);
                if (self.state.tabs.switchTo(idx)) self.activateCurrentTab();
            },
            .close_tab => |idx| {
                self.state.tabs.syncActive(self.gpa, &self.state.location, &self.state.history);
                if (self.state.tabs.close(self.gpa, idx)) self.activateCurrentTab();
            },
            .cycle_tab => |delta| {
                self.state.tabs.syncActive(self.gpa, &self.state.location, &self.state.history);
                if (self.state.tabs.cycle(delta)) self.activateCurrentTab();
            },
            .cancel_op => {
                self.worker.cancelCurrentOp();
                self.state.notify(self.nowMs(), "正在取消操作...");
            },
        }
    }

    fn navigateTo(self: *App, target: loc.Location, push_history: bool) void {
        self.state.location.set(target) catch return;
        if (push_history) self.state.history.push(self.gpa, target) catch {};
        self.state.tabs.syncActive(self.gpa, &self.state.location, &self.state.history);
        self.state.selection.clear();
        self.state.menu.kind = .none;
        self.listing_scroll.viewport.y = 0;
        self.watcher_dirty_since = null;
        self.updateWatcher();
        self.requestScan();
    }

    fn activateCurrentTab(self: *App) void {
        const tab = self.state.tabs.activeTab() orelse return;
        self.state.location = tab.location;
        self.state.history.copyFrom(self.gpa, &tab.history) catch {};
        self.state.selection.clear();
        self.state.menu.kind = .none;
        self.listing_scroll.viewport.y = 0;
        self.watcher_dirty_since = null;
        self.updateWatcher();
        self.requestScan();
    }

    fn updateWatcher(self: *App) void {
        if (self.watcher) |w| {
            if (self.state.isTrash()) {
                w.watchPath(null);
            } else {
                w.watchPath(self.state.location.path.slice());
            }
        }
    }

    fn openEntry(self: *App, idx: usize) void {
        if (idx >= self.state.entries.items.items.len) return;
        const item = self.state.entries.items.items[idx];
        if (self.state.isTrash()) return;
        if (item.kind == .directory) {
            self.navigateTo(loc.Location.local(item.path), true);
        } else if (item.kind == .sym_link) {
            if (item.broken_link) {
                self.state.notify(self.nowMs(), "符号链接目标不存在");
                const p = Files.Text.init(item.path) catch return;
                self.worker.submitBrowse(.{
                    .id = self.nextId(),
                    .generation = self.listing_generation,
                    .task = .{ .stat = p },
                });
            } else if (item.link_target_is_dir) {
                self.navigateTo(loc.Location.local(item.path), true);
            } else {
                const p = Files.Text.init(item.path) catch return;
                self.submitOpOrNotify(.{ .id = self.nextId(), .task = .{ .open = p } });
            }
        } else if (device_mod.isSpecial(item.kind)) {
            if (item.kind == .block_device) {
                if (self.state.volumes.findByDevice(item.path)) |vol| {
                    self.navigateTo(loc.Location.local(vol.mount_point), true);
                    return;
                }
            }
            const p = Files.Text.init(item.path) catch return;
            self.worker.submitBrowse(.{
                .id = self.nextId(),
                .generation = self.listing_generation,
                .task = .{ .stat = p },
            });
        } else {
            const p = Files.Text.init(item.path) catch return;
            self.submitOpOrNotify(.{ .id = self.nextId(), .task = .{ .open = p } });
        }
    }

    fn pasteClipboard(self: *App) void {
        if (self.state.isTrash() or self.state.clipboard.paths.items.len == 0) return;
        if (self.state.isReadOnlyVirtualFs()) {
            self.state.notify(self.nowMs(), "内核虚拟文件系统不支持粘贴操作");
            return;
        }
        const sources = self.gpa.dupe(Files.Text, self.state.clipboard.paths.items) catch return;
        const transfer: worker_mod.BatchTransfer = .{
            .sources = sources,
            .dest_dir = self.state.location.path,
            .cut = self.state.clipboard.cut,
        };
        const task: worker_mod.Task = if (self.state.clipboard.cut)
            .{ .move_batch = transfer }
        else
            .{ .copy_batch = transfer };
        self.submitOpOrNotify(.{
            .id = self.nextId(),
            .clipboard_revision = self.state.clipboard.revision,
            .task = task,
        });
    }

    fn dropSelectionToFolder(self: *App, dest: Files.Text, is_copy: bool) void {
        if (self.state.isReadOnlyVirtualFs() or device_mod.detectVirtualFs(dest.slice()).isReadOnlyKernelFs()) {
            self.state.notify(self.nowMs(), "内核虚拟文件系统不支持此修改操作");
            return;
        }
        const indices = self.state.selection.ordered(self.gpa, self.state.entries.visible.items) catch return;
        defer self.gpa.free(indices);
        if (indices.len == 0) return;

        var list: std.ArrayList(Files.Text) = .empty;
        for (indices) |idx| {
            const entry = self.state.entries.items.items[idx];
            if (device_mod.isSpecial(entry.kind)) continue;
            const path = entry.path;
            if (std.mem.eql(u8, path, dest.slice())) continue;
            const t = Files.Text.init(path) catch continue;
            list.append(self.gpa, t) catch break;
        }
        const sources = list.toOwnedSlice(self.gpa) catch return;
        if (sources.len == 0) {
            self.gpa.free(sources);
            return;
        }
        const transfer: worker_mod.BatchTransfer = .{
            .sources = sources,
            .dest_dir = dest,
            .cut = !is_copy,
        };
        const task: worker_mod.Task = if (is_copy) .{ .copy_batch = transfer } else .{ .move_batch = transfer };
        self.submitOpOrNotify(.{ .id = self.nextId(), .task = task });
    }

    fn enqueueSelectedPaths(self: *App, comptime kind: enum { trash_batch, delete_permanent_batch, duplicate_batch }) void {
        if (self.state.isReadOnlyVirtualFs()) {
            self.state.notify(self.nowMs(), "内核虚拟文件系统不支持此修改操作");
            return;
        }
        const indices = self.state.selection.ordered(self.gpa, self.state.entries.visible.items) catch return;
        defer self.gpa.free(indices);
        if (indices.len == 0) return;

        var list: std.ArrayList(Files.Text) = .empty;
        for (indices) |idx| {
            const entry = self.state.entries.items.items[idx];
            if (device_mod.isSpecial(entry.kind)) continue;
            const t = Files.Text.init(entry.path) catch continue;
            list.append(self.gpa, t) catch break;
        }
        const paths = list.toOwnedSlice(self.gpa) catch return;
        if (paths.len == 0) {
            self.gpa.free(paths);
            self.state.notify(self.nowMs(), "不支持对设备或特殊文件执行此操作");
            return;
        }
        const task: worker_mod.Task = switch (kind) {
            .trash_batch => .{ .trash_batch = .{ .paths = paths } },
            .delete_permanent_batch => .{ .delete_permanent_batch = .{ .paths = paths } },
            .duplicate_batch => .{ .duplicate_batch = .{ .paths = paths } },
        };
        self.submitOpOrNotify(.{ .id = self.nextId(), .task = task });
    }

    fn enqueueSelectedTrashIds(self: *App, comptime kind: enum { restore_batch, delete_trash_batch }) void {
        const indices = self.state.selection.ordered(self.gpa, self.state.entries.visible.items) catch return;
        defer self.gpa.free(indices);
        if (indices.len == 0) return;

        var list: std.ArrayList(Files.Text) = .empty;
        for (indices) |idx| {
            const t = Files.Text.init(self.state.entries.items.items[idx].trash_id) catch continue;
            list.append(self.gpa, t) catch break;
        }
        const ids = list.toOwnedSlice(self.gpa) catch return;
        if (ids.len == 0) {
            self.gpa.free(ids);
            return;
        }
        const task: worker_mod.Task = switch (kind) {
            .restore_batch => .{ .restore_batch = .{ .paths = ids } },
            .delete_trash_batch => .{ .delete_trash_batch = .{ .paths = ids } },
        };
        self.submitOpOrNotify(.{ .id = self.nextId(), .task = task });
    }

    fn requestScan(self: *App) void {
        self.listing_generation +%= 1;
        self.state.loading = true;
        if (self.state.isTrash()) {
            self.worker.submitBrowse(.{
                .id = self.nextId(),
                .generation = self.listing_generation,
                .task = .{ .list_trash = {} },
            });
        } else {
            self.worker.submitBrowse(.{
                .id = self.nextId(),
                .generation = self.listing_generation,
                .task = .{
                    .scan = .{
                        .path = self.state.location.path,
                        .sort = self.state.sort,
                        .descending = self.state.descending,
                        .show_hidden = true,
                    },
                },
            });
            if (self.state.trash_count == null) self.requestTrashCount();
        }
    }

    fn requestTrashCount(self: *App) void {
        self.worker.submitBrowse(.{
            .id = self.nextId(),
            .generation = self.listing_generation,
            .task = .{ .list_trash = {} },
        });
    }

    fn warmIcons(self: *App) void {
        const logical = layout.iconLogical(self.state.view_mode);
        const scale = iconScale(self.view.scale());
        const limit = @min(self.state.entries.visible.items.len, 64);
        for (self.state.entries.visible.items[0..limit]) |idx| {
            const entry = &self.state.entries.items.items[idx];
            if (device_mod.isSpecial(entry.kind)) continue;
            _ = self.icon_service.get(layout.iconKey(entry, logical, scale));
        }
    }

    fn persistBookmarks(self: *App) void {
        const dir = self.config_dir orelse return;
        self.state.bookmarks.saveToDir(self.io, dir) catch |err| {
            std.log.warn("Failed to save bookmarks: {s}", .{@errorName(err)});
        };
    }

    fn persistPreferences(self: *App) void {
        const dir = self.config_dir orelse return;
        const prefs: settings_mod.Preferences = .{
            .view_mode = self.state.view_mode,
            .sort = self.state.sort,
            .descending = self.state.descending,
            .show_hidden = self.state.show_hidden,
        };
        prefs.saveToDir(self.gpa, self.io, dir) catch |err| {
            std.log.warn("Failed to save preferences: {s}", .{@errorName(err)});
        };
    }

    fn submitOpOrNotify(self: *App, job: worker_mod.Job) void {
        self.worker.submitOp(job) catch |err| self.notifyError(err);
    }

    fn notifyBatch(self: *App, verb: []const u8, succeeded: usize, failed: usize, last_error: ?anyerror) void {
        var buf: [160]u8 = undefined;
        const msg = if (failed == 0)
            std.fmt.bufPrint(&buf, "{s} {d} 项", .{ verb, succeeded }) catch ""
        else if (last_error) |err|
            std.fmt.bufPrint(&buf, "{s} {d} 项，失败 {d} 项 ({s})", .{ verb, succeeded, failed, @errorName(err) }) catch ""
        else
            std.fmt.bufPrint(&buf, "{s} {d} 项，失败 {d} 项", .{ verb, succeeded, failed }) catch "";
        self.state.notify(self.nowMs(), msg);
    }

    fn notifyError(self: *App, err: anyerror) void {
        var buf: [96]u8 = undefined;
        const msg = std.fmt.bufPrint(&buf, "操作失败: {s}", .{@errorName(err)}) catch "操作失败";
        self.state.notify(self.nowMs(), msg);
    }

    fn nextId(self: *App) u64 {
        const id = self.next_id;
        self.next_id +%= 1;
        return id;
    }

    fn nowMs(self: *App) u64 {
        const ns = std.Io.Clock.awake.now(self.io).nanoseconds;
        return @intCast(@max(0, @divTrunc(ns, std.time.ns_per_ms)));
    }
};

fn iconScale(scale: f32) u32 {
    return @intFromFloat(@ceil(std.math.clamp(scale, 1.0, 8.0)));
}

fn wakeFromBg(ctx: ?*anyopaque) void {
    const ptr = ctx orelse return;
    const waker: *const views.Waker = @ptrCast(@alignCast(ptr));
    waker.wake();
}

fn wakeAppearance(ctx: *anyopaque) void {
    const waker: *const views.Waker = @ptrCast(@alignCast(ctx));
    waker.wake();
}
