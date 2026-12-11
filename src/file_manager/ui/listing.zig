//! Main file listing pane: Grid view & aligned 4-column sortable List view (with Trash-specific columns),
//! multi-select (Ctrl/Shift + rubber-band marquee), drag-and-drop (Move / Ctrl+Copy), and blank-area context menu.
const std = @import("std");
const dvui = @import("dvui");
const Files = @import("file_operations");
const Theme = @import("nalume_ui").theme;
const Components = @import("nalume_ui").components;
const browser = @import("../model/state.zig");
const device_mod = @import("../fs/device.zig");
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
        state.marquee.clear();
        renderEmptyState(state, container);
        return;
    }

    const pane_rect = container.data().borderRectScale().r;
    var item_hit_any = false;
    const modal_open = state.dialog.kind != .none;
    const menu_open = state.menu.kind != .none;
    if (modal_open or menu_open) {
        state.marquee.clear();
        if (state.drag.kind == .pending_entries or state.drag.kind == .entries) {
            state.drag.clear();
        }
    } else if (state.marquee.active) {
        const mp = dvui.currentWindow().mouse_pt;
        state.marquee.cur_x = mp.x;
        state.marquee.cur_y = mp.y;
    }

    if (!modal_open and !menu_open and state.drag.kind == .pending_entries and !hasLeftRelease()) {
        const mp = dvui.currentWindow().mouse_pt;
        if (@abs(mp.x - state.drag.start_x) >= 6.0 or @abs(mp.y - state.drag.start_y) >= 6.0) {
            if (!state.isTrash() and state.selection.count() > 0) {
                beginEntriesDrag(state);
            } else {
                state.drag.clear();
            }
        }
    }

    const marquee_rect = activeMarqueeRect(state);
    if (marquee_rect != null) {
        state.selection.clear();
        if (state.marquee.additive) {
            for (state.marquee.base_selected.items) |idx| {
                state.selection.add(idx);
            }
        }
    }

    const has_mouse_event = !modal_open and hasAnyMouseEvent();

    switch (state.view_mode) {
        .grid => renderGrid(state, frame, action, &item_hit_any, marquee_rect, has_mouse_event),
        .list => if (state.isTrash())
            renderTrashList(state, frame, action, &item_hit_any, marquee_rect, has_mouse_event)
        else
            renderList(state, frame, action, &item_hit_any, marquee_rect, has_mouse_event),
    }

    // Update live Ctrl modifier during drag.
    if (state.drag.kind == .entries) {
        for (dvui.events()) |event| {
            switch (event.evt) {
                .mouse => |m| state.drag.copy_mode = m.mod.control(),
                .key => |k| state.drag.copy_mode = k.mod.control(),
                else => {},
            }
        }
    }

    // Blank-area interactions: right-click context menu, left-click clear + rubber-band marquee start.
    if (!modal_open) {
        for (dvui.events()) |*event| {
            if (event.evt != .mouse) continue;
            const mouse = event.evt.mouse;

            if (state.marquee.active) {
                if (mouse.action == .motion) {
                    state.marquee.cur_x = mouse.p.x;
                    state.marquee.cur_y = mouse.p.y;
                } else if (mouse.action == .release and mouse.button == .left) {
                    state.marquee.clear();
                }
                continue;
            }

            if (event.handled or item_hit_any or !pane_rect.contains(mouse.p)) continue;

            if (mouse.action == .press and mouse.button == .right) {
                dvui.focusWidget(null, null, null);
                const nat = mouse.p.toNatural();
                state.menu.open(.background, .{ nat.x, nat.y });
                event.handled = true;
                return;
            }
            if (menu_open or state.drag.isActive()) continue;
            if (mouse.action == .press and mouse.button == .left) {
                dvui.focusWidget(null, null, null);
                state.pending_single_select = null;
                state.drag.clear();
                const additive = ctrlHeld(mouse.mod);
                state.marquee.base_selected.clearRetainingCapacity();
                if (additive) {
                    for (state.entries.visible.items) |idx| {
                        if (state.selection.isSelected(idx)) {
                            state.marquee.base_selected.append(state.gpa, idx) catch {};
                        }
                    }
                } else if (!shiftHeld(mouse.mod)) {
                    state.selection.clear();
                }
                state.marquee.active = true;
                state.marquee.additive = additive;
                state.marquee.start_x = mouse.p.x;
                state.marquee.start_y = mouse.p.y;
                state.marquee.cur_x = mouse.p.x;
                state.marquee.cur_y = mouse.p.y;
            }
        }
    }

    // Draw translucent marquee selection rectangle overlay.
    if (activeMarqueeRect(state)) |mr| {
        mr.fill(.all(4), .{ .color = .{ .color = C.accent.opacity(0.18) } });
        mr.stroke(.all(4), .{ .thickness = 1.5, .color = .{ .color = C.accent.opacity(0.8) } });
    }
}

fn activeMarqueeRect(state: *const browser.State) ?dvui.Rect.Physical {
    if (!state.marquee.active) return null;
    const dx = @abs(state.marquee.cur_x - state.marquee.start_x);
    const dy = @abs(state.marquee.cur_y - state.marquee.start_y);
    if (dx < 6 and dy < 6) return null;
    return .{
        .x = @min(state.marquee.start_x, state.marquee.cur_x),
        .y = @min(state.marquee.start_y, state.marquee.cur_y),
        .w = dx,
        .h = dy,
    };
}

fn rectsIntersect(a: dvui.Rect.Physical, b: dvui.Rect.Physical) bool {
    return a.x < b.x + b.w and a.x + a.w > b.x and a.y < b.y + b.h and a.y + a.h > b.y;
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

    if (state.dialog.kind != .none) return;
    const pane_rect = container.data().borderRectScale().r;
    for (dvui.events()) |*event| {
        if (event.handled) continue;
        if (event.evt == .mouse and event.evt.mouse.action == .press and event.evt.mouse.button == .right and pane_rect.contains(event.evt.mouse.p)) {
            dvui.focusWidget(null, null, null);
            const nat = event.evt.mouse.p.toNatural();
            state.menu.open(.background, .{ nat.x, nat.y });
            event.handled = true;
            return;
        }
    }
}

const RowRange = struct { start: usize, end: usize };

fn visibleRowRange(total_rows: usize, row_h: f32, scroll_y: f32, viewport_h: f32) RowRange {
    if (total_rows == 0 or row_h <= 0) return .{ .start = 0, .end = 0 };
    const overscan: usize = 2;
    const clamped_y = @max(0.0, scroll_y);
    const eff_h = if (viewport_h > 1.0) viewport_h else 900.0;
    const raw_start: usize = @intFromFloat(@floor(clamped_y / row_h));
    const raw_end: usize = @intFromFloat(@ceil((clamped_y + eff_h) / row_h));
    const start = raw_start -| overscan;
    const end = @min(total_rows, raw_end + overscan);
    return .{ .start = @min(start, end), .end = end };
}

fn renderSpacer(id: usize, height: f32) void {
    if (height <= 0.0) return;
    var sp = dvui.box(@src(), .{}, .{
        .id_extra = id,
        .expand = .horizontal,
        .min_size_content = .{ .h = height },
        .max_size_content = .height(height),
        .padding = .{},
        .margin = .{},
        .role = .none,
    });
    sp.deinit();
}

fn itemRectId(scroll_data: *dvui.WidgetData, entry_index: usize) dvui.Id {
    return scroll_data.id.update(std.mem.asBytes(&entry_index));
}

fn hasAnyMouseEvent() bool {
    for (dvui.events()) |event| {
        if (event.evt == .mouse) return true;
    }
    return false;
}

fn hasLeftRelease() bool {
    for (dvui.events()) |event| {
        if (event.evt == .mouse and event.evt.mouse.action == .release and event.evt.mouse.button == .left) {
            return true;
        }
    }
    return false;
}

fn renderGrid(
    state: *browser.State,
    frame: layout.Frame,
    action: *?layout.Action,
    item_hit_any: *bool,
    marquee_rect: ?dvui.Rect.Physical,
    has_mouse_event: bool,
) void {
    const avail_w = @max(
        layout.Metrics.tile_width + layout.Metrics.tile_gap,
        dvui.windowRect().w - layout.Metrics.sidebar_width - layout.Metrics.window_padding * 2 - layout.Metrics.card_gap - layout.Metrics.content_padding * 2 - 16,
    );
    const cell_w = layout.Metrics.tile_width + layout.Metrics.tile_gap;
    const cols = @max(1, @as(usize, @intFromFloat(@floor(avail_w / cell_w))));
    state.grid_columns = cols;

    var scroll = dvui.scrollArea(@src(), .{
        .scroll_info = frame.listing_scroll,
        .vertical = .auto,
        .horizontal = .none,
    }, .{
        .id_extra = 410,
        .expand = .both,
        .padding = .{},
        .margin = .{},
        .role = .none,
    });
    defer scroll.deinit();

    const scroll_data = scroll.data();
    const visible = state.entries.visible.items;
    const total_rows = (visible.len + cols - 1) / cols;
    const row_h = layout.Metrics.tile_height + layout.Metrics.tile_gap;
    const range = visibleRowRange(total_rows, row_h, frame.listing_scroll.viewport.y, frame.listing_scroll.viewport.h);
    const icon_scale = @max(frame.scale, @as(u32, @intFromFloat(@ceil(std.math.clamp(dvui.windowNaturalScale(), 1.0, 8.0)))));

    renderSpacer(412, @as(f32, @floatFromInt(range.start)) * row_h);

    var row_idx = range.start;
    while (row_idx < range.end) : (row_idx += 1) {
        var row_box = dvui.box(@src(), .{ .dir = .horizontal }, .{
            .id_extra = 415 + row_idx,
            .expand = .horizontal,
            .min_size_content = .{ .h = row_h },
            .max_size_content = .height(row_h),
            .padding = .{ .x = 4, .w = 4 },
            .margin = .{},
            .role = .none,
        });
        defer row_box.deinit();

        const row_start = row_idx * cols;
        const row_end = @min(visible.len, row_start + cols);
        var vis_idx = row_start;
        while (vis_idx < row_end) : (vis_idx += 1) {
            const entry_index = visible[vis_idx];
            const item = &state.entries.items.items[entry_index];
            const rect_id = itemRectId(scroll_data, entry_index);
            const prev_rect = dvui.dataGet(null, rect_id, "fm_r", dvui.Rect.Physical);
            if (marquee_rect) |mr| {
                if (prev_rect) |pr| {
                    if (rectsIntersect(pr, mr)) {
                        state.selection.add(entry_index);
                    }
                }
            }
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
                .color_fill = .{ .color = if (selected) C.selected else C.selected.opacity(0.28) },
                .border = .{},
                .corners = .all(radii.control),
                .role = .none,
            });
            {
                defer tile.deinit();
                const icon_alpha: f32 = (if (is_cut) @as(f32, 0.45) else @as(f32, 1.0)) * (if (item.broken_link) @as(f32, 0.55) else @as(f32, 1.0));
                const is_mount_point = item.kind == .directory and state.volumes.findByMountPoint(item.path) != null;
                fileIcon(frame, item, @intFromFloat(layout.Metrics.grid_icon_size), icon_scale, 2000 + entry_index, true, 0, icon_alpha, is_mount_point);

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
                    .font = Theme.font(.caption),
                    .color_text = .{ .color = (if (selected) C.accent else C.text).opacity(icon_alpha) },
                });
            }

            const item_rect = tile_data.borderRectScale().r;
            dvui.dataSet(null, rect_id, "fm_r", item_rect);
            if (drop_hover) {
                const active_target = item_rect.contains(dvui.currentWindow().mouse_pt);
                item_rect.stroke(.all(radii.control), .{
                    .thickness = if (active_target) 1.5 else 1.0,
                    .color = .{ .color = if (active_target) C.accent else C.accent.opacity(0.45) },
                });
            }
            if (marquee_rect) |mr| {
                if (prev_rect == null and rectsIntersect(item_rect, mr)) {
                    state.selection.add(entry_index);
                    dvui.refresh(null, @src(), null);
                }
            }
            if (has_mouse_event or state.drag.kind != .none) {
                handleItemEvents(state, frame, action, entry_index, vis_idx, item, item_rect, item_hit_any);
            }
        }
    }

    renderSpacer(413, @as(f32, @floatFromInt(total_rows - range.end)) * row_h);
}

fn renderList(
    state: *browser.State,
    frame: layout.Frame,
    action: *?layout.Action,
    item_hit_any: *bool,
    marquee_rect: ?dvui.Rect.Physical,
    has_mouse_event: bool,
) void {
    state.grid_columns = 1;
    const avail_w = dvui.windowRect().w - layout.Metrics.sidebar_width - layout.Metrics.window_padding * 2 - layout.Metrics.card_gap - layout.Metrics.content_padding * 2;
    const cols = layout.ColumnLayout.compute(@max(320.0, avail_w));

    renderListHeader(state, cols, action);

    var scroll = dvui.scrollArea(@src(), .{
        .scroll_info = frame.listing_scroll,
        .vertical = .auto,
        .horizontal = .none,
    }, .{
        .id_extra = 450,
        .expand = .both,
        .padding = .{},
        .margin = .{},
        .role = .none,
    });
    defer scroll.deinit();

    const scroll_data = scroll.data();
    const visible = state.entries.visible.items;
    const row_h = layout.Metrics.list_row_height + 1.0;
    const range = visibleRowRange(visible.len, row_h, frame.listing_scroll.viewport.y, frame.listing_scroll.viewport.h);
    const icon_scale = @max(frame.scale, @as(u32, @intFromFloat(@ceil(std.math.clamp(dvui.windowNaturalScale(), 1.0, 8.0)))));

    renderSpacer(451, @as(f32, @floatFromInt(range.start)) * row_h);

    var vis_idx = range.start;
    while (vis_idx < range.end) : (vis_idx += 1) {
        const entry_index = visible[vis_idx];
        const item = &state.entries.items.items[entry_index];
        const rect_id = itemRectId(scroll_data, entry_index);
        const prev_rect = dvui.dataGet(null, rect_id, "fm_r", dvui.Rect.Physical);
        if (marquee_rect) |mr| {
            if (prev_rect) |pr| {
                if (rectsIntersect(pr, mr)) {
                    state.selection.add(entry_index);
                }
            }
        }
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
            .color_fill = .{ .color = if (selected) C.selected else C.selected.opacity(0.28) },
            .border = .{},
            .corners = .all(radii.control),
            .role = .none,
        });
        {
            defer row.deinit();
            const alpha: f32 = (if (is_cut) @as(f32, 0.45) else @as(f32, 1.0)) * (if (item.broken_link) @as(f32, 0.55) else @as(f32, 1.0));
            const is_mount_point = item.kind == .directory and state.volumes.findByMountPoint(item.path) != null;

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
                fileIcon(frame, item, @intFromFloat(layout.Metrics.list_icon_size), icon_scale, 7000 + entry_index, true, 0.5, alpha, is_mount_point);
            }

            // Column 2: Name
            dvui.labelNoFmt(@src(), item.name, .{ .ellipsize = true, .align_y = 0.5 }, .{
                .id_extra = 8000 + entry_index,
                .min_size_content = .{ .w = cols.name_w },
                .max_size_content = .width(cols.name_w),
                .expand = .horizontal,
                .gravity_y = 0.5,
                .margin = .{ .w = layout.ColumnLayout.gap },
                .font = Theme.font(.control),
                .color_text = .{ .color = (if (selected) C.accent else C.text).opacity(alpha) },
            });

            // Column 3: Size (or major, minor for Linux block/char device nodes)
            var sbuf: [32]u8 = undefined;
            const size_str: []const u8 = if (item.kind == .directory)
                "—"
            else if (device_mod.isDevice(item.kind))
                if (item.has_dev_num) device_mod.formatDevNum(item.dev_major, item.dev_minor, &sbuf) else "—"
            else if (device_mod.isSpecial(item.kind))
                "—"
            else
                layout.formatSize(item.size, &sbuf);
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
            const kind_text = if (item.broken_link) "断链" else browser.State.kindLabel(item.kind);
            const kind_color = if (item.broken_link) dvui.Color{ .r = 220, .g = 38, .b = 38, .a = 255 } else C.muted;
            dvui.labelNoFmt(@src(), kind_text, .{ .align_x = 0, .align_y = 0.5 }, .{
                .id_extra = 11000 + entry_index,
                .min_size_content = .{ .w = layout.ColumnLayout.kind_w },
                .max_size_content = .width(layout.ColumnLayout.kind_w),
                .gravity_y = 0.5,
                .font = Theme.font(.caption),
                .color_text = .{ .color = kind_color.opacity(alpha) },
            });
        }

        const item_rect = row_data.borderRectScale().r;
        dvui.dataSet(null, rect_id, "fm_r", item_rect);
        if (drop_hover) {
            const active_target = item_rect.contains(dvui.currentWindow().mouse_pt);
            item_rect.stroke(.all(radii.control), .{
                .thickness = if (active_target) 1.5 else 1.0,
                .color = .{ .color = if (active_target) C.accent else C.accent.opacity(0.45) },
            });
        }
        if (marquee_rect) |mr| {
            if (prev_rect == null and rectsIntersect(item_rect, mr)) {
                state.selection.add(entry_index);
                dvui.refresh(null, @src(), null);
            }
        }
        if (has_mouse_event or state.drag.kind != .none) {
            handleItemEvents(state, frame, action, entry_index, vis_idx, item, item_rect, item_hit_any);
        }
    }

    renderSpacer(452, @as(f32, @floatFromInt(visible.len - range.end)) * row_h);
}

fn renderTrashList(
    state: *browser.State,
    frame: layout.Frame,
    action: *?layout.Action,
    item_hit_any: *bool,
    marquee_rect: ?dvui.Rect.Physical,
    has_mouse_event: bool,
) void {
    state.grid_columns = 1;
    const avail_w = dvui.windowRect().w - layout.Metrics.sidebar_width - layout.Metrics.window_padding * 2 - layout.Metrics.card_gap - layout.Metrics.content_padding * 2;
    const cols = layout.TrashColumnLayout.compute(@max(320.0, avail_w));

    // Trash list header
    {
        var hdr = dvui.box(@src(), .{ .dir = .horizontal }, .{
            .id_extra = 460,
            .expand = .horizontal,
            .min_size_content = .{ .h = 28 },
            .max_size_content = .height(28),
            .padding = .{ .x = layout.TrashColumnLayout.row_pad_x, .w = layout.TrashColumnLayout.row_pad_x },
            .margin = .{ .h = 4 },
            .background = true,
            .color_fill = .{ .color = C.raised },
            .corners = .all(6),
            .role = .none,
        });
        defer hdr.deinit();

        var spacer = dvui.box(@src(), .{}, .{
            .id_extra = 461,
            .min_size_content = .{ .w = layout.TrashColumnLayout.icon_w },
            .max_size_content = .width(layout.TrashColumnLayout.icon_w),
            .margin = .{ .w = layout.TrashColumnLayout.gap },
            .role = .none,
        });
        spacer.deinit();

        if (headerSortButton(462, "名称", .name, state.sort, state.descending, cols.name_w, 0, true)) {
            triggerHeaderSort(state, .name, action);
        }
        dvui.labelNoFmt(@src(), "原位置", .{ .align_x = 0, .align_y = 0.5 }, .{
            .id_extra = 463,
            .min_size_content = .{ .w = cols.origin_w },
            .max_size_content = .width(cols.origin_w),
            .gravity_y = 0.5,
            .margin = .{ .w = layout.TrashColumnLayout.gap },
            .font = Theme.font(.caption),
            .color_text = .{ .color = C.muted },
        });
        if (headerSortButton(464, "删除时间", .modified, state.sort, state.descending, layout.TrashColumnLayout.deleted_w, 0, false)) {
            triggerHeaderSort(state, .modified, action);
        }
        if (headerSortButton(465, "大小", .size, state.sort, state.descending, layout.TrashColumnLayout.size_w, 1.0, false)) {
            triggerHeaderSort(state, .size, action);
        }
    }

    var scroll = dvui.scrollArea(@src(), .{
        .scroll_info = frame.listing_scroll,
        .vertical = .auto,
        .horizontal = .none,
    }, .{
        .id_extra = 470,
        .expand = .both,
        .padding = .{},
        .margin = .{},
        .role = .none,
    });
    defer scroll.deinit();

    const scroll_data = scroll.data();
    const visible = state.entries.visible.items;
    const row_h = layout.Metrics.list_row_height + 1.0;
    const range = visibleRowRange(visible.len, row_h, frame.listing_scroll.viewport.y, frame.listing_scroll.viewport.h);
    const icon_scale = @max(frame.scale, @as(u32, @intFromFloat(@ceil(std.math.clamp(dvui.windowNaturalScale(), 1.0, 8.0)))));

    renderSpacer(471, @as(f32, @floatFromInt(range.start)) * row_h);

    var vis_idx = range.start;
    while (vis_idx < range.end) : (vis_idx += 1) {
        const entry_index = visible[vis_idx];
        const item = &state.entries.items.items[entry_index];
        const rect_id = itemRectId(scroll_data, entry_index);
        const prev_rect = dvui.dataGet(null, rect_id, "fm_r", dvui.Rect.Physical);
        if (marquee_rect) |mr| {
            if (prev_rect) |pr| {
                if (rectsIntersect(pr, mr)) {
                    state.selection.add(entry_index);
                }
            }
        }
        const selected = state.selection.isSelected(entry_index);

        var row_data: dvui.WidgetData = undefined;
        var row = dvui.box(@src(), .{ .dir = .horizontal }, .{
            .id_extra = 12000 + entry_index,
            .data_out = &row_data,
            .expand = .horizontal,
            .min_size_content = .{ .h = layout.Metrics.list_row_height },
            .max_size_content = .height(layout.Metrics.list_row_height),
            .padding = .{ .x = layout.TrashColumnLayout.row_pad_x, .w = layout.TrashColumnLayout.row_pad_x },
            .margin = .{ .h = 1 },
            .background = selected,
            .color_fill = .{ .color = C.selected },
            .corners = .all(radii.control),
            .role = .none,
        });
        {
            defer row.deinit();

            {
                var icon_cell = dvui.box(@src(), .{ .dir = .horizontal }, .{
                    .id_extra = 13000 + entry_index,
                    .min_size_content = .{ .w = layout.TrashColumnLayout.icon_w },
                    .max_size_content = .width(layout.TrashColumnLayout.icon_w),
                    .gravity_y = 0.5,
                    .margin = .{ .w = layout.TrashColumnLayout.gap },
                    .role = .none,
                });
                defer icon_cell.deinit();
                fileIcon(frame, item, @intFromFloat(layout.Metrics.list_icon_size), icon_scale, 14000 + entry_index, true, 0.5, 1.0, false);
            }

            dvui.labelNoFmt(@src(), item.name, .{ .ellipsize = true, .align_y = 0.5 }, .{
                .id_extra = 15000 + entry_index,
                .min_size_content = .{ .w = cols.name_w },
                .max_size_content = .width(cols.name_w),
                .expand = .horizontal,
                .gravity_y = 0.5,
                .margin = .{ .w = layout.TrashColumnLayout.gap },
                .font = Theme.font(.control),
                .color_text = .{ .color = if (selected) C.accent else C.text },
            });

            const origin = if (item.original_path.len > 0) item.original_path else "—";
            dvui.labelNoFmt(@src(), origin, .{ .ellipsize = true, .align_y = 0.5 }, .{
                .id_extra = 16000 + entry_index,
                .min_size_content = .{ .w = cols.origin_w },
                .max_size_content = .width(cols.origin_w),
                .gravity_y = 0.5,
                .margin = .{ .w = layout.TrashColumnLayout.gap },
                .font = Theme.font(.caption),
                .color_text = .{ .color = C.muted },
            });

            const del_at = if (item.deleted_at.len > 0) item.deleted_at else "—";
            dvui.labelNoFmt(@src(), del_at, .{ .ellipsize = true, .align_y = 0.5 }, .{
                .id_extra = 17000 + entry_index,
                .min_size_content = .{ .w = layout.TrashColumnLayout.deleted_w },
                .max_size_content = .width(layout.TrashColumnLayout.deleted_w),
                .gravity_y = 0.5,
                .margin = .{ .w = layout.TrashColumnLayout.gap },
                .font = Theme.font(.caption),
                .color_text = .{ .color = C.muted },
            });

            var sbuf: [32]u8 = undefined;
            const size_str: []const u8 = if (item.kind == .directory) "—" else layout.formatSize(item.size, &sbuf);
            dvui.labelNoFmt(@src(), size_str, .{ .align_x = 1.0, .align_y = 0.5 }, .{
                .id_extra = 18000 + entry_index,
                .min_size_content = .{ .w = layout.TrashColumnLayout.size_w },
                .max_size_content = .width(layout.TrashColumnLayout.size_w),
                .gravity_y = 0.5,
                .font = Theme.font(.caption),
                .color_text = .{ .color = C.muted },
            });
        }

        const item_rect = row_data.borderRectScale().r;
        dvui.dataSet(null, rect_id, "fm_r", item_rect);
        if (marquee_rect) |mr| {
            if (prev_rect == null and rectsIntersect(item_rect, mr)) {
                state.selection.add(entry_index);
                dvui.refresh(null, @src(), null);
            }
        }
        if (has_mouse_event or state.drag.kind != .none) {
            handleItemEvents(state, frame, action, entry_index, vis_idx, item, item_rect, item_hit_any);
        }
    }

    renderSpacer(472, @as(f32, @floatFromInt(visible.len - range.end)) * row_h);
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
    if (state.marquee.active) return;

    if (state.drag.kind == .entries and item.kind == .directory and !state.selection.isSelected(entry_index) and !state.isTrash()) {
        for (dvui.events()) |*event| {
            if (event.evt == .mouse and event.evt.mouse.action == .release and event.evt.mouse.button == .left and rect.contains(event.evt.mouse.p)) {
                if (Files.Text.init(item.path)) |dest| {
                    action.* = if (state.drag.copy_mode) .{ .drop_copy_to_folder = dest } else .{ .drop_to_folder = dest };
                } else |_| {}
                state.drag.clear();
                event.handled = true;
                return;
            }
        }
    }

    const menu_open = state.menu.kind != .none;
    for (dvui.events()) |*event| {
        if (event.handled or event.evt != .mouse) continue;
        const mouse = event.evt.mouse;
        if (!rect.contains(mouse.p)) continue;

        if (mouse.action == .press) {
            item_hit_any.* = true;
        }

        if (mouse.action == .press and mouse.button == .right) {
            dvui.focusWidget(null, null, null);
            state.pending_single_select = null;
            if (!state.selection.isSelected(entry_index)) {
                state.selection.selectSingle(entry_index);
            }
            const nat = mouse.p.toNatural();
            state.menu.open(.item, .{ nat.x, nat.y });
            state.menu.target_index = entry_index;
            event.handled = true;
            return;
        }

        if (menu_open) continue;

        if (mouse.action == .press and mouse.button == .middle and item.kind == .directory and !state.isTrash()) {
            dvui.focusWidget(null, null, null);
            if (Files.Text.init(item.path)) |p| action.* = .{ .open_in_new_tab = p } else |_| {}
            event.handled = true;
            return;
        }

        if (mouse.action == .press and mouse.button == .left) {
            dvui.focusWidget(null, null, null);
            state.menu.close();
            state.pending_single_select = null;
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
                } else if (state.selection.count() > 1) {
                    state.pending_single_select = entry_index;
                }
                if (is_double) {
                    state.last_click_ms = 0;
                    state.pending_single_select = null;
                    action.* = .{ .open = entry_index };
                    event.handled = true;
                    return;
                }
                state.last_click_ms = frame.now_ms;
                state.last_click_index = entry_index;
                if (!state.isTrash() and !device_mod.isSpecial(item.kind)) {
                    state.drag.clear();
                    state.drag.kind = .pending_entries;
                    state.drag.start_x = mouse.p.x;
                    state.drag.start_y = mouse.p.y;
                    state.drag.copy_mode = ctrlHeld(mouse.mod);
                }
            }
            event.handled = true;
            return;
        }

        if (mouse.action == .release and mouse.button == .left) {
            const pending = state.pending_single_select;
            state.pending_single_select = null;
            if (pending == entry_index and !state.drag.isActive() and !state.marquee.active and state.selection.count() > 1 and state.selection.isSelected(entry_index)) {
                state.selection.selectSingle(entry_index);
            }
        }
    }
}

fn beginEntriesDrag(state: *browser.State) void {
    state.pending_single_select = null;
    const indices = state.selection.ordered(state.gpa, state.entries.visible.items) catch return;
    defer state.gpa.free(indices);
    if (indices.len == 0) return;

    var draggable_count: usize = 0;
    var single_name: []const u8 = "";
    state.drag.has_directory = false;
    state.drag.first_dir_path = .{};
    state.drag.copy_mode = false;

    for (indices) |idx| {
        const entry = state.entries.items.items[idx];
        if (device_mod.isSpecial(entry.kind)) continue;
        draggable_count += 1;
        single_name = entry.name;
        if (entry.kind == .directory and !state.drag.has_directory) {
            state.drag.has_directory = true;
            state.drag.first_dir_path = Files.Text.init(entry.path) catch .{};
        }
    }
    if (draggable_count == 0) {
        state.drag.clear();
        return;
    }

    state.drag.kind = .entries;
    state.drag.count = draggable_count;

    if (draggable_count == 1) {
        state.drag.label = Files.Text.init(single_name) catch .{};
    } else {
        var buf: [64]u8 = undefined;
        const msg = std.fmt.bufPrint(&buf, "{d} 个项目", .{draggable_count}) catch "";
        state.drag.label = Files.Text.init(msg) catch .{};
    }
}

fn aspectFitRect(bounds: dvui.RectScale, width: u32, height: u32) dvui.RectScale {
    if (width == 0 or height == 0 or bounds.r.empty()) return bounds;
    const w: f32 = @floatFromInt(width);
    const h: f32 = @floatFromInt(height);
    const scale = @min(bounds.r.w / w, bounds.r.h / h);
    const out_w = @round(w * scale);
    const out_h = @round(h * scale);
    return .{
        .s = bounds.s,
        .r = .{
            .x = @round(bounds.r.x + (bounds.r.w - out_w) / 2.0),
            .y = @round(bounds.r.y + (bounds.r.h - out_h) / 2.0),
            .w = out_w,
            .h = out_h,
        },
    };
}

fn fileIcon(frame: layout.Frame, item: *const browser.Entry, logical: u32, scale: u32, id: usize, center: bool, gravity_y: f32, alpha: f32, is_mount_point: bool) void {
    const size_f: f32 = @floatFromInt(logical);
    var slot = dvui.overlay(@src(), .{
        .id_extra = id,
        .min_size_content = .{ .w = size_f, .h = size_f },
        .max_size_content = .{ .w = size_f, .h = size_f },
        .gravity_x = if (center) 0.5 else 0,
        .gravity_y = gravity_y,
        .padding = .{},
        .margin = .{},
        .role = .none,
    });
    defer slot.deinit();

    if (device_mod.isSpecial(item.kind)) {
        renderSpecialFileBadge(item.kind, item.name, size_f, logical, id, alpha);
        return;
    }

    const key = layout.iconKey(item, logical, scale);
    if (frame.icons.get(key)) |image| {
        const dest = aspectFitRect(slot.data().contentRectScale(), image.width, image.height);
        dvui.renderImage(.{
            .pixels = .{
                .rgba = image.rgba,
                .width = image.width,
                .height = image.height,
                .invalidation = .bytes,
            },
        }, dest, .{
            .colormod = .{ .r = 255, .g = 255, .b = 255, .a = @intFromFloat(@round(std.math.clamp(alpha, 0.0, 1.0) * 255.0)) },
        }) catch {};
    } else if (frame.icons.awaiting(key)) {
        var skel = dvui.box(@src(), .{}, .{
            .id_extra = id,
            .expand = .both,
            .background = true,
            .color_fill = .{ .color = C.track },
            .corners = .all(10),
            .role = .none,
        });
        skel.deinit();
    } else {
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

    if (item.broken_link) {
        renderCornerBadge(logical, id, dvui.entypo.circle_with_cross, .{ .r = 220, .g = 38, .b = 38, .a = 255 }, alpha);
    } else if (item.kind == .sym_link) {
        renderCornerBadge(logical, id, dvui.entypo.forward, C.accent, alpha);
    } else if (is_mount_point) {
        renderCornerBadge(logical, id, dvui.entypo.drive, C.accent, alpha);
    } else if (item.inaccessible) {
        renderCornerBadge(logical, id, dvui.entypo.lock, .{ .r = 217, .g = 119, .b = 6, .a = 255 }, alpha);
    }
}

fn renderCornerBadge(logical: u32, id: usize, glyph: []const u8, tint: dvui.Color, alpha: f32) void {
    const is_large = logical >= 32;
    const badge_size: f32 = if (is_large) 16.0 else 10.0;
    const glyph_size: f32 = if (is_large) 10.0 else 6.0;
    const corner_r: f32 = if (is_large) 5.0 else 3.0;

    var badge = dvui.box(@src(), .{ .dir = .vertical }, .{
        .id_extra = id + 50_000,
        .min_size_content = .{ .w = badge_size, .h = badge_size },
        .max_size_content = .{ .w = badge_size, .h = badge_size },
        .gravity_x = 1.0,
        .gravity_y = 1.0,
        .padding = .{},
        .margin = .{},
        .background = true,
        .color_fill = .{ .color = C.surface.opacity(0.95) },
        .border = .all(1),
        .color_border = .{ .color = tint.opacity(0.65 * alpha) },
        .corners = .all(corner_r),
        .role = .none,
    });
    defer badge.deinit();

    dvui.icon(@src(), "badge", glyph, .{}, .{
        .id_extra = id + 50_000,
        .min_size_content = .all(glyph_size),
        .max_size_content = .all(glyph_size),
        .gravity_x = 0.5,
        .gravity_y = 0.5,
        .padding = .{},
        .margin = .{},
        .color_text = .{ .color = tint.opacity(alpha) },
        .role = .none,
    });
}

fn renderSpecialFileBadge(kind: std.Io.File.Kind, name: []const u8, size_f: f32, logical: u32, id: usize, alpha: f32) void {
    const style: struct { glyph: []const u8, tint: dvui.Color } = switch (kind) {
        .block_device => .{ .glyph = dvui.entypo.drive, .tint = C.accent },
        .character_device => .{ .glyph = dvui.entypo.cog, .tint = .{ .r = 217, .g = 119, .b = 6, .a = 255 } },
        .named_pipe => .{ .glyph = dvui.entypo.swap, .tint = .{ .r = 13, .g = 148, .b = 136, .a = 255 } },
        .unix_domain_socket => .{ .glyph = dvui.entypo.link, .tint = .{ .r = 124, .g = 58, .b = 237, .a = 255 } },
        else => .{ .glyph = dvui.entypo.document, .tint = C.muted },
    };
    const is_large = logical >= 32;
    const badge_size = if (is_large) @min(size_f, 44.0) else size_f;
    const glyph_size: f32 = if (is_large) 22.0 else 13.0;
    const corner_r: f32 = if (is_large) 10.0 else 5.0;

    var badge = dvui.box(@src(), .{ .dir = .vertical }, .{
        .id_extra = id,
        .min_size_content = .{ .w = badge_size, .h = badge_size },
        .max_size_content = .{ .w = badge_size, .h = badge_size },
        .gravity_x = 0.5,
        .gravity_y = 0.5,
        .padding = .{},
        .margin = .{},
        .background = true,
        .color_fill = .{ .color = style.tint.opacity(0.14 * alpha) },
        .border = .all(1),
        .color_border = .{ .color = style.tint.opacity(0.32 * alpha) },
        .corners = .all(corner_r),
        .role = .none,
    });
    defer badge.deinit();

    dvui.icon(@src(), name, style.glyph, .{}, .{
        .id_extra = id,
        .min_size_content = .all(glyph_size),
        .max_size_content = .all(glyph_size),
        .gravity_x = 0.5,
        .gravity_y = 0.5,
        .padding = .{},
        .margin = .{},
        .color_text = .{ .color = style.tint.opacity(alpha) },
        .role = .none,
    });
}

fn ctrlHeld(mod: dvui.enums.Mod) bool {
    return mod.control();
}

fn shiftHeld(mod: dvui.enums.Mod) bool {
    return mod.shift();
}

test "visibleRowRange clamps overscan window to total rows" {
    const top = visibleRowRange(1000, 37.0, 0.0, 370.0);
    try std.testing.expectEqual(@as(usize, 0), top.start);
    try std.testing.expectEqual(@as(usize, 12), top.end);

    const mid = visibleRowRange(1000, 37.0, 3700.0, 370.0);
    try std.testing.expectEqual(@as(usize, 98), mid.start);
    try std.testing.expectEqual(@as(usize, 112), mid.end);

    const bottom = visibleRowRange(10, 37.0, 300.0, 370.0);
    try std.testing.expectEqual(@as(usize, 6), bottom.start);
    try std.testing.expectEqual(@as(usize, 10), bottom.end);

    const empty = visibleRowRange(0, 37.0, 0.0, 370.0);
    try std.testing.expectEqual(@as(usize, 0), empty.start);
    try std.testing.expectEqual(@as(usize, 0), empty.end);
}
