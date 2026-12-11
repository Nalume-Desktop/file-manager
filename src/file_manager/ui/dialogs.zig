//! Modal dialogs: new folder, new file, rename, trash/delete/empty confirmations, and properties.
const std = @import("std");
const dvui = @import("dvui");
const Files = @import("file_operations");
const icons = @import("system_icons");
const Theme = @import("nalume_ui").theme;
const Components = @import("nalume_ui").components;
const browser = @import("../model/state.zig");
const vol_mod = @import("../model/volumes.zig");
const apps_mod = @import("../fs/apps.zig");
const device_mod = @import("../fs/device.zig");
const layout = @import("layout.zig");

const C = &Theme.colors;
const radii = &Theme.radii;

pub fn render(state: *browser.State, frame: layout.Frame, action: *?layout.Action) void {
    if (state.dialog.kind == .none) return;

    const viewport = dvui.windowRect();
    const max_w: f32 = if (state.dialog.kind == .open_with) 500.0 else 440.0;
    const width = @max(300.0, @min(max_w, viewport.w - 48.0));
    const max_h = @max(220.0, viewport.h - 48.0);

    var win = dvui.floatingWindow(@src(), .{
        .modal = true,
        .modal_alpha = 112,
        .center_on = viewport,
        .resize = .none,
        .window_avoid = .none,
    }, .{
        .id_extra = 980 + @as(usize, @backingInt(state.dialog.kind)),
        .min_size_content = .{ .w = width - 40 },
        .max_size_content = .{ .w = width - 40, .h = max_h - 40 },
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
        .properties => renderPropertiesDialog(state, action),
        .open_with => renderOpenWithDialog(state, frame, action),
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

    const font = Theme.font(.control);
    const line_h = font.textHeight();
    const pad_y = @max(4.0, @floor((36.0 - 2.0 - line_h) / 2.0));

    var entry_data: dvui.WidgetData = undefined;
    const res = Components.textEntry(@src(), .{
        .buffer = &state.dialog.buffer,
        .placeholder = placeholder,
    }, .{
        .id_extra = 982,
        .data_out = &entry_data,
        .expand = .horizontal,
        .min_size_content = .{ .h = line_h },
        .padding = .{ .x = 10, .y = pad_y, .w = 10, .h = pad_y },
        .margin = .{ .h = 16 },
        .font = font,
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

fn renderPropertiesDialog(state: *browser.State, action: *?layout.Action) void {
    const p = state.dialog.properties;
    const is_special = device_mod.isSpecial(p.kind);
    const is_dev = device_mod.isDevice(p.kind);
    const title = if (is_dev) "设备详情" else if (is_special) "特殊文件属性" else "属性";
    Components.sectionTitle(@src(), title, .{ .id_extra = 992, .margin = .{ .h = 12 } });

    var sbuf: [32]u8 = undefined;
    var tbuf: [32]u8 = undefined;
    var pbuf: [10]u8 = undefined;
    var perm_full_buf: [11]u8 = undefined;
    var ibuf: [32]u8 = undefined;
    var dir_size_buf: [96]u8 = undefined;
    const time_str = layout.formatModified(p.modified, &tbuf);
    const perm_rwx = layout.formatPermissions(p.permissions, &pbuf);
    perm_full_buf[0] = switch (p.kind) {
        .directory => 'd',
        .sym_link => 'l',
        .block_device => 'b',
        .character_device => 'c',
        .named_pipe => 'p',
        .unix_domain_socket => 's',
        else => '-',
    };
    @memcpy(perm_full_buf[1..10], perm_rwx);
    const perm_str = perm_full_buf[0..10];
    const inode_str = std.fmt.bufPrint(&ibuf, "{d} (链接 {d})", .{ p.inode, p.links }) catch "";

    const mounted_vol = if (p.kind == .block_device) state.volumes.findByDevice(p.path.slice()) else null;
    const dir_mount_vol = if (p.kind == .directory) state.volumes.findByMountPoint(p.path.slice()) else null;

    propRow(993, "名称", p.name.slice());
    propRow(994, "类型", if (p.kind == .sym_link and p.device_info.link_broken) "符号链接（目标不存在）" else browser.State.kindLabel(p.kind));
    propRow(995, "位置", p.path.slice());

    if (is_special) {
        const dev = &p.device_info;
        if (dev.has_rdev) {
            var dbuf: [32]u8 = undefined;
            propRow(1003, "设备号", device_mod.formatDevNum(dev.major, dev.minor, &dbuf));
        }
        if (dev.block_bytes) |bytes| {
            var cap_buf: [32]u8 = undefined;
            propRow(1004, "设备容量", vol_mod.formatCapacity(bytes, &cap_buf));
        }
        if (dev.modelSlice().len > 0) {
            propRow(1005, "硬件型号", dev.modelSlice());
        }
        const sub = dev.subsystemSlice();
        const drv = dev.driverSlice();
        if (sub.len > 0 or drv.len > 0) {
            var sd_buf: [140]u8 = undefined;
            const sd_str = if (sub.len > 0 and drv.len > 0)
                std.fmt.bufPrint(&sd_buf, "{s} / {s}", .{ sub, drv }) catch sub
            else if (sub.len > 0)
                sub
            else
                drv;
            propRow(1006, "子系统 / 驱动", sd_str);
        }
        if (mounted_vol) |vol| {
            var mbuf: [256]u8 = undefined;
            const mstr = if (vol.fs_type.len > 0)
                std.fmt.bufPrint(&mbuf, "{s} ({s})", .{ vol.mount_point, vol.fs_type }) catch vol.mount_point
            else
                vol.mount_point;
            propRow(1007, "挂载点", mstr);
        }
        if (dev.ipc_hint.len > 0) {
            propRow(1008, "通信类型", dev.ipc_hint);
        }
        if (dev.has_owner and dev.ownerSlice().len > 0) {
            propRow(1009, "所有者", dev.ownerSlice());
        }
        propRow(998, "权限", perm_str);
        propRow(997, "修改时间", time_str);
        propRow(999, "索引节点", inode_str);
    } else {
        const dev = &p.device_info;
        if (p.kind == .sym_link and dev.linkTargetSlice().len > 0) {
            propRow(1003, "链接目标", dev.linkTargetSlice());
        }
        if (dir_mount_vol) |vol| {
            if (vol.device.len > 0) propRow(1004, "挂载设备", vol.device);
            if (vol.fs_type.len > 0) propRow(1005, "文件系统", vol.fs_type);
            if (vol.total > 0) {
                var ubuf: [32]u8 = undefined;
                var tot_buf: [32]u8 = undefined;
                var cbuf: [96]u8 = undefined;
                const cap_str = std.fmt.bufPrint(&cbuf, "已用 {s} / 共 {s}", .{
                    vol_mod.formatCapacity(vol.used(), &ubuf),
                    vol_mod.formatCapacity(vol.total, &tot_buf),
                }) catch "";
                propRow(1006, "挂载点容量", cap_str);
            }
        }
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
        propRow(996, "大小", size_str);
        if (dev.has_owner and dev.ownerSlice().len > 0) {
            propRow(1009, "所有者", dev.ownerSlice());
        }
        propRow(998, "权限", perm_str);
        propRow(997, "修改时间", time_str);
        propRow(999, "索引节点", inode_str);
    }

    var actions = dvui.box(@src(), .{ .dir = .horizontal }, .{
        .id_extra = 1001,
        .gravity_x = 1,
        .margin = .{ .y = 14 },
        .role = .none,
    });
    defer actions.deinit();
    if (mounted_vol) |vol| {
        if (Components.button(@src(), "打开挂载点", .{ .tone = .neutral }, .{ .id_extra = 10011, .margin = .{ .w = 8 } })) {
            if (Files.Text.init(vol.mount_point)) |mp| action.* = .{ .navigate = mp } else |_| {}
            state.closeDialog();
            return;
        }
    }
    if (p.kind == .sym_link and !p.device_info.link_broken and p.device_info.linkTargetSlice().len > 0) {
        if (Components.button(@src(), "跳转到目标位置", .{ .tone = .neutral }, .{ .id_extra = 10012, .margin = .{ .w = 8 } })) {
            var resolved_buf: [std.fs.max_path_bytes]u8 = undefined;
            if (device_mod.resolveSymlinkTargetPath(p.path.slice(), &resolved_buf)) |resolved| {
                const nav_target = if (p.device_info.link_target_is_dir) resolved else (std.fs.path.dirname(resolved) orelse "/");
                if (Files.Text.init(nav_target)) |mp| action.* = .{ .navigate = mp } else |_| {}
            }
            state.closeDialog();
            return;
        }
    }
    if (Components.button(@src(), "确定", .{ .tone = .primary }, .{ .id_extra = 1002, .tag = "fm-dialog-ok-btn" })) {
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

fn renderOpenWithDialog(state: *browser.State, frame: layout.Frame, action: *?layout.Action) void {
    Components.sectionTitle(@src(), "打开方式", .{ .id_extra = 1010, .margin = .{ .h = 6 } });
    const file_path = state.dialog.single_path.slice();
    const file_name = std.fs.path.basename(file_path);
    Components.text(@src(), file_name, C.muted, .{
        .id_extra = 1011,
        .margin = .{ .h = 10 },
        .font = Theme.font(.caption),
    });

    const font = Theme.font(.control);
    const line_h = font.textHeight();
    const pad_y = @max(4.0, @floor((36.0 - 2.0 - line_h) / 2.0));

    var entry_data: dvui.WidgetData = undefined;
    const res = Components.textEntry(@src(), .{
        .buffer = &state.dialog.buffer,
        .placeholder = "搜索已安装程序或输入命令（如 code、mpv）",
    }, .{
        .id_extra = 1012,
        .data_out = &entry_data,
        .expand = .horizontal,
        .min_size_content = .{ .h = line_h },
        .padding = .{ .x = 10, .y = pad_y, .w = 10, .h = pad_y },
        .margin = .{ .h = 10 },
        .font = font,
        .label = .{ .text = "搜索应用或命令" },
        .tag = "fm-open-with-input",
    });
    if (state.dialog.needs_focus) {
        dvui.focusWidget(entry_data.id, null, null);
        state.dialog.needs_focus = false;
    }

    const query = std.mem.trim(u8, state.dialog.textSlice(), " \t\r\n");
    const mime_hint = apps_mod.guessMimePrefix(file_path);

    if (res.changed) {
        state.dialog.open_with_selected = null;
    }

    var launch_exec: ?[]const u8 = null;
    var matched_count: usize = 0;

    // Scrollable installed-applications list (recommended MIME matches first).
    {
        var list_frame = dvui.box(@src(), .{ .dir = .vertical }, .{
            .id_extra = 1013,
            .expand = .horizontal,
            .min_size_content = .{ .h = 220 },
            .max_size_content = .height(220),
            .padding = .all(4),
            .margin = .{ .h = 12 },
            .background = true,
            .color_fill = .{ .color = C.input },
            .border = .all(1),
            .color_border = .{ .color = C.border },
            .corners = .all(radii.control),
            .role = .none,
        });
        defer list_frame.deinit();

        var scroll = dvui.scrollArea(@src(), .{ .vertical = .auto, .horizontal = .none }, .{
            .id_extra = 1014,
            .expand = .both,
            .padding = .{},
            .margin = .{},
            .background = false,
            .role = .none,
        });
        defer scroll.deinit();

        const icon_scale = @max(frame.scale, @as(u32, @intFromFloat(@ceil(std.math.clamp(dvui.windowNaturalScale(), 1.0, 8.0)))));

        inline for (.{ true, false }) |want_recommended| {
            for (frame.apps, 0..) |app, idx| {
                const is_rec = apps_mod.appMatchesMimeHint(app, mime_hint);
                if (is_rec != want_recommended) continue;
                if (!matchesAppQuery(app, query)) continue;
                matched_count += 1;

                const is_selected = state.dialog.open_with_selected == idx;
                if (openWithAppRow(frame, app, icon_scale, is_selected, is_rec, 1100 + idx)) {
                    const is_double = state.dialog.open_with_last_click_idx == idx and
                        frame.now_ms >= state.dialog.open_with_last_click_ms and
                        frame.now_ms - state.dialog.open_with_last_click_ms < 400;
                    state.dialog.open_with_selected = idx;
                    state.dialog.open_with_last_click_idx = idx;
                    state.dialog.open_with_last_click_ms = frame.now_ms;
                    if (is_double) {
                        launch_exec = app.exec_bin;
                    }
                }
            }
        }

        if (matched_count == 0) {
            const empty_msg = if (frame.apps.len == 0)
                "未检测到已安装应用，可输入命令并点击「作为命令启动」"
            else
                "未找到匹配的应用，可直接点击下方「作为命令启动」";
            Components.text(@src(), empty_msg, C.muted, .{
                .id_extra = 1015,
                .gravity_x = 0.5,
                .gravity_y = 0.5,
                .padding = .all(16),
                .font = Theme.font(.caption),
            });
        }
    }

    const selected_app_exec: ?[]const u8 = if (state.dialog.open_with_selected) |sel_idx|
        (if (sel_idx < frame.apps.len) frame.apps[sel_idx].exec_bin else null)
    else
        null;

    if (res.enter_pressed) {
        if (selected_app_exec) |exec| {
            launch_exec = exec;
        } else if (query.len > 0) {
            launch_exec = query;
        }
    }

    {
        var actions = dvui.box(@src(), .{ .dir = .horizontal }, .{
            .id_extra = 1030,
            .expand = .horizontal,
            .role = .none,
        });
        defer actions.deinit();

        if (Components.button(@src(), "作为命令启动", .{
            .icon = dvui.entypo.code,
            .tone = .neutral,
            .enabled = query.len > 0,
        }, .{
            .id_extra = 1033,
            .tag = "fm-open-with-cmd-btn",
        })) {
            launch_exec = query;
        }

        var spacer = dvui.box(@src(), .{}, .{
            .id_extra = 1034,
            .expand = .horizontal,
            .role = .none,
        });
        spacer.deinit();

        if (Components.button(@src(), "取消", .{ .tone = .neutral }, .{ .id_extra = 1031, .margin = .{ .w = 8 } })) {
            state.closeDialog();
            return;
        }
        const can_open = selected_app_exec != null or query.len > 0;
        if (Components.button(@src(), "打开", .{ .tone = .primary, .enabled = can_open }, .{ .id_extra = 1032 })) {
            launch_exec = selected_app_exec orelse query;
        }
    }

    if (launch_exec) |exec_str| {
        if (exec_str.len > 0) {
            if (Files.Text.init(exec_str)) |exec| {
                action.* = .{ .open_with = .{ .path = state.dialog.single_path, .executable = exec } };
            } else |_| {}
            state.closeDialog();
        }
    }
}

fn openWithAppRow(
    frame: layout.Frame,
    app: apps_mod.AppInfo,
    icon_scale: u32,
    selected: bool,
    recommended: bool,
    id: usize,
) bool {
    var btn: dvui.ButtonWidget = undefined;
    btn.init(@src(), .{}, .{
        .id_extra = id,
        .label = .{ .text = app.name },
        .expand = .horizontal,
        .min_size_content = .{ .h = 34 },
        .max_size_content = .height(34),
        .padding = .{ .x = 10, .w = 10 },
        .margin = .{ .h = 2 },
        .border = .{},
        .corners = .all(radii.control),
        .background = true,
        .color_fill = .{ .color = if (selected) C.selected else C.input },
        .color_fill_hover = .{ .color = if (selected) C.selected else C.raised },
        .color_fill_press = .{ .color = C.selected },
        .role = .none,
    });
    defer btn.deinit();
    btn.processEvents();
    btn.drawBackground();

    var row = dvui.box(@src(), .{ .dir = .horizontal }, .{
        .id_extra = id,
        .expand = .both,
        .gravity_y = 0.5,
        .padding = .{},
        .margin = .{},
        .role = .none,
    });
    defer row.deinit();

    renderAppIcon(frame, app, icon_scale, id + 40000);

    dvui.labelNoFmt(@src(), app.name, .{ .ellipsize = true, .align_y = 0.5 }, .{
        .id_extra = id,
        .expand = .horizontal,
        .gravity_y = 0.5,
        .padding = .{},
        .margin = .{ .w = 8 },
        .font = Theme.font(.control),
        .color_text = .{ .color = if (selected) C.accent else C.text },
    });

    if (recommended) {
        Components.text(@src(), "推荐", C.accent, .{
            .id_extra = id + 50000,
            .gravity_y = 0.5,
            .margin = .{ .w = 8 },
            .font = Theme.font(.caption),
        });
    }

    const bin_name = std.fs.path.basename(app.exec_bin);
    dvui.labelNoFmt(@src(), bin_name, .{ .ellipsize = true, .align_x = 1.0, .align_y = 0.5 }, .{
        .id_extra = id + 60000,
        .max_size_content = .width(130),
        .gravity_y = 0.5,
        .padding = .{},
        .margin = .{},
        .font = Theme.font(.caption),
        .color_text = .{ .color = C.muted },
    });

    return btn.clicked();
}

fn renderAppIcon(frame: layout.Frame, app: apps_mod.AppInfo, scale: u32, id: usize) void {
    const logical: u32 = 20;
    const size_f: f32 = @floatFromInt(logical);
    var slot = dvui.box(@src(), .{ .dir = .vertical }, .{
        .id_extra = id,
        .min_size_content = .{ .w = size_f, .h = size_f },
        .max_size_content = .{ .w = size_f, .h = size_f },
        .gravity_y = 0.5,
        .padding = .{},
        .margin = .{ .w = 10 },
        .role = .none,
    });
    defer slot.deinit();

    const key: icons.Key = .{
        .path = icons.Text.init(app.desktop_path) catch .{},
        .desktop_icon = icons.Text.init(app.icon) catch .{},
        .desktop_launcher = true,
        .kind = .file,
        .logical_size = logical,
        .scale = scale,
    };

    if (frame.icons.get(key)) |image| {
        const bounds = slot.data().contentRectScale();
        const dest = aspectFitIconRect(bounds, image.width, image.height);
        dvui.renderImage(.{
            .pixels = .{
                .rgba = image.rgba,
                .width = image.width,
                .height = image.height,
                .invalidation = .bytes,
            },
        }, dest, .{}) catch {};
        return;
    }

    dvui.icon(@src(), app.name, dvui.entypo.cog, .{}, .{
        .id_extra = id + 1,
        .min_size_content = .all(15),
        .max_size_content = .all(15),
        .gravity_x = 0.5,
        .gravity_y = 0.5,
        .color_text = .{ .color = C.muted },
        .role = .none,
    });
}

fn aspectFitIconRect(bounds: dvui.RectScale, width: u32, height: u32) dvui.RectScale {
    if (width == 0 or height == 0 or bounds.r.empty()) return bounds;
    const w: f32 = @floatFromInt(width);
    const h: f32 = @floatFromInt(height);
    const s = @min(bounds.r.w / w, bounds.r.h / h);
    const out_w = @round(w * s);
    const out_h = @round(h * s);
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

fn matchesAppQuery(app: apps_mod.AppInfo, query: []const u8) bool {
    if (query.len == 0) return true;
    return containsIgnoreCase(app.name, query) or
        containsIgnoreCase(app.exec_bin, query) or
        containsIgnoreCase(app.id, query);
}

fn containsIgnoreCase(haystack: []const u8, needle: []const u8) bool {
    if (needle.len == 0) return true;
    if (needle.len > haystack.len) return false;
    var i: usize = 0;
    while (i + needle.len <= haystack.len) : (i += 1) {
        if (std.ascii.eqlIgnoreCase(haystack[i .. i + needle.len], needle)) return true;
    }
    return false;
}

fn renderRenameBookmarkDialog(state: *browser.State, action: *?layout.Action) void {
    Components.sectionTitle(@src(), "重命名收藏", .{ .id_extra = 1040, .margin = .{ .h = 12 } });
    const font = Theme.font(.control);
    const line_h = font.textHeight();
    const pad_y = @max(4.0, @floor((36.0 - 2.0 - line_h) / 2.0));

    var entry_data: dvui.WidgetData = undefined;
    const res = Components.textEntry(@src(), .{
        .buffer = &state.dialog.buffer,
        .placeholder = "收藏夹显示名称",
    }, .{
        .id_extra = 1041,
        .data_out = &entry_data,
        .expand = .horizontal,
        .min_size_content = .{ .h = line_h },
        .padding = .{ .x = 10, .y = pad_y, .w = 10, .h = pad_y },
        .margin = .{ .h = 16 },
        .font = font,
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
