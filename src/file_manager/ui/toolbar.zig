//! Top navigation toolbar: back/forward/up, clickable/editable breadcrumb, search, view mode, sort, and new folder.
const std = @import("std");
const dvui = @import("dvui");
const Files = @import("file_operations");
const Theme = @import("nalume_ui").theme;
const Components = @import("nalume_ui").components;
const browser = @import("../model/state.zig");
const layout = @import("layout.zig");
const breadcrumb = @import("breadcrumb.zig");

const C = &Theme.colors;
const radii = &Theme.radii;

pub fn render(state: *browser.State, action: *?layout.Action) void {
    var bar = dvui.box(@src(), .{ .dir = .horizontal }, .{
        .id_extra = 200,
        .expand = .horizontal,
        .min_size_content = .{ .h = layout.Metrics.toolbar_height },
        .max_size_content = .height(layout.Metrics.toolbar_height),
        .padding = .{},
        .margin = .{},
        .role = .none,
    });
    defer bar.deinit();

    const can_back = state.history.canBack();
    const can_forward = state.history.canForward();
    const can_up = !state.isTrash() and !std.mem.eql(u8, state.location.path.slice(), "/");

    if (navButton(201, "后退", dvui.entypo.chevron_left, can_back)) action.* = .back;
    if (navButton(202, "前进", dvui.entypo.chevron_right, can_forward)) action.* = .forward;
    if (navButton(203, "上级目录", dvui.entypo.chevron_up, can_up)) action.* = .up;

    breadcrumb.render(state, action);

    if (state.search_open) {
        renderSearchBox(state);
    } else {
        state.search_widget_id = null;
    }

    if (iconToggleButton(210, "搜索", dvui.entypo.magnifying_glass, state.search_open)) {
        state.search_open = !state.search_open;
        if (state.search_open) {
            state.search_needs_focus = true;
        } else {
            state.setQuery("");
        }
    }

    const view_icon = if (state.view_mode == .grid) dvui.entypo.list else dvui.entypo.grid;
    const view_label = if (state.view_mode == .grid) "切换为列表视图" else "切换为网格视图";
    if (iconToggleButton(211, view_label, view_icon, false)) {
        action.* = .{ .set_view_mode = if (state.view_mode == .grid) .list else .grid };
    }

    var sort_data: dvui.WidgetData = undefined;
    if (iconToggleButtonWithData(212, "排序", dvui.entypo.select_arrows, state.menu.kind == .sort, &sort_data, true)) {
        const r = sort_data.borderRectScale().r;
        const scale = dvui.windowNaturalScale();
        state.menu.at = .{ r.x / scale, (r.y + r.h + 4) / scale };
        state.menu.kind = if (state.menu.kind == .sort) .none else .sort;
    }

    if (!state.isTrash()) {
        if (Components.button(@src(), "新建文件夹", .{
            .icon = dvui.entypo.folder,
            .tone = .primary,
            .weight = .bold,
        }, .{
            .id_extra = 213,
            .gravity_y = 0.5,
            .min_size_content = .{ .h = layout.Metrics.toolbar_height },
            .max_size_content = .height(layout.Metrics.toolbar_height),
            .padding = .{ .x = 12, .w = 12 },
            .margin = .{ .x = 6 },
            .tag = "fm-new-folder-btn",
        })) {
            state.startNewFolderDialog();
        }
    }
}

fn renderSearchBox(state: *browser.State) void {
    var box = dvui.box(@src(), .{ .dir = .horizontal }, .{
        .id_extra = 220,
        .gravity_y = 0.5,
        .min_size_content = .{ .w = 190, .h = layout.Metrics.toolbar_height },
        .max_size_content = .{ .w = 190, .h = layout.Metrics.toolbar_height },
        .padding = .{},
        .margin = .{ .w = 6 },
        .role = .none,
    });
    defer box.deinit();

    const font = Theme.font(.control);
    const line_h = font.textHeight();
    const pad_y = @max(2.0, @floor((layout.Metrics.toolbar_height - 2.0 - line_h) / 2.0));

    var data: dvui.WidgetData = undefined;
    const res = Components.textEntry(@src(), .{
        .buffer = &state.search_buffer,
        .placeholder = "筛选当前目录...",
    }, .{
        .id_extra = 221,
        .data_out = &data,
        .expand = .horizontal,
        .gravity_y = 0.5,
        .min_size_content = .{ .h = line_h },
        .padding = .{ .x = 10, .y = pad_y, .w = 10, .h = pad_y },
        .margin = .{},
        .font = font,
        .label = .{ .text = "搜索框" },
        .tag = "fm-search-input",
    });

    state.search_widget_id = @backingInt(data.id);

    if (state.search_needs_focus) {
        dvui.focusWidget(data.id, null, null);
        state.search_needs_focus = false;
    }

    if (res.changed) {
        state.reconcileVisibility();
    }

    for (dvui.events()) |*event| {
        if (event.evt == .key and event.evt.key.action == .down and event.evt.key.code == .escape) {
            if (dvui.focusedWidgetId() == data.id) {
                event.handle(@src(), &data);
                state.search_open = false;
                state.setQuery("");
                break;
            }
        }
    }
}

fn navButton(id: usize, label: []const u8, icon: []const u8, enabled: bool) bool {
    return iconToggleButtonWithData(id, label, icon, false, null, enabled);
}

fn iconToggleButton(id: usize, label: []const u8, icon: []const u8, active: bool) bool {
    return iconToggleButtonWithData(id, label, icon, active, null, true);
}

fn iconToggleButtonWithData(
    id: usize,
    label: []const u8,
    icon: []const u8,
    active: bool,
    data_out: ?*dvui.WidgetData,
    enabled_opt: ?bool,
) bool {
    const enabled = enabled_opt orelse true;
    var local_data: dvui.WidgetData = undefined;
    const out_ptr = data_out orelse &local_data;

    var button: dvui.ButtonWidget = undefined;
    button.init(@src(), .{}, .{
        .id_extra = id,
        .data_out = out_ptr,
        .label = .{ .text = label },
        .tab_index = if (enabled) null else 0,
        .gravity_y = 0.5,
        .min_size_content = .all(layout.Metrics.toolbar_height),
        .max_size_content = .all(layout.Metrics.toolbar_height),
        .padding = .{},
        .margin = .{ .w = 4 },
        .border = .{},
        .corners = .all(radii.control),
        .background = true,
        .color_fill = .{ .color = if (active) C.selected else C.raised },
        .color_fill_hover = .{ .color = if (!enabled) C.raised else if (active) C.selected else C.border },
        .color_fill_press = .{ .color = if (enabled) C.border else C.raised },
        .role = .none,
    });
    defer button.deinit();
    if (enabled) button.processEvents() else if (button.data().accesskit_node()) |node| {
        dvui.AccessKit.nodeSetDisabled(node);
    }
    button.drawBackground();
    dvui.icon(@src(), label, icon, .{}, .{
        .id_extra = id,
        .min_size_content = .all(15),
        .max_size_content = .all(15),
        .gravity_x = 0.5,
        .gravity_y = 0.5,
        .padding = .{},
        .margin = .{},
        .color_text = .{ .color = if (!enabled) C.muted.opacity(0.4) else if (active) C.accent else C.text },
        .role = .none,
    });
    button.drawFocus();
    return enabled and button.clicked();
}
