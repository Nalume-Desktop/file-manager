//! Navigation address bar: clickable breadcrumbs by default, right-click switches to IME path editor.
const std = @import("std");
const dvui = @import("dvui");
const Files = @import("file_operations");
const Theme = @import("nalume_ui").theme;
const Components = @import("nalume_ui").components;
const browser = @import("../model/state.zig");
const layout = @import("layout.zig");

const C = &Theme.colors;
const radii = &Theme.radii;

pub const Segment = struct {
    label: []const u8,
    full_path: []const u8,
};

pub fn splitSegments(path: []const u8, out: []Segment) []Segment {
    if (path.len == 0 or out.len == 0) return out[0..0];
    var count: usize = 0;
    if (path[0] == '/') {
        out[0] = .{ .label = "/", .full_path = "/" };
        count = 1;
    }
    var at: usize = 0;
    while (at < path.len and count < out.len) {
        while (at < path.len and path[at] == '/') at += 1;
        if (at >= path.len) break;
        const start = at;
        while (at < path.len and path[at] != '/') at += 1;
        out[count] = .{ .label = path[start..at], .full_path = path[0..at] };
        count += 1;
    }
    return out[0..count];
}

pub fn render(state: *browser.State, action: *?layout.Action) void {
    if (state.address_edit.active) {
        renderEditMode(state, action);
        return;
    }
    renderBreadcrumbMode(state, action);
}

fn renderEditMode(state: *browser.State, action: *?layout.Action) void {
    var slot = dvui.box(@src(), .{ .dir = .horizontal }, .{
        .id_extra = 300,
        .expand = .horizontal,
        .gravity_y = 0.5,
        .min_size_content = .{ .h = layout.Metrics.toolbar_height },
        .max_size_content = .height(layout.Metrics.toolbar_height),
        .padding = .{},
        .margin = .{ .x = 8, .w = 8 },
        .role = .none,
    });
    defer slot.deinit();

    const font = Theme.font(.control);
    const line_h = font.textHeight();
    const pad_y = @max(2.0, @floor((layout.Metrics.toolbar_height - 2.0 - line_h) / 2.0));

    const just_focused = state.address_edit.needs_focus;
    if (!just_focused and state.address_edit.move_cursor_to_end) {
        state.address_edit.move_cursor_to_end = false;
        const win = dvui.currentWindow();
        const saved_mod = win.modifiers;
        _ = win.addEventKey(.{ .code = .end, .action = .down, .mod = .none }) catch {};
        win.modifiers = saved_mod;
    }

    var entry_data: dvui.WidgetData = undefined;
    const res = Components.textEntry(@src(), .{
        .buffer = &state.address_edit.buffer,
        .placeholder = "输入路径（支持 ~ 或 trash:///），Enter 跳转，Esc 取消",
    }, .{
        .id_extra = 301,
        .data_out = &entry_data,
        .expand = .horizontal,
        .gravity_y = 0.5,
        .min_size_content = .{ .h = line_h },
        .padding = .{ .x = 10, .y = pad_y, .w = 10, .h = pad_y },
        .margin = .{},
        .border = .all(1),
        .color_border = .{ .color = C.accent },
        .corners = .all(radii.control),
        .background = true,
        .color_fill = .{ .color = C.input },
        .font = font,
        .label = .{ .text = "路径输入框" },
        .tag = "fm-address-input",
    });

    if (just_focused) {
        dvui.focusWidget(entry_data.id, null, null);
        state.address_edit.needs_focus = false;
        dvui.refresh(null, @src(), null);
    }

    if (res.enter_pressed) {
        dvui.focusWidget(null, null, null);
        action.* = .{ .navigate_input = state.address_edit.textSlice() };
        return;
    }

    for (dvui.events()) |*event| {
        if (event.evt == .key and event.evt.key.action == .down and event.evt.key.code == .escape) {
            event.handle(@src(), &entry_data);
            dvui.focusWidget(null, null, null);
            state.address_edit.cancel();
            return;
        }
    }

    // Immediately exit edit mode once focus leaves the address bar or the user clicks outside it.
    if (!just_focused) {
        if (dvui.focusedWidgetId() != entry_data.id) {
            state.address_edit.cancel();
            return;
        }
        const entry_rect = entry_data.borderRectScale().r;
        for (dvui.events()) |event| {
            if (event.evt == .mouse and event.evt.mouse.action == .press and !entry_rect.contains(event.evt.mouse.p)) {
                dvui.focusWidget(null, null, null);
                state.address_edit.cancel();
                return;
            }
        }
    }
}

fn renderBreadcrumbMode(state: *browser.State, action: *?layout.Action) void {
    var bar = dvui.box(@src(), .{ .dir = .horizontal }, .{
        .id_extra = 310,
        .expand = .horizontal,
        .gravity_y = 0.5,
        .min_size_content = .{ .h = layout.Metrics.toolbar_height - 2 },
        .max_size_content = .height(layout.Metrics.toolbar_height - 2),
        .padding = .{ .x = 6, .w = 6 },
        .margin = .{ .x = 8, .w = 8 },
        .background = true,
        .color_fill = .{ .color = C.input },
        .border = .all(1),
        .color_border = .{ .color = C.border },
        .corners = .all(radii.control),
        .tag = "fm-breadcrumb-bar",
        .role = .none,
    });
    defer bar.deinit();

    const bar_rect = bar.data().borderRectScale().r;

    if (state.isTrash()) {
        Components.text(@src(), "回收站", C.text, .{
            .id_extra = 311,
            .gravity_y = 0.5,
            .padding = .{ .x = 6, .w = 6 },
            .font = Theme.font(.control).withWeight(.bold),
        });
    } else {
        var seg_buf: [64]Segment = undefined;
        const segs = splitSegments(state.location.path.slice(), &seg_buf);
        const avail_w = bar.data().contentRect().w;
        const visible_start = visibleStartIndex(segs, avail_w);

        if (visible_start > 0) {
            if (crumbButton(312, "…", false)) {
                const pos = bar.data().borderRectScale().r;
                const scale = dvui.windowNaturalScale();
                state.menu.open(.breadcrumb_overflow, .{ pos.x / scale, (pos.y + pos.h + 4) / scale });
            }
            separatorIcon(313);
        }

        for (segs[visible_start..], 0..) |seg, offset| {
            const idx = visible_start + offset;
            if (offset > 0) separatorIcon(320 + idx * 4);
            const is_last = idx + 1 == segs.len;
            if (crumbButton(321 + idx * 4, seg.label, is_last)) {
                if (Files.Text.init(seg.full_path)) |t| {
                    action.* = .{ .navigate = t };
                } else |_| {}
            }
        }
    }

    // Trailing spacer fills remaining width so right-clicking anywhere in the bar works.
    var spacer = dvui.box(@src(), .{ .dir = .horizontal }, .{
        .id_extra = 398,
        .expand = .both,
        .role = .none,
    });
    spacer.deinit();

    for (dvui.events()) |*event| {
        switch (event.evt) {
            .mouse => |mouse| {
                if (mouse.action == .press and mouse.button == .right and bar_rect.contains(mouse.p)) {
                    event.handled = true;
                    state.menu.close();
                    state.address_edit.begin(state.currentLocation());
                    return;
                }
            },
            else => {},
        }
    }
}

fn visibleStartIndex(segs: []const Segment, avail_w: f32) usize {
    if (segs.len <= 2 or avail_w <= 0) return 0;
    const budget = @max(120.0, avail_w - 44.0);
    var used: f32 = 0;
    var start: usize = segs.len;
    while (start > 0) {
        const seg = segs[start - 1];
        const est_w: f32 = @as(f32, @floatFromInt(@min(seg.label.len, 24))) * 8.5 + 28.0;
        if (used + est_w > budget and start < segs.len) break;
        used += est_w;
        start -= 1;
    }
    return start;
}

fn separatorIcon(id: usize) void {
    dvui.icon(@src(), "›", dvui.entypo.chevron_right, .{}, .{
        .id_extra = id,
        .min_size_content = .all(12),
        .max_size_content = .all(12),
        .gravity_y = 0.5,
        .padding = .{},
        .margin = .{ .x = 1, .w = 1 },
        .color_text = .{ .color = C.muted },
        .role = .none,
    });
}

fn crumbButton(id: usize, label: []const u8, current: bool) bool {
    var button: dvui.ButtonWidget = undefined;
    button.init(@src(), .{}, .{
        .id_extra = id,
        .label = .{ .text = label },
        .tab_index = 0,
        .gravity_y = 0.5,
        .min_size_content = .{ .h = 24 },
        .max_size_content = .height(24),
        .padding = .{ .x = 6, .w = 6 },
        .margin = .{},
        .border = .{},
        .corners = .all(6),
        .background = false,
        .color_fill_hover = .{ .color = C.raised },
        .color_fill_press = .{ .color = C.border },
        .role = .none,
    });
    defer button.deinit();
    button.processEvents();
    button.drawBackground();
    Components.text(@src(), label, if (current) C.text else C.muted, .{
        .id_extra = id,
        .gravity_y = 0.5,
        .padding = .{},
        .margin = .{},
        .font = Theme.font(.control).withWeight(if (current) .bold else .normal),
    });
    return button.clicked();
}

test "splitSegments parses root and nested paths cleanly" {
    var buf: [16]Segment = undefined;
    const root_segs = splitSegments("/", &buf);
    try std.testing.expectEqual(@as(usize, 1), root_segs.len);
    try std.testing.expectEqualStrings("/", root_segs[0].label);

    const nested = splitSegments("/home/alice/Projects", &buf);
    try std.testing.expectEqual(@as(usize, 4), nested.len);
    try std.testing.expectEqualStrings("/", nested[0].full_path);
    try std.testing.expectEqualStrings("/home", nested[1].full_path);
    try std.testing.expectEqualStrings("/home/alice", nested[2].full_path);
    try std.testing.expectEqualStrings("/home/alice/Projects", nested[3].full_path);
}
