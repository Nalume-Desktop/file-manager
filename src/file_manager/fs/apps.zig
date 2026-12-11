//! XDG application discovery for the "Open With" picker, built on `desktop_entry`.
const std = @import("std");
const DesktopEntry = @import("desktop_entry");

pub const AppInfo = struct {
    id: []const u8,
    desktop_path: []const u8,
    name: []const u8,
    icon: []const u8,
    exec_bin: []const u8,
    mime_types: []const u8,
};

pub const AppCatalog = struct {
    arena: std.heap.ArenaAllocator,
    items: std.ArrayList(AppInfo) = .empty,

    pub fn init(gpa: std.mem.Allocator) AppCatalog {
        return .{ .arena = std.heap.ArenaAllocator.init(gpa) };
    }

    pub fn deinit(self: *AppCatalog) void {
        const gpa = self.arena.child_allocator;
        self.items.deinit(gpa);
        self.arena.deinit();
    }

    pub fn clear(self: *AppCatalog) void {
        self.items.clearRetainingCapacity();
        _ = self.arena.reset(.retain_capacity);
    }

    /// Scan XDG application directories (user dir first, then XDG_DATA_DIRS, with NixOS fallbacks).
    pub fn scanSystem(
        self: *AppCatalog,
        io: std.Io,
        home: []const u8,
        xdg_data_home: ?[]const u8,
        xdg_data_dirs: ?[]const u8,
        locale: []const u8,
    ) void {
        self.clear();
        const gpa = self.arena.child_allocator;

        var seen: std.StringHashMapUnmanaged(void) = .empty;
        defer seen.deinit(gpa);

        var dir_buf: [4096]u8 = undefined;
        if (xdg_data_home) |dh| {
            if (dh.len > 0) {
                if (std.fmt.bufPrint(&dir_buf, "{s}/applications", .{std.mem.trimEnd(u8, dh, "/")})) |p| {
                    self.scanDir(io, p, locale, &seen);
                } else |_| {}
            }
        } else if (home.len > 0) {
            if (std.fmt.bufPrint(&dir_buf, "{s}/.local/share/applications", .{std.mem.trimEnd(u8, home, "/")})) |p| {
                self.scanDir(io, p, locale, &seen);
            } else |_| {}
        }

        const data_dirs = if (xdg_data_dirs) |dd|
            (if (dd.len > 0) dd else "/usr/local/share:/usr/share")
        else
            "/usr/local/share:/usr/share";

        var it = std.mem.splitScalar(u8, data_dirs, ':');
        while (it.next()) |base| {
            const trimmed = std.mem.trimEnd(u8, std.mem.trim(u8, base, " \t"), "/");
            if (trimmed.len == 0 or trimmed[0] != '/') continue;
            if (std.fmt.bufPrint(&dir_buf, "{s}/applications", .{trimmed})) |p| {
                self.scanDir(io, p, locale, &seen);
            } else |_| {}
        }

        // Standard NixOS / profile fallbacks in case XDG_DATA_DIRS is minimal.
        if (home.len > 0) {
            if (std.fmt.bufPrint(&dir_buf, "{s}/.nix-profile/share/applications", .{std.mem.trimEnd(u8, home, "/")})) |p| {
                self.scanDir(io, p, locale, &seen);
            } else |_| {}
        }
        self.scanDir(io, "/run/current-system/sw/share/applications", locale, &seen);

        std.mem.sort(AppInfo, self.items.items, {}, struct {
            fn lessThan(_: void, a: AppInfo, b: AppInfo) bool {
                return std.ascii.lessThanIgnoreCase(a.name, b.name);
            }
        }.lessThan);
    }

    pub fn scanDir(
        self: *AppCatalog,
        io: std.Io,
        dir_path: []const u8,
        locale: []const u8,
        seen: *std.StringHashMapUnmanaged(void),
    ) void {
        var dir = std.Io.Dir.cwd().openDir(io, dir_path, .{ .iterate = true }) catch return;
        defer dir.close(io);

        const gpa = self.arena.child_allocator;
        const a = self.arena.allocator();

        var full_buf: [4096]u8 = undefined;
        var iter = dir.iterate();
        while (iter.next(io) catch null) |ent| {
            if (ent.kind != .file and ent.kind != .sym_link) continue;
            if (!std.mem.endsWith(u8, ent.name, ".desktop")) continue;
            if (seen.contains(ent.name)) continue;

            const bytes = dir.readFileAlloc(io, ent.name, gpa, .limited(DesktopEntry.max_bytes)) catch continue;
            defer gpa.free(bytes);

            const id_copy = a.dupe(u8, ent.name) catch continue;
            seen.put(gpa, id_copy, {}) catch continue;

            const full_path = std.fmt.bufPrint(&full_buf, "{s}/{s}", .{ dir_path, ent.name }) catch continue;
            const parsed = parseDesktopEntry(gpa, bytes, full_path, locale) orelse continue;
            defer parsed.deinit(gpa);

            const path_copy = a.dupe(u8, full_path) catch continue;
            const name_copy = a.dupe(u8, parsed.name) catch continue;
            const icon_copy = a.dupe(u8, parsed.icon) catch continue;
            const exec_copy = a.dupe(u8, parsed.exec_bin) catch continue;
            const mime_copy = a.dupe(u8, parsed.mime_types) catch continue;

            self.items.append(gpa, .{
                .id = id_copy,
                .desktop_path = path_copy,
                .name = name_copy,
                .icon = icon_copy,
                .exec_bin = exec_copy,
                .mime_types = mime_copy,
            }) catch continue;
        }
    }
};

const ParsedApp = struct {
    name: []u8,
    icon: []u8,
    exec_bin: []u8,
    mime_types: []u8,

    fn deinit(self: ParsedApp, gpa: std.mem.Allocator) void {
        gpa.free(self.name);
        gpa.free(self.icon);
        gpa.free(self.exec_bin);
        gpa.free(self.mime_types);
    }
};

fn parseDesktopEntry(
    gpa: std.mem.Allocator,
    source: []const u8,
    desktop_path: []const u8,
    locale: []const u8,
) ?ParsedApp {
    var doc = DesktopEntry.Document.parse(gpa, source) catch return null;
    defer doc.deinit();

    const entry = doc.entry(locale) catch return null;
    if (entry.kind != .application or entry.hidden or entry.no_display) return null;

    var cmd = entry.command(gpa, .{ .desktop_file = desktop_path }) catch return null;
    defer cmd.deinit();

    const exec_bin = primaryExecutable(cmd.argv) orelse return null;
    const mime_raw = doc.get("Desktop Entry", "MimeType") orelse "";
    const icon_raw = entry.icon orelse "";

    const name_dup = gpa.dupe(u8, entry.name) catch return null;
    errdefer gpa.free(name_dup);
    const icon_dup = gpa.dupe(u8, icon_raw) catch return null;
    errdefer gpa.free(icon_dup);
    const exec_dup = gpa.dupe(u8, exec_bin) catch return null;
    errdefer gpa.free(exec_dup);
    const mime_dup = gpa.dupe(u8, mime_raw) catch return null;

    return .{
        .name = name_dup,
        .icon = icon_dup,
        .exec_bin = exec_dup,
        .mime_types = mime_dup,
    };
}

/// Skip leading `env` wrapper and `KEY=VALUE` assignments to find the real executable.
pub fn primaryExecutable(argv: []const []const u8) ?[]const u8 {
    var skip_env = false;
    for (argv) |tok| {
        if (tok.len == 0) continue;
        if (!skip_env and (std.mem.eql(u8, tok, "env") or std.mem.endsWith(u8, tok, "/env"))) {
            skip_env = true;
            continue;
        }
        if (skip_env and (tok[0] == '-' or std.mem.indexOfScalar(u8, tok, '=') != null)) {
            continue;
        }
        if (tok[0] == '-') return null;
        return tok;
    }
    return null;
}

/// Best-effort MIME hint for ranking recommended apps at the top of the Open With list.
pub fn guessMimePrefix(file_path: []const u8) []const u8 {
    const ext = std.fs.path.extension(file_path);
    if (ext.len == 0) return "text/";
    if (eqlExt(ext, ".png") or eqlExt(ext, ".jpg") or eqlExt(ext, ".jpeg") or eqlExt(ext, ".webp") or eqlExt(ext, ".gif") or eqlExt(ext, ".svg") or eqlExt(ext, ".bmp"))
        return "image/";
    if (eqlExt(ext, ".mp4") or eqlExt(ext, ".mkv") or eqlExt(ext, ".webm") or eqlExt(ext, ".avi") or eqlExt(ext, ".mov"))
        return "video/";
    if (eqlExt(ext, ".mp3") or eqlExt(ext, ".flac") or eqlExt(ext, ".ogg") or eqlExt(ext, ".wav") or eqlExt(ext, ".m4a") or eqlExt(ext, ".opus"))
        return "audio/";
    if (eqlExt(ext, ".pdf"))
        return "application/pdf";
    if (eqlExt(ext, ".html") or eqlExt(ext, ".htm"))
        return "text/html";
    if (eqlExt(ext, ".zip") or eqlExt(ext, ".tar") or eqlExt(ext, ".gz") or eqlExt(ext, ".xz") or eqlExt(ext, ".zst") or eqlExt(ext, ".7z"))
        return "application/zip";
    return "text/";
}

pub fn appMatchesMimeHint(app: AppInfo, mime_hint: []const u8) bool {
    if (mime_hint.len == 0 or app.mime_types.len == 0) return false;
    return std.mem.indexOf(u8, app.mime_types, mime_hint) != null;
}

fn eqlExt(a: []const u8, b: []const u8) bool {
    return std.ascii.eqlIgnoreCase(a, b);
}

test "parseDesktopEntry reuses desktop_entry for localized name, exec, and hidden filtering" {
    const gpa = std.testing.allocator;
    const sample =
        \\[Desktop Entry]
        \\Type=Application
        \\Name=Code Editor
        \\Name[zh_CN]=代码编辑器
        \\Icon=vscode
        \\Exec=env WAYLAND=1 "/nix/store/abc/bin/code" --new-window %F
        \\MimeType=text/plain;inode/directory;
        \\
    ;
    const parsed = parseDesktopEntry(gpa, sample, "/usr/share/applications/code.desktop", "zh_CN.UTF-8").?;
    defer parsed.deinit(gpa);
    try std.testing.expectEqualStrings("代码编辑器", parsed.name);
    try std.testing.expectEqualStrings("vscode", parsed.icon);
    try std.testing.expectEqualStrings("/nix/store/abc/bin/code", parsed.exec_bin);
    try std.testing.expect(appMatchesMimeHint(.{
        .id = "code.desktop",
        .desktop_path = "/usr/share/applications/code.desktop",
        .name = parsed.name,
        .icon = parsed.icon,
        .exec_bin = parsed.exec_bin,
        .mime_types = parsed.mime_types,
    }, guessMimePrefix("flake.nix")));

    const hidden =
        \\[Desktop Entry]
        \\Type=Application
        \\Name=Hidden App
        \\Exec=foo
        \\NoDisplay=true
        \\
    ;
    try std.testing.expect(parseDesktopEntry(gpa, hidden, "/usr/share/applications/hidden.desktop", "zh_CN.UTF-8") == null);
}
