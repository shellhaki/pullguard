const std = @import("std");
const build_options = @import("build_options");
const Git = @import("git.zig").Git;
const check = @import("check.zig");
const init = @import("init.zig");
const prompt = @import("prompt.zig");

pub const usage =
    \\pullguard - warns before you commit on a branch that is behind its upstream
    \\
    \\Usage:
    \\  pullguard init               Set up the guard in the current repository
    \\  pullguard init --global      Set up the guard for every repository
    \\  pullguard uninstall          Remove it from the current repository
    \\  pullguard uninstall --global Remove the global setup and restore core.hooksPath
    \\  pullguard check              Run the check (the hook calls this)
    \\  pullguard version            Print the version
    \\  pullguard help               Show this help
    \\
    \\Bypass the check once with: git commit --no-verify
    \\
    \\Environment:
    \\  PULLGUARD_SKIP=1             Skip the check
    \\  PULLGUARD_NO_FETCH=1         Compare with the last known remote state, no fetch
    \\  PULLGUARD_FETCH_TIMEOUT=N    Fetch timeout in seconds (default 5)
    \\  PULLGUARD_HOME=DIR           Where the global hooks live (default ~/.config/pullguard)
    \\  NO_COLOR=1                   Plain output
    \\
;

pub const Command = union(enum) {
    help,
    version,
    init: struct { global: bool },
    uninstall: struct { global: bool },
    check: check.Options,
};

pub const ParseError = error{ UnknownCommand, UnknownOption, MissingValue };

pub fn parse(args: []const []const u8) ParseError!Command {
    if (args.len == 0) return .help;
    const cmd = args[0];
    const rest = args[1..];

    if (eqlAny(cmd, &.{ "help", "-h", "--help" })) return .help;
    if (eqlAny(cmd, &.{ "version", "-V", "--version" })) return .version;

    if (eqlAny(cmd, &.{ "init", "install", "uninstall" })) {
        var global = false;
        for (rest) |arg| {
            if (std.mem.eql(u8, arg, "--global") or std.mem.eql(u8, arg, "-g")) {
                global = true;
            } else return error.UnknownOption;
        }
        if (std.mem.eql(u8, cmd, "uninstall")) return .{ .uninstall = .{ .global = global } };
        return .{ .init = .{ .global = global } };
    }

    if (std.mem.eql(u8, cmd, "check")) {
        var opts = check.Options{};
        var i: usize = 0;
        while (i < rest.len) : (i += 1) {
            const arg = rest[i];
            if (std.mem.eql(u8, arg, "--")) {
                opts.hook_args = rest[i + 1 ..];
                break;
            } else if (std.mem.eql(u8, arg, "--chain")) {
                i += 1;
                if (i >= rest.len) return error.MissingValue;
                opts.chain = rest[i];
            } else return error.UnknownOption;
        }
        return .{ .check = opts };
    }

    return error.UnknownCommand;
}

fn eqlAny(s: []const u8, options: []const []const u8) bool {
    for (options) |o| if (std.mem.eql(u8, s, o)) return true;
    return false;
}

pub fn main(init_: std.process.Init) u8 {
    const a = init_.arena.allocator();
    const io = init_.io;
    const env = init_.environ_map;
    const ui = prompt.Ui.detect(io, env);
    const args = init_.minimal.args.toSlice(a) catch return 2;

    const command = parse(args[1..]) catch |err| {
        const what: []const u8 = if (args.len > 1) args[1] else "";
        switch (err) {
            error.UnknownCommand => ui.say(.err, "unknown command '{s}'. Run `pullguard help`.", .{what}),
            error.UnknownOption => ui.say(.err, "unknown option for '{s}'. Run `pullguard help`.", .{what}),
            error.MissingValue => ui.say(.err, "--chain needs a path.", .{}),
        }
        return 2;
    };

    return execute(a, io, env, ui, command) catch |err| {
        ui.say(.err, "unexpected error: {s}", .{@errorName(err)});
        return 2;
    };
}

fn printStdout(io: std.Io, text: []const u8) !void {
    try std.Io.File.stdout().writeStreamingAll(io, text);
}

fn execute(a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map, ui: prompt.Ui, command: Command) !u8 {
    const git = Git{ .allocator = a, .io = io, .env = env };
    switch (command) {
        .help => {
            try printStdout(io, usage);
            return 0;
        },
        .version => {
            try printStdout(io, "pullguard " ++ build_options.version ++ "\n");
            return 0;
        },
        .check => |opts| {
            return check.run(.{ .allocator = a, .io = io, .git = git, .env = env, .ui = ui }, opts);
        },
        .init, .uninstall => {
            const ctx = init.Context{
                .allocator = a,
                .io = io,
                .git = git,
                .env = env,
                .ui = ui,
                .exe_path = try std.process.executablePathAlloc(io, a),
            };
            return switch (command) {
                .init => |o| if (o.global) init.initGlobal(ctx) else init.initRepo(ctx),
                .uninstall => |o| if (o.global) init.uninstallGlobal(ctx) else init.uninstallRepo(ctx),
                else => unreachable,
            };
        },
    }
}

test {
    _ = @import("git.zig");
    _ = @import("check.zig");
    _ = @import("init.zig");
    _ = @import("prompt.zig");
}

test "parse commands" {
    try std.testing.expectEqual(Command.help, try parse(&.{}));
    try std.testing.expectEqual(Command.help, try parse(&.{"--help"}));
    try std.testing.expectEqual(Command.version, try parse(&.{"--version"}));

    const repo = try parse(&.{"init"});
    try std.testing.expect(!repo.init.global);
    const global = try parse(&.{ "init", "--global" });
    try std.testing.expect(global.init.global);
    const un = try parse(&.{ "uninstall", "--global" });
    try std.testing.expect(un.uninstall.global);

    try std.testing.expectError(error.UnknownCommand, parse(&.{"pull"}));
    try std.testing.expectError(error.UnknownOption, parse(&.{ "init", "--force" }));
}

test "parse check options" {
    const plain = try parse(&.{"check"});
    try std.testing.expect(plain.check.chain == null);
    try std.testing.expectEqual(@as(usize, 0), plain.check.hook_args.len);

    const chained = try parse(&.{ "check", "--chain", "/repo/.git/hooks/pre-commit.pullguard-orig", "--", "a", "b" });
    try std.testing.expectEqualStrings("/repo/.git/hooks/pre-commit.pullguard-orig", chained.check.chain.?);
    try std.testing.expectEqual(@as(usize, 2), chained.check.hook_args.len);
    try std.testing.expectEqualStrings("b", chained.check.hook_args[1]);

    try std.testing.expectError(error.MissingValue, parse(&.{ "check", "--chain" }));
    try std.testing.expectError(error.UnknownOption, parse(&.{ "check", "--nope" }));
}
