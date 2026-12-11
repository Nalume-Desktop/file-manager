//! Multi-selection state supporting single click, Ctrl-toggle, Shift-range, and select-all.
const std = @import("std");

pub const Selection = struct {
    allocator: std.mem.Allocator,
    set: std.AutoHashMapUnmanaged(usize, void) = .empty,
    primary: ?usize = null,
    anchor: ?usize = null,

    pub fn init(allocator: std.mem.Allocator) Selection {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *Selection) void {
        self.set.deinit(self.allocator);
    }

    pub fn clear(self: *Selection) void {
        self.set.clearRetainingCapacity();
        self.primary = null;
        self.anchor = null;
    }

    pub fn count(self: *const Selection) usize {
        return self.set.count();
    }

    pub fn isSelected(self: *const Selection, index: usize) bool {
        return self.set.contains(index);
    }

    pub fn selectSingle(self: *Selection, index: usize) void {
        self.set.clearRetainingCapacity();
        self.set.put(self.allocator, index, {}) catch return;
        self.primary = index;
        self.anchor = index;
    }

    pub fn add(self: *Selection, index: usize) void {
        self.set.put(self.allocator, index, {}) catch return;
        self.primary = index;
        if (self.anchor == null) self.anchor = index;
    }

    pub fn toggle(self: *Selection, index: usize) void {
        if (self.set.remove(index)) {
            if (self.primary == index) {
                var it = self.set.keyIterator();
                self.primary = if (it.next()) |next| next.* else null;
            }
            if (self.anchor == index) self.anchor = self.primary;
            return;
        }
        self.set.put(self.allocator, index, {}) catch return;
        self.primary = index;
        if (self.anchor == null) self.anchor = index;
    }

    pub fn selectRange(self: *Selection, target_index: usize, visible: []const usize) void {
        const anchor_index = self.anchor orelse {
            self.selectSingle(target_index);
            return;
        };
        const a_pos = std.mem.indexOfScalar(usize, visible, anchor_index) orelse {
            self.selectSingle(target_index);
            return;
        };
        const b_pos = std.mem.indexOfScalar(usize, visible, target_index) orelse return;
        const lo = @min(a_pos, b_pos);
        const hi = @max(a_pos, b_pos);
        self.set.clearRetainingCapacity();
        for (visible[lo .. hi + 1]) |idx| {
            self.set.put(self.allocator, idx, {}) catch break;
        }
        self.primary = target_index;
    }

    pub fn selectAll(self: *Selection, visible: []const usize) void {
        self.set.clearRetainingCapacity();
        for (visible) |idx| {
            self.set.put(self.allocator, idx, {}) catch break;
        }
        self.primary = if (visible.len != 0) visible[0] else null;
        self.anchor = self.primary;
    }

    /// Prune indices that are no longer present in `visible`.
    pub fn prune(self: *Selection, visible: []const usize) void {
        if (self.set.count() == 0) return;
        if (visible.len == 0) {
            self.clear();
            return;
        }
        var kept: std.AutoHashMapUnmanaged(usize, void) = .empty;
        defer kept.deinit(self.allocator);
        kept.ensureTotalCapacity(self.allocator, @intCast(@min(self.set.count(), visible.len))) catch {};
        for (visible) |idx| {
            if (self.set.contains(idx)) {
                kept.put(self.allocator, idx, {}) catch return;
            }
        }
        std.mem.swap(std.AutoHashMapUnmanaged(usize, void), &self.set, &kept);
        if (self.primary) |p| if (!self.set.contains(p)) {
            var it = self.set.keyIterator();
            self.primary = if (it.next()) |next| next.* else null;
        };
        if (self.anchor) |a| if (!self.set.contains(a)) {
            self.anchor = self.primary;
        };
    }

    /// Collect selected indices in visible display order.
    pub fn ordered(self: *const Selection, allocator: std.mem.Allocator, visible: []const usize) ![]usize {
        var out: std.ArrayList(usize) = .empty;
        errdefer out.deinit(allocator);
        for (visible) |idx| {
            if (self.set.contains(idx)) try out.append(allocator, idx);
        }
        return out.toOwnedSlice(allocator);
    }
};

test "Selection supports single, toggle, range, selectAll, and prune" {
    var sel = Selection.init(std.testing.allocator);
    defer sel.deinit();

    const visible = [_]usize{ 2, 0, 5, 3 };
    sel.selectSingle(0);
    try std.testing.expectEqual(@as(usize, 1), sel.count());
    sel.selectRange(3, &visible);
    try std.testing.expectEqual(@as(usize, 3), sel.count());
    try std.testing.expect(sel.isSelected(0));
    try std.testing.expect(sel.isSelected(5));
    try std.testing.expect(sel.isSelected(3));

    sel.toggle(5);
    try std.testing.expect(!sel.isSelected(5));
    try std.testing.expectEqual(@as(usize, 2), sel.count());

    sel.selectAll(&visible);
    try std.testing.expectEqual(@as(usize, 4), sel.count());

    sel.prune(&.{ 2, 3 });
    try std.testing.expectEqual(@as(usize, 2), sel.count());
    try std.testing.expect(!sel.isSelected(0));
}
