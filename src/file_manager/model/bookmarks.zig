//! Favorites / bookmarks model with JSON persistence under Nalume config dir.
const std = @import("std");
const loc = @import("location.zig");

pub const IconKind = enum {
    home,
    desktop,
    documents,
    downloads,
    pictures,
    music,
    videos,
    folder,
};

pub const Bookmark = struct {
    id: u64,
    label: []const u8,
    path: []const u8,
    icon: IconKind = .folder,
};

const StoredEntry = struct {
    label: []const u8,
    path: []const u8,
    icon: []const u8 = "folder",
};

const StoredDoc = struct {
    schema: u32 = 1,
    bookmarks: []const StoredEntry = &.{},
};

pub const BookmarkList = struct {
    gpa: std.mem.Allocator,
    items: std.ArrayList(Bookmark) = .empty,
    next_id: u64 = 1,

    pub fn init(gpa: std.mem.Allocator) BookmarkList {
        return .{ .gpa = gpa };
    }

    pub fn deinit(self: *BookmarkList) void {
        self.clear();
        self.items.deinit(self.gpa);
    }

    pub fn clear(self: *BookmarkList) void {
        for (self.items.items) |item| {
            self.gpa.free(item.label);
            self.gpa.free(item.path);
        }
        self.items.clearRetainingCapacity();
    }

    pub fn findById(self: *const BookmarkList, id: u64) ?Bookmark {
        for (self.items.items) |item| {
            if (item.id == id) return item;
        }
        return null;
    }

    pub fn containsPath(self: *const BookmarkList, path: []const u8) bool {
        return self.indexOfPath(path) != null;
    }

    pub fn indexOfPath(self: *const BookmarkList, path: []const u8) ?usize {
        for (self.items.items, 0..) |item, index| {
            if (std.mem.eql(u8, item.path, path)) return index;
        }
        return null;
    }

    pub fn add(self: *BookmarkList, path: []const u8, label_override: ?[]const u8, icon: IconKind) !bool {
        if (path.len == 0 or path[0] != '/') return error.InvalidPath;
        var norm_buf: [4096]u8 = undefined;
        const normalized = try loc.normalizeLocal(&norm_buf, path);
        if (self.containsPath(normalized)) return false;

        const base = std.fs.path.basename(normalized);
        const label_src = label_override orelse if (base.len != 0) base else "/";
        const owned_label = try self.gpa.dupe(u8, label_src);
        errdefer self.gpa.free(owned_label);
        const owned_path = try self.gpa.dupe(u8, normalized);
        errdefer self.gpa.free(owned_path);

        const id = self.next_id;
        self.next_id += 1;
        try self.items.append(self.gpa, .{
            .id = id,
            .label = owned_label,
            .path = owned_path,
            .icon = icon,
        });
        return true;
    }

    pub fn rename(self: *BookmarkList, id: u64, new_label: []const u8) !bool {
        const trimmed = std.mem.trim(u8, new_label, " \t\r\n");
        if (trimmed.len == 0) return error.InvalidName;
        for (self.items.items) |*item| {
            if (item.id == id) {
                const duped = try self.gpa.dupe(u8, trimmed);
                self.gpa.free(item.label);
                item.label = duped;
                return true;
            }
        }
        return false;
    }

    pub fn remove(self: *BookmarkList, id: u64) bool {
        for (self.items.items, 0..) |item, index| {
            if (item.id != id) continue;
            self.gpa.free(item.label);
            self.gpa.free(item.path);
            _ = self.items.orderedRemove(index);
            return true;
        }
        return false;
    }

    pub fn move(self: *BookmarkList, id: u64, to_index: usize) bool {
        const from_index = for (self.items.items, 0..) |item, idx| {
            if (item.id == id) break idx;
        } else return false;
        if (to_index >= self.items.items.len or from_index == to_index) return false;
        const item = self.items.orderedRemove(from_index);
        self.items.insert(self.gpa, to_index, item) catch return false;
        return true;
    }

    pub fn populateDefaults(self: *BookmarkList, io: std.Io, home: []const u8) !void {
        self.clear();
        _ = try self.add(home, "主目录", .home);
        const defaults = [_]struct { dir: []const u8, label: []const u8, icon: IconKind }{
            .{ .dir = "Desktop", .label = "桌面", .icon = .desktop },
            .{ .dir = "Documents", .label = "文档", .icon = .documents },
            .{ .dir = "Downloads", .label = "下载", .icon = .downloads },
            .{ .dir = "Pictures", .label = "图片", .icon = .pictures },
            .{ .dir = "Music", .label = "音乐", .icon = .music },
            .{ .dir = "Videos", .label = "视频", .icon = .videos },
        };
        var buf: [4096]u8 = undefined;
        for (defaults) |entry| {
            const full = loc.joinPath(&buf, home, entry.dir) catch continue;
            _ = std.Io.Dir.cwd().statFile(io, full, .{}) catch continue;
            _ = self.add(full, entry.label, entry.icon) catch continue;
        }
    }

    pub fn loadFromDir(self: *BookmarkList, io: std.Io, config_dir: []const u8) !bool {
        var path_buf: [4096]u8 = undefined;
        const file_path = try loc.joinPath(&path_buf, config_dir, "bookmarks.json");
        const bytes = std.Io.Dir.cwd().readFileAlloc(io, file_path, self.gpa, .limited(256 * 1024)) catch |err| switch (err) {
            error.FileNotFound => return false,
            else => return err,
        };
        defer self.gpa.free(bytes);

        const parsed = try std.json.parseFromSlice(StoredDoc, self.gpa, bytes, .{ .ignore_unknown_fields = true });
        defer parsed.deinit();
        if (parsed.value.schema != 1) return error.UnsupportedBookmarksSchema;

        self.clear();
        for (parsed.value.bookmarks) |entry| {
            const icon = std.meta.stringToEnum(IconKind, entry.icon) orelse .folder;
            _ = self.add(entry.path, entry.label, icon) catch continue;
        }
        return true;
    }

    pub fn saveToDir(self: *const BookmarkList, io: std.Io, config_dir: []const u8) !void {
        var dir = try std.Io.Dir.cwd().createDirPathOpen(io, config_dir, .{});
        defer dir.close(io);

        var entries = try self.gpa.alloc(StoredEntry, self.items.items.len);
        defer self.gpa.free(entries);
        for (self.items.items, 0..) |item, i| {
            entries[i] = .{ .label = item.label, .path = item.path, .icon = @tagName(item.icon) };
        }
        const doc: StoredDoc = .{ .schema = 1, .bookmarks = entries };
        const encoded = try std.json.Stringify.valueAlloc(self.gpa, doc, .{ .whitespace = .indent_2 });
        defer self.gpa.free(encoded);

        var temp_buf: [96]u8 = undefined;
        const temp_name = try std.fmt.bufPrint(&temp_buf, ".bookmarks.tmp.{d}", .{std.Io.Clock.awake.now(io).nanoseconds});
        errdefer dir.deleteFile(io, temp_name) catch {};

        var file = try dir.createFile(io, temp_name, .{ .truncate = true });
        errdefer file.close(io);
        try file.writeStreamingAll(io, encoded);
        try file.sync(io);
        file.close(io);

        try dir.rename(temp_name, dir, "bookmarks.json", io);
    }
};

test "BookmarkList add deduplicates, reorders, and round-trips JSON" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir_path = try tmp.dir.realPathFileAlloc(io, ".", gpa);
    defer gpa.free(dir_path);

    var list = BookmarkList.init(gpa);
    defer list.deinit();
    try std.testing.expect(try list.add("/home/user", "主目录", .home));
    try std.testing.expect(!try list.add("/home/user/", "主目录", .home));
    try std.testing.expect(try list.add("/home/user/Projects", null, .folder));
    try std.testing.expectEqual(@as(usize, 2), list.items.items.len);
    try std.testing.expectEqualStrings("Projects", list.items.items[1].label);

    const second_id = list.items.items[1].id;
    try std.testing.expect(list.move(second_id, 0));
    try std.testing.expectEqualStrings("Projects", list.items.items[0].label);

    try list.saveToDir(io, dir_path);

    var reloaded = BookmarkList.init(gpa);
    defer reloaded.deinit();
    try std.testing.expect(try reloaded.loadFromDir(io, dir_path));
    try std.testing.expectEqual(@as(usize, 2), reloaded.items.items.len);
    try std.testing.expectEqualStrings("Projects", reloaded.items.items[0].label);
    try std.testing.expectEqualStrings("/home/user/Projects", reloaded.items.items[0].path);
}
