//! Linux special-file inspection: block/char device numbers, sysfs metadata, owner, and IPC hints.
//! Never calls `open()` on device nodes, FIFOs, or sockets to avoid blocking or triggering device I/O.
const std = @import("std");

pub const DevNum = struct {
    major: u32,
    minor: u32,
};

pub const VirtualFsKind = enum {
    none,
    procfs,
    sysfs,
    devtmpfs,

    pub fn isReadOnlyKernelFs(self: VirtualFsKind) bool {
        return self == .procfs or self == .sysfs;
    }

    pub fn label(self: VirtualFsKind) []const u8 {
        return switch (self) {
            .none => "",
            .procfs => "虚拟文件系统 (procfs) — 内核进程与运行时接口，文件大小常为 0，不支持常规增删改",
            .sysfs => "虚拟文件系统 (sysfs) — 内核设备与驱动属性接口，不支持常规增删改",
            .devtmpfs => "设备文件系统 (devtmpfs) — 包含系统设备节点，设备文件已受安全保护",
        };
    }
};

pub const EntryProbe = struct {
    dev_major: u32 = 0,
    dev_minor: u32 = 0,
    has_dev_num: bool = false,
    broken_link: bool = false,
    link_target_is_dir: bool = false,
    inaccessible: bool = false,
    executable: bool = false,
};

pub const DeviceInfo = struct {
    has_rdev: bool = false,
    major: u32 = 0,
    minor: u32 = 0,
    block_bytes: ?u64 = null,
    subsystem: [64]u8 = @splat(0),
    subsystem_len: usize = 0,
    driver: [64]u8 = @splat(0),
    driver_len: usize = 0,
    model: [96]u8 = @splat(0),
    model_len: usize = 0,
    has_owner: bool = false,
    uid: u32 = 0,
    gid: u32 = 0,
    owner_label: [64]u8 = @splat(0),
    owner_len: usize = 0,
    link_target: [512]u8 = @splat(0),
    link_target_len: usize = 0,
    link_broken: bool = false,
    link_target_is_dir: bool = false,
    ipc_hint: []const u8 = "",

    pub fn subsystemSlice(self: *const DeviceInfo) []const u8 {
        return self.subsystem[0..self.subsystem_len];
    }

    pub fn driverSlice(self: *const DeviceInfo) []const u8 {
        return self.driver[0..self.driver_len];
    }

    pub fn modelSlice(self: *const DeviceInfo) []const u8 {
        return self.model[0..self.model_len];
    }

    pub fn ownerSlice(self: *const DeviceInfo) []const u8 {
        return self.owner_label[0..self.owner_len];
    }

    pub fn linkTargetSlice(self: *const DeviceInfo) []const u8 {
        return self.link_target[0..self.link_target_len];
    }
};

pub fn detectVirtualFs(path: []const u8) VirtualFsKind {
    if (matchesPrefix(path, "/proc")) return .procfs;
    if (matchesPrefix(path, "/sys")) return .sysfs;
    if (matchesPrefix(path, "/dev")) return .devtmpfs;
    return .none;
}

fn matchesPrefix(path: []const u8, prefix: []const u8) bool {
    if (!std.mem.startsWith(u8, path, prefix)) return false;
    return path.len == prefix.len or path[prefix.len] == '/';
}

pub fn isSpecial(kind: std.Io.File.Kind) bool {
    return switch (kind) {
        .block_device, .character_device, .named_pipe, .unix_domain_socket => true,
        else => false,
    };
}

pub fn isDevice(kind: std.Io.File.Kind) bool {
    return kind == .block_device or kind == .character_device;
}

pub fn decodeMajor(rdev: u64) u32 {
    return @truncate(((rdev >> 8) & 0x0000_0fff) | ((rdev >> 32) & 0xffff_f000));
}

pub fn decodeMinor(rdev: u64) u32 {
    return @truncate((rdev & 0x0000_00ff) | ((rdev >> 12) & 0xffff_ff00));
}

pub fn formatDevNum(major: u32, minor: u32, buf: []u8) []const u8 {
    return std.fmt.bufPrint(buf, "{d}, {d}", .{ major, minor }) catch "";
}

pub fn probeRdev(path: []const u8) ?DevNum {
    const st = statxPath(path, false) orelse return null;
    return .{
        .major = st.rdev_major,
        .minor = st.rdev_minor,
    };
}

/// Lightweight per-entry probe for listing: device numbers, symlink state, access check, and +x bit.
/// Never calls `open()` on any file or device node.
pub fn probeEntry(path: []const u8, kind: std.Io.File.Kind) EntryProbe {
    var out: EntryProbe = .{};
    if (path.len == 0 or path.len >= std.fs.max_path_bytes) return out;

    if (isDevice(kind)) {
        if (statxPath(path, false)) |st| {
            out.has_dev_num = true;
            out.dev_major = st.rdev_major;
            out.dev_minor = st.rdev_minor;
        }
        return out;
    }

    if (kind == .sym_link) {
        if (statxPath(path, true)) |target_st| {
            out.link_target_is_dir = (target_st.mode & std.os.linux.S.IFMT) == std.os.linux.S.IFDIR;
        } else {
            out.broken_link = true;
        }
        return out;
    }

    if (kind == .file) {
        if (statxPath(path, false)) |st| {
            out.executable = (st.mode & 0o111) != 0;
        }
        out.inaccessible = isAccessDenied(path, std.os.linux.R_OK);
    } else if (kind == .directory) {
        out.inaccessible = isAccessDenied(path, std.os.linux.R_OK | std.os.linux.X_OK);
    }
    return out;
}

/// Inspect a file/directory/symlink/special-file asynchronously (call on worker thread).
pub fn inspect(io: std.Io, path: []const u8, kind: std.Io.File.Kind) DeviceInfo {
    var info: DeviceInfo = .{};

    if (statxPath(path, false)) |st| {
        info.has_owner = true;
        info.uid = st.uid;
        info.gid = st.gid;
        resolveOwnerLabel(io, st.uid, st.gid, &info);

        if (isDevice(kind)) {
            info.has_rdev = true;
            info.major = st.rdev_major;
            info.minor = st.rdev_minor;
            inspectSysfs(io, kind, info.major, info.minor, &info);
        }
    }

    if (kind == .sym_link) {
        var lbuf: [512]u8 = undefined;
        if (readSymlinkTarget(path, &lbuf)) |target| {
            copyFixed(&info.link_target, &info.link_target_len, target);
        }
        if (statxPath(path, true)) |target_st| {
            info.link_target_is_dir = (target_st.mode & std.os.linux.S.IFMT) == std.os.linux.S.IFDIR;
        } else {
            info.link_broken = true;
        }
    }

    if (kind == .unix_domain_socket or kind == .named_pipe) {
        info.ipc_hint = detectIpcHint(path, kind);
    }

    return info;
}

pub fn readSymlinkTarget(path: []const u8, out_buf: []u8) ?[]const u8 {
    if (path.len == 0 or path.len >= std.fs.max_path_bytes) return null;
    var zbuf: [std.fs.max_path_bytes]u8 = undefined;
    @memcpy(zbuf[0..path.len], path);
    zbuf[path.len] = 0;
    const rc = std.os.linux.readlink(zbuf[0..path.len :0], out_buf.ptr, out_buf.len);
    if (std.os.linux.errno(rc) != .SUCCESS) return null;
    const target = out_buf[0..rc];
    if (target.len == 0) return null;
    return target;
}

/// Resolve a symlink's target to a normalized absolute path (handles relative targets).
pub fn resolveSymlinkTargetPath(link_path: []const u8, out_buf: []u8) ?[]const u8 {
    var raw_buf: [std.fs.max_path_bytes]u8 = undefined;
    const raw = readSymlinkTarget(link_path, &raw_buf) orelse return null;

    var combined_buf: [std.fs.max_path_bytes]u8 = undefined;
    const combined: []const u8 = if (raw[0] == '/')
        raw
    else blk: {
        const parent = std.fs.path.dirname(link_path) orelse "/";
        const sep: []const u8 = if (std.mem.eql(u8, parent, "/")) "" else "/";
        break :blk std.fmt.bufPrint(&combined_buf, "{s}{s}{s}", .{ parent, sep, raw }) catch return null;
    };

    // Normalize '.' and '..' segments into out_buf.
    var segs: [128][]const u8 = undefined;
    var seg_count: usize = 0;
    var it = std.mem.splitScalar(u8, combined, '/');
    while (it.next()) |seg| {
        if (seg.len == 0 or std.mem.eql(u8, seg, ".")) continue;
        if (std.mem.eql(u8, seg, "..")) {
            if (seg_count > 0) seg_count -= 1;
            continue;
        }
        if (seg_count < segs.len) {
            segs[seg_count] = seg;
            seg_count += 1;
        }
    }

    if (seg_count == 0) {
        if (out_buf.len < 1) return null;
        out_buf[0] = '/';
        return out_buf[0..1];
    }
    var pos: usize = 0;
    for (segs[0..seg_count]) |seg| {
        if (pos + 1 + seg.len > out_buf.len) return null;
        out_buf[pos] = '/';
        pos += 1;
        @memcpy(out_buf[pos .. pos + seg.len], seg);
        pos += seg.len;
    }
    return out_buf[0..pos];
}

pub fn isTargetDirectory(path: []const u8) bool {
    const st = statxPath(path, true) orelse return false;
    return (st.mode & std.os.linux.S.IFMT) == std.os.linux.S.IFDIR;
}

fn isAccessDenied(path: []const u8, mode: std.os.linux.mode_t) bool {
    if (path.len == 0 or path.len >= std.fs.max_path_bytes) return false;
    var zbuf: [std.fs.max_path_bytes]u8 = undefined;
    @memcpy(zbuf[0..path.len], path);
    zbuf[path.len] = 0;
    const rc = std.os.linux.faccessat(std.os.linux.AT.FDCWD, zbuf[0..path.len :0], mode, 0);
    return std.os.linux.errno(rc) == .ACCES;
}

fn statxPath(path: []const u8, follow_symlinks: bool) ?std.os.linux.Statx {
    if (path.len == 0 or path.len >= std.fs.max_path_bytes) return null;
    var zbuf: [std.fs.max_path_bytes]u8 = undefined;
    @memcpy(zbuf[0..path.len], path);
    zbuf[path.len] = 0;
    const path_z: [*:0]const u8 = zbuf[0..path.len :0];
    var st: std.os.linux.Statx = std.mem.zeroes(std.os.linux.Statx);
    const flags: u32 = if (follow_symlinks) 0 else std.os.linux.AT.SYMLINK_NOFOLLOW;
    const rc = std.os.linux.statx(
        std.os.linux.AT.FDCWD,
        path_z,
        flags,
        .{ .TYPE = true, .MODE = true, .UID = true, .GID = true },
        &st,
    );
    if (std.os.linux.errno(rc) != .SUCCESS) return null;
    return st;
}

fn inspectSysfs(io: std.Io, kind: std.Io.File.Kind, major: u32, minor: u32, info: *DeviceInfo) void {
    const class_dir: []const u8 = if (kind == .block_device) "block" else "char";
    var path_buf: [256]u8 = undefined;

    if (std.fmt.bufPrint(&path_buf, "/sys/dev/{s}/{d}:{d}/subsystem", .{ class_dir, major, minor })) |sub_path| {
        var link_buf: [256]u8 = undefined;
        if (readLinkBasename(sub_path, &link_buf)) |sub_name| {
            copyFixed(&info.subsystem, &info.subsystem_len, sub_name);
        }
    } else |_| {}

    if (std.fmt.bufPrint(&path_buf, "/sys/dev/{s}/{d}:{d}/device/driver", .{ class_dir, major, minor })) |drv_path| {
        var link_buf: [256]u8 = undefined;
        if (readLinkBasename(drv_path, &link_buf)) |drv_name| {
            copyFixed(&info.driver, &info.driver_len, drv_name);
        }
    } else |_| {}

    if (kind == .block_device) {
        if (std.fmt.bufPrint(&path_buf, "/sys/dev/block/{d}:{d}/size", .{ major, minor })) |sz_path| {
            var txt_buf: [64]u8 = undefined;
            if (readTrimmedFile(io, sz_path, &txt_buf)) |sectors_str| {
                if (std.fmt.parseInt(u64, sectors_str, 10)) |sectors| {
                    info.block_bytes = sectors *| 512;
                } else |_| {}
            }
        } else |_| {}

        const model_candidates = [_][]const u8{
            "/sys/dev/block/{d}:{d}/device/model",
            "/sys/dev/block/{d}:{d}/../device/model",
        };
        inline for (model_candidates) |tmpl| {
            if (info.model_len > 0) break;
            if (std.fmt.bufPrint(&path_buf, tmpl, .{ major, minor })) |m_path| {
                var txt_buf: [128]u8 = undefined;
                if (readTrimmedFile(io, m_path, &txt_buf)) |m_str| {
                    copyFixed(&info.model, &info.model_len, m_str);
                }
            } else |_| {}
        }
    }
}

fn readLinkBasename(path: []const u8, out_buf: []u8) ?[]const u8 {
    if (path.len == 0 or path.len >= std.fs.max_path_bytes) return null;
    var zbuf: [std.fs.max_path_bytes]u8 = undefined;
    @memcpy(zbuf[0..path.len], path);
    zbuf[path.len] = 0;
    const rc = std.os.linux.readlink(zbuf[0..path.len :0], out_buf.ptr, out_buf.len);
    if (std.os.linux.errno(rc) != .SUCCESS) return null;
    const target = out_buf[0..rc];
    if (target.len == 0) return null;
    return std.fs.path.basename(target);
}

fn readTrimmedFile(io: std.Io, path: []const u8, buf: []u8) ?[]const u8 {
    const data = std.Io.Dir.cwd().readFile(io, path, buf) catch return null;
    const trimmed = std.mem.trim(u8, data, " \t\r\n");
    if (trimmed.len == 0) return null;
    return trimmed;
}

fn resolveOwnerLabel(io: std.Io, uid: u32, gid: u32, info: *DeviceInfo) void {
    var u_buf: [32]u8 = undefined;
    var g_buf: [32]u8 = undefined;
    const u_name = lookupColonId(io, "/etc/passwd", uid, &u_buf) orelse
        (std.fmt.bufPrint(&u_buf, "{d}", .{uid}) catch "");
    const g_name = lookupColonId(io, "/etc/group", gid, &g_buf) orelse
        (std.fmt.bufPrint(&g_buf, "{d}", .{gid}) catch "");
    var out_buf: [64]u8 = undefined;
    if (std.fmt.bufPrint(&out_buf, "{s}:{s}", .{ u_name, g_name })) |s| {
        copyFixed(&info.owner_label, &info.owner_len, s);
    } else |_| {}
}

fn lookupColonId(io: std.Io, db_path: []const u8, target_id: u32, out_buf: []u8) ?[]const u8 {
    var file_buf: [64 * 1024]u8 = undefined;
    const bytes = std.Io.Dir.cwd().readFile(io, db_path, &file_buf) catch return null;
    var lines = std.mem.splitScalar(u8, bytes, '\n');
    while (lines.next()) |line| {
        if (line.len == 0 or line[0] == '#') continue;
        var cols = std.mem.splitScalar(u8, line, ':');
        const name = cols.next() orelse continue;
        _ = cols.next() orelse continue;
        const id_str = cols.next() orelse continue;
        const parsed = std.fmt.parseInt(u32, id_str, 10) catch continue;
        if (parsed == target_id) {
            const n = @min(name.len, out_buf.len);
            @memcpy(out_buf[0..n], name[0..n]);
            return out_buf[0..n];
        }
    }
    return null;
}

pub fn detectIpcHint(path: []const u8, kind: std.Io.File.Kind) []const u8 {
    const name = std.fs.path.basename(path);
    if (kind == .named_pipe) {
        return "进程间通信命名管道（FIFO），读取会阻塞";
    }
    if (std.mem.startsWith(u8, name, "wayland-")) return "Wayland 图形合成器通信套接字";
    if (std.mem.startsWith(u8, name, "pipewire")) return "PipeWire 音视频守护进程套接字";
    if (std.mem.eql(u8, name, "bus") or std.mem.indexOf(u8, path, "dbus") != null) return "D-Bus 系统/会话消息总线套接字";
    if (std.mem.indexOf(u8, path, "pulse") != null) return "PulseAudio 音频通信套接字";
    if (std.mem.indexOf(u8, path, "systemd") != null) return "systemd 服务通信套接字";
    return "本地 Unix 域套接字（IPC 端点）";
}

fn copyFixed(dest: []u8, len_out: *usize, src: []const u8) void {
    const n = @min(dest.len, src.len);
    @memcpy(dest[0..n], src[0..n]);
    len_out.* = n;
}

test "decodeMajor and decodeMinor match Linux gnu_dev_makedev layout" {
    // major=8, minor=0 -> (8 << 8) | 0 = 0x800
    try std.testing.expectEqual(@as(u32, 8), decodeMajor(0x800));
    try std.testing.expectEqual(@as(u32, 0), decodeMinor(0x800));
    // major=259, minor=3 -> (259 << 8) | 3 = 0x10303
    try std.testing.expectEqual(@as(u32, 259), decodeMajor(0x10303));
    try std.testing.expectEqual(@as(u32, 3), decodeMinor(0x10303));
    // extended minor > 255: major=1, minor=300 (0x12c -> low 0x2c, high 0x1 << 20)
    const ext_rdev: u64 = (1 << 8) | 0x2c | (1 << 20);
    try std.testing.expectEqual(@as(u32, 1), decodeMajor(ext_rdev));
    try std.testing.expectEqual(@as(u32, 300), decodeMinor(ext_rdev));
}

test "detectIpcHint identifies common runtime sockets and FIFOs" {
    try std.testing.expect(std.mem.indexOf(u8, detectIpcHint("/run/user/1000/wayland-0", .unix_domain_socket), "Wayland") != null);
    try std.testing.expect(std.mem.indexOf(u8, detectIpcHint("/run/user/1000/pipewire-0", .unix_domain_socket), "PipeWire") != null);
    try std.testing.expect(std.mem.indexOf(u8, detectIpcHint("/tmp/my.fifo", .named_pipe), "FIFO") != null);
}

test "probeRdev reads /dev/null device number via statx" {
    const dev = probeRdev("/dev/null") orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(u32, 1), dev.major);
    try std.testing.expectEqual(@as(u32, 3), dev.minor);
}

test "detectVirtualFs classifies procfs, sysfs, devtmpfs, and regular paths" {
    try std.testing.expectEqual(VirtualFsKind.procfs, detectVirtualFs("/proc"));
    try std.testing.expectEqual(VirtualFsKind.procfs, detectVirtualFs("/proc/1/fd"));
    try std.testing.expectEqual(VirtualFsKind.sysfs, detectVirtualFs("/sys/class/net"));
    try std.testing.expectEqual(VirtualFsKind.devtmpfs, detectVirtualFs("/dev"));
    try std.testing.expectEqual(VirtualFsKind.none, detectVirtualFs("/dev_backup"));
    try std.testing.expectEqual(VirtualFsKind.none, detectVirtualFs("/home/user"));
}
