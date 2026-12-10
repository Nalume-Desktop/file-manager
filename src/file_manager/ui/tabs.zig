//! Horizontal tab strip rendered above the toolbar when multiple tabs are open.
const std = @import("std");
const dvui = @import("dvui");
const Theme = @import("nalume_ui").theme;
const Components = @import("nalume_ui").components;
const browser = @import("../model/state.zig");
const layout = @import("layout.zig");

const C = &Theme.colors;
const radii = &Theme.radii;

pub fn render(state: *browser.State, action: *?layout.Action) void {
    if (state.tabs.count() <= 1) return;

    var bar = dvui.box(@src(), .{ .dir = .horizontal }, .{
        .id_extra = 160,
        .expand = .horizontal,
        .min_size_content = .{ .h = 30 },
        .max_size_content = .height(30),
        .padding = .{ .x = 2, .w = 2 },
        .margin = .{ .h = 6 },
        .tag = "fm-tab-strip",
        .role = .none,
    });
    defer bar.deinit();

    const tabs = state.tabs.slice();
    for (tabs, 0..) |tab, idx| {
        const active = idx == state.tabs.active;
        var tab_data: dvui.WidgetData = undefined;
        var chip = dvui.box(@src(), .{ .dir = .horizontal }, .{
            .id_extra = 165 + idx * 4,
            .data_out = &tab_data,
            .min_size_content = .{ .w = 96, .h = 28 },
            .max_size_content = .{ .w = 180, .h = 28 },
            .gravity_y = 0.5,
            .padding = .{ .x = 10, .w = 6 },
            .margin = .{ .w = 4 },
            .background = true,
            .color_fill = .{ .color = if (active) C.selected else C.raised },
            .border = if (active) .all(1) else .{},
            .color_border = .{ .color = C.accent.opacity(0.6) },
            .corners = .all(radii.control),
            .role = .none,
        });
        {
            defer chip.deinit();

            const icon_glyph = if (tab.location.scheme == .trash) dvui.entypo.trash else dvui.entypo.folder;
            dvui.icon(@src(), tab.title.slice(), icon_glyph, .{}, .{
                .id_extra = 166 + idx * 4,
                .min_size_content = .all(13),
                .max_size_content = .all(13),
                .gravity_y = 0.5,
                .margin = .{ .w = 6 },
                .color_text = .{ .color = if (active) C.accent else C.muted },
                .role = .none,
            });

            dvui.labelNoFmt(@src(), tab.title.slice(), .{ .ellipsize = true, .align_y = 0.5 }, .{
                .id_extra = 167 + idx * 4,
                .expand = .horizontal,
                .gravity_y = 0.5,
                .padding = .{},
                .margin = .{ .w = 4 },
                .font = Theme.font(.caption).withWeight(if (active) .bold else .normal),
                .color_text = .{ .color = if (active) C.accent else C.text },
            });

            var close_btn: dvui.ButtonWidget = undefined;
            close_btn.init(@src(), .{}, .{
                .id_extra = 168 + idx * 4,
                .label = .{ .text = "关闭标签页" },
                .min_size_content = .all(18),
                .max_size_content = .all(18),
                .gravity_y = 0.5,
                .padding = .{},
                .margin = .{},
                .border = .{},
                .corners = .all(4),
                .background = false,
                .color_fill_hover = .{ .color = C.border },
                .role = .none,
            });
            defer close_btn.deinit();
            close_btn.processEvents();
            close_btn.drawBackground();
            dvui.icon(@src(), "×", dvui.entypo.cross, .{}, .{
                .id_extra = 168 + idx * 4,
                .min_size_content = .all(11),
                .max_size_content = .all(11),
                .gravity_x = 0.5,
                .gravity_y = 0.5,
                .color_text = .{ .color = C.muted },
                .role = .none,
            });
            if (close_btn.clicked()) {
                action.* = .{ .close_tab = idx };
            }
        }

        const rect = tab_data.borderRectScale().r;
        for (dvui.events()) |*event| {
            if (event.handled or event.evt != .mouse) continue;
            const mouse = event.evt.mouse;
            if (!rect.contains(mouse.p)) continue;
            if (mouse.action == .press and mouse.button == .left and !active) {
                action.* = .{ .switch_tab = idx };
                event.handled = true;
                break;
            }
            if (mouse.action == .press and mouse.button == .middle) {
                action.* = .{ .close_tab = idx };
                event.handled = true;
                break;
            }
        }
    }

    // New tab "+" button
    var add_btn: dvui.ButtonWidget = undefined;
    add_btn.init(@src(), .{}, .{
        .id_extra = 240,
        .label = .{ .text = "新建标签页" },
        .min_size_content = .all(26),
        .max_size_content = .all(26),
        .gravity_y = 0.5,
        .padding = .{},
        .margin = .{},
        .border = .{},
        .corners = .all(6),
        .background = true,
        .color_fill = .{ .color = C.raised },
        .color_fill_hover = .{ .color = C.border },
        .tag = "fm-new-tab-btn",
        .role = .none,
    });
    defer add_btn.deinit();
    add_btn.processEvents();
    add_btn.drawBackground();
    dvui.icon(@src(), "+", dvui.entypo.plus, .{}, .{
        .id_extra = 240,
        .min_size_content = .all(13),
        .max_size_content = .all(13),
        .gravity_x = 0.5,
        .gravity_y = 0.5,
        .color_text = .{ .color = C.text },
        .role = .none,
    });
    if (add_btn.clicked()) {
        action.* = .new_tab;
    }
}
