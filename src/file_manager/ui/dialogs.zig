//! Modal dialogs: new folder, new file, rename, trash/delete/empty confirmations, and properties.
const std = @import("std");
const dvui = @import("dvui");
const Files = @import("file_operations");
const Theme = @import("nalume_ui").theme;
const Components = @import("nalume_ui").components;
const browser = @import("../model/state.zig");
const layout = @import("layout.zig");

const C = &Theme.colors;
const radii = &Theme.radii;

pub fn render(state: *browser.State, action: *?layout.Action) void {
    if (state.dialog.kind == .none) return;

    const viewport = dvui.windowRect();
    const width = @max(280.0, @min(440.0, viewport.w - 48.0));
    const id = dvui.parentGet().extendId(@src(), 980);
    const prev_h = if (dvui.minSizeGet(id)) |sz| sz.h else 180.0;
    const height = @min(viewport.h - 40.0, prev_h);
    var rect: dvui.Rect = .{
        .x = viewport.x + (viewport.w - width) / 2.0,
        .y = viewport.y + (viewport.h - height) / 2.0,
        .w = width,
        .h = height,
    };

    var win = dvui.floatingWindow(@src(), .{
        .modal = true,
        .modal_alpha = 112,
        .rect = &rect,
        .resize = .none,
        .window_avoid = .none,
    }, .{
        .id_extra = 980,
        .min_size_content = .width(width - 40),
        .max_size_content = .width(width - 40),
        .background = true,
        .color_fill = .{ .color = C.surface },
        .color_border = .{ .color = C.border },
        .color_text = .{ .color = dvui.Color.black },
        .border = .all(1),
        .corners = .all(radii.window),
        .padding = .all(20),
        .margin = .{},
        .tag = "fm-modal-dialog",
    });
    win.dragAreaSet(.{ .x = -1, .y = -1 });
    defer win.deinit();

    switch (state.dialog.kind) {
        .none => {},
        .new_folder => renderTextInputDialog(state, action, "新建文件夹", "文件夹名称", "创建", false),
        .new_file => renderTextInputDialog(state, action, "新建文件", "文件名称", "创建", false),
        .rename => renderTextInputDialog(state, action, "重命名", "新名称", "确定", true),
        .confirm_trash => renderConfirmDialog(state, action, "移到回收站", "确定要将所选项目移到回收站吗？", "移到回收站", .danger, .trash_selected),
        .confirm_delete => renderConfirmDialog(state, action, "彻底删除", "此操作不可恢复，确定要彻底删除所选项目吗？", "彻底删除", .danger, if (state.isTrash()) .delete_trash_selected else .delete_permanent_selected),
        .confirm_empty => renderConfirmDialog(state, action, "清空回收站", "确定要永久清空回收站中的所有项目吗？", "清空回收站", .danger, .empty_trash),
        .properties => renderPropertiesDialog(state),
        .open_with => renderOpenWithDialog(state, action),
        .rename_bookmark => renderRenameBookmarkDialog(state, action),
    }

    for (dvui.events()) |*event| {
        if (event.evt == .key and event.evt.key.action == .down and event.evt.key.code == .escape) {
            event.handled = true;
            state.closeDialog();
            return;
        }
    }
}

fn renderTextInputDialog(
    state: *browser.State,
    action: *?layout.Action,
    title: []const u8,
    placeholder: []const u8,
    confirm_label: []const u8,
    is_rename: bool,
) void {
    Components.sectionTitle(@src(), title, .{ .id_extra = 981, .margin = .{ .h = 12 } });

    var entry_data: dvui.WidgetData = undefined;
    const res = Components.textEntry(@src(), .{
        .buffer = &state.dialog.buffer,
        .placeholder = placeholder,
    }, .{
        .id_extra = 982,
        .data_out = &entry_data,
        .expand = .horizontal,
        .min_size_content = .{ .h = 34 },
        .padding = .{ .x = 10, .y = 6, .w = 10, .h = 6 },
        .margin = .{ .h = 16 },
        .font = Theme.font(.control),
        .label = .{ .text = title },
        .tag = "fm-dialog-input",
    });

    if (state.dialog.needs_focus) {
        dvui.focusWidget(entry_data.id, null, null);
        state.dialog.needs_focus = false;
    }

    const name_slice = std.mem.trim(u8, state.dialog.textSlice(), " \t\r\n");
    const has_slash = std.mem.indexOfScalar(u8, name_slice, '/') != null;
    const is_dot = std.mem.eql(u8, name_slice, ".") or std.mem.eql(u8, name_slice, "..");
    const orig_name = if (is_rename) std.fs.path.basename(state.dialog.single_path.slice()) else "";
    const duplicate = name_slice.len > 0 and (!is_rename or !std.mem.eql(u8, name_slice, orig_name)) and state.hasEntryNamed(name_slice);
    const valid = name_slice.len > 0 and !has_slash and !is_dot and !duplicate;

    if (has_slash or is_dot) {
        Components.text(@src(), "名称不能包含 / 或为 . / ..", C.danger, .{
            .id_extra = 9821,
            .margin = .{ .h = 10 },
            .font = Theme.font(.caption),
        });
    } else if (duplicate) {
        Components.text(@src(), "当前目录已存在同名项目", C.danger, .{
            .id_extra = 9822,
            .margin = .{ .h = 10 },
            .font = Theme.font(.caption),
        });
    }

    var submit = res.enter_pressed and valid;
    {
        var actions = dvui.box(@src(), .{ .dir = .horizontal }, .{
            .id_extra = 983,
            .gravity_x = 1,
            .padding = .{},
            .margin = .{},
            .role = .none,
        });
        defer actions.deinit();

        if (Components.button(@src(), "取消", .{ .tone = .neutral }, .{ .id_extra = 984, .margin = .{ .w = 8 } })) {
            state.closeDialog();
            return;
        }
        if (Components.button(@src(), confirm_label, .{ .tone = .primary, .enabled = valid }, .{ .id_extra = 985 })) {
            submit = true;
        }
    }

    if (submit) {
        const name = Files.Text.init(name_slice) catch return;
        if (is_rename) {
            action.* = .{ .rename = .{ .path = state.dialog.single_path, .name = name } };
        } else if (state.dialog.kind == .new_folder) {
            action.* = .{ .create_directory = .{ .parent = state.dialog.parent_path, .name = name } };
        } else {
            action.* = .{ .create_file = .{ .parent = state.dialog.parent_path, .name = name } };
        }
        state.closeDialog();
    }
}

fn renderConfirmDialog(
    state: *browser.State,
    action: *?layout.Action,
    title: []const u8,
    prompt: []const u8,
    confirm_label: []const u8,
    tone: Components.Tone,
    confirm_action: layout.Action,
) void {
    Components.sectionTitle(@src(), title, .{ .id_extra = 986, .margin = .{ .h = 10 } });

    const target_name = state.dialog.textSlice();
    if (target_name.len > 0) {
        Components.text(@src(), target_name, C.text, .{
            .id_extra = 987,
            .expand = .horizontal,
            .margin = .{ .h = 6 },
            .font = Theme.font(.body).withWeight(.bold),
        });
    }
    Components.text(@src(), prompt, C.muted, .{
        .id_extra = 988,
        .expand = .horizontal,
        .margin = .{ .h = 16 },
        .font = Theme.font(.body),
    });

    var actions = dvui.box(@src(), .{ .dir = .horizontal }, .{
        .id_extra = 989,
        .gravity_x = 1,
        .padding = .{},
        .margin = .{},
        .role = .none,
    });
    defer actions.deinit();

    if (Components.button(@src(), "取消", .{ .tone = .neutral }, .{ .id_extra = 990, .margin = .{ .w = 8 } })) {
        state.closeDialog();
        return;
    }
    if (Components.button(@src(), confirm_label, .{ .tone = tone }, .{ .id_extra = 991 })) {
        action.* = confirm_action;
        state.closeDialog();
    }
}

fn renderPropertiesDialog(state: *browser.State) void {
    const p = state.dialog.properties;
    Components.sectionTitle(@src(), "属性", .{ .id_extra = 992, .margin = .{ .h = 12 } });

    var sbuf: [32]u8 = undefined;
    var tbuf: [32]u8 = undefined;
    var pbuf: [10]u8 = undefined;
    var ibuf: [32]u8 = undefined;
    var dir_size_buf: [96]u8 = undefined;
    const size_str: []const u8 = if (p.kind == .directory) blk: {
        if (p.dir_stats_loading) break :blk "正在计算...";
        var bbuf: [32]u8 = undefined;
        const bytes_s = layout.formatSize(p.dir_total_bytes, &bbuf);
        const suffix = if (p.dir_truncated) "+" else "";
        break :blk std.fmt.bufPrint(&dir_size_buf, "{s}{s}（{d} 个文件，{d} 个文件夹）", .{
            bytes_s,
            suffix,
            p.dir_file_count,
            p.dir_dir_count,
        }) catch bytes_s;
    } else layout.formatSize(p.size, &sbuf);
    const time_str = layout.formatModified(p.modified, &tbuf);
    const perm_str = layout.formatPermissions(p.permissions, &pbuf);
    const inode_str = std.fmt.bufPrint(&ibuf, "{d} (链接 {d})", .{ p.inode, p.links }) catch "";

    propRow(993, "名称", p.name.slice());
    propRow(994, "类型", browser.State.kindLabel(p.kind));
    propRow(995, "位置", p.path.slice());
    propRow(996, "大小", size_str);
    propRow(997, "修改时间", time_str);
    propRow(998, "权限", perm_str);
    propRow(999, "索引节点", inode_str);

    var actions = dvui.box(@src(), .{ .dir = .horizontal }, .{
        .id_extra = 1001,
        .gravity_x = 1,
        .margin = .{ .y = 14 },
        .role = .none,
    });
    defer actions.deinit();
    if (Components.button(@src(), "关闭", .{ .tone = .primary }, .{ .id_extra = 1002 })) {
        state.closeDialog();
    }
}

fn propRow(id: usize, key: []const u8, val: []const u8) void {
    var row = dvui.box(@src(), .{ .dir = .horizontal }, .{
        .id_extra = id,
        .expand = .horizontal,
        .min_size_content = .{ .h = 24 },
        .margin = .{ .h = 4 },
        .role = .none,
    });
    defer row.deinit();

    Components.text(@src(), key, C.muted, .{
        .id_extra = id,
        .min_size_content = .{ .w = 84 },
        .max_size_content = .width(84),
        .gravity_y = 0.5,
        .font = Theme.font(.caption),
    });
    dvui.labelNoFmt(@src(), val, .{ .ellipsize = true, .align_y = 0.5 }, .{
        .id_extra = id,
        .expand = .horizontal,
        .gravity_y = 0.5,
        .padding = .{},
        .margin = .{},
        .font = Theme.font(.control),
        .color_text = .{ .color = C.text },
    });
}

fn renderOpenWithDialog(state: *browser.State, action: *?layout.Action) void {
    Components.sectionTitle(@src(), "打开方式", .{ .id_extra = 1010, .margin = .{ .h = 8 } });
    const file_name = std.fs.path.basename(state.dialog.single_path.slice());
    Components.text(@src(), file_name, C.muted, .{
        .id_extra = 1011,
        .margin = .{ .h = 10 },
        .font = Theme.font(.caption),
    });

    var entry_data: dvui.WidgetData = undefined;
    const res = Components.textEntry(@src(), .{
        .buffer = &state.dialog.buffer,
        .placeholder = "输入命令或应用名（如 code、mpv、firefox）",
    }, .{
        .id_extra = 1012,
        .data_out = &entry_data,
        .expand = .horizontal,
        .min_size_content = .{ .h = 34 },
        .padding = .{ .x = 10, .y = 6, .w = 10, .h = 6 },
        .margin = .{ .h = 10 },
        .font = Theme.font(.control),
        .label = .{ .text = "应用命令" },
        .tag = "fm-open-with-input",
    });
    if (state.dialog.needs_focus) {
        dvui.focusWidget(entry_data.id, null, null);
        state.dialog.needs_focus = false;
    }

    // Quick-pick presets
    {
        var presets = dvui.flexbox(@src(), .{ .justify_content = .start }, .{
            .id_extra = 1013,
            .expand = .horizontal,
            .margin = .{ .h = 12 },
            .role = .none,
        });
        defer presets.deinit();
        const apps = [_][]const u8{ "code", "gedit", "mpv", "firefox", "zathura", "gimp" };
        for (apps, 0..) |app_cmd, idx| {
            if (Components.button(@src(), app_cmd, .{ .tone = .neutral, .weight = .normal }, .{
                .id_extra = 1020 + idx,
                .min_size_content = .{ .h = 26 },
                .padding = .{ .x = 10, .w = 10 },
                .margin = .{ .w = 6, .h = 4 },
            })) {
                state.dialog.setPrefill(app_cmd);
            }
        }
    }

    const cmd_slice = std.mem.trim(u8, state.dialog.textSlice(), " \t\r\n");
    const valid = cmd_slice.len > 0;
    var submit = res.enter_pressed and valid;

    var actions = dvui.box(@src(), .{ .dir = .horizontal }, .{
        .id_extra = 1030,
        .gravity_x = 1,
        .role = .none,
    });
    defer actions.deinit();
    if (Components.button(@src(), "取消", .{ .tone = .neutral }, .{ .id_extra = 1031, .margin = .{ .w = 8 } })) {
        state.closeDialog();
        return;
    }
    if (Components.button(@src(), "打开", .{ .tone = .primary, .enabled = valid }, .{ .id_extra = 1032 })) {
        submit = true;
    }

    if (submit) {
        if (Files.Text.init(cmd_slice)) |exec| {
            action.* = .{ .open_with = .{ .path = state.dialog.single_path, .executable = exec } };
        } else |_| {}
        state.closeDialog();
    }
}

fn renderRenameBookmarkDialog(state: *browser.State, action: *?layout.Action) void {
    Components.sectionTitle(@src(), "重命名收藏", .{ .id_extra = 1040, .margin = .{ .h = 12 } });
    var entry_data: dvui.WidgetData = undefined;
    const res = Components.textEntry(@src(), .{
        .buffer = &state.dialog.buffer,
        .placeholder = "收藏夹显示名称",
    }, .{
        .id_extra = 1041,
        .data_out = &entry_data,
        .expand = .horizontal,
        .min_size_content = .{ .h = 34 },
        .padding = .{ .x = 10, .y = 6, .w = 10, .h = 6 },
        .margin = .{ .h = 16 },
        .font = Theme.font(.control),
        .label = .{ .text = "收藏夹名称" },
    });
    if (state.dialog.needs_focus) {
        dvui.focusWidget(entry_data.id, null, null);
        state.dialog.needs_focus = false;
    }

    const trimmed = std.mem.trim(u8, state.dialog.textSlice(), " \t\r\n");
    const valid = trimmed.len > 0;
    var submit = res.enter_pressed and valid;

    var actions = dvui.box(@src(), .{ .dir = .horizontal }, .{
        .id_extra = 1042,
        .gravity_x = 1,
        .role = .none,
    });
    defer actions.deinit();
    if (Components.button(@src(), "取消", .{ .tone = .neutral }, .{ .id_extra = 1043, .margin = .{ .w = 8 } })) {
        state.closeDialog();
        return;
    }
    if (Components.button(@src(), "确定", .{ .tone = .primary, .enabled = valid }, .{ .id_extra = 1044 })) {
        submit = true;
    }

    if (submit) {
        if (Files.Text.init(trimmed)) |lbl| {
            action.* = .{ .rename_bookmark = .{ .id = state.dialog.bookmark_id, .label = lbl } };
        } else |_| {}
        state.closeDialog();
    }
}
