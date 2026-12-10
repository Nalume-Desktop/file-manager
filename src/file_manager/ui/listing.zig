//! Main file listing pane: Grid view & aligned 4-column sortable List view,
//! multi-select (Ctrl/Shift), drag-and-drop initiation & folder drop targets, and blank-area context menu.
const std = @import("std");
const dvui = @import("dvui");
const Files = @import("file_operations");
const Theme = @import("nalume_ui").theme;
const Components = @import("nalume_ui").components;
const browser = @import("../model/state.zig");
const layout = @import("layout.zig");

const C = &Theme.colors;
const radii = &Theme.radii;

pub fn render(state: *browser.State, frame: layout.Frame, action: *?layout.Action) void {
    var container = dvui.box(@src(), .{ .dir = .vertical }, .{
        .id_extra = 400,
        .expand = .both,
        .padding = .{},
        .margin = .{},
        .tag = "fm-listing-pane",
        .role = .none,
    });
    defer container.deinit();

    if (state.entries.visible.items.len == 0) {
        renderEmptyState(state, container);
        return;
    }

    var item_hit_any = false;
    switch (state.view_mode) {
        .grid => renderGrid(state, frame, action, &item_hit_any),
        .list => renderList(state, frame, action, &item_hit_any),
    }

    // Blank-area right-click opens background context menu; left-click clears selection.
    const pane_rect = container.data().borderRectScale().r;
    if (!item_hit_any) {
        for (dvui.events()) |*event| {
            if (event.evt != .mouse) continue;
            const mouse = event.evt.mouse;
            if (!pane_rect.contains(mouse.p)) continue;
            if (mouse.action == .press and mouse.button == .right) {
                const nat = mouse.p.toNatural();
                state.menu.kind = .background;
                state.menu.at = .{ nat.x, nat.y };
                event.handled = true;
                return;
            }
            if (mouse.action == .press and mouse.button == .left and !ctrlHeld(mouse.mod) and !shiftHeld(mouse.mod)) {
                state.selection.clear();
            }
        }
    }
}

fn renderEmptyState(state: *browser.State, container: *dvui.BoxWidget) void {
    const msg: []const u8 = if (state.loading)
        "正在加载..."
    else if (state.querySlice().len > 0)
        "没有匹配的项目"
    else if (state.isTrash())
        "回收站为空"
    else
        "此文件夹为空";

    {
        var center = dvui.box(@src(), .{ .dir = .vertical }, .{
            .id_extra = 401,
            .expand = .both,
            .gravity_x = 0.5,
            .gravity_y = 0.5,
            .role = .none,
        });
        defer center.deinit();
        Components.text(@src(), msg, C.muted, .{
            .id_extra = 402,
            .gravity_x = 0.5,
            .gravity_y = 0.5,
            .font = Theme.font(.body),
        });
    }

    const pane_rect = container.data().borderRectScale().r;
    for (dvui.events()) |*event| {
        if (event.evt == .mouse and event.evt.mouse.action == .press and event.evt.mouse.button == .right and pane_rect.contains(event.evt.mouse.p)) {
            const nat = event.evt.mouse.p.toNatural();
            state.menu.kind = .background;
            state.menu.at = .{ nat.x, nat.y };
            event.handled = true;
            return;
        }
    }
}

fn renderGrid(state: *browser.State, frame: layout.Frame, action: *?layout.Action, item_hit_any: *bool) void {
    var scroll = dvui.scrollArea(@src(), .{ .vertical = .auto, .horizontal = .none }, .{
        .id_extra = 410,
        .expand = .both,
        .padding = .{},
        .margin = .{},
        .role = .none,
    });
    defer scroll.deinit();

    var flex = dvui.flexbox(@src(), .{ .justify_content = .start }, .{
        .id_extra = 411,
        .expand = .horizontal,
        .padding = .all(4),
        .margin = .{},
        .role = .none,
    });
    defer flex.deinit();

    for (state.entries.visible.items, 0..) |entry_index, vis_idx| {
        const item = &state.entries.items.items[entry_index];
        const selected = state.selection.isSelected(entry_index);
        const is_cut = state.clipboard.containsCutPath(item.path);

        var tile_data: dvui.WidgetData = undefined;
        const drop_hover = state.drag.kind == .entries and item.kind == .directory and !selected and !state.isTrash();

        var tile = dvui.box(@src(), .{ .dir = .vertical }, .{
            .id_extra = 1000 + entry_index,
            .data_out = &tile_data,
            .min_size_content = .{ .w = layout.Metrics.tile_width, .h = layout.Metrics.tile_height },
            .max_size_content = .{ .w = layout.Metrics.tile_width, .h = layout.Metrics.tile_height },
            .padding = .{ .x = 6, .y = 8, .w = 6, .h = 6 },
            .margin = .all(layout.Metrics.tile_gap / 2.0),
            .background = selected or drop_hover,
            .color_fill = .{ .color = if (selected) C.selected else C.selected.opacity(0.35) },
            .border = if (drop_hover) .all(1) else .{},
            .color_border = .{ .color = C.accent },
            .corners = .all(radii.control),
            .role = .none,
        });
        {
            defer tile.deinit();
            const icon_alpha: f32 = if (is_cut) 0.45 else 1.0;
            fileIcon(frame, item, @intFromFloat(layout.Metrics.grid_icon_size), 2000 + entry_index, true, icon_alpha);

            var label_wrap = dvui.box(@src(), .{ .dir = .horizontal }, .{
                .id_extra = 3000 + entry_index,
                .expand = .horizontal,
                .margin = .{ .y = 6 },
                .padding = .{},
                .role = .none,
            });
            defer label_wrap.deinit();
            dvui.labelNoFmt(@src(), item.name, .{
                .align_x = 0.5,
                .align_y = 0,
                .ellipsize = true,
            }, .{
                .id_extra = 4000 + entry_index,
                .expand = .horizontal,
                .padding = .{},
                .margin = .{},
                .font = Theme.font(.caption).withWeight(if (selected) .bold else .normal),
                .color_text = .{ .color = (if (selected) C.accent else C.text).opacity(icon_alpha) },
            });
        }

        handleItemEvents(state, frame, action, entry_index, vis_idx, item, tile_data.borderRectScale().r, item_hit_any);
    }
}

fn renderList(state: *browser.State, frame: layout.Frame, action: *?layout.Action, item_hit_any: *bool) void {
    const avail_w = dvui.windowRect().w - layout.Metrics.sidebar_width - layout.Metrics.window_padding * 2 - layout.Metrics.card_gap - layout.Metrics.content_padding * 2;
    const cols = layout.ColumnLayout.compute(@max(320.0, avail_w));

    renderListHeader(state, cols, action);

    var scroll = dvui.scrollArea(@src(), .{ .vertical = .auto, .horizontal = .none }, .{
        .id_extra = 450,
        .expand = .both,
        .padding = .{},
        .margin = .{},
        .role = .none,
    });
    defer scroll.deinit();

    for (state.entries.visible.items, 0..) |entry_index, vis_idx| {
        const item = &state.entries.items.items[entry_index];
        const selected = state.selection.isSelected(entry_index);
        const is_cut = state.clipboard.containsCutPath(item.path);
        const drop_hover = state.drag.kind == .entries and item.kind == .directory and !selected and !state.isTrash();

        var row_data: dvui.WidgetData = undefined;
        var row = dvui.box(@src(), .{ .dir = .horizontal }, .{
            .id_extra = 5000 + entry_index,
            .data_out = &row_data,
            .expand = .horizontal,
            .min_size_content = .{ .h = layout.Metrics.list_row_height },
            .max_size_content = .height(layout.Metrics.list_row_height),
            .padding = .{ .x = layout.ColumnLayout.row_pad_x, .w = layout.ColumnLayout.row_pad_x },
            .margin = .{ .h = 1 },
            .background = selected or drop_hover,
            .color_fill = .{ .color = if (selected) C.selected else C.selected.opacity(0.35) },
            .border = if (drop_hover) .all(1) else .{},
            .color_border = .{ .color = C.accent },
            .corners = .all(radii.control),
            .role = .none,
        });
        {
            defer row.deinit();
            const alpha: f32 = if (is_cut) 0.45 else 1.0;

            // Column 1: Icon
            {
                var icon_cell = dvui.box(@src(), .{ .dir = .horizontal }, .{
                    .id_extra = 6000 + entry_index,
                    .min_size_content = .{ .w = layout.ColumnLayout.icon_w },
                    .max_size_content = .width(layout.ColumnLayout.icon_w),
                    .gravity_y = 0.5,
                    .margin = .{ .w = layout.ColumnLayout.gap },
                    .role = .none,
                });
                defer icon_cell.deinit();
                fileIcon(frame, item, @intFromFloat(layout.Metrics.list_icon_size), 7000 + entry_index, true, alpha);
            }

            // Column 2: Name
            dvui.labelNoFmt(@src(), item.name, .{ .ellipsize = true, .align_y = 0.5 }, .{
                .id_extra = 8000 + entry_index,
                .min_size_content = .{ .w = cols.name_w },
                .max_size_content = .width(cols.name_w),
                .expand = .horizontal,
                .gravity_y = 0.5,
                .margin = .{ .w = layout.ColumnLayout.gap },
                .font = Theme.font(.control).withWeight(if (selected) .bold else .normal),
                .color_text = .{ .color = (if (selected) C.accent else C.text).opacity(alpha) },
            });

            // Column 3: Size
            var sbuf: [32]u8 = undefined;
            const size_str: []const u8 = if (item.kind == .directory) "—" else layout.formatSize(item.size, &sbuf);
            dvui.labelNoFmt(@src(), size_str, .{ .align_x = 1.0, .align_y = 0.5 }, .{
                .id_extra = 9000 + entry_index,
                .min_size_content = .{ .w = layout.ColumnLayout.size_w },
                .max_size_content = .width(layout.ColumnLayout.size_w),
                .gravity_y = 0.5,
                .margin = .{ .w = layout.ColumnLayout.gap },
                .font = Theme.font(.caption),
                .color_text = .{ .color = C.muted.opacity(alpha) },
            });

            // Column 4: Modified time
            var tbuf: [32]u8 = undefined;
            const time_str = layout.formatModified(item.modified, &tbuf);
            dvui.labelNoFmt(@src(), time_str, .{ .align_x = 0, .align_y = 0.5 }, .{
                .id_extra = 10000 + entry_index,
                .min_size_content = .{ .w = layout.ColumnLayout.time_w },
                .max_size_content = .width(layout.ColumnLayout.time_w),
                .gravity_y = 0.5,
                .margin = .{ .w = layout.ColumnLayout.gap },
                .font = Theme.font(.caption),
                .color_text = .{ .color = C.muted.opacity(alpha) },
            });

            // Column 5: Kind
            dvui.labelNoFmt(@src(), browser.State.kindLabel(item.kind), .{ .align_x = 0, .align_y = 0.5 }, .{
                .id_extra = 11000 + entry_index,
                .min_size_content = .{ .w = layout.ColumnLayout.kind_w },
                .max_size_content = .width(layout.ColumnLayout.kind_w),
                .gravity_y = 0.5,
                .font = Theme.font(.caption),
                .color_text = .{ .color = C.muted.opacity(alpha) },
            });
        }

        handleItemEvents(state, frame, action, entry_index, vis_idx, item, row_data.borderRectScale().r, item_hit_any);
    }
}

fn renderListHeader(state: *browser.State, cols: layout.ColumnLayout, action: *?layout.Action) void {
    var hdr = dvui.box(@src(), .{ .dir = .horizontal }, .{
        .id_extra = 440,
        .expand = .horizontal,
        .min_size_content = .{ .h = 28 },
        .max_size_content = .height(28),
        .padding = .{ .x = layout.ColumnLayout.row_pad_x, .w = layout.ColumnLayout.row_pad_x },
        .margin = .{ .h = 4 },
        .background = true,
        .color_fill = .{ .color = C.raised },
        .corners = .all(6),
        .role = .none,
    });
    defer hdr.deinit();

    // Icon spacer
    var spacer = dvui.box(@src(), .{}, .{
        .id_extra = 441,
        .min_size_content = .{ .w = layout.ColumnLayout.icon_w },
        .max_size_content = .width(layout.ColumnLayout.icon_w),
        .margin = .{ .w = layout.ColumnLayout.gap },
        .role = .none,
    });
    spacer.deinit();

    if (headerSortButton(442, "名称", .name, state.sort, state.descending, cols.name_w, 0, true)) {
        triggerHeaderSort(state, .name, action);
    }
    if (headerSortButton(443, "大小", .size, state.sort, state.descending, layout.ColumnLayout.size_w, 1.0, false)) {
        triggerHeaderSort(state, .size, action);
    }
    if (headerSortButton(444, "修改时间", .modified, state.sort, state.descending, layout.ColumnLayout.time_w, 0, false)) {
        triggerHeaderSort(state, .modified, action);
    }
    if (headerSortButton(445, "类型", .type, state.sort, state.descending, layout.ColumnLayout.kind_w, 0, false)) {
        triggerHeaderSort(state, .type, action);
    }
}

fn triggerHeaderSort(state: *browser.State, sort: Files.Sort, action: *?layout.Action) void {
    if (state.sort == sort) {
        action.* = .toggle_descending;
    } else {
        action.* = .{ .set_sort = sort };
    }
}

fn headerSortButton(
    id: usize,
    label: []const u8,
    col_sort: Files.Sort,
    active_sort: Files.Sort,
    descending: bool,
    width: f32,
    align_x: f32,
    expand_h: bool,
) bool {
    const active = col_sort == active_sort;
    var text_buf: [48]u8 = undefined;
    const arrow: []const u8 = if (!active) "" else if (descending) " ▼" else " ▲";
    const full = std.fmt.bufPrint(&text_buf, "{s}{s}", .{ label, arrow }) catch label;

    var btn: dvui.ButtonWidget = undefined;
    btn.init(@src(), .{}, .{
        .id_extra = id,
        .label = .{ .text = full },
        .min_size_content = .{ .w = width, .h = 24 },
        .max_size_content = if (expand_h) null else .width(width),
        .expand = if (expand_h) .horizontal else .none,
        .gravity_y = 0.5,
        .padding = .{ .x = 2, .w = 2 },
        .margin = .{ .w = if (col_sort == .type) 0 else layout.ColumnLayout.gap },
        .border = .{},
        .background = false,
        .color_fill_hover = .{ .color = C.border },
        .corners = .all(4),
        .role = .none,
    });
    defer btn.deinit();
    btn.processEvents();
    btn.drawBackground();
    dvui.labelNoFmt(@src(), full, .{ .align_x = align_x, .align_y = 0.5 }, .{
        .id_extra = id,
        .expand = .horizontal,
        .gravity_y = 0.5,
        .padding = .{},
        .margin = .{},
        .font = Theme.font(.caption).withWeight(if (active) .bold else .normal),
        .color_text = .{ .color = if (active) C.accent else C.muted },
    });
    return btn.clicked();
}

fn handleItemEvents(
    state: *browser.State,
    frame: layout.Frame,
    action: *?layout.Action,
    entry_index: usize,
    vis_idx: usize,
    item: *const browser.Entry,
    rect: dvui.Rect.Physical,
    item_hit_any: *bool,
) void {
    _ = vis_idx;
    // Drop onto directory item.
    if (state.drag.kind == .entries and item.kind == .directory and !state.selection.isSelected(entry_index) and !state.isTrash()) {
        for (dvui.events()) |*event| {
            if (event.evt == .mouse and event.evt.mouse.action == .release and event.evt.mouse.button == .left and rect.contains(event.evt.mouse.p)) {
                if (Files.Text.init(item.path)) |dest| {
                    action.* = .{ .drop_to_folder = dest };
                } else |_| {}
                state.drag.clear();
                dvui.dragEnd();
                event.handled = true;
                return;
            }
        }
    }

    for (dvui.events()) |*event| {
        if (event.evt != .mouse) continue;
        const mouse = event.evt.mouse;
        if (!rect.contains(mouse.p)) continue;

        item_hit_any.* = true;

        if (mouse.action == .press and mouse.button == .left) {
            state.menu.kind = .none;
            const is_double = state.last_click_index == entry_index and
                frame.now_ms >= state.last_click_ms and
                frame.now_ms - state.last_click_ms < 400;

            if (ctrlHeld(mouse.mod)) {
                state.selection.toggle(entry_index);
            } else if (shiftHeld(mouse.mod)) {
                state.selection.selectRange(entry_index, state.entries.visible.items);
            } else {
                if (!state.selection.isSelected(entry_index)) {
                    state.selection.selectSingle(entry_index);
                }
                if (is_double) {
                    state.last_click_ms = 0;
                    action.* = .{ .open = entry_index };
                    event.handled = true;
                    return;
                }
                state.last_click_ms = frame.now_ms;
                state.last_click_index = entry_index;
                if (!state.isTrash()) {
                    dvui.dragPreStart(mouse.button, mouse.p, .{ .name = "fm_entries" });
                }
            }
            event.handled = true;
            return;
        }

        if (mouse.action == .release and mouse.button == .left and !ctrlHeld(mouse.mod) and !shiftHeld(mouse.mod)) {
            if (state.drag.kind == .none and state.selection.count() > 1 and state.selection.isSelected(entry_index)) {
                state.selection.selectSingle(entry_index);
            }
        }

        if (mouse.action == .press and mouse.button == .right) {
            if (!state.selection.isSelected(entry_index)) {
                state.selection.selectSingle(entry_index);
            }
            const nat = mouse.p.toNatural();
            state.menu.kind = .item;
            state.menu.target_index = entry_index;
            state.menu.at = .{ nat.x, nat.y };
            event.handled = true;
            return;
        }
    }

    // Activate drag state once mouse moves beyond DVUI drag threshold.
    if (state.drag.kind == .none and !state.isTrash() and dvui.dragName("fm_entries")) {
        if (dvui.dragging(dvui.currentWindow().mouse_pt, "fm_entries") != null and state.selection.isSelected(entry_index)) {
            beginEntriesDrag(state);
        }
    }
}

fn beginEntriesDrag(state: *browser.State) void {
    const indices = state.selection.ordered(state.gpa, state.entries.visible.items) catch return;
    defer state.gpa.free(indices);
    if (indices.len == 0) return;

    state.drag.kind = .entries;
    state.drag.count = indices.len;
    state.drag.has_directory = false;
    state.drag.first_dir_path = .{};

    for (indices) |idx| {
        const entry = state.entries.items.items[idx];
        if (entry.kind == .directory and !state.drag.has_directory) {
            state.drag.has_directory = true;
            state.drag.first_dir_path = Files.Text.init(entry.path) catch .{};
        }
    }

    if (indices.len == 1) {
        state.drag.label = Files.Text.init(state.entries.items.items[indices[0]].name) catch .{};
    } else {
        var buf: [64]u8 = undefined;
        const msg = std.fmt.bufPrint(&buf, "{d} 个项目", .{indices.len}) catch "";
        state.drag.label = Files.Text.init(msg) catch .{};
    }
}

fn fileIcon(frame: layout.Frame, item: *const browser.Entry, logical: u32, id: usize, center: bool, alpha: f32) void {
    const size_f: f32 = @floatFromInt(logical);
    var slot = dvui.box(@src(), .{ .dir = .vertical }, .{
        .id_extra = id,
        .min_size_content = .{ .w = size_f, .h = size_f },
        .max_size_content = .{ .w = size_f, .h = size_f },
        .gravity_x = if (center) 0.5 else 0,
        .gravity_y = 0.5,
        .padding = .{},
        .margin = .{},
        .role = .none,
    });
    defer slot.deinit();

    const key = layout.iconKey(item, logical, frame.scale);
    if (frame.icons.get(key)) |image| {
        dvui.renderImage(.{
            .pixels = .{
                .rgba = image.rgba,
                .width = image.width,
                .height = image.height,
                .invalidation = .bytes,
            },
        }, slot.data().contentRectScale(), .{}) catch {};
        return;
    }

    if (frame.icons.awaiting(key)) {
        var skel = dvui.box(@src(), .{}, .{
            .id_extra = id,
            .expand = .both,
            .background = true,
            .color_fill = .{ .color = C.track },
            .corners = .all(10),
            .role = .none,
        });
        skel.deinit();
        return;
    }

    const glyph = if (item.kind == .directory) dvui.entypo.folder else dvui.entypo.document;
    const glyph_color = (if (item.kind == .directory) C.accent else C.muted).opacity(alpha);
    const glyph_size = @min(size_f, if (logical >= 32) @as(f32, 32) else @as(f32, 16));
    dvui.icon(@src(), item.name, glyph, .{}, .{
        .id_extra = id,
        .min_size_content = .all(glyph_size),
        .max_size_content = .all(glyph_size),
        .gravity_x = 0.5,
        .gravity_y = 0.5,
        .padding = .{},
        .margin = .{},
        .color_text = .{ .color = glyph_color },
        .role = .none,
    });
}

fn ctrlHeld(mod: dvui.enums.Mod) bool {
    return mod.control();
}

fn shiftHeld(mod: dvui.enums.Mod) bool {
    return mod.shift();
}
