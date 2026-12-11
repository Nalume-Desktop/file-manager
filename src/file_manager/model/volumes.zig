//! Mounted disk/volume model and capacity formatting helpers.
const std = @import("std");

pub const Volume = struct {
    label: []const u8,
    mount_point: []const u8,
    device: []const u8,
    fs_type: []const u8,
    total: u64 = 0,
    free: u64 = 0,
    removable: bool = false,

    pub fn used(self: Volume) u64 {
        return if (self.total > self.free) self.total - self.free else 0;
    }

    pub fn usedFraction(self: Volume) f32 {
        if (self.total == 0) return 0;
        return @min(1.0, @as(f32, @floatFromInt(self.used())) / @as(f32, @floatFromInt(self.total)));
    }
};

pub const VolumeList = struct {
    arena: std.heap.ArenaAllocator,
    items: std.ArrayList(Volume) = .empty,

    pub fn init(gpa: std.mem.Allocator) VolumeList {
        return .{ .arena = std.heap.ArenaAllocator.init(gpa) };
    }

    pub fn deinit(self: *VolumeList) void {
        const gpa = self.arena.child_allocator;
        self.items.deinit(gpa);
        self.arena.deinit();
    }

    pub fn replaceFrom(self: *VolumeList, src: []const Volume) !void {
        const gpa = self.arena.child_allocator;
        self.items.clearRetainingCapacity();
        _ = self.arena.reset(.retain_capacity);
        const alloc = self.arena.allocator();
        try self.items.ensureTotalCapacity(gpa, src.len);
        for (src) |v| {
            self.items.appendAssumeCapacity(.{
                .label = try alloc.dupe(u8, v.label),
                .mount_point = try alloc.dupe(u8, v.mount_point),
                .device = try alloc.dupe(u8, v.device),
                .fs_type = try alloc.dupe(u8, v.fs_type),
                .total = v.total,
                .free = v.free,
                .removable = v.removable,
            });
        }
    }

    pub fn findForPath(self: *const VolumeList, path: []const u8) ?Volume {
        var best: ?Volume = null;
        for (self.items.items) |vol| {
            if (!pathMatchesMount(path, vol.mount_point)) continue;
            if (best == null or vol.mount_point.len > best.?.mount_point.len) {
                best = vol;
            }
        }
        return best;
    }

    pub fn findByDevice(self: *const VolumeList, device_path: []const u8) ?Volume {
        if (device_path.len == 0) return null;
        for (self.items.items) |vol| {
            if (std.mem.eql(u8, vol.device, device_path)) return vol;
        }
        return null;
    }

    pub fn findByMountPoint(self: *const VolumeList, mount_point: []const u8) ?Volume {
        if (mount_point.len == 0) return null;
        for (self.items.items) |vol| {
            if (std.mem.eql(u8, vol.mount_point, mount_point)) return vol;
        }
        return null;
    }
};

fn pathMatchesMount(path: []const u8, mount_point: []const u8) bool {
    if (std.mem.eql(u8, mount_point, "/")) return path.len != 0 and path[0] == '/';
    if (!std.mem.startsWith(u8, path, mount_point)) return false;
    return path.len == mount_point.len or path[mount_point.len] == '/';
}

pub fn formatCapacity(bytes: u64, buffer: []u8) []const u8 {
    if (bytes < 1024 * 1024) {
        const kb = @as(f64, @floatFromInt(bytes)) / 1024.0;
        return std.fmt.bufPrint(buffer, "{d:.0} KB", .{kb}) catch "";
    }
    if (bytes < 1024 * 1024 * 1024) {
        const mb = @as(f64, @floatFromInt(bytes)) / (1024.0 * 1024.0);
        return std.fmt.bufPrint(buffer, "{d:.0} MB", .{mb}) catch "";
    }
    const gb = @as(f64, @floatFromInt(bytes)) / (1024.0 * 1024.0 * 1024.0);
    if (gb >= 1000.0) {
        const tb = gb / 1024.0;
        return std.fmt.bufPrint(buffer, "{d:.2} TB", .{tb}) catch "";
    }
    if (gb >= 10.0) return std.fmt.bufPrint(buffer, "{d:.0} GB", .{gb}) catch "";
    return std.fmt.bufPrint(buffer, "{d:.1} GB", .{gb}) catch "";
}

test "VolumeList findForPath selects deepest matching mount" {
    var vols = VolumeList.init(std.testing.allocator);
    defer vols.deinit();
    try vols.replaceFrom(&.{
        .{ .label = "系统盘", .mount_point = "/", .device = "/dev/nvme0n1p2", .fs_type = "ext4", .total = 100, .free = 40 },
        .{ .label = "数据盘", .mount_point = "/mnt/data", .device = "/dev/sda1", .fs_type = "ext4", .total = 200, .free = 100 },
    });
    const match = vols.findForPath("/mnt/data/projects").?;
    try std.testing.expectEqualStrings("数据盘", match.label);
    const root_match = vols.findForPath("/mnt/data2/file").?;
    try std.testing.expectEqualStrings("系统盘", root_match.label);
    const dev_match = vols.findByDevice("/dev/sda1").?;
    try std.testing.expectEqualStrings("/mnt/data", dev_match.mount_point);
    try std.testing.expect(vols.findByDevice("/dev/null") == null);
    const mp_match = vols.findByMountPoint("/mnt/data").?;
    try std.testing.expectEqualStrings("/dev/sda1", mp_match.device);
    try std.testing.expect(vols.findByMountPoint("/mnt/data/sub") == null);
}
