//! Top-level file manager UI composition: Trash banner, stats/status bars, floating drag badge, and keyboard shortcuts.
const std = @import("std");
const dvui = @import("dvui");
const Files = @import("file_operations");
const Theme = @import("nalume_ui").theme;
const Components = @import("nalume_ui").components;
const browser = @import("../model/state.zig");
const vol_mod = @import("../model/volumes.zig");
const device_mod = @import("../fs/device.zig");
const layout = @import("layout.zig");
const sidebar = @import("sidebar.zig");
const tabs_ui = @import("tabs.zig");
const toolbar = @import("toolbar.zig");
const listing = @import("listing.zig");
const menus = @import("menus.zig");
const dialogs = @import("dialogs.zig");

const C = &Theme.colors;
const radii = &Theme.radii;

pub fn render(state: *browser.State, frame: layout.Frame) ?layout.Action {
    var action: ?layout.Action = null;

    {
        var root = dvui.box(@src(), .{ .dir = .horizontal }, .{
            .id_extra = 1,
            .expand = .both,
            .padding = .all(layout.Metrics.window_padding),
            .margin = .{},
            .background = true,
            .color_fill = .{ .color = C.background },
            .role = .none,
        });
        defer root.deinit();

        sidebar.render(state, &action);
        renderContent(state, frame, &action);
    }

    menus.render(state, &action);
    dialogs.render(state, frame, &action);
    renderDragBadge(state);
    handleGlobalRelease(state);
    handleMouseNavigation(state, &action);
    keyboard(state, frame, &action);

    return action;
}

fn renderContent(state: *browser.State, frame: layout.Frame, action: *?layout.Action) void {
    var content = dvui.box(@src(), .{ .dir = .vertical }, .{
        .id_extra = 150,
        .expand = .both,
        .padding = .all(layout.Metrics.content_padding),
        .margin = .{},
        .background = true,
        .color_fill = .{ .color = C.surface },
        .corners = .all(radii.surface),
        .role = .none,
    });
    defer content.deinit();

    tabs_ui.render(state, action);
    toolbar.render(state, action);
    layout.renderDivider(@src(), 290);
    if (state.isTrash()) {
        renderTrashBanner(state, action);
    } else if (state.virtualFs() != .none) {
        renderVirtualFsBanner(state.virtualFs());
    }
    renderStats(state);
    listing.render(state, frame, action);
    if (frame.op_progress.active) renderProgressBar(frame, action);
    layout.renderDivider(@src(), 295);
    renderStatus(state, frame);
}

fn renderTrashBanner(state: *browser.State, action: *?layout.Action) void {
    const has_items = state.entries.items.items.len > 0;
    var banner = dvui.box(@src(), .{ .dir = .horizontal }, .{
        .id_extra = 285,
        .expand = .horizontal,
        .min_size_content = .{ .h = 40 },
        .max_size_content = .height(40),
        .padding = .{ .x = 12, .w = 12 },
        .margin = .{ .h = 6 },
        .background = true,
        .color_fill = .{ .color = C.raised },
        .corners = .all(radii.control),
        .tag = "fm-trash-banner",
        .role = .none,
    });
    defer banner.deinit();

    var buf: [64]u8 = undefined;
    const msg = if (has_items)
        std.fmt.bufPrint(&buf, "回收站中有 {d} 个项目，可随时还原或彻底清空", .{state.entries.items.items.len}) catch "回收站"
    else
        "回收站当前为空";
    Components.text(@src(), msg, C.text, .{
        .id_extra = 286,
        .expand = .horizontal,
        .gravity_y = 0.5,
        .font = Theme.font(.caption),
    });

    if (Components.button(@src(), "全部还原", .{
        .icon = dvui.entypo.ccw,
        .tone = .neutral,
        .enabled = has_items,
    }, .{
        .id_extra = 287,
        .gravity_y = 0.5,
        .min_size_content = .{ .h = 28 },
        .max_size_content = .height(28),
        .padding = .{ .x = 10, .w = 10 },
        .margin = .{ .w = 8 },
        .tag = "fm-trash-restore-all",
    })) {
        action.* = .restore_all_trash;
    }

    if (Components.button(@src(), "清空回收站", .{
        .icon = dvui.entypo.trash,
        .tone = .danger,
        .enabled = has_items,
    }, .{
        .id_extra = 288,
        .gravity_y = 0.5,
        .min_size_content = .{ .h = 28 },
        .max_size_content = .height(28),
        .padding = .{ .x = 10, .w = 10 },
        .tag = "fm-trash-empty-btn",
    })) {
        state.startEmptyTrashDialog();
    }
}

fn renderVirtualFsBanner(vfs: device_mod.VirtualFsKind) void {
    var banner = dvui.box(@src(), .{ .dir = .horizontal }, .{
        .id_extra = 289,
        .expand = .horizontal,
        .min_size_content = .{ .h = 34 },
        .max_size_content = .height(34),
        .padding = .{ .x = 12, .w = 12 },
        .margin = .{ .h = 6 },
        .background = true,
        .color_fill = .{ .color = C.raised },
        .border = .all(1),
        .color_border = .{ .color = C.border },
        .corners = .all(radii.control),
        .tag = "fm-vfs-banner",
        .role = .none,
    });
    defer banner.deinit();

    dvui.icon(@src(), "vfs-info", dvui.entypo.info, .{}, .{
        .id_extra = 2891,
        .min_size_content = .all(14),
        .max_size_content = .all(14),
        .gravity_y = 0.5,
        .margin = .{ .w = 8 },
        .color_text = .{ .color = C.accent },
        .role = .none,
    });
    dvui.labelNoFmt(@src(), vfs.label(), .{ .ellipsize = true, .align_y = 0.5 }, .{
        .id_extra = 2892,
        .expand = .horizontal,
        .gravity_y = 0.5,
        .padding = .{},
        .margin = .{},
        .font = Theme.font(.caption),
        .color_text = .{ .color = C.muted },
    });
}

fn renderStats(state: *browser.State) void {
    var row = dvui.box(@src(), .{ .dir = .horizontal }, .{
        .id_extra = 291,
        .expand = .horizontal,
        .min_size_content = .{ .h = layout.Metrics.stats_height },
        .max_size_content = .height(layout.Metrics.stats_height),
        .padding = .{ .x = 4, .w = 4 },
        .margin = .{ .h = 4 },
        .role = .none,
    });
    defer row.deinit();

    var left_buf: [128]u8 = undefined;
    const sel_count = state.selection.count();
    const total = state.visibleCount();
    const left_text = if (sel_count > 0)
        std.fmt.bufPrint(&left_buf, "{d} 个项目 · 已选中 {d} 项", .{ total, sel_count }) catch ""
    else
        std.fmt.bufPrint(&left_buf, "{d} 个项目", .{total}) catch "";

    Components.text(@src(), left_text, C.muted, .{
        .id_extra = 292,
        .expand = .horizontal,
        .gravity_y = 0.5,
        .font = Theme.font(.caption),
    });

    if (state.clipboard.paths.items.len > 0) {
        var cbuf: [64]u8 = undefined;
        const clip_msg = std.fmt.bufPrint(&cbuf, "{s} {d} 项待粘贴", .{
            if (state.clipboard.cut) "已剪切" else "已复制",
            state.clipboard.paths.items.len,
        }) catch "";
        Components.text(@src(), clip_msg, C.accent, .{
            .id_extra = 293,
            .gravity_y = 0.5,
            .margin = .{ .w = 10 },
            .font = Theme.font(.caption),
        });
    }

    if (state.loading) {
        Components.text(@src(), "刷新中...", C.accent, .{
            .id_extra = 294,
            .gravity_y = 0.5,
            .font = Theme.font(.caption),
        });
    }
}

fn renderStatus(state: *browser.State, frame: layout.Frame) void {
    var row = dvui.box(@src(), .{ .dir = .horizontal }, .{
        .id_extra = 296,
        .expand = .horizontal,
        .min_size_content = .{ .h = layout.Metrics.status_height },
        .max_size_content = .height(layout.Metrics.status_height),
        .padding = .{ .x = 4, .w = 4 },
        .margin = .{},
        .role = .none,
    });
    defer row.deinit();

    const toast = state.toastText(frame.now_ms);
    if (toast.len > 0) {
        Components.text(@src(), toast, C.accent, .{
            .id_extra = 297,
            .expand = .horizontal,
            .gravity_y = 0.5,
            .font = Theme.font(.caption).withWeight(.bold),
        });
    } else if (frame.font_message) |msg| {
        Components.text(@src(), msg, C.muted, .{
            .id_extra = 297,
            .expand = .horizontal,
            .gravity_y = 0.5,
            .font = Theme.font(.caption),
        });
    } else if (!state.isTrash()) {
        if (state.volumes.findForPath(state.location.path.slice())) |vol| {
            var vbuf: [96]u8 = undefined;
            var fbuf: [32]u8 = undefined;
            var tbuf: [32]u8 = undefined;
            const free_str = vol_mod.formatCapacity(vol.free, &fbuf);
            const total_str = vol_mod.formatCapacity(vol.total, &tbuf);
            const info = std.fmt.bufPrint(&vbuf, "{s} · 可用 {s} / 共 {s}", .{ vol.label, free_str, total_str }) catch "";
            Components.text(@src(), info, C.muted, .{
                .id_extra = 297,
                .expand = .horizontal,
                .gravity_y = 0.5,
                .font = Theme.font(.caption),
            });
        } else {
            Components.text(@src(), state.location.path.slice(), C.muted, .{
                .id_extra = 297,
                .expand = .horizontal,
                .gravity_y = 0.5,
                .font = Theme.font(.caption),
            });
        }
    } else {
        Components.text(@src(), "回收站 · 右键项目可还原或彻底删除", C.muted, .{
            .id_extra = 297,
            .expand = .horizontal,
            .gravity_y = 0.5,
            .font = Theme.font(.caption),
        });
    }

    if (!state.isTrash() and state.show_hidden) {
        Components.text(@src(), "显示隐藏文件", C.muted, .{
            .id_extra = 298,
            .gravity_y = 0.5,
            .font = Theme.font(.caption),
        });
    }
}

fn renderDragBadge(state: *browser.State) void {
    if (!state.drag.isActive()) return;
    const nat = dvui.currentWindow().mouse_pt.toNatural();
    var rect: dvui.Rect = .{ .x = nat.x + 14, .y = nat.y + 14, .w = 210, .h = 30 };
    var float = dvui.floatingWindow(@src(), .{
        .rect = &rect,
        .resize = .none,
        .window_avoid = .none,
        .stay_above_parent_window = true,
    }, .{
        .id_extra = 1090,
        .background = true,
        .color_fill = .{ .color = C.surface },
        .border = .all(1),
        .color_border = .{ .color = C.accent },
        .corners = .all(radii.control),
        .padding = .{ .x = 10, .y = 5, .w = 10, .h = 5 },
        .margin = .{},
    });
    defer float.deinit();

    var buf: [96]u8 = undefined;
    const prefix: []const u8 = switch (state.drag.kind) {
        .bookmark => "排序: ",
        .entries => if (state.drag.copy_mode) "复制: " else "移动: ",
        else => "",
    };
    const text_str = std.fmt.bufPrint(&buf, "{s}{s}", .{ prefix, state.drag.label.slice() }) catch state.drag.label.slice();
    Components.text(@src(), text_str, C.text, .{
        .id_extra = 1091,
        .gravity_y = 0.5,
        .font = Theme.font(.caption).withWeight(.bold),
    });
}

fn handleGlobalRelease(state: *browser.State) void {
    if (state.drag.kind == .none and !state.marquee.active and state.pending_single_select == null) return;
    for (dvui.events()) |event| {
        if (event.evt == .mouse and event.evt.mouse.action == .release and event.evt.mouse.button == .left) {
            state.pending_single_select = null;
            if (state.drag.kind != .none) {
                state.drag.clear();
            }
            if (state.marquee.active) {
                state.marquee.clear();
            }
            return;
        }
    }
}

fn handleMouseNavigation(state: *browser.State, action: *?layout.Action) void {
    if (state.dialog.kind != .none) return;
    for (dvui.events()) |*event| {
        if (event.handled or event.evt != .mouse) continue;
        const mouse = event.evt.mouse;
        if (mouse.action != .press) continue;
        if (mouse.button == .four) {
            state.menu.close();
            if (state.address_edit.active) state.address_edit.cancel();
            if (state.history.canBack()) action.* = .back;
            event.handled = true;
            return;
        }
        if (mouse.button == .five) {
            state.menu.close();
            if (state.address_edit.active) state.address_edit.cancel();
            if (state.history.canForward()) action.* = .forward;
            event.handled = true;
            return;
        }
    }
}

fn renderProgressBar(frame: layout.Frame, action: *?layout.Action) void {
    const p = frame.op_progress;
    var bar = dvui.box(@src(), .{ .dir = .horizontal }, .{
        .id_extra = 2940,
        .expand = .horizontal,
        .min_size_content = .{ .h = 34 },
        .max_size_content = .height(34),
        .padding = .{ .x = 10, .w = 10 },
        .margin = .{ .y = 4 },
        .background = true,
        .color_fill = .{ .color = C.raised },
        .corners = .all(radii.control),
        .tag = "fm-op-progress-bar",
        .role = .none,
    });
    defer bar.deinit();

    var text_buf: [192]u8 = undefined;
    const summary = std.fmt.bufPrint(&text_buf, "{s} ({d}/{d}) · {s}", .{
        p.labelSlice(),
        p.completed,
        p.total,
        p.currentSlice(),
    }) catch p.labelSlice();

    dvui.labelNoFmt(@src(), summary, .{ .ellipsize = true, .align_y = 0.5 }, .{
        .id_extra = 2941,
        .expand = .horizontal,
        .gravity_y = 0.5,
        .font = Theme.font(.caption).withWeight(.bold),
        .color_text = .{ .color = C.text },
    });

    {
        var track = dvui.box(@src(), .{ .dir = .horizontal }, .{
            .id_extra = 2942,
            .min_size_content = .{ .w = 120, .h = 6 },
            .max_size_content = .{ .w = 120, .h = 6 },
            .gravity_y = 0.5,
            .margin = .{ .x = 10, .w = 10 },
            .background = true,
            .color_fill = .{ .color = C.track },
            .corners = .all(3),
            .role = .none,
        });
        defer track.deinit();
        const fill_w = @max(4.0, 120.0 * p.fraction());
        var fill = dvui.box(@src(), .{}, .{
            .id_extra = 2943,
            .min_size_content = .{ .w = fill_w, .h = 6 },
            .max_size_content = .{ .w = fill_w, .h = 6 },
            .background = true,
            .color_fill = .{ .color = C.accent },
            .corners = .all(3),
            .role = .none,
        });
        fill.deinit();
    }

    if (Components.button(@src(), "取消", .{ .tone = .danger }, .{
        .id_extra = 2944,
        .gravity_y = 0.5,
        .min_size_content = .{ .h = 24 },
        .max_size_content = .height(24),
        .padding = .{ .x = 8, .w = 8 },
        .tag = "fm-op-cancel-btn",
    })) {
        action.* = .cancel_op;
    }
}

fn keyboard(state: *browser.State, frame: layout.Frame, action: *?layout.Action) void {
    if (state.dialog.kind != .none or state.address_edit.active) return;
    if (dvui.focusedWidgetId()) |focused| {
        if (state.search_widget_id) |sid| {
            if (@backingInt(focused) == sid) return;
        }
    }

    for (dvui.events()) |*event| {
        if (event.handled) continue;
        if (event.evt == .text and event.evt.text.action == .value) {
            const win_mods = dvui.currentWindow().modifiers;
            if (win_mods.control() or win_mods.alt()) continue;
            const txt = event.evt.text.action.value.txt;
            if (txt.len > 0 and txt[0] >= 0x20) {
                if (state.pushTypeAhead(frame.now_ms, txt)) {
                    ensurePrimaryVisible(state, frame);
                }
                event.handled = true;
                return;
            }
            continue;
        }
        if (event.evt != .key or event.evt.key.action != .down) continue;
        const key = event.evt.key;
        const ctrl = key.mod.control();
        const shift = key.mod.shift();
        const alt = key.mod.alt();

        if (key.code == .escape) {
            if (state.drag.kind != .none) {
                state.drag.clear();
                event.handled = true;
                return;
            }
            if (state.marquee.active) {
                state.marquee.clear();
                event.handled = true;
                return;
            }
            if (state.search_open) {
                state.search_open = false;
                state.setQuery("");
                event.handled = true;
                return;
            }
            if (state.selection.count() > 0) {
                state.selection.clear();
                event.handled = true;
                return;
            }
            continue;
        }
        if (ctrl and shift and key.code == .c and !state.isTrash()) {
            if (state.selection.primary) |idx| {
                action.* = .{ .copy_path = idx };
                event.handled = true;
                return;
            }
        }
        if (ctrl and key.code == .one) {
            action.* = .{ .set_view_mode = .grid };
            event.handled = true;
            return;
        }
        if (ctrl and key.code == .two) {
            action.* = .{ .set_view_mode = .list };
            event.handled = true;
            return;
        }
        if (alt and key.code == .enter) {
            if (state.selection.primary) |idx| {
                action.* = .{ .properties = idx };
                event.handled = true;
                return;
            }
        }
        if (key.code == .menu or (shift and key.code == .f10)) {
            const win = dvui.windowRect();
            const pos: [2]f32 = .{ @max(layout.Metrics.sidebar_width + 40, win.w * 0.4), @max(120, win.h * 0.35) };
            if (state.selection.primary) |idx| {
                state.menu.open(.item, pos);
                state.menu.target_index = idx;
            } else {
                state.menu.open(.background, pos);
            }
            event.handled = true;
            return;
        }
        if (ctrl and key.code == .space) {
            if (state.selection.primary) |idx| {
                state.selection.toggle(idx);
                event.handled = true;
                return;
            } else if (state.entries.visible.items.len > 0) {
                state.selection.selectSingle(state.entries.visible.items[0]);
                ensurePrimaryVisible(state, frame);
                event.handled = true;
                return;
            }
        }

        if (ctrl and key.code == .t) {
            action.* = .new_tab;
            event.handled = true;
            return;
        }
        if (ctrl and key.code == .w and state.tabs.count() > 1) {
            action.* = .{ .close_tab = state.tabs.active };
            event.handled = true;
            return;
        }
        if (ctrl and key.code == .tab and state.tabs.count() > 1) {
            action.* = .{ .cycle_tab = if (shift) -1 else 1 };
            event.handled = true;
            return;
        }
        if (ctrl and key.code == .a) {
            state.selection.selectAll(state.entries.visible.items);
            event.handled = true;
            return;
        }
        if (ctrl and key.code == .c and !state.isTrash()) {
            action.* = .copy_selected;
            event.handled = true;
            return;
        }
        if (ctrl and key.code == .x and !state.isTrash()) {
            action.* = .cut_selected;
            event.handled = true;
            return;
        }
        if (ctrl and key.code == .v and !state.isTrash()) {
            action.* = .paste;
            event.handled = true;
            return;
        }
        if (ctrl and key.code == .d and !state.isTrash()) {
            if (state.selection.count() > 0) {
                action.* = .duplicate_selected;
                event.handled = true;
                return;
            }
        }
        if (ctrl and key.code == .f) {
            state.search_open = true;
            state.search_needs_focus = true;
            event.handled = true;
            return;
        }
        if (ctrl and key.code == .h) {
            action.* = .toggle_hidden;
            event.handled = true;
            return;
        }
        if ((ctrl and key.code == .l) or key.code == .f4) {
            state.address_edit.begin(state.currentLocation());
            event.handled = true;
            return;
        }
        if ((ctrl and key.code == .r) or key.code == .f5) {
            action.* = .refresh;
            event.handled = true;
            return;
        }
        if (ctrl and shift and key.code == .n and !state.isTrash()) {
            state.startNewFolderDialog();
            event.handled = true;
            return;
        }
        if (key.code == .f2 and !state.isTrash()) {
            if (state.selection.primary) |idx| {
                state.startRenameDialog(idx);
                event.handled = true;
                return;
            }
        }
        if (key.code == .delete) {
            if (state.selection.count() > 0) {
                if (shift or state.isTrash()) {
                    state.startDeletePermanentDialog();
                } else {
                    state.startTrashDialog();
                }
                event.handled = true;
                return;
            }
        }
        if (key.code == .backspace or (alt and key.code == .left)) {
            action.* = .back;
            event.handled = true;
            return;
        }
        if (alt and key.code == .right) {
            action.* = .forward;
            event.handled = true;
            return;
        }
        if (alt and key.code == .up) {
            action.* = .up;
            event.handled = true;
            return;
        }
        if (key.code == .enter) {
            if (state.selection.primary) |idx| {
                action.* = .{ .open = idx };
                event.handled = true;
                return;
            }
        }
        if (key.code == .home) {
            jumpSelection(state, frame, true, shift);
            event.handled = true;
            return;
        }
        if (key.code == .end) {
            jumpSelection(state, frame, false, shift);
            event.handled = true;
            return;
        }
        if (key.code == .page_up or key.code == .page_down) {
            const cols: isize = if (state.view_mode == .grid) @intCast(@max(1, state.grid_columns)) else 1;
            const row_h = if (state.view_mode == .grid)
                layout.Metrics.tile_height + layout.Metrics.tile_gap
            else
                layout.Metrics.list_row_height + 1.0;
            const vp_h = if (frame.listing_scroll.viewport.h > row_h) frame.listing_scroll.viewport.h else row_h * 8.0;
            const page_rows: isize = @max(1, @as(isize, @intFromFloat(@floor(vp_h / row_h))));
            const delta = if (key.code == .page_up) -(page_rows * cols) else page_rows * cols;
            stepSelection(state, frame, delta, shift);
            event.handled = true;
            return;
        }
        if (key.code == .up or key.code == .down or key.code == .left or key.code == .right) {
            const cols: isize = if (state.view_mode == .grid) @intCast(@max(1, state.grid_columns)) else 1;
            const delta: isize = switch (key.code) {
                .left => -1,
                .right => 1,
                .up => -cols,
                .down => cols,
                else => 0,
            };
            stepSelection(state, frame, delta, shift);
            event.handled = true;
            return;
        }
    }
}

fn ensurePrimaryVisible(state: *const browser.State, frame: layout.Frame) void {
    const primary = state.selection.primary orelse return;
    const visible = state.entries.visible.items;
    const pos = std.mem.indexOfScalar(usize, visible, primary) orelse return;
    const vp_h = frame.listing_scroll.viewport.h;
    if (vp_h <= 1.0) return;

    const cols = if (state.view_mode == .grid) @max(1, state.grid_columns) else 1;
    const row_h = if (state.view_mode == .grid)
        layout.Metrics.tile_height + layout.Metrics.tile_gap
    else
        layout.Metrics.list_row_height + 1.0;
    const row_top = @as(f32, @floatFromInt(pos / cols)) * row_h;
    const row_bottom = row_top + row_h;

    if (row_top < frame.listing_scroll.viewport.y) {
        frame.listing_scroll.viewport.y = row_top;
    } else if (row_bottom > frame.listing_scroll.viewport.y + vp_h) {
        frame.listing_scroll.viewport.y = row_bottom - vp_h;
    }
}

fn jumpSelection(state: *browser.State, frame: layout.Frame, to_start: bool, extend: bool) void {
    const visible = state.entries.visible.items;
    if (visible.len == 0) return;
    const target = if (to_start) visible[0] else visible[visible.len - 1];
    if (extend) {
        state.selection.selectRange(target, visible);
    } else {
        state.selection.selectSingle(target);
    }
    ensurePrimaryVisible(state, frame);
}

fn stepSelection(state: *browser.State, frame: layout.Frame, delta: isize, extend: bool) void {
    const visible = state.entries.visible.items;
    if (visible.len == 0) return;

    const current_pos: ?usize = if (state.selection.primary) |p|
        std.mem.indexOfScalar(usize, visible, p)
    else
        null;

    const next_pos: usize = if (current_pos) |pos| blk: {
        const signed: isize = @as(isize, @intCast(pos)) + delta;
        const clamped = std.math.clamp(signed, 0, @as(isize, @intCast(visible.len - 1)));
        break :blk @intCast(clamped);
    } else 0;

    if (extend) {
        state.selection.selectRange(visible[next_pos], visible);
    } else {
        state.selection.selectSingle(visible[next_pos]);
    }
    ensurePrimaryVisible(state, frame);
}
