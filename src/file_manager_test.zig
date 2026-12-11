//! Comprehensive test suite for file-manager model, fs, watcher, worker, and headless DVUI UI.
const std = @import("std");
const dvui = @import("dvui");
const Files = @import("file_operations");
const icons = @import("system_icons");
const Theme = @import("nalume_ui").theme;

const loc = @import("file_manager/model/location.zig");
const entry_mod = @import("file_manager/model/entry.zig");
const sel_mod = @import("file_manager/model/selection.zig");
const bm_mod = @import("file_manager/model/bookmarks.zig");
const vol_mod = @import("file_manager/model/volumes.zig");
const settings_mod = @import("file_manager/model/settings.zig");
const tabs_mod = @import("file_manager/model/tabs.zig");
const browser = @import("file_manager/model/state.zig");
const mounts = @import("file_manager/fs/mounts.zig");
const apps_mod = @import("file_manager/fs/apps.zig");
const device_mod = @import("file_manager/fs/device.zig");
const provider = @import("file_manager/fs/provider.zig");
const worker_mod = @import("file_manager/fs/worker.zig");
const vol_worker_mod = @import("file_manager/fs/volume_worker.zig");
const watcher_mod = @import("file_manager/fs/watcher.zig");
const layout = @import("file_manager/ui/layout.zig");
const breadcrumb = @import("file_manager/ui/breadcrumb.zig");
const listing_ui = @import("file_manager/ui/listing.zig");
const ui_root = @import("file_manager/ui/root.zig");

test {
    _ = loc;
    _ = entry_mod;
    _ = sel_mod;
    _ = bm_mod;
    _ = vol_mod;
    _ = settings_mod;
    _ = tabs_mod;
    _ = mounts;
    _ = apps_mod;
    _ = device_mod;
    _ = provider;
    _ = worker_mod;
    _ = vol_worker_mod;
    _ = watcher_mod;
    _ = layout;
    _ = breadcrumb;
    _ = listing_ui;
}

const UiHarness = struct {
    var state: browser.State = undefined;
    var icon_service: *icons.Service = undefined;
    var last_action: ?layout.Action = null;
    var op_progress: worker_mod.OpProgress = .{};
    var listing_scroll: dvui.ScrollInfo = .{ .vertical = .auto, .horizontal = .none };

    fn frame() !dvui.App.Result {
        Theme.install(.{}, true);
        if (ui_root.render(&state, .{
            .icons = icon_service,
            .scale = 1,
            .now_ms = 1000,
            .op_progress = op_progress,
            .listing_scroll = &listing_scroll,
        })) |act| {
            last_action = act;
        }
        return .ok;
    }
};

fn populateSampleState(gpa: std.mem.Allocator) !void {
    UiHarness.state = browser.State.init(gpa);
    UiHarness.last_action = null;
    UiHarness.op_progress = .{};
    UiHarness.listing_scroll = .{ .vertical = .auto, .horizontal = .none };
    try UiHarness.state.home.set("/home/user");
    try UiHarness.state.location.set(loc.Location.local("/home/user/Documents"));
    try UiHarness.state.history.push(std.testing.allocator, loc.Location.local("/home/user/Documents"));

    _ = try UiHarness.state.bookmarks.add("/home/user", "主目录", .home);
    _ = try UiHarness.state.bookmarks.add("/home/user/Documents", "文档", .documents);
    _ = try UiHarness.state.bookmarks.add("/home/user/Downloads", "下载", .downloads);

    const e1 = try Files.Text.init("/home/user/Documents/notes.txt");
    const e2 = try Files.Text.init("/home/user/Documents/Projects");
    var listing: Files.Listing = .{ .entries = try gpa.alloc(Files.Entry, 2) };
    defer listing.deinit(gpa);
    listing.entries[0] = .{
        .name = try Files.Text.init("notes.txt"),
        .path = e1,
        .kind = .file,
        .size = 1024,
        .modified = 1_700_000_000 * std.time.ns_per_s,
    };
    listing.entries[1] = .{
        .name = try Files.Text.init("Projects"),
        .path = e2,
        .kind = .directory,
        .size = 4096,
        .modified = 1_700_000_000 * std.time.ns_per_s,
    };
    UiHarness.state.applyListing(&listing);
}

test "headless UI renders sidebar, breadcrumb click, and right-click path editor" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    try populateSampleState(gpa);
    defer UiHarness.state.deinit();

    UiHarness.icon_service = try icons.Service.create(gpa, io, .{});
    defer UiHarness.icon_service.destroy();

    var window = try dvui.testing.init(.{ .window_size = .{ .w = 1024, .h = 720 } });
    defer window.deinit();

    try dvui.testing.settle(UiHarness.frame);

    _ = try dvui.testing.tagGet("fm-favorites-dropzone");
    _ = try dvui.testing.tagGet("fm-trash-entry");

    _ = try dvui.testing.tagGet("fm-breadcrumb-bar");
    try dvui.testing.moveTo("fm-breadcrumb-bar");
    try dvui.testing.click(.right);
    _ = try dvui.testing.step(UiHarness.frame);

    try std.testing.expect(UiHarness.state.address_edit.active);
    _ = try dvui.testing.step(UiHarness.frame);
    _ = try dvui.testing.tagGet("fm-address-input");

    try dvui.testing.pressKey(.escape, .none);
    _ = try dvui.testing.step(UiHarness.frame);
    try std.testing.expect(!UiHarness.state.address_edit.active);
}

test "headless UI supports Ctrl+A, Ctrl+D duplicate, list view, and new folder dialog" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    try populateSampleState(gpa);
    defer UiHarness.state.deinit();

    UiHarness.icon_service = try icons.Service.create(gpa, io, .{});
    defer UiHarness.icon_service.destroy();

    var window = try dvui.testing.init(.{ .window_size = .{ .w = 1024, .h = 720 } });
    defer window.deinit();

    try dvui.testing.settle(UiHarness.frame);

    try dvui.testing.pressKey(.a, .lcontrol);
    _ = try dvui.testing.step(UiHarness.frame);
    try std.testing.expectEqual(@as(usize, 2), UiHarness.state.selection.count());

    try dvui.testing.pressKey(.d, .lcontrol);
    _ = try dvui.testing.step(UiHarness.frame);
    try std.testing.expect(UiHarness.last_action != null and UiHarness.last_action.? == .duplicate_selected);

    UiHarness.state.view_mode = .list;
    try dvui.testing.settle(UiHarness.frame);

    var ctrl_shift: dvui.enums.Mod = .lcontrol;
    ctrl_shift.combine(.lshift);
    try dvui.testing.pressKey(.n, ctrl_shift);
    _ = try dvui.testing.step(UiHarness.frame);
    try std.testing.expectEqual(browser.DialogKind.new_folder, UiHarness.state.dialog.kind);
    _ = try dvui.testing.step(UiHarness.frame);
    _ = try dvui.testing.tagGet("fm-modal-dialog");
}

test "headless UI exits address edit on outside click, opens context menu, and handles side buttons" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    try populateSampleState(gpa);
    defer UiHarness.state.deinit();

    try UiHarness.state.history.push(gpa, loc.Location.local("/home/user/Downloads"));
    UiHarness.state.view_mode = .list;

    UiHarness.icon_service = try icons.Service.create(gpa, io, .{});
    defer UiHarness.icon_service.destroy();

    var window = try dvui.testing.init(.{ .window_size = .{ .w = 1024, .h = 720 } });
    defer window.deinit();

    try dvui.testing.settle(UiHarness.frame);

    // 1. Address bar enters edit mode on right-click and exits immediately on clicking outside.
    try dvui.testing.moveTo("fm-breadcrumb-bar");
    try dvui.testing.click(.right);
    _ = try dvui.testing.step(UiHarness.frame);
    try std.testing.expect(UiHarness.state.address_edit.active);
    _ = try dvui.testing.step(UiHarness.frame);

    try dvui.testing.moveTo("fm-listing-pane");
    try dvui.testing.click(.left);
    _ = try dvui.testing.step(UiHarness.frame);
    try std.testing.expect(!UiHarness.state.address_edit.active);

    // 2. Right-clicking listing pane opens context menu and keeps it open across frames.
    try dvui.testing.moveTo("fm-listing-pane");
    try dvui.testing.click(.right);
    _ = try dvui.testing.step(UiHarness.frame);
    try std.testing.expect(UiHarness.state.menu.kind != .none);
    _ = try dvui.testing.step(UiHarness.frame);
    try std.testing.expect(UiHarness.state.menu.kind != .none);
    _ = try dvui.testing.tagGet("fm-context-menu");

    // Pressing Escape closes the context menu.
    try dvui.testing.pressKey(.escape, .none);
    _ = try dvui.testing.step(UiHarness.frame);
    try std.testing.expectEqual(browser.MenuKind.none, UiHarness.state.menu.kind);

    // 3. Mouse side button (.four) triggers back navigation.
    UiHarness.last_action = null;
    try dvui.testing.click(.four);
    _ = try dvui.testing.step(UiHarness.frame);
    try std.testing.expect(UiHarness.last_action != null and UiHarness.last_action.? == .back);

    // 4. Ctrl+1 / Ctrl+2 switch view mode and Escape clears selection.
    try dvui.testing.pressKey(.one, .lcontrol);
    _ = try dvui.testing.step(UiHarness.frame);
    try std.testing.expect(UiHarness.last_action != null and UiHarness.last_action.? == .set_view_mode);
    try std.testing.expectEqual(browser.ViewMode.grid, UiHarness.last_action.?.set_view_mode);

    UiHarness.state.selection.selectAll(UiHarness.state.entries.visible.items);
    try std.testing.expectEqual(@as(usize, 2), UiHarness.state.selection.count());
    try dvui.testing.pressKey(.escape, .none);
    _ = try dvui.testing.step(UiHarness.frame);
    try std.testing.expectEqual(@as(usize, 0), UiHarness.state.selection.count());

    // 5. Properties dialog shows a bottom "确定" button that closes the dialog.
    UiHarness.state.dialog.kind = .properties;
    UiHarness.state.dialog.properties.name = try Files.Text.init("notes.txt");
    UiHarness.state.dialog.properties.path = try Files.Text.init("/home/user/Documents/notes.txt");
    try dvui.testing.settle(UiHarness.frame);
    try dvui.testing.moveTo("fm-dialog-ok-btn");
    try dvui.testing.click(.left);
    _ = try dvui.testing.step(UiHarness.frame);
    try std.testing.expectEqual(browser.DialogKind.none, UiHarness.state.dialog.kind);

    // 6. Open With dialog renders search input and "作为命令启动" button without clipping.
    UiHarness.state.startOpenWithDialog(0);
    try dvui.testing.settle(UiHarness.frame);
    _ = try dvui.testing.tagGet("fm-open-with-input");
    _ = try dvui.testing.tagGet("fm-open-with-cmd-btn");
}

test "headless UI renders Trash banner and Trash list columns" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    try populateSampleState(gpa);
    defer UiHarness.state.deinit();

    try UiHarness.state.location.set(loc.Location.trash());
    UiHarness.state.view_mode = .list;

    var trash_listing: Files.TrashListing = .{ .entries = try gpa.alloc(Files.TrashEntry, 1) };
    defer trash_listing.deinit(gpa);
    trash_listing.entries[0] = .{
        .id = try Files.Text.init("old.txt"),
        .name = try Files.Text.init("old.txt"),
        .path = try Files.Text.init("/home/user/.local/share/Trash/files/old.txt"),
        .kind = .file,
        .size = 512,
        .modified = 1_700_000_000 * std.time.ns_per_s,
        .original_path = try Files.Text.init("/home/user/Documents/old.txt"),
        .deleted_at = try Files.Text.init("2026-12-09T23:00:00"),
    };
    UiHarness.state.applyTrashListing(&trash_listing);
    const trash_items = UiHarness.state.entries.items.items;
    try std.testing.expectEqual(@as(usize, 1), trash_items.len);
    try std.testing.expectEqualStrings("/home/user/.local/share/Trash/files/old.txt", trash_items[0].path);
    try std.testing.expectEqualStrings("/home/user/Documents/old.txt", trash_items[0].original_path);
    try std.testing.expectEqualStrings("2026-12-09T23:00:00", trash_items[0].deleted_at);

    UiHarness.icon_service = try icons.Service.create(gpa, io, .{});
    defer UiHarness.icon_service.destroy();

    var window = try dvui.testing.init(.{ .window_size = .{ .w = 1024, .h = 720 } });
    defer window.deinit();

    try dvui.testing.settle(UiHarness.frame);
    _ = try dvui.testing.tagGet("fm-trash-banner");
    _ = try dvui.testing.tagGet("fm-trash-restore-all");
    _ = try dvui.testing.tagGet("fm-trash-empty-btn");
}

test "headless UI renders multi-tab strip, op progress bar, type-ahead jump, and open-with dialog" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    try populateSampleState(gpa);
    defer UiHarness.state.deinit();

    _ = try UiHarness.state.tabs.open(std.testing.allocator, loc.Location.local("/home/user/Documents"), true);
    _ = try UiHarness.state.tabs.open(std.testing.allocator, loc.Location.local("/home/user/Downloads"), false);

    // Simulate active batch progress
    UiHarness.op_progress = .{ .active = true, .completed = 2, .total = 5 };
    const lbl = "正在复制";
    @memcpy(UiHarness.op_progress.label[0..lbl.len], lbl);
    UiHarness.op_progress.label_len = lbl.len;

    UiHarness.icon_service = try icons.Service.create(gpa, io, .{});
    defer UiHarness.icon_service.destroy();

    var window = try dvui.testing.init(.{ .window_size = .{ .w = 1024, .h = 720 } });
    defer window.deinit();

    try dvui.testing.settle(UiHarness.frame);
    _ = try dvui.testing.tagGet("fm-tab-strip");
    _ = try dvui.testing.tagGet("fm-op-progress-bar");

    // Type-ahead 'n' selects notes.txt
    try dvui.testing.writeText("n");
    _ = try dvui.testing.step(UiHarness.frame);
    try std.testing.expect(UiHarness.state.primaryEntry() != null);
    try std.testing.expectEqualStrings("notes.txt", UiHarness.state.primaryEntry().?.name);

    // Open With dialog renders cleanly
    UiHarness.state.startOpenWithDialog(0);
    _ = try dvui.testing.step(UiHarness.frame);
    _ = try dvui.testing.tagGet("fm-open-with-input");
}
