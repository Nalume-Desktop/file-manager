//! Pure browser state: no DVUI backend calls, no file I/O, no global variables.
const std = @import("std");
const Files = @import("file_operations");
const loc = @import("location.zig");
const entry_mod = @import("entry.zig");
const sel_mod = @import("selection.zig");
const bm_mod = @import("bookmarks.zig");
const vol_mod = @import("volumes.zig");
const tabs_mod = @import("tabs.zig");
const device_mod = @import("../fs/device.zig");

pub const Text = Files.Text;
pub const Sort = Files.Sort;
pub const Location = loc.Location;
pub const OwnedLocation = loc.OwnedLocation;
pub const Entry = entry_mod.Entry;
pub const EntryList = entry_mod.EntryList;
pub const Selection = sel_mod.Selection;
pub const Bookmark = bm_mod.Bookmark;
pub const BookmarkList = bm_mod.BookmarkList;
pub const Volume = vol_mod.Volume;
pub const VolumeList = vol_mod.VolumeList;
pub const History = tabs_mod.History;
pub const Tab = tabs_mod.Tab;
pub const TabList = tabs_mod.TabList;

pub const ViewMode = enum { grid, list };

pub const Clipboard = struct {
    paths: std.ArrayList(Text) = .empty,
    cut_hashes: std.AutoHashMapUnmanaged(u64, void) = .empty,
    cut: bool = false,
    revision: u64 = 0,

    pub fn deinit(self: *Clipboard, gpa: std.mem.Allocator) void {
        self.paths.deinit(gpa);
        self.cut_hashes.deinit(gpa);
    }

    pub fn clear(self: *Clipboard) void {
        self.paths.clearRetainingCapacity();
        self.cut_hashes.clearRetainingCapacity();
        self.cut = false;
    }

    pub fn containsCutPath(self: *const Clipboard, path: []const u8) bool {
        if (!self.cut or self.paths.items.len == 0) return false;
        if (!self.cut_hashes.contains(std.hash.Wyhash.hash(0, path))) return false;
        for (self.paths.items) |item| {
            if (std.mem.eql(u8, item.slice(), path)) return true;
        }
        return false;
    }
};

pub const MenuKind = enum {
    none,
    item,
    background,
    bookmark,
    trash_sidebar,
    sort,
    breadcrumb_overflow,
};

pub const MenuState = struct {
    kind: MenuKind = .none,
    at: [2]f32 = .{ 0, 0 },
    target_index: usize = 0,
    bookmark_id: u64 = 0,
    just_opened: bool = false,

    pub fn open(self: *MenuState, kind: MenuKind, at: [2]f32) void {
        self.kind = kind;
        self.at = at;
        self.just_opened = true;
    }

    pub fn close(self: *MenuState) void {
        self.kind = .none;
        self.just_opened = false;
    }
};

pub const DialogKind = enum {
    none,
    new_folder,
    new_file,
    rename,
    confirm_trash,
    confirm_delete,
    confirm_empty,
    properties,
    open_with,
    rename_bookmark,
};

pub const Properties = struct {
    name: Text = .{},
    path: Text = .{},
    kind: std.Io.File.Kind = .file,
    size: u64 = 0,
    modified: i96 = 0,
    permissions: u32 = 0,
    inode: u64 = 0,
    links: u64 = 0,
    dir_stats_loading: bool = false,
    dir_total_bytes: u64 = 0,
    dir_file_count: usize = 0,
    dir_dir_count: usize = 0,
    dir_truncated: bool = false,
    device_info: device_mod.DeviceInfo = .{},
};

pub const Dialog = struct {
    kind: DialogKind = .none,
    target_paths: std.ArrayList(Text) = .empty,
    target_ids: std.ArrayList(Text) = .empty,
    parent_path: Text = .{},
    single_path: Text = .{},
    bookmark_id: u64 = 0,
    buffer: [512]u8 = @splat(0),
    properties: Properties = .{},
    needs_focus: bool = false,
    open_with_selected: ?usize = null,
    open_with_last_click_idx: ?usize = null,
    open_with_last_click_ms: u64 = 0,

    pub fn deinit(self: *Dialog, gpa: std.mem.Allocator) void {
        self.target_paths.deinit(gpa);
        self.target_ids.deinit(gpa);
    }

    pub fn clearTargets(self: *Dialog) void {
        self.target_paths.clearRetainingCapacity();
        self.target_ids.clearRetainingCapacity();
        self.parent_path = .{};
        self.single_path = .{};
        self.bookmark_id = 0;
        @memset(&self.buffer, 0);
        self.needs_focus = false;
        self.open_with_selected = null;
        self.open_with_last_click_idx = null;
        self.open_with_last_click_ms = 0;
    }

    pub fn setPrefill(self: *Dialog, text: []const u8) void {
        @memset(&self.buffer, 0);
        const n = @min(text.len, self.buffer.len - 1);
        @memcpy(self.buffer[0..n], text[0..n]);
    }

    pub fn textSlice(self: *const Dialog) []const u8 {
        return std.mem.sliceTo(&self.buffer, 0);
    }
};

pub const AddressEdit = struct {
    active: bool = false,
    needs_focus: bool = false,
    move_cursor_to_end: bool = false,
    buffer: [4096]u8 = @splat(0),

    pub fn begin(self: *AddressEdit, current: Location) void {
        @memset(&self.buffer, 0);
        var tmp: [4096]u8 = undefined;
        const formatted = current.formatUri(&tmp) catch "";
        const n = @min(formatted.len, self.buffer.len - 1);
        @memcpy(self.buffer[0..n], formatted[0..n]);
        self.active = true;
        self.needs_focus = true;
        self.move_cursor_to_end = true;
    }

    pub fn cancel(self: *AddressEdit) void {
        self.active = false;
        self.needs_focus = false;
        self.move_cursor_to_end = false;
        @memset(&self.buffer, 0);
    }

    pub fn textSlice(self: *const AddressEdit) []const u8 {
        return std.mem.sliceTo(&self.buffer, 0);
    }
};

pub const DragKind = enum { none, pending_entries, entries, pending_bookmark, bookmark };

pub const DragState = struct {
    kind: DragKind = .none,
    bookmark_id: u64 = 0,
    bookmark_label: Text = .{},
    start_x: f32 = 0,
    start_y: f32 = 0,
    label: Text = .{},
    count: usize = 0,
    has_directory: bool = false,
    first_dir_path: Text = .{},
    copy_mode: bool = false,

    pub fn isActive(self: *const DragState) bool {
        return self.kind == .entries or self.kind == .bookmark;
    }

    pub fn clear(self: *DragState) void {
        self.* = .{};
    }
};

pub const MarqueeState = struct {
    active: bool = false,
    additive: bool = false,
    start_x: f32 = 0,
    start_y: f32 = 0,
    cur_x: f32 = 0,
    cur_y: f32 = 0,
    base_selected: std.ArrayList(usize) = .empty,

    pub fn deinit(self: *MarqueeState, gpa: std.mem.Allocator) void {
        self.base_selected.deinit(gpa);
    }

    pub fn clear(self: *MarqueeState) void {
        self.active = false;
        self.additive = false;
        self.start_x = 0;
        self.start_y = 0;
        self.cur_x = 0;
        self.cur_y = 0;
        self.base_selected.clearRetainingCapacity();
    }
};

pub const State = struct {
    gpa: std.mem.Allocator,
    home: Text = .{},
    config_dir: ?[]const u8 = null,
    location: OwnedLocation = .{},
    history: History = .{},
    tabs: TabList = .{},
    bookmarks: BookmarkList,
    volumes: VolumeList,
    entries: EntryList,
    selection: Selection,
    view_mode: ViewMode = .grid,
    sort: Sort = .name,
    descending: bool = false,
    show_hidden: bool = false,
    search_open: bool = false,
    search_needs_focus: bool = false,
    search_widget_id: ?u64 = null,
    search_buffer: [256]u8 = @splat(0),
    address_edit: AddressEdit = .{},
    clipboard: Clipboard = .{},
    clipboard_revision: u64 = 0,
    drag: DragState = .{},
    marquee: MarqueeState = .{},
    grid_columns: usize = 1,
    menu: MenuState = .{},
    dialog: Dialog = .{},
    toast: [192]u8 = @splat(0),
    toast_len: usize = 0,
    toast_until: u64 = 0,
    loading: bool = false,
    trash_count: ?usize = null,
    last_click_ms: u64 = 0,
    last_click_index: usize = 0,
    pending_single_select: ?usize = null,
    type_ahead_buf: [64]u8 = @splat(0),
    type_ahead_len: usize = 0,
    type_ahead_ms: u64 = 0,

    pub fn init(gpa: std.mem.Allocator) State {
        return .{
            .gpa = gpa,
            .bookmarks = BookmarkList.init(gpa),
            .volumes = VolumeList.init(gpa),
            .entries = EntryList.init(gpa),
            .selection = Selection.init(gpa),
        };
    }

    pub fn deinit(self: *State) void {
        self.history.deinit(self.gpa);
        self.tabs.deinit(self.gpa);
        self.bookmarks.deinit();
        self.volumes.deinit();
        self.entries.deinit();
        self.selection.deinit();
        self.clipboard.deinit(self.gpa);
        self.marquee.deinit(self.gpa);
        self.dialog.deinit(self.gpa);
    }

    pub fn currentLocation(self: *const State) Location {
        return self.location.asLocation();
    }

    pub fn isTrash(self: *const State) bool {
        return self.location.scheme == .trash;
    }

    pub fn virtualFs(self: *const State) device_mod.VirtualFsKind {
        if (self.isTrash()) return .none;
        return device_mod.detectVirtualFs(self.location.path.slice());
    }

    pub fn isReadOnlyVirtualFs(self: *const State) bool {
        return self.virtualFs().isReadOnlyKernelFs();
    }

    pub fn querySlice(self: *const State) []const u8 {
        return std.mem.sliceTo(&self.search_buffer, 0);
    }

    pub fn setQuery(self: *State, bytes: []const u8) void {
        @memset(&self.search_buffer, 0);
        const n = @min(bytes.len, self.search_buffer.len - 1);
        @memcpy(self.search_buffer[0..n], bytes[0..n]);
        self.reconcileVisibility();
    }

    pub fn reconcileVisibility(self: *State) void {
        self.entries.rebuildVisible(self.show_hidden, self.querySlice(), self.sort, self.descending);
        self.selection.prune(self.entries.visible.items);
        if (self.menu.kind == .item and !self.isIndexVisible(self.menu.target_index)) {
            self.menu.kind = .none;
        }
    }

    pub fn isIndexVisible(self: *const State, entry_index: usize) bool {
        return std.mem.indexOfScalar(usize, self.entries.visible.items, entry_index) != null;
    }

    pub fn visibleCount(self: *const State) usize {
        return self.entries.visible.items.len;
    }

    pub fn primaryEntry(self: *const State) ?*const Entry {
        const idx = self.selection.primary orelse return null;
        if (idx >= self.entries.items.items.len) return null;
        return &self.entries.items.items[idx];
    }

    pub fn notify(self: *State, now_ms: u64, message: []const u8) void {
        const n = @min(message.len, self.toast.len);
        @memcpy(self.toast[0..n], message[0..n]);
        self.toast_len = n;
        self.toast_until = now_ms + 4000;
    }

    pub fn toastText(self: *const State, now_ms: u64) []const u8 {
        if (self.toast_until <= now_ms) return "";
        return self.toast[0..self.toast_len];
    }

    pub fn stashSelection(self: *State, cut: bool) usize {
        if (self.isTrash()) return 0;
        const indices = self.selection.ordered(self.gpa, self.entries.visible.items) catch return 0;
        defer self.gpa.free(indices);
        if (indices.len == 0) return 0;

        var copyable: usize = 0;
        for (indices) |idx| {
            if (!device_mod.isSpecial(self.entries.items.items[idx].kind)) copyable += 1;
        }
        if (copyable == 0) return 0;

        self.clipboard.clear();
        self.clipboard_revision +%= 1;
        self.clipboard.cut = cut;
        self.clipboard.revision = self.clipboard_revision;
        for (indices) |idx| {
            const entry = self.entries.items.items[idx];
            if (device_mod.isSpecial(entry.kind)) continue;
            const raw = entry.path;
            const path = Text.init(raw) catch continue;
            self.clipboard.paths.append(self.gpa, path) catch break;
            if (cut) {
                self.clipboard.cut_hashes.put(self.gpa, std.hash.Wyhash.hash(0, raw), {}) catch {};
            }
        }
        return self.clipboard.paths.items.len;
    }

    pub fn startNewFolderDialog(self: *State) void {
        if (self.isTrash() or self.isReadOnlyVirtualFs()) return;
        self.dialog.clearTargets();
        self.dialog.kind = .new_folder;
        self.dialog.parent_path = self.location.path;
        self.dialog.needs_focus = true;
        self.menu.kind = .none;
    }

    pub fn startNewFileDialog(self: *State) void {
        if (self.isTrash() or self.isReadOnlyVirtualFs()) return;
        self.dialog.clearTargets();
        self.dialog.kind = .new_file;
        self.dialog.parent_path = self.location.path;
        self.dialog.needs_focus = true;
        self.menu.kind = .none;
    }

    pub fn startOpenWithDialog(self: *State, entry_index: usize) void {
        if (self.isTrash() or entry_index >= self.entries.items.items.len) return;
        const item = self.entries.items.items[entry_index];
        self.dialog.clearTargets();
        self.dialog.kind = .open_with;
        self.dialog.single_path = Text.init(item.path) catch return;
        self.dialog.needs_focus = true;
        self.menu.kind = .none;
    }

    pub fn startRenameBookmarkDialog(self: *State, bookmark_id: u64) void {
        const bm = self.bookmarks.findById(bookmark_id) orelse return;
        self.dialog.clearTargets();
        self.dialog.kind = .rename_bookmark;
        self.dialog.bookmark_id = bookmark_id;
        self.dialog.setPrefill(bm.label);
        self.dialog.needs_focus = true;
        self.menu.kind = .none;
    }

    pub fn pushTypeAhead(self: *State, now_ms: u64, text: []const u8) bool {
        if (text.len == 0) return false;
        if (now_ms < self.type_ahead_ms or now_ms - self.type_ahead_ms > 900) {
            self.type_ahead_len = 0;
        }
        self.type_ahead_ms = now_ms;
        const room = self.type_ahead_buf.len - self.type_ahead_len;
        const take = @min(text.len, room);
        @memcpy(self.type_ahead_buf[self.type_ahead_len .. self.type_ahead_len + take], text[0..take]);
        self.type_ahead_len += take;
        const prefix = self.type_ahead_buf[0..self.type_ahead_len];
        for (self.entries.visible.items) |idx| {
            const name = self.entries.items.items[idx].name;
            if (name.len >= prefix.len and std.ascii.eqlIgnoreCase(name[0..prefix.len], prefix)) {
                self.selection.selectSingle(idx);
                return true;
            }
        }
        return false;
    }

    pub fn startRenameDialog(self: *State, entry_index: usize) void {
        if (self.isTrash() or self.isReadOnlyVirtualFs() or entry_index >= self.entries.items.items.len) return;
        const item = self.entries.items.items[entry_index];
        self.dialog.clearTargets();
        self.dialog.kind = .rename;
        self.dialog.single_path = Text.init(item.path) catch return;
        self.dialog.setPrefill(item.name);
        self.dialog.needs_focus = true;
        self.menu.kind = .none;
    }

    pub fn startTrashDialog(self: *State) void {
        if (self.isTrash() or self.isReadOnlyVirtualFs()) return;
        const indices = self.selection.ordered(self.gpa, self.entries.visible.items) catch return;
        defer self.gpa.free(indices);
        if (indices.len == 0) return;

        self.dialog.clearTargets();
        for (indices) |idx| {
            const item = self.entries.items.items[idx];
            const path = Text.init(item.path) catch continue;
            self.dialog.target_paths.append(self.gpa, path) catch break;
        }
        if (self.dialog.target_paths.items.len == 0) return;
        if (indices.len == 1) {
            self.dialog.setPrefill(self.entries.items.items[indices[0]].name);
        } else {
            var buf: [64]u8 = undefined;
            const msg = std.fmt.bufPrint(&buf, "共 {d} 个项目", .{indices.len}) catch "";
            self.dialog.setPrefill(msg);
        }
        self.dialog.kind = .confirm_trash;
        self.menu.kind = .none;
    }

    pub fn startDeletePermanentDialog(self: *State) void {
        if (self.isReadOnlyVirtualFs()) return;
        const indices = self.selection.ordered(self.gpa, self.entries.visible.items) catch return;
        defer self.gpa.free(indices);
        if (indices.len == 0) return;

        self.dialog.clearTargets();
        for (indices) |idx| {
            const item = self.entries.items.items[idx];
            if (self.isTrash()) {
                const tid = Text.init(item.trash_id) catch continue;
                self.dialog.target_ids.append(self.gpa, tid) catch break;
            } else {
                const path = Text.init(item.path) catch continue;
                self.dialog.target_paths.append(self.gpa, path) catch break;
            }
        }
        if (indices.len == 1) {
            self.dialog.setPrefill(self.entries.items.items[indices[0]].name);
        } else {
            var buf: [64]u8 = undefined;
            const msg = std.fmt.bufPrint(&buf, "共 {d} 个项目", .{indices.len}) catch "";
            self.dialog.setPrefill(msg);
        }
        self.dialog.kind = .confirm_delete;
        self.menu.kind = .none;
    }

    pub fn startEmptyTrashDialog(self: *State) void {
        self.dialog.clearTargets();
        self.dialog.kind = .confirm_empty;
        self.menu.kind = .none;
    }

    pub fn closeDialog(self: *State) void {
        self.dialog.kind = .none;
        self.dialog.clearTargets();
    }

    pub fn applyListing(self: *State, listing: *const Files.Listing) void {
        if (self.menu.kind == .item or self.menu.kind == .background) self.menu.kind = .none;
        self.last_click_ms = 0;

        var keep_primary_path: ?Text = null;
        if (self.primaryEntry()) |item| {
            keep_primary_path = Text.init(item.path) catch null;
        }
        self.entries.loadListing(listing) catch {};
        self.reconcileVisibility();
        self.selection.clear();
        if (keep_primary_path) |path| {
            if (self.entries.findByPath(path.slice())) |idx| {
                if (self.isIndexVisible(idx)) self.selection.selectSingle(idx);
            }
        }
        self.loading = false;
    }

    pub fn applyTrashListing(self: *State, listing: *const Files.TrashListing) void {
        if (self.menu.kind == .item or self.menu.kind == .background) self.menu.kind = .none;
        self.last_click_ms = 0;

        var keep_id: ?Text = null;
        if (self.primaryEntry()) |item| {
            keep_id = Text.init(item.trash_id) catch null;
        }
        self.entries.loadTrashListing(listing) catch {};
        self.trash_count = self.entries.items.items.len;
        self.reconcileVisibility();
        self.selection.clear();
        if (keep_id) |tid| {
            if (self.entries.findByTrashId(tid.slice())) |idx| {
                if (self.isIndexVisible(idx)) self.selection.selectSingle(idx);
            }
        }
        self.loading = false;
    }

    pub fn applyProperties(self: *State, properties: Files.Properties, device_info: device_mod.DeviceInfo, display_name: []const u8) void {
        self.dialog.clearTargets();
        self.dialog.kind = .properties;
        self.dialog.properties = .{
            .name = Text.init(display_name) catch .{},
            .path = properties.entry.path,
            .kind = properties.entry.kind,
            .size = properties.entry.size,
            .modified = properties.entry.modified,
            .permissions = properties.permissions,
            .inode = @intCast(properties.inode),
            .links = @intCast(properties.link_count),
            .dir_stats_loading = properties.entry.kind == .directory,
            .device_info = device_info,
        };
    }

    pub fn applyDirStats(self: *State, path: []const u8, total_bytes: u64, file_count: usize, dir_count: usize, truncated: bool) void {
        if (self.dialog.kind != .properties) return;
        if (!std.mem.eql(u8, self.dialog.properties.path.slice(), path)) return;
        self.dialog.properties.dir_stats_loading = false;
        self.dialog.properties.dir_total_bytes = total_bytes;
        self.dialog.properties.dir_file_count = file_count;
        self.dialog.properties.dir_dir_count = dir_count;
        self.dialog.properties.dir_truncated = truncated;
    }

    pub fn hasEntryNamed(self: *const State, name: []const u8) bool {
        for (self.entries.items.items) |item| {
            if (std.mem.eql(u8, item.name, name)) return true;
        }
        return false;
    }

    pub fn kindLabel(kind: std.Io.File.Kind) []const u8 {
        return switch (kind) {
            .directory => "文件夹",
            .sym_link => "符号链接",
            .block_device => "块设备",
            .character_device => "字符设备",
            .named_pipe => "管道",
            .unix_domain_socket => "套接字",
            else => "文件",
        };
    }
};
