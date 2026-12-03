const std = @import("std");
const builtin = @import("builtin");
const git_mod = @import("git.zig");
const prompt = @import("prompt.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;
const Map = std.process.Environ.Map;
const Git = git_mod.Git;

pub const default_fetch_timeout_ms: u64 = 5000;
pub const max_incoming_shown = 5;
pub const question = "Commit anyway? [y/N]";
pub const active_env = "PULLGUARD_ACTIVE";

pub const Options = struct {
    chain: ?[]const u8 = null,
    hook_args: []const []const u8 = &.{},
};

pub const Verdict = union(enum) {
    pass,
    ask: u32,
};

pub fn verdict(behind: u32) Verdict {
    return if (behind == 0) .pass else .{ .ask = behind };
}

pub fn plural(n: u32) []const u8 {
    return if (n == 1) "" else "s";
}

pub const Context = struct {
    allocator: Allocator,
    io: Io,
    git: Git,
    env: *const Map,
    ui: prompt.Ui,
};

pub fn run(ctx: Context, opts: Options) !u8 {
    const code = try guard(ctx);
    if (code != 0) return code;
    return runChain(ctx, opts);
}

pub fn guard(ctx: Context) !u8 {
    const git = ctx.git;
    const ui = ctx.ui;

    if (envFlag(ctx.env, "PULLGUARD_SKIP")) return 0;
    if (envFlag(ctx.env, active_env)) return 0;

    const branch = (try git.value(&.{ "symbolic-ref", "--short", "-q", "HEAD" })) orelse return 0;
    if (!try git.succeeds(&.{ "rev-parse", "-q", "--verify", "HEAD" })) return 0;
    const upstream = (try git.value(&.{ "rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{u}" })) orelse return 0;
    if (try git.succeeds(&.{ "rev-parse", "-q", "--verify", "MERGE_HEAD" })) return 0;

    if (!envFlag(ctx.env, "PULLGUARD_NO_FETCH")) {
        const remote_key = try std.fmt.allocPrint(ctx.allocator, "branch.{s}.remote", .{branch});
        const merge_key = try std.fmt.allocPrint(ctx.allocator, "branch.{s}.merge", .{branch});
        const remote = try git.value(&.{ "config", "--get", remote_key });
        const merge = try git.value(&.{ "config", "--get", merge_key });
        if (remote != null and !std.mem.eql(u8, remote.?, ".")) {
            const r = remote.?;
            const timeout_ms = fetchTimeoutMs(ctx.env);
            switch (try git.fetch(r, merge, timeout_ms)) {
                .ok => {},
                .failed => ui.say(.warn, "could not fetch from {s}; using the last known state of {s}.", .{ r, upstream }),
                .timed_out => ui.say(.warn, "fetch from {s} timed out after {d}s; using the last known state of {s}.", .{ r, timeout_ms / 1000, upstream }),
            }
        }
    }

    const count_text = (try git.output(&.{ "rev-list", "--count", "HEAD..@{u}" })) orelse return 0;
    const behind = git_mod.parseCount(count_text) catch return 0;
    const n = switch (verdict(behind)) {
        .pass => return 0,
        .ask => |n| n,
    };

    ui.say(.warn, "{s} is {d} commit{s} behind {s}.", .{ branch, n, plural(n), upstream });
    const max = std.fmt.comptimePrint("{d}", .{max_incoming_shown});
    if (try git.output(&.{ "log", "--format=%h %s", "-n", max, "HEAD..@{u}" })) |log| {
        var lines = std.mem.splitScalar(u8, log, '\n');
        while (lines.next()) |line| {
            const l = std.mem.trimEnd(u8, line, "\r");
            if (l.len > 0) ui.detail("{s}", .{l});
        }
        if (n > max_incoming_shown) ui.detail("... and {d} more", .{n - max_incoming_shown});
    }

    switch (ui.ask(question, ctx.env.get("PULLGUARD_TTY"))) {
        .yes => return 0,
        .no => {
            ui.say(.err, "commit aborted. Pull first: git pull --rebase", .{});
            return 1;
        },
        .no_terminal => {
            ui.say(.err, "no terminal to ask, so the commit is blocked.", .{});
            ui.detail("Pull first, or bypass this once with: git commit --no-verify", .{});
            return 1;
        },
    }
}

pub fn runChain(ctx: Context, opts: Options) !u8 {
    const path = opts.chain orelse return 0;
    if (!isRunnableHook(ctx.io, path)) return 0;

    var argv: std.ArrayList([]const u8) = .empty;
    if (builtin.os.tag == .windows) try argv.append(ctx.allocator, "sh");
    try argv.append(ctx.allocator, path);
    try argv.appendSlice(ctx.allocator, opts.hook_args);

    var env = try ctx.env.clone(ctx.allocator);
    try env.put(active_env, "1");

    var child = try std.process.spawn(ctx.io, .{ .argv = argv.items, .environ_map = &env });
    const term = try child.wait(ctx.io);
    return switch (term) {
        .exited => |c| c,
        else => 1,
    };
}

pub fn isRunnableHook(io: Io, path: []const u8) bool {
    const stat = Io.Dir.cwd().statFile(io, path, .{}) catch return false;
    if (stat.kind == .directory) return false;
    if (comptime !Io.File.Permissions.has_executable_bit) return true;
    return stat.permissions.toMode() & 0o111 != 0;
}

pub fn envFlag(env: *const Map, key: []const u8) bool {
    const v = env.get(key) orelse return false;
    return v.len > 0 and !std.mem.eql(u8, v, "0") and !std.ascii.eqlIgnoreCase(v, "false");
}

pub fn fetchTimeoutMs(env: *const Map) u64 {
    const v = env.get("PULLGUARD_FETCH_TIMEOUT") orelse return default_fetch_timeout_ms;
    const secs = std.fmt.parseInt(u32, std.mem.trim(u8, v, " "), 10) catch return default_fetch_timeout_ms;
    if (secs == 0) return default_fetch_timeout_ms;
    return @as(u64, secs) * 1000;
}

test "verdict passes when up to date and asks when behind" {
    try std.testing.expectEqual(Verdict.pass, verdict(0));
    try std.testing.expectEqual(Verdict{ .ask = 3 }, verdict(3));
}

test "plural" {
    try std.testing.expectEqualStrings("", plural(1));
    try std.testing.expectEqualStrings("s", plural(0));
    try std.testing.expectEqualStrings("s", plural(7));
}

test "envFlag treats empty, 0 and false as off" {
    var env = Map.init(std.testing.allocator);
    defer env.deinit();
    try std.testing.expect(!envFlag(&env, "X"));
    try env.put("X", "");
    try std.testing.expect(!envFlag(&env, "X"));
    try env.put("X", "0");
    try std.testing.expect(!envFlag(&env, "X"));
    try env.put("X", "False");
    try std.testing.expect(!envFlag(&env, "X"));
    try env.put("X", "1");
    try std.testing.expect(envFlag(&env, "X"));
}

test "fetchTimeoutMs defaults to 5 seconds" {
    var env = Map.init(std.testing.allocator);
    defer env.deinit();
    try std.testing.expectEqual(@as(u64, 5000), fetchTimeoutMs(&env));
    try env.put("PULLGUARD_FETCH_TIMEOUT", "2");
    try std.testing.expectEqual(@as(u64, 2000), fetchTimeoutMs(&env));
    try env.put("PULLGUARD_FETCH_TIMEOUT", "nope");
    try std.testing.expectEqual(@as(u64, 5000), fetchTimeoutMs(&env));
    try env.put("PULLGUARD_FETCH_TIMEOUT", "0");
    try std.testing.expectEqual(@as(u64, 5000), fetchTimeoutMs(&env));
}

test "isRunnableHook needs an executable file" {
    const io = std.testing.io;
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const plain = try tmp.dir.createFile(io, "plain", .{});
    plain.close(io);
    const plain_path = try tmp.dir.realPathFileAlloc(io, "plain", a);
    defer a.free(plain_path);
    try std.testing.expect(!isRunnableHook(io, "/nonexistent/pullguard/hook"));

    if (comptime Io.File.Permissions.has_executable_bit) {
        try std.testing.expect(!isRunnableHook(io, plain_path));
        const exe = try tmp.dir.createFile(io, "exe", .{ .permissions = .fromMode(0o755) });
        exe.close(io);
        const exe_path = try tmp.dir.realPathFileAlloc(io, "exe", a);
        defer a.free(exe_path);
        try std.testing.expect(isRunnableHook(io, exe_path));
    } else {
        try std.testing.expect(isRunnableHook(io, plain_path));
    }
}
