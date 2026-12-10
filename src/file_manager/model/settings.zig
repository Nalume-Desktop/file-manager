//! Persistent user preferences for file-manager ($XDG_CONFIG_HOME/nalume/file-manager/settings.json).
const std = @import("std");
const Files = @import("file_operations");
const state_mod = @import("state.zig");

pub const filename = "settings.json";

const Stored = struct {
    schema: u32 = 1,
    view_mode: []const u8 = "grid",
    sort: []const u8 = "name",
    descending: bool = false,
    show_hidden: bool = false,
};

pub const Preferences = struct {
    view_mode: state_mod.ViewMode = .grid,
    sort: Files.Sort = .name,
    descending: bool = false,
    show_hidden: bool = false,

    pub fn loadFromDir(gpa: std.mem.Allocator, io: std.Io, config_dir: []const u8) !Preferences {
        var dir = std.Io.Dir.cwd().openDir(io, config_dir, .{}) catch |err| switch (err) {
            error.FileNotFound => return .{},
            else => return err,
        };
        defer dir.close(io);

        const data = dir.readFileAlloc(io, filename, gpa, .limited(16 * 1024)) catch |err| switch (err) {
            error.FileNotFound => return .{},
            else => return err,
        };
        defer gpa.free(data);

        const parsed = std.json.parseFromSlice(Stored, gpa, data, .{ .ignore_unknown_fields = true }) catch return .{};
        defer parsed.deinit();

        return .{
            .view_mode = parseViewMode(parsed.value.view_mode),
            .sort = parseSort(parsed.value.sort),
            .descending = parsed.value.descending,
            .show_hidden = parsed.value.show_hidden,
        };
    }

    pub fn saveToDir(self: Preferences, gpa: std.mem.Allocator, io: std.Io, config_dir: []const u8) !void {
        var dir = try std.Io.Dir.cwd().createDirPathOpen(io, config_dir, .{});
        defer dir.close(io);

        const stored: Stored = .{
            .schema = 1,
            .view_mode = @tagName(self.view_mode),
            .sort = @tagName(self.sort),
            .descending = self.descending,
            .show_hidden = self.show_hidden,
        };

        var out: std.Io.Writer.Allocating = .init(gpa);
        defer out.deinit();
        try std.json.Stringify.value(stored, .{ .whitespace = .indent_2 }, &out.writer);

        const tmp_name = "settings.json.tmp";
        try dir.writeFile(io, .{ .sub_path = tmp_name, .data = out.written() });
        try dir.rename(tmp_name, dir, filename, io);
    }
};

fn parseViewMode(raw: []const u8) state_mod.ViewMode {
    if (std.mem.eql(u8, raw, "list")) return .list;
    return .grid;
}

fn parseSort(raw: []const u8) Files.Sort {
    if (std.mem.eql(u8, raw, "size")) return .size;
    if (std.mem.eql(u8, raw, "modified")) return .modified;
    if (std.mem.eql(u8, raw, "type")) return .type;
    return .name;
}

test "Preferences roundtrips JSON atomically" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir_path = try tmp.dir.realPathFileAlloc(io, ".", gpa);
    defer gpa.free(dir_path);

    // Missing file returns defaults.
    const def = try Preferences.loadFromDir(gpa, io, dir_path);
    try std.testing.expectEqual(state_mod.ViewMode.grid, def.view_mode);
    try std.testing.expectEqual(Files.Sort.name, def.sort);
    try std.testing.expect(!def.descending);
    try std.testing.expect(!def.show_hidden);

    const custom: Preferences = .{
        .view_mode = .list,
        .sort = .modified,
        .descending = true,
        .show_hidden = true,
    };
    try custom.saveToDir(gpa, io, dir_path);

    const loaded = try Preferences.loadFromDir(gpa, io, dir_path);
    try std.testing.expectEqual(state_mod.ViewMode.list, loaded.view_mode);
    try std.testing.expectEqual(Files.Sort.modified, loaded.sort);
    try std.testing.expect(loaded.descending);
    try std.testing.expect(loaded.show_hidden);
}
