//! Multi-tab browsing model: each tab owns its Location and heap-backed navigation History.
const std = @import("std");
const Files = @import("file_operations");
const loc = @import("location.zig");

pub const max_tabs = 16;

pub const History = struct {
    pub const capacity = 64;
    entries: std.ArrayListUnmanaged(loc.OwnedLocation) = .empty,
    index: usize = 0,

    pub fn deinit(self: *History, gpa: std.mem.Allocator) void {
        self.entries.deinit(gpa);
        self.index = 0;
    }

    pub fn count(self: *const History) usize {
        return self.entries.items.len;
    }

    pub fn canBack(self: *const History) bool {
        return self.entries.items.len > 0 and self.index > 0;
    }

    pub fn canForward(self: *const History) bool {
        return self.entries.items.len > 0 and self.index + 1 < self.entries.items.len;
    }

    pub fn current(self: *const History) ?loc.Location {
        if (self.entries.items.len == 0) return null;
        return self.entries.items[self.index].asLocation();
    }

    pub fn push(self: *History, gpa: std.mem.Allocator, location: loc.Location) !void {
        if (self.entries.items.len != 0 and self.entries.items[self.index].asLocation().eql(location)) return;
        const owned = try loc.OwnedLocation.fromLocation(location);
        if (self.entries.items.len == 0) {
            try self.entries.append(gpa, owned);
            self.index = 0;
            return;
        }
        if (self.index + 1 < self.entries.items.len) {
            self.entries.shrinkRetainingCapacity(self.index + 1);
        }
        if (self.entries.items.len >= capacity) {
            @memmove(self.entries.items[0 .. capacity - 1], self.entries.items[1..capacity]);
            self.entries.shrinkRetainingCapacity(capacity - 1);
            if (self.index != 0) self.index -= 1;
        }
        try self.entries.append(gpa, owned);
        self.index = self.entries.items.len - 1;
    }

    pub fn copyFrom(self: *History, gpa: std.mem.Allocator, other: *const History) !void {
        self.entries.clearRetainingCapacity();
        try self.entries.appendSlice(gpa, other.entries.items);
        self.index = other.index;
    }

    pub fn back(self: *History) ?loc.Location {
        if (!self.canBack()) return null;
        self.index -= 1;
        return self.entries.items[self.index].asLocation();
    }

    pub fn forward(self: *History) ?loc.Location {
        if (!self.canForward()) return null;
        self.index += 1;
        return self.entries.items[self.index].asLocation();
    }
};

pub const Tab = struct {
    id: u64 = 0,
    location: loc.OwnedLocation = .{},
    history: History = .{},
    title: Files.Text = .{},

    pub fn deinit(self: *Tab, gpa: std.mem.Allocator) void {
        self.history.deinit(gpa);
    }

    pub fn updateTitle(self: *Tab) void {
        if (self.location.scheme == .trash) {
            self.title = Files.Text.init("回收站") catch .{};
            return;
        }
        const p = self.location.path.slice();
        const base = std.fs.path.basename(p);
        self.title = Files.Text.init(if (base.len > 0) base else "/") catch .{};
    }
};

pub const TabList = struct {
    items: std.ArrayListUnmanaged(Tab) = .empty,
    active: usize = 0,
    next_id: u64 = 1,

    pub fn deinit(self: *TabList, gpa: std.mem.Allocator) void {
        for (self.items.items) |*tab| tab.deinit(gpa);
        self.items.deinit(gpa);
        self.active = 0;
    }

    pub fn count(self: *const TabList) usize {
        return self.items.items.len;
    }

    pub fn slice(self: *const TabList) []const Tab {
        return self.items.items;
    }

    pub fn open(self: *TabList, gpa: std.mem.Allocator, location: loc.Location, activate: bool) !usize {
        if (self.items.items.len >= max_tabs) return error.TooManyTabs;
        var tab: Tab = .{ .id = self.next_id };
        errdefer tab.deinit(gpa);
        try tab.location.set(location);
        try tab.history.push(gpa, location);
        tab.updateTitle();

        const idx = self.items.items.len;
        try self.items.append(gpa, tab);
        self.next_id += 1;
        if (activate) self.active = idx;
        return idx;
    }

    pub fn close(self: *TabList, gpa: std.mem.Allocator, idx: usize) bool {
        if (self.items.items.len <= 1 or idx >= self.items.items.len) return false;
        var removed = self.items.orderedRemove(idx);
        removed.deinit(gpa);
        if (self.active >= self.items.items.len) {
            self.active = self.items.items.len - 1;
        } else if (idx < self.active) {
            self.active -= 1;
        }
        return true;
    }

    pub fn switchTo(self: *TabList, idx: usize) bool {
        if (idx >= self.items.items.len or idx == self.active) return false;
        self.active = idx;
        return true;
    }

    pub fn cycle(self: *TabList, delta: isize) bool {
        if (self.items.items.len <= 1) return false;
        const n: isize = @intCast(self.items.items.len);
        const cur: isize = @intCast(self.active);
        const next: usize = @intCast(@mod(cur + delta, n));
        return self.switchTo(next);
    }

    pub fn syncActive(self: *TabList, gpa: std.mem.Allocator, location: *const loc.OwnedLocation, history: *const History) void {
        if (self.items.items.len == 0) return;
        self.items.items[self.active].location = location.*;
        self.items.items[self.active].history.copyFrom(gpa, history) catch {};
        self.items.items[self.active].updateTitle();
    }

    pub fn activeTab(self: *const TabList) ?*const Tab {
        if (self.items.items.len == 0) return null;
        return &self.items.items[self.active];
    }
};

test "TabList open, switch, cycle, and close preserve active index" {
    const gpa = std.testing.allocator;
    var tabs: TabList = .{};
    defer tabs.deinit(gpa);

    _ = try tabs.open(gpa, loc.Location.local("/home/user"), true);
    try std.testing.expectEqual(@as(usize, 1), tabs.count());
    try std.testing.expectEqualStrings("user", tabs.activeTab().?.title.slice());

    _ = try tabs.open(gpa, loc.Location.local("/home/user/Documents"), true);
    try std.testing.expectEqual(@as(usize, 2), tabs.count());
    try std.testing.expectEqual(@as(usize, 1), tabs.active);
    try std.testing.expectEqualStrings("Documents", tabs.activeTab().?.title.slice());

    _ = try tabs.open(gpa, loc.Location.trash(), false);
    try std.testing.expectEqual(@as(usize, 3), tabs.count());
    try std.testing.expectEqual(@as(usize, 1), tabs.active);
    try std.testing.expectEqualStrings("回收站", tabs.items.items[2].title.slice());

    try std.testing.expect(tabs.cycle(1));
    try std.testing.expectEqual(@as(usize, 2), tabs.active);

    try std.testing.expect(tabs.close(gpa, 2));
    try std.testing.expectEqual(@as(usize, 2), tabs.count());
    try std.testing.expectEqual(@as(usize, 1), tabs.active);

    try std.testing.expect(tabs.switchTo(0));
    try std.testing.expectEqual(@as(usize, 0), tabs.active);
}
