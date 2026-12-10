//! Linux /proc/self/mounts + statvfs volume discovery.
const std = @import("std");
const Volume = @import("../model/volumes.zig").Volume;

const libc = struct {
    const Statvfs = extern struct {
        f_bsize: usize,
        f_frsize: usize,
        f_blocks: usize,
        f_bfree: usize,
        f_bavail: usize,
        f_files: usize,
        f_ffree: usize,
        f_favail: usize,
        f_fsid: usize,
        f_flag: usize,
        f_namemax: usize,
        spare: [6]c_int,
    };
    extern "c" fn statvfs(path: [*:0]const u8, buffer: *Statvfs) c_int;
};

pub const StatResult = struct { total: u64, free: u64 };

pub fn queryStatvfs(path: []const u8) ?StatResult {
    var buffer: [4096]u8 = undefined;
    if (path.len == 0 or path.len >= buffer.len) return null;
    @memcpy(buffer[0..path.len], path);
    buffer[path.len] = 0;
    var info: libc.Statvfs = undefined;
    if (libc.statvfs(@ptrCast(&buffer), &info) != 0) return null;
    const block: u64 = @intCast(info.f_frsize);
    const total = std.math.mul(u64, @intCast(info.f_blocks), block) catch return null;
    const free = std.math.mul(u64, @intCast(info.f_bavail), block) catch return null;
    return .{ .total = total, .free = free };
}

fn isVirtualFs(fs_type: []const u8, mount_point: []const u8) bool {
    const ignored_fs = [_][]const u8{
        "proc",        "sysfs",      "tmpfs",      "devtmpfs",     "devpts",
        "cgroup",      "cgroup2",    "overlay",    "squashfs",     "tracefs",
        "debugfs",     "securityfs", "pstore",     "efivarfs",     "autofs",
        "mqueue",      "hugetlbfs",  "rpc_pipefs", "binfmt_misc",  "configfs",
        "fusectl",     "bpf",        "nsfs",       "ramfs",        "fuse.gvfsd-fuse",
        "fuse.portal", "fuse.lxcfs", "selinuxfs",  "devicemapper",
    };
    for (ignored_fs) |name| {
        if (std.mem.eql(u8, fs_type, name)) return true;
    }
    const ignored_prefixes = [_][]const u8{ "/sys", "/proc", "/dev", "/run/user/", "/run/lock", "/snap/" };
    for (ignored_prefixes) |prefix| {
        if (std.mem.startsWith(u8, mount_point, prefix)) return true;
    }
    return false;
}

fn unescapeMountField(alloc: std.mem.Allocator, raw: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(alloc);
    var i: usize = 0;
    while (i < raw.len) {
        if (raw[i] == '\\' and i + 3 < raw.len and
            raw[i + 1] >= '0' and raw[i + 1] <= '7' and
            raw[i + 2] >= '0' and raw[i + 2] <= '7' and
            raw[i + 3] >= '0' and raw[i + 3] <= '7')
        {
            const b = ((raw[i + 1] - '0') << 6) | ((raw[i + 2] - '0') << 3) | (raw[i + 3] - '0');
            try out.append(alloc, b);
            i += 4;
        } else {
            try out.append(alloc, raw[i]);
            i += 1;
        }
    }
    return out.toOwnedSlice(alloc);
}

fn deriveLabel(mount_point: []const u8) []const u8 {
    if (std.mem.eql(u8, mount_point, "/")) return "系统盘";
    if (std.mem.eql(u8, mount_point, "/home")) return "用户目录";
    const base = std.fs.path.basename(mount_point);
    return if (base.len != 0) base else mount_point;
}

fn isRemovableMount(mount_point: []const u8) bool {
    return std.mem.startsWith(u8, mount_point, "/media/") or
        std.mem.startsWith(u8, mount_point, "/run/media/") or
        std.mem.startsWith(u8, mount_point, "/mnt/");
}

pub fn parseMounts(alloc: std.mem.Allocator, content: []const u8, stat_fn: *const fn ([]const u8) ?StatResult) ![]Volume {
    var list: std.ArrayList(Volume) = .empty;
    errdefer {
        for (list.items) |v| {
            alloc.free(v.label);
            alloc.free(v.mount_point);
            alloc.free(v.device);
            alloc.free(v.fs_type);
        }
        list.deinit(alloc);
    }

    var lines = std.mem.tokenizeScalar(u8, content, '\n');
    while (lines.next()) |line| {
        var fields = std.mem.tokenizeScalar(u8, line, ' ');
        const device_raw = fields.next() orelse continue;
        const mount_raw = fields.next() orelse continue;
        const fs_raw = fields.next() orelse continue;
        if (isVirtualFs(fs_raw, mount_raw)) continue;

        const mount_point = try unescapeMountField(alloc, mount_raw);
        errdefer alloc.free(mount_point);
        if (isVirtualFs(fs_raw, mount_point)) {
            alloc.free(mount_point);
            continue;
        }

        // Deduplicate by device (preferring shorter mount point, e.g., `/` over subvolumes).
        var duplicate_idx: ?usize = null;
        for (list.items, 0..) |existing, idx| {
            if (std.mem.eql(u8, existing.mount_point, mount_point) or
                (std.mem.startsWith(u8, device_raw, "/dev/") and std.mem.eql(u8, existing.device, device_raw)))
            {
                duplicate_idx = idx;
                break;
            }
        }
        if (duplicate_idx) |idx| {
            if (mount_point.len >= list.items[idx].mount_point.len) {
                alloc.free(mount_point);
                continue;
            }
            const stat = stat_fn(mount_point) orelse {
                alloc.free(mount_point);
                continue;
            };
            const old = list.items[idx];
            alloc.free(old.label);
            alloc.free(old.mount_point);
            alloc.free(old.device);
            alloc.free(old.fs_type);
            list.items[idx] = .{
                .label = try alloc.dupe(u8, deriveLabel(mount_point)),
                .mount_point = mount_point,
                .device = try alloc.dupe(u8, device_raw),
                .fs_type = try alloc.dupe(u8, fs_raw),
                .total = stat.total,
                .free = stat.free,
                .removable = isRemovableMount(mount_point),
            };
            continue;
        }

        const stat = stat_fn(mount_point) orelse {
            alloc.free(mount_point);
            continue;
        };
        if (stat.total == 0) {
            alloc.free(mount_point);
            continue;
        }

        const label = try alloc.dupe(u8, deriveLabel(mount_point));
        errdefer alloc.free(label);
        const device = try alloc.dupe(u8, device_raw);
        errdefer alloc.free(device);
        const fs_type = try alloc.dupe(u8, fs_raw);
        errdefer alloc.free(fs_type);

        try list.append(alloc, .{
            .label = label,
            .mount_point = mount_point,
            .device = device,
            .fs_type = fs_type,
            .total = stat.total,
            .free = stat.free,
            .removable = isRemovableMount(mount_point),
        });
    }

    return list.toOwnedSlice(alloc);
}

pub fn freeVolumes(alloc: std.mem.Allocator, volumes: []Volume) void {
    for (volumes) |v| {
        alloc.free(v.label);
        alloc.free(v.mount_point);
        alloc.free(v.device);
        alloc.free(v.fs_type);
    }
    alloc.free(volumes);
}

pub fn discover(alloc: std.mem.Allocator, io: std.Io) ![]Volume {
    const file = try std.Io.Dir.cwd().openFile(io, "/proc/self/mounts", .{});
    defer file.close(io);

    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(alloc);

    var chunk: [4096]u8 = undefined;
    const max_bytes: usize = 512 * 1024;
    while (buf.items.len < max_bytes) {
        const n = file.readStreaming(io, &.{&chunk}) catch |err| switch (err) {
            error.EndOfStream => break,
            else => return err,
        };
        if (n == 0) break;
        const keep = @min(n, max_bytes - buf.items.len);
        try buf.appendSlice(alloc, chunk[0..keep]);
    }
    return parseMounts(alloc, buf.items, queryStatvfs);
}

test "parseMounts filters virtual filesystems, unescapes spaces, and deduplicates devices" {
    const sample =
        \\proc /proc proc rw 0 0
        \\tmpfs /tmp tmpfs rw 0 0
        \\/dev/nvme0n1p2 / ext4 rw 0 0
        \\/dev/nvme0n1p2 /var/lib/docker ext4 rw 0 0
        \\/dev/sdb1 /media/USB\040Drive exfat rw 0 0
    ;
    const Mock = struct {
        fn stat(_: []const u8) ?StatResult {
            return .{ .total = 1000, .free = 400 };
        }
    };
    const vols = try parseMounts(std.testing.allocator, sample, Mock.stat);
    defer freeVolumes(std.testing.allocator, vols);
    try std.testing.expectEqual(@as(usize, 2), vols.len);
    try std.testing.expectEqualStrings("系统盘", vols[0].label);
    try std.testing.expectEqualStrings("/", vols[0].mount_point);
    try std.testing.expect(!vols[0].removable);
    try std.testing.expectEqualStrings("USB Drive", vols[1].label);
    try std.testing.expectEqualStrings("/media/USB Drive", vols[1].mount_point);
    try std.testing.expect(vols[1].removable);
}

test "discover reads procfs mounts via streaming" {
    const vols = try discover(std.testing.allocator, std.testing.io);
    defer freeVolumes(std.testing.allocator, vols);
    try std.testing.expect(vols.len > 0);
}
