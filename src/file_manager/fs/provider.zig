//! Storage provider abstraction: local & trash today, cloud providers in the future.
const std = @import("std");
const loc = @import("../model/location.zig");

pub const Capabilities = struct {
    supports_trash: bool = true,
    supports_permissions: bool = true,
    supports_open_terminal: bool = true,
};

pub const Provider = struct {
    scheme: loc.Scheme,
    capabilities: Capabilities,
};

pub const local_provider: Provider = .{
    .scheme = .local,
    .capabilities = .{ .supports_trash = true, .supports_permissions = true, .supports_open_terminal = true },
};

pub const trash_provider: Provider = .{
    .scheme = .trash,
    .capabilities = .{ .supports_trash = false, .supports_permissions = false, .supports_open_terminal = false },
};

pub fn forScheme(scheme: loc.Scheme) Provider {
    return switch (scheme) {
        .local => local_provider,
        .trash => trash_provider,
    };
}
