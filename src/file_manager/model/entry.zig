//! Arena-backed lightweight file/trash entries and index-based sorting/filtering.
const std = @import("std");
const Files = @import("file_operations");

pub const Sort = Files.Sort;

pub const Entry = struct {
    name: []const u8,
    path: []const u8,
    trash_id: []const u8 = "",
    original_path: []const u8 = "",
    deleted_at: []const u8 = "",
    icon: []const u8 = "",
    kind: std.Io.File.Kind = .file,
    size: u64 = 0,
    modified: i96 = 0,
    launcher: bool = false,
};

pub const EntryList = struct {
    arena: std.heap.ArenaAllocator,
    items: std.ArrayList(Entry) = .empty,
    visible: std.ArrayList(usize) = .empty,
    truncated: bool = false,
    skipped: usize = 0,

    pub fn init(gpa: std.mem.Allocator) EntryList {
        return .{ .arena = std.heap.ArenaAllocator.init(gpa) };
    }

    pub fn deinit(self: *EntryList) void {
        const gpa = self.arena.child_allocator;
        self.items.deinit(gpa);
        self.visible.deinit(gpa);
        self.arena.deinit();
    }

    pub fn clear(self: *EntryList) void {
        self.items.clearRetainingCapacity();
        self.visible.clearRetainingCapacity();
        self.truncated = false;
        self.skipped = 0;
        _ = self.arena.reset(.retain_capacity);
    }

    pub fn loadListing(self: *EntryList, listing: *const Files.Listing) !void {
        self.clear();
        const gpa = self.arena.child_allocator;
        const alloc = self.arena.allocator();
        try self.items.ensureTotalCapacity(gpa, listing.entries.len);
        for (listing.entries) |src| {
            var icon: []const u8 = "";
            var launcher = false;
            if (src.desktop) |desktop| {
                if (desktop.icon) |value| icon = try alloc.dupe(u8, value);
                launcher = desktop.kind == .application;
            }
            self.items.appendAssumeCapacity(.{
                .name = try alloc.dupe(u8, src.name.slice()),
                .path = try alloc.dupe(u8, src.path.slice()),
                .icon = icon,
                .kind = src.kind,
                .size = src.size,
                .modified = src.modified,
                .launcher = launcher,
            });
        }
        self.truncated = listing.truncated;
        self.skipped = listing.skipped;
    }

    pub fn loadTrashListing(self: *EntryList, listing: *const Files.TrashListing) !void {
        self.clear();
        const gpa = self.arena.child_allocator;
        const alloc = self.arena.allocator();
        try self.items.ensureTotalCapacity(gpa, listing.entries.len);
        for (listing.entries) |src| {
            self.items.appendAssumeCapacity(.{
                .name = try alloc.dupe(u8, src.name.slice()),
                .path = try alloc.dupe(u8, src.path.slice()),
                .trash_id = try alloc.dupe(u8, src.id.slice()),
                .original_path = try alloc.dupe(u8, src.original_path.slice()),
                .deleted_at = try alloc.dupe(u8, src.deleted_at.slice()),
                .kind = src.kind,
                .size = src.size,
                .modified = src.modified,
            });
        }
        self.truncated = listing.truncated;
        self.skipped = listing.invalid_entries;
    }

    pub fn rebuildVisible(self: *EntryList, show_hidden: bool, query: []const u8, sort: Sort, descending: bool) void {
        const gpa = self.arena.child_allocator;
        self.visible.clearRetainingCapacity();
        self.visible.ensureTotalCapacity(gpa, self.items.items.len) catch {};
        for (self.items.items, 0..) |*item, index| {
            if (!matchesFilter(item, show_hidden, query)) continue;
            self.visible.append(gpa, index) catch break;
        }
        const ctx = SortCtx{ .items = self.items.items, .sort = sort, .descending = descending };
        std.mem.sort(usize, self.visible.items, ctx, SortCtx.lessThan);
    }

    pub fn matchesFilter(item: *const Entry, show_hidden: bool, query: []const u8) bool {
        if (!show_hidden and item.name.len != 0 and item.name[0] == '.') return false;
        if (query.len == 0) return true;
        return containsIgnoreCase(item.name, query);
    }

    pub fn findByPath(self: *const EntryList, path: []const u8) ?usize {
        for (self.items.items, 0..) |item, index| {
            if (std.mem.eql(u8, item.path, path)) return index;
        }
        return null;
    }

    pub fn findByTrashId(self: *const EntryList, id: []const u8) ?usize {
        for (self.items.items, 0..) |item, index| {
            if (std.mem.eql(u8, item.trash_id, id)) return index;
        }
        return null;
    }
};

const SortCtx = struct {
    items: []const Entry,
    sort: Sort,
    descending: bool,

    fn lessThan(ctx: SortCtx, a_idx: usize, b_idx: usize) bool {
        const a = ctx.items[a_idx];
        const b = ctx.items[b_idx];
        // Keep directories grouped before files when sorting by name/type.
        if ((ctx.sort == .name or ctx.sort == .type) and (a.kind == .directory) != (b.kind == .directory)) {
            return a.kind == .directory;
        }
        var order = switch (ctx.sort) {
            .name => orderIgnoreCase(a.name, b.name),
            .size => std.math.order(a.size, b.size),
            .modified => std.math.order(a.modified, b.modified),
            .type => blk: {
                if (a.kind != b.kind) break :blk std.math.order(@backingInt(a.kind), @backingInt(b.kind));
                break :blk orderIgnoreCase(std.fs.path.extension(a.name), std.fs.path.extension(b.name));
            },
        };
        if (order == .eq) order = orderIgnoreCase(a.name, b.name);
        if (order == .eq) order = std.mem.order(u8, a.name, b.name);
        return if (ctx.descending) order == .gt else order == .lt;
    }
};

fn orderIgnoreCase(a: []const u8, b: []const u8) std.math.Order {
    const len = @min(a.len, b.len);
    for (a[0..len], b[0..len]) |ca, cb| {
        const la = std.ascii.toLower(ca);
        const lb = std.ascii.toLower(cb);
        if (la < lb) return .lt;
        if (la > lb) return .gt;
    }
    return std.math.order(a.len, b.len);
}

pub fn containsIgnoreCase(haystack: []const u8, needle: []const u8) bool {
    if (needle.len == 0) return true;
    if (needle.len > haystack.len) return false;
    var index: usize = 0;
    while (index + needle.len <= haystack.len) : (index += 1) {
        if (std.ascii.eqlIgnoreCase(haystack[index .. index + needle.len], needle)) return true;
    }
    return false;
}

test "EntryList stores compact entries, filters hidden/query, and sorts by index" {
    var list = EntryList.init(std.testing.allocator);
    defer list.deinit();

    const alloc = list.arena.allocator();
    const gpa = list.arena.child_allocator;
    try list.items.appendSlice(gpa, &.{
        .{ .name = try alloc.dupe(u8, ".hidden"), .path = try alloc.dupe(u8, "/tmp/.hidden"), .kind = .file, .size = 10 },
        .{ .name = try alloc.dupe(u8, "zebra.txt"), .path = try alloc.dupe(u8, "/tmp/zebra.txt"), .kind = .file, .size = 200 },
        .{ .name = try alloc.dupe(u8, "Alpha"), .path = try alloc.dupe(u8, "/tmp/Alpha"), .kind = .directory, .size = 0 },
        .{ .name = try alloc.dupe(u8, "beta.zig"), .path = try alloc.dupe(u8, "/tmp/beta.zig"), .kind = .file, .size = 50 },
    });

    list.rebuildVisible(false, "", .name, false);
    try std.testing.expectEqual(@as(usize, 3), list.visible.items.len);
    try std.testing.expectEqualStrings("Alpha", list.items.items[list.visible.items[0]].name);
    try std.testing.expectEqualStrings("beta.zig", list.items.items[list.visible.items[1]].name);
    try std.testing.expectEqualStrings("zebra.txt", list.items.items[list.visible.items[2]].name);

    list.rebuildVisible(true, "", .size, true);
    try std.testing.expectEqual(@as(usize, 4), list.visible.items.len);
    try std.testing.expectEqualStrings("zebra.txt", list.items.items[list.visible.items[0]].name);
}
