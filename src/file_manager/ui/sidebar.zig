//! Left sidebar:
//! - Top: Favorites (drag-and-drop folders here to pin, reorder, or drop files to move/copy)
//! - Middle: Fixed Trash entry (click to browse, drop files/folders to move to Trash)
//! - Bottom: Disks / mounted volumes with capacity bars
const std = @import("std");
const dvui = @import("dvui");
const Files = @import("file_operations");
const Theme = @import("nalume_ui").theme;
const Components = @import("nalume_ui").components;
const browser = @import("../model/state.zig");
const bm_mod = @import("../model/bookmarks.zig");
const vol_mod = @import("../model/volumes.zig");
const layout = @import("layout.zig");

const C = &Theme.colors;
const radii = &Theme.radii;

pub fn render(state: *browser.State, action: *?layout.Action) void {
    var side = dvui.box(@src(), .{ .dir = .vertical }, .{
        .id_extra = 10,
        .min_size_content = .{ .w = layout.Metrics.sidebar_width },
        .max_size_content = .width(layout.Metrics.sidebar_width),
        .expand = .vertical,
        .padding = .all(layout.Metrics.sidebar_padding),
        .margin = .{ .w = layout.Metrics.card_gap },
        .background = true,
        .color_fill = .{ .color = C.surface },
        .corners = .all(radii.surface),
        .role = .none,
    });
    defer side.deinit();

    renderFavoritesSection(state, action);
    layout.renderDivider(@src(), 80);
    renderTrashEntry(state, action);
    layout.renderDivider(@src(), 85);
    renderVolumesSection(state, action);
}

fn renderFavoritesSection(state: *browser.State, action: *?layout.Action) void {
    {
        var hdr = dvui.box(@src(), .{ .dir = .horizontal }, .{
            .id_extra = 11,
            .expand = .horizontal,
            .min_size_content = .{ .h = 26 },
            .max_size_content = .height(26),
            .padding = .{ .x = 10, .w = 4 },
            .margin = .{ .h = 2 },
            .role = .none,
        });
        defer hdr.deinit();
        Components.text(@src(), "收藏夹", C.muted, .{
            .id_extra = 110,
            .expand = .horizontal,
            .gravity_y = 0.5,
            .font = Theme.font(.caption).withWeight(.bold),
        });
        const can_pin = !state.isTrash() and !state.bookmarks.containsPath(state.location.path.slice());
        var pin_btn: dvui.ButtonWidget = undefined;
        pin_btn.init(@src(), .{}, .{
            .id_extra = 111,
            .label = .{ .text = "收藏当前目录" },
            .min_size_content = .all(22),
            .max_size_content = .all(22),
            .gravity_y = 0.5,
            .padding = .{},
            .margin = .{},
            .border = .{},
            .corners = .all(6),
            .background = false,
            .color_fill_hover = .{ .color = if (can_pin) C.raised else C.surface },
            .tag = "fm-pin-current-btn",
            .role = .none,
        });
        defer pin_btn.deinit();
        if (can_pin) pin_btn.processEvents();
        pin_btn.drawBackground();
        dvui.icon(@src(), "+", dvui.entypo.plus, .{}, .{
            .id_extra = 112,
            .min_size_content = .all(13),
            .max_size_content = .all(13),
            .gravity_x = 0.5,
            .gravity_y = 0.5,
            .color_text = .{ .color = if (can_pin) C.accent else C.muted.opacity(0.35) },
            .role = .none,
        });
        if (can_pin and pin_btn.clicked()) {
            action.* = .{ .add_bookmark = state.location.path };
        }
    }

    const dragging_entries = state.drag.kind == .entries;
    const dragging_bookmark = state.drag.kind == .bookmark;

    var fav_box = dvui.box(@src(), .{ .dir = .vertical }, .{
        .id_extra = 12,
        .expand = .both,
        .padding = .all(2),
        .margin = .{},
        .background = dragging_entries and state.drag.has_directory,
        .color_fill = .{ .color = C.selected.opacity(0.25) },
        .border = if (dragging_entries and state.drag.has_directory) .all(1) else .{},
        .color_border = .{ .color = C.accent },
        .corners = .all(radii.control),
        .tag = "fm-favorites-dropzone",
        .role = .none,
    });
    defer fav_box.deinit();

    const fav_rect = fav_box.data().borderRectScale().r;
    var dropped_on_specific_row = false;

    {
        var scroll = dvui.scrollArea(@src(), .{ .vertical = .auto, .horizontal = .none }, .{
            .id_extra = 13,
            .expand = .both,
            .padding = .{},
            .margin = .{},
            .role = .none,
        });
        defer scroll.deinit();

        for (state.bookmarks.items.items, 0..) |bm, idx| {
            const selected = !state.isTrash() and std.mem.eql(u8, bm.path, state.location.path.slice());
            var row_rect: dvui.Rect.Physical = .{};
            const hovered_drag = (dragging_entries or dragging_bookmark) and isMouseInRect(&row_rect);

            const clicked = bookmarkRow(bm, selected, hovered_drag, 20 + idx, &row_rect);
            if (clicked) {
                if (Files.Text.init(bm.path)) |t| {
                    action.* = .{ .navigate = t };
                } else |_| {}
            }

            // Right-click bookmark context menu & drag-to-reorder.
            handleBookmarkRowEvents(state, action, bm, idx, row_rect, &dropped_on_specific_row);
        }

        if (dragging_entries and state.drag.has_directory) {
            var hint = dvui.box(@src(), .{ .dir = .horizontal }, .{
                .id_extra = 78,
                .expand = .horizontal,
                .min_size_content = .{ .h = 28 },
                .padding = .{ .x = 8, .w = 8 },
                .margin = .{ .y = 4 },
                .role = .none,
            });
            defer hint.deinit();
            Components.text(@src(), "拖放文件夹到此添加收藏", C.accent, .{
                .id_extra = 79,
                .gravity_y = 0.5,
                .font = Theme.font(.caption),
            });
        }
    }

    // Drop a dragged folder anywhere onto the Favorites dropzone (when not dropped on an existing item to move/copy).
    if (dragging_entries and state.drag.has_directory and !dropped_on_specific_row) {
        if (releaseInside(fav_rect)) {
            action.* = .{ .add_bookmark = state.drag.first_dir_path };
            state.drag.clear();
            dvui.dragEnd();
        }
    }
}

fn handleBookmarkRowEvents(
    state: *browser.State,
    action: *?layout.Action,
    bm: bm_mod.Bookmark,
    idx: usize,
    row_rect: dvui.Rect.Physical,
    dropped_on_specific_row: *bool,
) void {
    for (dvui.events()) |*event| {
        if (event.evt != .mouse) continue;
        const mouse = event.evt.mouse;
        if (!row_rect.contains(mouse.p)) continue;

        if (mouse.action == .press and mouse.button == .right) {
            const nat = mouse.p.toNatural();
            state.menu.kind = .bookmark;
            state.menu.at = .{ nat.x, nat.y };
            state.menu.bookmark_id = bm.id;
            event.handled = true;
            return;
        }
        if (mouse.action == .press and mouse.button == .middle) {
            if (Files.Text.init(bm.path)) |p| action.* = .{ .open_in_new_tab = p } else |_| {}
            event.handled = true;
            return;
        }
        if (mouse.action == .press and mouse.button == .left and state.drag.kind == .none) {
            dvui.dragPreStart(mouse.button, mouse.p, .{ .name = "fm_bookmark" });
            state.drag.bookmark_id = bm.id;
        }
    }

    if (state.drag.kind == .none and dvui.dragName("fm_bookmark")) {
        if (dvui.dragging(dvui.currentWindow().mouse_pt, "fm_bookmark") != null and state.drag.bookmark_id == bm.id) {
            state.drag.kind = .bookmark;
            state.drag.label = Files.Text.init(bm.label) catch .{};
        }
    }

    if (state.drag.kind == .entries and releaseInside(row_rect)) {
        dropped_on_specific_row.* = true;
        if (Files.Text.init(bm.path)) |dest| {
            action.* = if (state.drag.copy_mode) .{ .drop_copy_to_folder = dest } else .{ .drop_to_folder = dest };
        } else |_| {}
        state.drag.clear();
        dvui.dragEnd();
    } else if (state.drag.kind == .bookmark and state.drag.bookmark_id != bm.id and releaseInside(row_rect)) {
        action.* = .{ .move_bookmark = .{ .id = state.drag.bookmark_id, .to_index = idx } };
        state.drag.clear();
        dvui.dragEnd();
    }
}

fn renderTrashEntry(state: *browser.State, action: *?layout.Action) void {
    const selected = state.isTrash();
    const dragging_entries = state.drag.kind == .entries;

    var row_data: dvui.WidgetData = undefined;
    var button: dvui.ButtonWidget = undefined;
    button.init(@src(), .{}, .{
        .id_extra = 81,
        .data_out = &row_data,
        .label = .{ .text = "回收站" },
        .tab_index = 0,
        .expand = .horizontal,
        .min_size_content = .{ .h = 34 },
        .max_size_content = .height(34),
        .padding = .{ .x = 10, .w = 10 },
        .margin = .{},
        .border = if (dragging_entries) .all(1) else .{},
        .color_border = .{ .color = C.danger },
        .corners = .all(radii.control),
        .background = true,
        .color_fill = .{ .color = if (selected) C.selected else C.surface },
        .color_fill_hover = .{ .color = if (selected) C.selected else C.raised },
        .color_fill_press = .{ .color = C.raised },
        .tag = "fm-trash-entry",
        .role = .none,
    });
    defer button.deinit();
    button.processEvents();
    button.drawBackground();
    {
        var row = dvui.box(@src(), .{ .dir = .horizontal }, .{
            .id_extra = 82,
            .expand = .both,
            .gravity_y = 0.5,
            .padding = .{},
            .margin = .{},
            .role = .none,
        });
        defer row.deinit();
        dvui.icon(@src(), "回收站", dvui.entypo.trash, .{}, .{
            .id_extra = 83,
            .min_size_content = .all(16),
            .max_size_content = .all(16),
            .gravity_y = 0.5,
            .margin = .{ .w = 10 },
            .color_text = .{ .color = if (selected) C.accent else C.muted },
            .role = .none,
        });
        Components.text(@src(), "回收站", if (selected) C.accent else C.text, .{
            .id_extra = 84,
            .gravity_y = 0.5,
            .expand = .horizontal,
            .font = Theme.font(.control).withWeight(if (selected) .bold else .normal),
        });
        if (state.trash_count) |count| {
            if (count > 0) {
                var cbuf: [16]u8 = undefined;
                const badge = std.fmt.bufPrint(&cbuf, "{d}", .{count}) catch "";
                Components.text(@src(), badge, C.muted, .{
                    .id_extra = 85,
                    .gravity_y = 0.5,
                    .font = Theme.font(.caption),
                });
            }
        }
    }
    if (button.clicked()) action.* = .open_trash;

    const rect = row_data.borderRectScale().r;
    for (dvui.events()) |*event| {
        if (event.evt == .mouse and event.evt.mouse.action == .press and event.evt.mouse.button == .right and rect.contains(event.evt.mouse.p)) {
            const nat = event.evt.mouse.p.toNatural();
            state.menu.kind = .trash_sidebar;
            state.menu.at = .{ nat.x, nat.y };
            event.handled = true;
            return;
        }
    }

    if (dragging_entries and releaseInside(rect)) {
        action.* = .drop_to_trash;
        state.drag.clear();
        dvui.dragEnd();
    }
}

fn renderVolumesSection(state: *browser.State, action: *?layout.Action) void {
    sectionLabel(@src(), "磁盘", 90);
    if (state.volumes.items.items.len == 0) {
        Components.text(@src(), "正在读取磁盘…", C.muted, .{
            .id_extra = 91,
            .padding = .{ .x = 10, .w = 10 },
            .font = Theme.font(.caption),
        });
        return;
    }

    var scroll = dvui.scrollArea(@src(), .{ .vertical = .auto, .horizontal = .none }, .{
        .id_extra = 92,
        .expand = .horizontal,
        .max_size_content = .height(168),
        .padding = .{},
        .margin = .{},
        .role = .none,
    });
    defer scroll.deinit();

    for (state.volumes.items.items, 0..) |vol, idx| {
        const selected = !state.isTrash() and std.mem.eql(u8, vol.mount_point, state.location.path.slice());
        if (volumeRow(vol, selected, 100 + idx * 4)) {
            if (Files.Text.init(vol.mount_point)) |t| {
                action.* = .{ .navigate = t };
            } else |_| {}
        }
    }
}

fn volumeRow(vol: vol_mod.Volume, selected: bool, id: usize) bool {
    var button: dvui.ButtonWidget = undefined;
    button.init(@src(), .{}, .{
        .id_extra = id,
        .label = .{ .text = vol.label },
        .tab_index = 0,
        .expand = .horizontal,
        .padding = .{ .x = 10, .y = 6, .w = 10, .h = 6 },
        .margin = .{ .h = 2 },
        .border = .{},
        .corners = .all(radii.control),
        .background = true,
        .color_fill = .{ .color = if (selected) C.selected else C.surface },
        .color_fill_hover = .{ .color = if (selected) C.selected else C.raised },
        .color_fill_press = .{ .color = C.raised },
        .role = .none,
    });
    defer button.deinit();
    button.processEvents();
    button.drawBackground();

    {
        var col = dvui.box(@src(), .{ .dir = .vertical }, .{
            .id_extra = id + 1,
            .expand = .horizontal,
            .padding = .{},
            .margin = .{},
            .role = .none,
        });
        defer col.deinit();

        {
            var top = dvui.box(@src(), .{ .dir = .horizontal }, .{
                .id_extra = id + 2,
                .expand = .horizontal,
                .margin = .{ .h = 4 },
                .role = .none,
            });
            defer top.deinit();
            dvui.icon(@src(), vol.label, if (vol.removable) dvui.entypo.drive else dvui.entypo.drive, .{}, .{
                .id_extra = id,
                .min_size_content = .all(14),
                .max_size_content = .all(14),
                .gravity_y = 0.5,
                .margin = .{ .w = 8 },
                .color_text = .{ .color = if (selected) C.accent else C.muted },
                .role = .none,
            });
            dvui.labelNoFmt(@src(), vol.label, .{ .ellipsize = true, .align_y = 0.5 }, .{
                .id_extra = id,
                .expand = .horizontal,
                .gravity_y = 0.5,
                .font = Theme.font(.caption).withWeight(if (selected) .bold else .normal),
                .color_text = .{ .color = if (selected) C.accent else C.text },
                .padding = .{},
                .margin = .{},
                .role = .none,
            });
            var fbuf: [24]u8 = undefined;
            Components.text(@src(), vol_mod.formatCapacity(vol.free, &fbuf), C.muted, .{
                .id_extra = id + 3,
                .gravity_y = 0.5,
                .font = Theme.font(.workspace),
            });
        }

        const track_w: f32 = layout.Metrics.sidebar_width - layout.Metrics.sidebar_padding * 2 - 20;
        const frac = vol.usedFraction();
        var track = dvui.box(@src(), .{ .dir = .horizontal }, .{
            .id_extra = id + 4,
            .min_size_content = .{ .w = track_w, .h = 3 },
            .max_size_content = .{ .w = track_w, .h = 3 },
            .background = true,
            .color_fill = .{ .color = C.track },
            .corners = .all(1.5),
            .role = .none,
        });
        defer track.deinit();
        const filled = @max(2.0, track_w * frac);
        var fill = dvui.box(@src(), .{ .dir = .horizontal }, .{
            .id_extra = id + 5,
            .min_size_content = .{ .w = filled, .h = 3 },
            .max_size_content = .{ .w = filled, .h = 3 },
            .background = true,
            .color_fill = .{ .color = if (frac > 0.9) C.danger else C.accent },
            .corners = .all(1.5),
            .role = .none,
        });
        fill.deinit();
    }

    return button.clicked();
}

fn bookmarkRow(bm: bm_mod.Bookmark, selected: bool, drag_hover: bool, id: usize, rect_out: *dvui.Rect.Physical) bool {
    var data: dvui.WidgetData = undefined;
    var button: dvui.ButtonWidget = undefined;
    button.init(@src(), .{}, .{
        .id_extra = id,
        .data_out = &data,
        .label = .{ .text = bm.label },
        .tab_index = 0,
        .expand = .horizontal,
        .min_size_content = .{ .h = 32 },
        .max_size_content = .height(32),
        .padding = .{ .x = 10, .w = 10 },
        .margin = .{ .h = 1 },
        .border = if (drag_hover) .all(1) else .{},
        .color_border = .{ .color = C.accent },
        .corners = .all(radii.control),
        .background = true,
        .color_fill = .{ .color = if (selected or drag_hover) C.selected else C.surface },
        .color_fill_hover = .{ .color = if (selected) C.selected else C.raised },
        .color_fill_press = .{ .color = C.raised },
        .role = .none,
    });
    defer button.deinit();
    button.processEvents();
    button.drawBackground();
    {
        var row = dvui.box(@src(), .{ .dir = .horizontal }, .{
            .id_extra = id,
            .expand = .both,
            .gravity_y = 0.5,
            .padding = .{},
            .margin = .{},
            .role = .none,
        });
        defer row.deinit();
        dvui.icon(@src(), bm.label, bookmarkIcon(bm.icon), .{}, .{
            .id_extra = id,
            .min_size_content = .all(16),
            .max_size_content = .all(16),
            .gravity_y = 0.5,
            .margin = .{ .w = 10 },
            .color_text = .{ .color = if (selected) C.accent else C.muted },
            .role = .none,
        });
        dvui.labelNoFmt(@src(), bm.label, .{ .ellipsize = true, .align_y = 0.5 }, .{
            .id_extra = id,
            .expand = .horizontal,
            .gravity_y = 0.5,
            .font = Theme.font(.control).withWeight(if (selected) .bold else .normal),
            .color_text = .{ .color = if (selected) C.accent else C.text },
            .padding = .{},
            .margin = .{},
            .role = .none,
        });
    }
    rect_out.* = data.borderRectScale().r;
    return button.clicked();
}

fn bookmarkIcon(kind: bm_mod.IconKind) []const u8 {
    return switch (kind) {
        .home => dvui.entypo.home,
        .desktop => dvui.entypo.classic_computer,
        .documents => dvui.entypo.text_document,
        .downloads => dvui.entypo.download,
        .pictures => dvui.entypo.image,
        .music => dvui.entypo.music,
        .videos => dvui.entypo.video,
        .folder => dvui.entypo.folder,
    };
}

fn sectionLabel(src: std.builtin.SourceLocation, label: []const u8, id: usize) void {
    var hdr = dvui.box(src, .{ .dir = .horizontal }, .{
        .id_extra = id,
        .expand = .horizontal,
        .min_size_content = .{ .h = 22 },
        .max_size_content = .height(22),
        .padding = .{ .x = 10, .w = 10 },
        .margin = .{ .h = 4 },
        .role = .none,
    });
    defer hdr.deinit();
    Components.text(src, label, C.muted, .{
        .id_extra = id + 1,
        .gravity_y = 0.5,
        .font = Theme.font(.caption).withWeight(.bold),
    });
}

fn isMouseInRect(rect_out: *const dvui.Rect.Physical) bool {
    return rect_out.contains(dvui.currentWindow().mouse_pt);
}

fn releaseInside(rect: dvui.Rect.Physical) bool {
    for (dvui.events()) |event| {
        if (event.evt == .mouse and event.evt.mouse.action == .release and event.evt.mouse.button == .left) {
            if (rect.contains(event.evt.mouse.p)) return true;
        }
    }
    return false;
}
