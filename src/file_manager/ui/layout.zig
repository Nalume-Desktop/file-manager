//! Shared UI layout metrics, action definitions, column alignment, and formatting helpers.
const std = @import("std");
const dvui = @import("dvui");
const Files = @import("file_operations");
const icons = @import("system_icons");
const Theme = @import("nalume_ui").theme;
const browser = @import("../model/state.zig");
const worker_mod = @import("../fs/worker.zig");
const apps_mod = @import("../fs/apps.zig");

pub const Action = union(enum) {
    navigate: Files.Text,
    navigate_input: []const u8,
    open: usize,
    open_with: Files.OpenWith,
    open_trash,
    back,
    forward,
    up,
    refresh,
    set_sort: Files.Sort,
    toggle_descending,
    toggle_hidden,
    set_view_mode: browser.ViewMode,
    create_directory: Files.CreateDirectory,
    create_file: Files.CreateDirectory,
    rename: Files.Rename,
    trash_selected,
    delete_permanent_selected,
    restore_selected,
    delete_trash_selected,
    empty_trash,
    restore_all_trash,
    duplicate_selected,
    copy_selected,
    cut_selected,
    paste,
    drop_to_folder: Files.Text,
    drop_copy_to_folder: Files.Text,
    drop_to_trash,
    add_bookmark: Files.Text,
    remove_bookmark: u64,
    rename_bookmark: struct { id: u64, label: Files.Text },
    move_bookmark: struct { id: u64, to_index: usize },
    properties: usize,
    open_terminal,
    run_in_terminal: usize,
    edit_as_text: usize,
    jump_to_link_target: usize,
    copy_path: usize,
    new_tab,
    open_in_new_tab: Files.Text,
    switch_tab: usize,
    close_tab: usize,
    cycle_tab: isize,
    cancel_op,
};

pub const Frame = struct {
    icons: *icons.Service,
    listing_scroll: *dvui.ScrollInfo,
    scale: u32,
    now_ms: u64,
    font_message: ?[]const u8 = null,
    op_progress: worker_mod.OpProgress = .{},
    apps: []const apps_mod.AppInfo = &.{},
};

pub const Metrics = struct {
    pub const window_padding: f32 = 16;
    pub const card_gap: f32 = 12;
    pub const sidebar_width: f32 = 228;
    pub const sidebar_padding: f32 = 10;
    pub const content_padding: f32 = 14;
    pub const content_gap: f32 = 8;
    pub const toolbar_height: f32 = 32;
    pub const control_height: f32 = 32;
    pub const stats_height: f32 = 26;
    pub const status_height: f32 = 26;
    pub const tile_width: f32 = 116;
    pub const tile_height: f32 = 104;
    pub const tile_gap: f32 = 10;
    pub const grid_icon_size: f32 = 48;
    pub const list_icon_size: f32 = 18;
    pub const list_row_height: f32 = 36;
};

pub const ColumnLayout = struct {
    pub const gap: f32 = 8;
    pub const row_pad_x: f32 = 10;
    pub const icon_w: f32 = 24;
    pub const size_w: f32 = 84;
    pub const time_w: f32 = 138;
    pub const kind_w: f32 = 78;

    name_w: f32,

    pub fn compute(available_width: f32) ColumnLayout {
        const fixed = row_pad_x * 2 + icon_w + size_w + time_w + kind_w + gap * 4;
        return .{
            .name_w = @max(140.0, available_width - fixed),
        };
    }
};

pub const TrashColumnLayout = struct {
    pub const gap: f32 = 8;
    pub const row_pad_x: f32 = 10;
    pub const icon_w: f32 = 24;
    pub const deleted_w: f32 = 152;
    pub const size_w: f32 = 84;

    name_w: f32,
    origin_w: f32,

    pub fn compute(available_width: f32) TrashColumnLayout {
        const fixed = row_pad_x * 2 + icon_w + deleted_w + size_w + gap * 4;
        const flex = @max(240.0, available_width - fixed);
        return .{
            .name_w = @max(120.0, flex * 0.44),
            .origin_w = @max(120.0, flex * 0.56),
        };
    }
};

pub fn iconKey(item: *const browser.Entry, logical: u32, scale: u32) icons.Key {
    if (item.icon.len > 0 or item.launcher) {
        return .{
            .path = icons.Text.init(item.path) catch .{},
            .desktop_icon = icons.Text.init(item.icon) catch .{},
            .desktop_launcher = item.launcher,
            .kind = item.kind,
            .logical_size = logical,
            .scale = scale,
        };
    }
    if (item.kind == .sym_link) {
        return .{
            .path = icons.Text.init(item.path) catch .{},
            .kind = .sym_link,
            .logical_size = logical,
            .scale = scale,
        };
    }
    if (item.kind == .directory) {
        return .{
            .path = icons.Text.init("/_dir") catch .{},
            .kind = .directory,
            .logical_size = logical,
            .scale = scale,
        };
    }

    var buf: [64]u8 = undefined;
    const prefix = "/_file";
    @memcpy(buf[0..prefix.len], prefix);
    var len: usize = prefix.len;

    const ext = effectiveExtension(item.name);
    if (ext.len > 0 and len + ext.len <= buf.len) {
        for (ext) |ch| {
            buf[len] = std.ascii.toLower(ch);
            len += 1;
        }
    }
    return .{
        .path = icons.Text.init(buf[0..len]) catch .{},
        .kind = item.kind,
        .logical_size = logical,
        .scale = scale,
    };
}

fn effectiveExtension(name: []const u8) []const u8 {
    const ext = std.fs.path.extension(name);
    if (ext.len == 0) return "";
    const stem = name[0 .. name.len - ext.len];
    if (std.ascii.endsWithIgnoreCase(stem, ".tar")) {
        return name[stem.len - 4 ..];
    }
    return ext;
}

pub fn iconLogical(view: browser.ViewMode) u32 {
    return switch (view) {
        .grid => @intFromFloat(Metrics.grid_icon_size),
        .list => @intFromFloat(Metrics.list_icon_size),
    };
}

pub fn formatSize(size: u64, buffer: []u8) []const u8 {
    if (size < 1024) return std.fmt.bufPrint(buffer, "{d} B", .{size}) catch "";
    const kb = @as(f64, @floatFromInt(size)) / 1024.0;
    if (kb < 1024) return std.fmt.bufPrint(buffer, "{d:.1} KB", .{kb}) catch "";
    const mb = kb / 1024.0;
    if (mb < 1024) return std.fmt.bufPrint(buffer, "{d:.1} MB", .{mb}) catch "";
    const gb = mb / 1024.0;
    return std.fmt.bufPrint(buffer, "{d:.1} GB", .{gb}) catch "";
}

const tm_c = extern struct {
    tm_sec: c_int,
    tm_min: c_int,
    tm_hour: c_int,
    tm_mday: c_int,
    tm_mon: c_int,
    tm_year: c_int,
    tm_wday: c_int,
    tm_yday: c_int,
    tm_isdst: c_int,
    tm_gmtoff: c_long,
    tm_zone: ?[*:0]const u8,
};

extern "c" fn localtime_r(timep: *const i64, result: *tm_c) ?*tm_c;

pub fn formatModified(value: i96, buffer: []u8) []const u8 {
    if (value <= 0) return "—";
    const sec_i96 = @divFloor(value, std.time.ns_per_s);
    if (sec_i96 < 0 or sec_i96 > std.math.maxInt(i64)) return "—";
    const sec: i64 = @intCast(sec_i96);
    var tm: tm_c = undefined;
    if (localtime_r(&sec, &tm) == null) return "—";
    const year: u32 = @intCast(@max(0, tm.tm_year + 1900));
    const month: u32 = @intCast(@max(1, tm.tm_mon + 1));
    const day: u32 = @intCast(@max(1, tm.tm_mday));
    const hour: u32 = @intCast(@max(0, tm.tm_hour));
    const minute: u32 = @intCast(@max(0, tm.tm_min));
    return std.fmt.bufPrint(buffer, "{d:0>4}-{d:0>2}-{d:0>2} {d:0>2}:{d:0>2}", .{ year, month, day, hour, minute }) catch "";
}

pub fn formatPermissions(mode: u32, buffer: *[10]u8) []const u8 {
    const bits = [_]u32{ 0o400, 0o200, 0o100, 0o040, 0o020, 0o010, 0o004, 0o002, 0o001 };
    const chars = "rwxrwxrwx";
    for (bits, 0..) |bit, i| {
        buffer[i] = if ((mode & bit) != 0) chars[i] else '-';
    }
    if ((mode & 0o4000) != 0) {
        buffer[2] = if ((mode & 0o100) != 0) 's' else 'S';
    }
    if ((mode & 0o2000) != 0) {
        buffer[5] = if ((mode & 0o010) != 0) 's' else 'S';
    }
    if ((mode & 0o1000) != 0) {
        buffer[8] = if ((mode & 0o001) != 0) 't' else 'T';
    }
    buffer[9] = 0;
    return buffer[0..9];
}

pub fn renderDivider(src: std.builtin.SourceLocation, id: usize) void {
    var wrap = dvui.box(src, .{ .dir = .vertical }, .{
        .id_extra = id,
        .expand = .horizontal,
        .padding = .{ .y = 6, .h = 6 },
        .margin = .{},
        .role = .none,
    });
    defer wrap.deinit();
    var line = dvui.box(@src(), .{ .dir = .horizontal }, .{
        .id_extra = id,
        .expand = .horizontal,
        .min_size_content = .{ .h = 1 },
        .max_size_content = .height(1),
        .padding = .{},
        .margin = .{},
        .background = true,
        .color_fill = .{ .color = Theme.colors.divider },
        .role = .none,
    });
    line.deinit();
}

test "ColumnLayout computes positive name width and formatPermissions formats mode" {
    const col = ColumnLayout.compute(800);
    try std.testing.expect(col.name_w > 300);
    const narrow = ColumnLayout.compute(200);
    try std.testing.expectEqual(@as(f32, 140), narrow.name_w);

    var pbuf: [10]u8 = undefined;
    try std.testing.expectEqualStrings("rwxr-xr-x", formatPermissions(0o755, &pbuf));
    try std.testing.expectEqualStrings("rw-r--r--", formatPermissions(0o644, &pbuf));
    try std.testing.expectEqualStrings("rwsr-xr-x", formatPermissions(0o4755, &pbuf));
    try std.testing.expectEqualStrings("rwSr--r--", formatPermissions(0o4644, &pbuf));
    try std.testing.expectEqualStrings("rwxr-sr-x", formatPermissions(0o2755, &pbuf));
    try std.testing.expectEqualStrings("rwxrwxrwt", formatPermissions(0o1777, &pbuf));
    try std.testing.expectEqualStrings("rw-rw-rwT", formatPermissions(0o1666, &pbuf));
}

test "iconKey canonicalizes directories and regular files by extension" {
    const dir_a: browser.Entry = .{ .name = "Alpha", .path = "/tmp/Alpha", .kind = .directory, .modified = 10 };
    const dir_b: browser.Entry = .{ .name = "Beta", .path = "/tmp/Beta", .kind = .directory, .modified = 20 };
    try std.testing.expectEqualStrings(iconKey(&dir_a, 48, 1).path.slice(), iconKey(&dir_b, 48, 1).path.slice());

    const png_a: browser.Entry = .{ .name = "photo.PNG", .path = "/tmp/photo.PNG", .kind = .file, .size = 100 };
    const png_b: browser.Entry = .{ .name = "icon.png", .path = "/home/icon.png", .kind = .file, .size = 200 };
    try std.testing.expectEqualStrings("/_file.png", iconKey(&png_a, 48, 1).path.slice());
    try std.testing.expectEqualStrings(iconKey(&png_a, 48, 1).path.slice(), iconKey(&png_b, 48, 1).path.slice());

    const tgz: browser.Entry = .{ .name = "archive.tar.gz", .path = "/tmp/archive.tar.gz", .kind = .file };
    try std.testing.expectEqualStrings("/_file.tar.gz", iconKey(&tgz, 48, 1).path.slice());

    const link_a: browser.Entry = .{ .name = "l1", .path = "/tmp/l1", .kind = .sym_link };
    const link_b: browser.Entry = .{ .name = "l2", .path = "/tmp/l2", .kind = .sym_link };
    try std.testing.expect(!std.mem.eql(u8, iconKey(&link_a, 48, 1).path.slice(), iconKey(&link_b, 48, 1).path.slice()));
}
