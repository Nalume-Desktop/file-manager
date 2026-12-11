//! Context menus for file items, background, bookmarks, trash sidebar, sort options, and breadcrumb overflow.
const std = @import("std");
const dvui = @import("dvui");
const Files = @import("file_operations");
const Theme = @import("nalume_ui").theme;
const Components = @import("nalume_ui").components;
const browser = @import("../model/state.zig");
const device_mod = @import("../fs/device.zig");
const layout = @import("layout.zig");
const breadcrumb = @import("breadcrumb.zig");

const C = &Theme.colors;

pub fn render(state: *browser.State, action: *?layout.Action) void {
    if (state.menu.kind == .none) return;

    const kind = state.menu.kind;
    const just_opened = state.menu.just_opened;
    state.menu.just_opened = false;
    var menu_rect: dvui.Rect.Physical = .{};
    {
        const win_rect = dvui.windowRect();
        const at = dvui.Point{
            .x = @min(state.menu.at[0], @max(0, win_rect.w - 220)),
            .y = @min(state.menu.at[1], @max(0, win_rect.h - 280)),
        };
        var float = dvui.floatingMenu(@src(), .{
            .from = .{ .x = at.x, .y = at.y, .w = 1, .h = 1 },
            .avoid = .none,
        }, Components.menuSurfaceOptions(.{
            .id_extra = 900,
            .min_size_content = .{ .w = 196 },
            .tag = "fm-context-menu",
        }));
        defer float.deinit();
        menu_rect = float.data().borderRectScale().r;

        switch (kind) {
            .none => {},
            .item => renderItemMenu(state, action),
            .background => renderBackgroundMenu(state, action),
            .bookmark => renderBookmarkMenu(state, action),
            .trash_sidebar => renderTrashSidebarMenu(state, action),
            .sort => renderSortMenu(state, action),
            .breadcrumb_overflow => renderBreadcrumbOverflowMenu(state, action),
        }
    }

    if (just_opened or state.menu.kind == .none) return;

    for (dvui.events()) |*event| {
        switch (event.evt) {
            .key => |key| {
                if (key.action == .down and key.code == .escape) {
                    event.handled = true;
                    state.menu.close();
                    return;
                }
            },
            .mouse => |mouse| {
                if (mouse.action == .press and !menu_rect.contains(mouse.p)) {
                    state.menu.close();
                    event.handled = true;
                    return;
                }
            },
            else => {},
        }
    }
}

fn renderItemMenu(state: *browser.State, action: *?layout.Action) void {
    const idx = state.menu.target_index;
    if (idx >= state.entries.items.items.len) {
        state.menu.kind = .none;
        return;
    }
    const item = state.entries.items.items[idx];
    const sel_count = state.selection.count();

    if (state.isTrash()) {
        if (Components.menuRow(@src(), "还原", .{ .icon = dvui.entypo.ccw, .height = 36 }, .{ .id_extra = 901 })) {
            action.* = .restore_selected;
            state.menu.kind = .none;
        }
        if (Components.menuRow(@src(), "彻底删除", .{ .icon = dvui.entypo.trash, .height = 36 }, .{ .id_extra = 902 })) {
            state.startDeletePermanentDialog();
        }
        if (sel_count <= 1) {
            if (Components.menuRow(@src(), "属性", .{ .icon = dvui.entypo.info, .height = 36 }, .{ .id_extra = 903 })) {
                action.* = .{ .properties = idx };
                state.menu.kind = .none;
            }
        }
        return;
    }

    if (sel_count <= 1 and device_mod.isSpecial(item.kind)) {
        if (item.kind == .block_device) {
            if (state.volumes.findByDevice(item.path)) |vol| {
                if (Components.menuRow(@src(), "打开挂载点", .{ .icon = dvui.entypo.drive, .height = 36 }, .{ .id_extra = 9103 })) {
                    if (Files.Text.init(vol.mount_point)) |p| action.* = .{ .navigate = p } else |_| {}
                    state.menu.kind = .none;
                }
                if (Components.menuRow(@src(), "在新标签页中打开挂载点", .{ .icon = dvui.entypo.plus, .height = 36 }, .{ .id_extra = 9104 })) {
                    if (Files.Text.init(vol.mount_point)) |p| action.* = .{ .open_in_new_tab = p } else |_| {}
                    state.menu.kind = .none;
                }
            }
        }
        const detail_label = if (device_mod.isDevice(item.kind)) "设备详情" else "属性";
        if (Components.menuRow(@src(), detail_label, .{ .icon = dvui.entypo.info, .height = 36 }, .{ .id_extra = 918 })) {
            action.* = .{ .properties = idx };
            state.menu.kind = .none;
        }
        if (Components.menuRow(@src(), "复制路径", .{ .icon = dvui.entypo.link, .height = 36 }, .{ .id_extra = 917 })) {
            action.* = .{ .copy_path = idx };
            state.menu.kind = .none;
        }
        if (Components.menuRow(@src(), "在此打开终端", .{ .icon = dvui.entypo.code, .height = 36 }, .{ .id_extra = 9105 })) {
            action.* = .open_terminal;
            state.menu.kind = .none;
        }
        return;
    }

    const ro_vfs = state.isReadOnlyVirtualFs();

    if (sel_count <= 1) {
        if (item.isDesktopFile()) {
            if (Components.menuRow(@src(), "运行", .{ .icon = dvui.entypo.forward, .height = 36 }, .{ .id_extra = 910 })) {
                action.* = .{ .open = idx };
                state.menu.kind = .none;
            }
            if (Components.menuRow(@src(), "以文本编辑", .{ .icon = dvui.entypo.pencil, .height = 36 }, .{ .id_extra = 9106 })) {
                action.* = .{ .edit_as_text = idx };
                state.menu.kind = .none;
            }
            if (Components.menuRow(@src(), "打开方式...", .{ .icon = dvui.entypo.documents, .height = 36 }, .{ .id_extra = 9102 })) {
                state.startOpenWithDialog(idx);
            }
        } else {
            if (Components.menuRow(@src(), "打开", .{ .icon = dvui.entypo.folder, .height = 36 }, .{ .id_extra = 910 })) {
                action.* = .{ .open = idx };
                state.menu.kind = .none;
            }
            if (item.kind == .sym_link) {
                if (Components.menuRow(@src(), "跳转到目标位置", .{ .icon = dvui.entypo.forward, .enabled = !item.broken_link, .height = 36 }, .{ .id_extra = 9107 })) {
                    action.* = .{ .jump_to_link_target = idx };
                    state.menu.kind = .none;
                }
            }
            if (item.kind == .directory or (item.kind == .sym_link and item.link_target_is_dir and !item.broken_link)) {
                if (Components.menuRow(@src(), "在新标签页中打开", .{ .icon = dvui.entypo.plus, .height = 36 }, .{ .id_extra = 9101 })) {
                    if (Files.Text.init(item.path)) |p| action.* = .{ .open_in_new_tab = p } else |_| {}
                    state.menu.kind = .none;
                }
            } else {
                if (item.kind == .file and item.executable) {
                    if (Components.menuRow(@src(), "在终端中运行", .{ .icon = dvui.entypo.code, .height = 36 }, .{ .id_extra = 9108 })) {
                        action.* = .{ .run_in_terminal = idx };
                        state.menu.kind = .none;
                    }
                }
                if (Components.menuRow(@src(), "打开方式...", .{ .icon = dvui.entypo.forward, .height = 36 }, .{ .id_extra = 9102 })) {
                    state.startOpenWithDialog(idx);
                }
            }
        }
    }
    if (Components.menuRow(@src(), "复制", .{ .icon = dvui.entypo.copy, .height = 36 }, .{ .id_extra = 911 })) {
        action.* = .copy_selected;
        state.menu.kind = .none;
    }
    if (!ro_vfs) {
        if (Components.menuRow(@src(), "剪切", .{ .icon = dvui.entypo.scissors, .height = 36 }, .{ .id_extra = 912 })) {
            action.* = .cut_selected;
            state.menu.kind = .none;
        }
        if (Components.menuRow(@src(), "创建副本", .{ .icon = dvui.entypo.documents, .height = 36 }, .{ .id_extra = 919 })) {
            action.* = .duplicate_selected;
            state.menu.kind = .none;
        }
    }
    if (sel_count <= 1) {
        if (!ro_vfs) {
            if (Components.menuRow(@src(), "重命名", .{ .icon = dvui.entypo.pencil, .height = 36 }, .{ .id_extra = 913 })) {
                state.startRenameDialog(idx);
            }
        }
        if (item.kind == .directory) {
            if (Components.menuRow(@src(), "添加到收藏夹", .{ .icon = dvui.entypo.star, .height = 36 }, .{ .id_extra = 914 })) {
                if (Files.Text.init(item.path)) |p| action.* = .{ .add_bookmark = p } else |_| {}
                state.menu.kind = .none;
            }
        }
    }
    if (!ro_vfs) {
        if (Components.menuRow(@src(), "移到回收站", .{ .icon = dvui.entypo.trash, .height = 36 }, .{ .id_extra = 915 })) {
            state.startTrashDialog();
        }
        if (Components.menuRow(@src(), "彻底删除", .{ .icon = dvui.entypo.circle_with_cross, .height = 36 }, .{ .id_extra = 916 })) {
            state.startDeletePermanentDialog();
        }
    }
    if (sel_count <= 1) {
        if (Components.menuRow(@src(), "复制路径", .{ .icon = dvui.entypo.link, .height = 36 }, .{ .id_extra = 917 })) {
            action.* = .{ .copy_path = idx };
            state.menu.kind = .none;
        }
        if (Components.menuRow(@src(), "属性", .{ .icon = dvui.entypo.info, .height = 36 }, .{ .id_extra = 918 })) {
            action.* = .{ .properties = idx };
            state.menu.kind = .none;
        }
    }
}

fn renderBackgroundMenu(state: *browser.State, action: *?layout.Action) void {
    if (state.isTrash()) {
        const has_items = state.entries.items.items.len > 0;
        if (Components.menuRow(@src(), "清空回收站", .{ .icon = dvui.entypo.trash, .enabled = has_items, .height = 36 }, .{ .id_extra = 920 })) {
            state.startEmptyTrashDialog();
        }
        if (Components.menuRow(@src(), "刷新", .{ .icon = dvui.entypo.cw, .height = 36 }, .{ .id_extra = 921 })) {
            action.* = .refresh;
            state.menu.kind = .none;
        }
        return;
    }

    const ro_vfs = state.isReadOnlyVirtualFs();
    if (Components.menuRow(@src(), "新建文件夹", .{ .icon = dvui.entypo.folder, .enabled = !ro_vfs, .height = 36 }, .{ .id_extra = 922 })) {
        state.startNewFolderDialog();
    }
    if (Components.menuRow(@src(), "新建文件", .{ .icon = dvui.entypo.document, .enabled = !ro_vfs, .height = 36 }, .{ .id_extra = 923 })) {
        state.startNewFileDialog();
    }
    const can_paste = !ro_vfs and state.clipboard.paths.items.len > 0;
    if (Components.menuRow(@src(), "粘贴", .{ .icon = dvui.entypo.clipboard, .enabled = can_paste, .height = 36 }, .{ .id_extra = 924 })) {
        action.* = .paste;
        state.menu.kind = .none;
    }
    if (Components.menuRow(@src(), "在此打开终端", .{ .icon = dvui.entypo.code, .height = 36 }, .{ .id_extra = 925 })) {
        action.* = .open_terminal;
        state.menu.kind = .none;
    }
    if (Components.menuRow(@src(), "全选", .{ .icon = dvui.entypo.check, .height = 36 }, .{ .id_extra = 926 })) {
        state.selection.selectAll(state.entries.visible.items);
        state.menu.kind = .none;
    }
    const hidden_label = if (state.show_hidden) "隐藏点文件" else "显示隐藏文件";
    if (Components.menuRow(@src(), hidden_label, .{ .icon = dvui.entypo.eye, .height = 36 }, .{ .id_extra = 927 })) {
        action.* = .toggle_hidden;
        state.menu.kind = .none;
    }
    if (Components.menuRow(@src(), "刷新", .{ .icon = dvui.entypo.cw, .height = 36 }, .{ .id_extra = 928 })) {
        action.* = .refresh;
        state.menu.kind = .none;
    }
}

fn renderBookmarkMenu(state: *browser.State, action: *?layout.Action) void {
    const bm = state.bookmarks.findById(state.menu.bookmark_id) orelse {
        state.menu.kind = .none;
        return;
    };
    if (Components.menuRow(@src(), "打开", .{ .icon = dvui.entypo.folder, .height = 36 }, .{ .id_extra = 930 })) {
        if (Files.Text.init(bm.path)) |p| action.* = .{ .navigate = p } else |_| {}
        state.menu.kind = .none;
    }
    if (Components.menuRow(@src(), "在新标签页中打开", .{ .icon = dvui.entypo.plus, .height = 36 }, .{ .id_extra = 9301 })) {
        if (Files.Text.init(bm.path)) |p| action.* = .{ .open_in_new_tab = p } else |_| {}
        state.menu.kind = .none;
    }
    if (Components.menuRow(@src(), "重命名收藏", .{ .icon = dvui.entypo.pencil, .height = 36 }, .{ .id_extra = 9302 })) {
        state.startRenameBookmarkDialog(bm.id);
    }
    if (Components.menuRow(@src(), "从收藏夹移除", .{ .icon = dvui.entypo.trash, .height = 36 }, .{ .id_extra = 931 })) {
        action.* = .{ .remove_bookmark = bm.id };
        state.menu.kind = .none;
    }
}

fn renderTrashSidebarMenu(state: *browser.State, action: *?layout.Action) void {
    if (Components.menuRow(@src(), "打开回收站", .{ .icon = dvui.entypo.trash, .height = 36 }, .{ .id_extra = 935 })) {
        action.* = .open_trash;
        state.menu.kind = .none;
    }
    const has_items = (state.trash_count orelse 0) > 0;
    if (Components.menuRow(@src(), "清空回收站", .{ .icon = dvui.entypo.circle_with_cross, .enabled = has_items, .height = 36 }, .{ .id_extra = 936 })) {
        state.startEmptyTrashDialog();
    }
}

fn renderSortMenu(state: *browser.State, action: *?layout.Action) void {
    const items = [_]struct { sort: Files.Sort, label: []const u8 }{
        .{ .sort = .name, .label = "按名称" },
        .{ .sort = .size, .label = "按大小" },
        .{ .sort = .modified, .label = "按修改时间" },
        .{ .sort = .type, .label = "按类型" },
    };
    for (items, 0..) |entry, i| {
        const icon: ?[]const u8 = if (state.sort == entry.sort) dvui.entypo.check else null;
        if (Components.menuRow(@src(), entry.label, .{ .icon = icon, .height = 36 }, .{ .id_extra = 940 + i })) {
            action.* = .{ .set_sort = entry.sort };
            state.menu.kind = .none;
        }
    }
    const dir_icon: ?[]const u8 = if (state.descending) dvui.entypo.check else null;
    if (Components.menuRow(@src(), "降序排列", .{ .icon = dir_icon, .height = 36 }, .{ .id_extra = 945 })) {
        action.* = .toggle_descending;
        state.menu.kind = .none;
    }
}

fn renderBreadcrumbOverflowMenu(state: *browser.State, action: *?layout.Action) void {
    var seg_buf: [64]breadcrumb.Segment = undefined;
    const segs = breadcrumb.splitSegments(state.location.path.slice(), &seg_buf);
    for (segs, 0..) |seg, i| {
        if (Components.menuRow(@src(), seg.label, .{ .icon = dvui.entypo.folder, .height = 34 }, .{ .id_extra = 950 + i })) {
            if (Files.Text.init(seg.full_path)) |p| action.* = .{ .navigate = p } else |_| {}
            state.menu.kind = .none;
        }
    }
}
