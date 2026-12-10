//! Unified location model: local paths, Trash, and future cloud providers.
const std = @import("std");
const Files = @import("file_operations");

pub const Text = Files.Text;

pub const Scheme = enum {
    local,
    trash,
    // Reserved for future cloud storage providers.
};

pub const Location = struct {
    scheme: Scheme = .local,
    authority: []const u8 = "",
    path: []const u8 = "",

    pub fn local(path: []const u8) Location {
        return .{ .scheme = .local, .path = path };
    }

    pub fn trash() Location {
        return .{ .scheme = .trash, .path = "/" };
    }

    pub fn eql(a: Location, b: Location) bool {
        return a.scheme == b.scheme and
            std.mem.eql(u8, a.authority, b.authority) and
            std.mem.eql(u8, a.path, b.path);
    }

    pub fn isRoot(self: Location) bool {
        return switch (self.scheme) {
            .trash => true,
            .local => std.mem.eql(u8, self.path, "/"),
        };
    }

    pub fn parent(self: Location) ?Location {
        if (self.scheme == .trash) return null;
        if (self.isRoot()) return null;
        const dir = std.fs.path.dirname(self.path) orelse return null;
        return .{ .scheme = self.scheme, .authority = self.authority, .path = dir };
    }

    pub fn formatUri(self: Location, buf: []u8) ![]const u8 {
        return switch (self.scheme) {
            .trash => std.fmt.bufPrint(buf, "trash:///", .{}),
            .local => std.fmt.bufPrint(buf, "{s}", .{self.path}),
        };
    }
};

pub const OwnedLocation = struct {
    scheme: Scheme = .local,
    authority: Text = .{},
    path: Text = .{},

    pub fn set(self: *OwnedLocation, loc: Location) !void {
        self.* = try fromLocation(loc);
    }

    pub fn fromLocation(loc: Location) !OwnedLocation {
        return .{
            .scheme = loc.scheme,
            .authority = try Text.init(loc.authority),
            .path = try Text.init(loc.path),
        };
    }

    pub fn fromLocal(path: []const u8) !OwnedLocation {
        return .{
            .scheme = .local,
            .path = try Text.init(path),
        };
    }

    pub fn initTrash() OwnedLocation {
        return .{
            .scheme = .trash,
            .path = Text.init("/") catch unreachable,
        };
    }

    pub fn asLocation(self: *const OwnedLocation) Location {
        return .{
            .scheme = self.scheme,
            .authority = self.authority.slice(),
            .path = self.path.slice(),
        };
    }

    pub fn eql(a: *const OwnedLocation, b: *const OwnedLocation) bool {
        return a.asLocation().eql(b.asLocation());
    }
};

/// Join `base` directory and `name` cleanly, avoiding `"//name"` when `base == "/"`.
pub fn joinPath(buf: []u8, base: []const u8, name: []const u8) ![]const u8 {
    if (base.len == 0 or name.len == 0) return error.InvalidPath;
    if (std.mem.eql(u8, base, "/")) {
        return std.fmt.bufPrint(buf, "/{s}", .{name});
    }
    const trimmed = std.mem.trimEnd(u8, base, "/");
    if (trimmed.len == 0) return std.fmt.bufPrint(buf, "/{s}", .{name});
    return std.fmt.bufPrint(buf, "{s}/{s}", .{ trimmed, name });
}

/// Normalize a local path: collapse duplicate `/` and resolve `.` / `..`.
pub fn normalizeLocal(buf: []u8, raw: []const u8) ![]const u8 {
    if (raw.len == 0 or raw[0] != '/') return error.InvalidPath;
    var parts: [128][]const u8 = undefined;
    var count: usize = 0;
    var it = std.mem.tokenizeScalar(u8, raw, '/');
    while (it.next()) |seg| {
        if (std.mem.eql(u8, seg, ".")) continue;
        if (std.mem.eql(u8, seg, "..")) {
            if (count > 0) count -= 1;
            continue;
        }
        if (count >= parts.len) return error.PathTooLong;
        parts[count] = seg;
        count += 1;
    }
    if (count == 0) {
        if (buf.len < 1) return error.PathTooLong;
        buf[0] = '/';
        return buf[0..1];
    }
    var out: usize = 0;
    for (parts[0..count]) |seg| {
        if (out + 1 + seg.len > buf.len) return error.PathTooLong;
        buf[out] = '/';
        out += 1;
        @memcpy(buf[out .. out + seg.len], seg);
        out += seg.len;
    }
    return buf[0..out];
}

/// Parse user-entered path string in the editable address bar.
/// Supports `trash:///`, `~`, `~/...`, absolute paths, and relative paths against `current`.
pub fn parseUserInput(raw_input: []const u8, current: Location, home: []const u8, out_buf: []u8) !OwnedLocation {
    const trimmed = std.mem.trim(u8, raw_input, " \t\r\n");
    if (trimmed.len == 0) return error.InvalidPath;

    if (std.mem.eql(u8, trimmed, "trash:///") or std.mem.eql(u8, trimmed, "trash:")) {
        return OwnedLocation.initTrash();
    }

    var scratch: [4096]u8 = undefined;
    const expanded: []const u8 = if (std.mem.eql(u8, trimmed, "~"))
        home
    else if (std.mem.startsWith(u8, trimmed, "~/"))
        try joinPath(&scratch, home, trimmed[2..])
    else if (trimmed[0] == '/')
        trimmed
    else if (current.scheme == .local and current.path.len != 0)
        try joinPath(&scratch, current.path, trimmed)
    else
        try joinPath(&scratch, home, trimmed);

    const normalized = try normalizeLocal(out_buf, expanded);
    return OwnedLocation.fromLocal(normalized);
}

test "joinPath handles root and nested directories cleanly" {
    var buf: [256]u8 = undefined;
    try std.testing.expectEqualStrings("/etc", try joinPath(&buf, "/", "etc"));
    try std.testing.expectEqualStrings("/home/user/docs", try joinPath(&buf, "/home/user", "docs"));
    try std.testing.expectEqualStrings("/home/user/docs", try joinPath(&buf, "/home/user/", "docs"));
}

test "parseUserInput resolves tilde, relative paths, dot-dot, and trash" {
    var buf: [4096]u8 = undefined;
    const cur = Location.local("/home/alice/projects");

    const home_loc = try parseUserInput("~", cur, "/home/alice", &buf);
    try std.testing.expectEqual(Scheme.local, home_loc.scheme);
    try std.testing.expectEqualStrings("/home/alice", home_loc.path.slice());

    const sub_loc = try parseUserInput("~/Downloads/", cur, "/home/alice", &buf);
    try std.testing.expectEqualStrings("/home/alice/Downloads", sub_loc.path.slice());

    const rel_loc = try parseUserInput("../Documents", cur, "/home/alice", &buf);
    try std.testing.expectEqualStrings("/home/alice/Documents", rel_loc.path.slice());

    const trash_loc = try parseUserInput("trash:///", cur, "/home/alice", &buf);
    try std.testing.expectEqual(Scheme.trash, trash_loc.scheme);
}
