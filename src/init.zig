const std = @import("std");
const builtin = @import("builtin");
const git_mod = @import("git.zig");
const prompt = @import("prompt.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;
const Dir = Io.Dir;
const Map = std.process.Environ.Map;
const Git = git_mod.Git;

pub const marker = "# pullguard-managed";
pub const orig_suffix = ".pullguard-orig";
pub const state_file = "state";

pub const hook_names = [_][]const u8{
    "applypatch-msg",        "pre-applypatch",     "post-applypatch",
    "pre-commit",            "pre-merge-commit",   "prepare-commit-msg",
    "commit-msg",            "post-commit",        "pre-rebase",
    "post-checkout",         "post-merge",         "pre-push",
    "pre-receive",           "update",             "proc-receive",
    "post-receive",          "post-update",        "reference-transaction",
    "push-to-checkout",      "pre-auto-gc",        "post-rewrite",
    "sendemail-validate",    "fsmonitor-watchman", "p4-changelist",
    "p4-prepare-changelist", "p4-post-changelist", "p4-pre-submit",
    "post-index-change",
};

pub const Context = struct {
    allocator: Allocator,
    io: Io,
    git: Git,
    env: *const Map,
    ui: prompt.Ui,
    exe_path: []const u8,
};

pub fn shellQuote(a: Allocator, s: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.append(a, '\'');
    for (s) |c| {
        if (c == '\'') try out.appendSlice(a, "'\\''") else try out.append(a, c);
    }
    try out.append(a, '\'');
    return out.toOwnedSlice(a);
}

pub fn forwardSlashes(a: Allocator, s: []const u8) ![]u8 {
    const out = try a.dupe(u8, s);
    std.mem.replaceScalar(u8, out, '\\', '/');
    return out;
}

pub fn isManaged(content: []const u8) bool {
    return std.mem.indexOf(u8, content, marker) != null;
}

fn exeLines(a: Allocator, exe_path: []const u8) ![]u8 {
    const quoted = try shellQuote(a, try forwardSlashes(a, exe_path));
    return std.fmt.allocPrint(a,
        \\PULLGUARD={s}
        \\command -v "$PULLGUARD" >/dev/null 2>&1 || PULLGUARD=pullguard
        \\
    , .{quoted});
}

pub fn chainDirLine(a: Allocator, previous: ?[]const u8) ![]u8 {
    const prev = previous orelse return a.dupe(u8,
        \\CHAIN_DIR="$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null)/hooks"
        \\
    );
    const p = try forwardSlashes(a, prev);
    if (std.mem.startsWith(u8, p, "~/")) {
        return std.fmt.allocPrint(a, "CHAIN_DIR=\"$HOME\"/{s}\n", .{try shellQuote(a, p[2..])});
    }
    return std.fmt.allocPrint(a, "CHAIN_DIR={s}\n", .{try shellQuote(a, p)});
}

pub fn repoHookScript(a: Allocator, exe_path: []const u8) ![]u8 {
    return std.fmt.allocPrint(a,
        \\#!/bin/sh
        \\{s} (repository)
        \\# Added by `pullguard init`; remove it with `pullguard uninstall`.
        \\{s}exec "$PULLGUARD" check --chain "$(dirname "$0")/pre-commit{s}" -- "$@"
        \\
    , .{ marker, try exeLines(a, exe_path), orig_suffix });
}

pub fn globalHookScript(a: Allocator, exe_path: []const u8, previous: ?[]const u8) ![]u8 {
    return std.fmt.allocPrint(a,
        \\#!/bin/sh
        \\{s} (global)
        \\# Added by `pullguard init --global`; remove it with `pullguard uninstall --global`.
        \\{s}{s}exec "$PULLGUARD" check --chain "$CHAIN_DIR/pre-commit" -- "$@"
        \\
    , .{ marker, try exeLines(a, exe_path), try chainDirLine(a, previous) });
}

pub fn shimScript(a: Allocator, name: []const u8, previous: ?[]const u8) ![]u8 {
    return std.fmt.allocPrint(a,
        \\#!/bin/sh
        \\{s} (global)
        \\# Runs the repository's own {s} hook, which core.hooksPath would otherwise hide.
        \\{s}if [ -x "$CHAIN_DIR/{s}" ]; then exec "$CHAIN_DIR/{s}" "$@"; fi
        \\exit 0
        \\
    , .{ marker, name, try chainDirLine(a, previous), name, name });
}

pub const State = struct {
    previous_hooks_path: ?[]const u8 = null,
};

pub fn parseState(text: []const u8) State {
    var state = State{};
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trimEnd(u8, raw, "\r");
        const key = "previous_hooks_path=";
        if (std.mem.startsWith(u8, line, key) and line.len > key.len) {
            state.previous_hooks_path = line[key.len..];
        }
    }
    return state;
}

pub fn formatState(a: Allocator, state: State) ![]u8 {
    if (state.previous_hooks_path) |p| return std.fmt.allocPrint(a, "previous_hooks_path={s}\n", .{p});
    return a.dupe(u8, "");
}

pub fn homeDir(a: Allocator, env: *const Map) ![]u8 {
    if (nonEmpty(env.get("PULLGUARD_HOME"))) |h| return forwardSlashes(a, h);
    if (nonEmpty(env.get("XDG_CONFIG_HOME"))) |x| return forwardSlashes(a, try join(a, x, "pullguard"));
    const home = nonEmpty(env.get("HOME")) orelse nonEmpty(env.get("USERPROFILE")) orelse return error.NoHomeDirectory;
    return forwardSlashes(a, try join(a, home, ".config/pullguard"));
}

fn nonEmpty(v: ?[]const u8) ?[]const u8 {
    const s = v orelse return null;
    return if (s.len == 0) null else s;
}

fn join(a: Allocator, dir: []const u8, name: []const u8) ![]u8 {
    return std.fmt.allocPrint(a, "{s}/{s}", .{ std.mem.trimEnd(u8, dir, "/\\"), name });
}

pub fn samePath(x: []const u8, y: []const u8) bool {
    const xs = std.mem.trimEnd(u8, x, "/\\");
    const ys = std.mem.trimEnd(u8, y, "/\\");
    if (xs.len != ys.len) return false;
    for (xs, ys) |cx, cy| {
        const nx = if (cx == '\\') '/' else cx;
        const ny = if (cy == '\\') '/' else cy;
        if (builtin.os.tag == .windows) {
            if (std.ascii.toLower(nx) != std.ascii.toLower(ny)) return false;
        } else if (nx != ny) return false;
    }
    return true;
}

fn readMaybe(ctx: Context, path: []const u8) !?[]u8 {
    return Dir.cwd().readFileAlloc(ctx.io, path, ctx.allocator, .limited(1024 * 1024)) catch |err| switch (err) {
        error.FileNotFound => null,
        else => err,
    };
}

fn exists(ctx: Context, path: []const u8) bool {
    Dir.cwd().access(ctx.io, path, .{}) catch return false;
    return true;
}

fn writeExecutable(ctx: Context, path: []const u8, content: []const u8) !void {
    const cwd = Dir.cwd();
    const perms: Io.File.Permissions = if (comptime Io.File.Permissions.has_executable_bit) .fromMode(0o755) else .default_file;
    try cwd.writeFile(ctx.io, .{ .sub_path = path, .data = content, .flags = .{ .permissions = perms } });
    if (comptime Io.File.Permissions.has_executable_bit) try cwd.setFilePermissions(ctx.io, path, perms, .{});
}

fn rename(ctx: Context, from: []const u8, to: []const u8) !void {
    try Dir.cwd().rename(from, Dir.cwd(), to, ctx.io);
}

const RepoHooks = union(enum) {
    dir: []const u8,
    covered,
    foreign_global: []const u8,
};

fn repoHooks(ctx: Context) !RepoHooks {
    if (try ctx.git.output(&.{ "config", "--show-scope", "--get", "core.hooksPath" })) |out| {
        if (git_mod.parseScoped(out)) |scoped| {
            const local = std.mem.eql(u8, scoped.scope, "local") or std.mem.eql(u8, scoped.scope, "worktree");
            if (!local) {
                const ours = try join(ctx.allocator, try homeDir(ctx.allocator, ctx.env), "hooks");
                if (samePath(scoped.value, ours)) return .covered;
                return .{ .foreign_global = scoped.value };
            }
        }
    }
    const dir = (try ctx.git.value(&.{ "rev-parse", "--path-format=absolute", "--git-path", "hooks" })) orelse
        return error.NoHooksDirectory;
    return .{ .dir = dir };
}

fn requireRepo(ctx: Context) !bool {
    if (try ctx.git.succeeds(&.{ "rev-parse", "--git-dir" })) return true;
    ctx.ui.say(.err, "not inside a Git repository.", .{});
    return false;
}

pub fn initRepo(ctx: Context) !u8 {
    const a = ctx.allocator;
    if (!try requireRepo(ctx)) return 1;

    const dir = switch (try repoHooks(ctx)) {
        .covered => {
            ctx.ui.say(.info, "the global setup already covers this repository; nothing changed.", .{});
            return 0;
        },
        .foreign_global => |path| {
            ctx.ui.say(.err, "core.hooksPath is set outside this repository ({s}).", .{path});
            ctx.ui.detail("Installing here would change hooks for every repository that uses it.", .{});
            ctx.ui.detail("Use `pullguard init --global` instead: it keeps those hooks running.", .{});
            return 1;
        },
        .dir => |d| d,
    };

    try Dir.cwd().createDirPath(ctx.io, dir);
    const hook = try join(a, dir, "pre-commit");
    const orig = try std.fmt.allocPrint(a, "{s}{s}", .{ hook, orig_suffix });
    const script = try repoHookScript(a, ctx.exe_path);

    if (try readMaybe(ctx, hook)) |existing| {
        if (isManaged(existing)) {
            try writeExecutable(ctx, hook, script);
            ctx.ui.say(.info, "already installed in this repository (hook refreshed).", .{});
            return 0;
        }
        if (exists(ctx, orig)) {
            ctx.ui.say(.err, "{s} already exists; refusing to overwrite it.", .{orig});
            return 1;
        }
        try rename(ctx, hook, orig);
        ctx.ui.say(.info, "kept your existing pre-commit hook; it runs after the check.", .{});
    }

    try writeExecutable(ctx, hook, script);
    ctx.ui.say(.info, "installed in {s}", .{hook});
    return 0;
}

pub fn uninstallRepo(ctx: Context) !u8 {
    const a = ctx.allocator;
    if (!try requireRepo(ctx)) return 1;

    const dir = switch (try repoHooks(ctx)) {
        .covered => {
            ctx.ui.say(.info, "this repository is covered by the global setup; remove that with `pullguard uninstall --global`.", .{});
            return 0;
        },
        .foreign_global => {
            ctx.ui.say(.info, "not installed in this repository.", .{});
            return 0;
        },
        .dir => |d| d,
    };

    const hook = try join(a, dir, "pre-commit");
    const orig = try std.fmt.allocPrint(a, "{s}{s}", .{ hook, orig_suffix });
    const existing = try readMaybe(ctx, hook);
    if (existing == null or !isManaged(existing.?)) {
        ctx.ui.say(.info, "not installed in this repository.", .{});
        return 0;
    }

    try Dir.cwd().deleteFile(ctx.io, hook);
    if (exists(ctx, orig)) {
        try rename(ctx, orig, hook);
        ctx.ui.say(.info, "removed; your original pre-commit hook is back.", .{});
    } else {
        ctx.ui.say(.info, "removed from this repository.", .{});
    }
    return 0;
}

pub fn initGlobal(ctx: Context) !u8 {
    const a = ctx.allocator;
    const home = try homeDir(a, ctx.env);
    const hooks_dir = try join(a, home, "hooks");
    const state_path = try join(a, home, state_file);

    const current = try ctx.git.value(&.{ "config", "--global", "--get", "core.hooksPath" });
    const already = current != null and samePath(current.?, hooks_dir);

    var previous: ?[]const u8 = null;
    if (already) {
        if (try readMaybe(ctx, state_path)) |text| previous = parseState(text).previous_hooks_path;
    } else {
        previous = current;
        try Dir.cwd().createDirPath(ctx.io, home);
        try Dir.cwd().writeFile(ctx.io, .{
            .sub_path = state_path,
            .data = try formatState(a, .{ .previous_hooks_path = previous }),
        });
    }

    try Dir.cwd().createDirPath(ctx.io, hooks_dir);
    for (hook_names) |name| {
        const script = if (std.mem.eql(u8, name, "pre-commit"))
            try globalHookScript(a, ctx.exe_path, previous)
        else
            try shimScript(a, name, previous);
        try writeExecutable(ctx, try join(a, hooks_dir, name), script);
    }

    if (already) {
        ctx.ui.say(.info, "global setup already installed (hooks refreshed).", .{});
        return 0;
    }

    if (!try ctx.git.succeeds(&.{ "config", "--global", "core.hooksPath", hooks_dir })) {
        ctx.ui.say(.err, "could not set the global core.hooksPath.", .{});
        return 1;
    }
    if (previous) |p| {
        ctx.ui.say(.warn, "your global core.hooksPath was {s}.", .{p});
        ctx.ui.detail("Its hooks still run after pullguard; `pullguard uninstall --global` restores it.", .{});
    }
    ctx.ui.say(.info, "installed for all repositories ({s}).", .{hooks_dir});
    ctx.ui.detail("Repositories with their own core.hooksPath (such as husky) keep using it.", .{});
    return 0;
}

pub fn uninstallGlobal(ctx: Context) !u8 {
    const a = ctx.allocator;
    const home = try homeDir(a, ctx.env);
    const hooks_dir = try join(a, home, "hooks");
    const state_path = try join(a, home, state_file);

    const current = try ctx.git.value(&.{ "config", "--global", "--get", "core.hooksPath" });
    if (current == null or !samePath(current.?, hooks_dir)) {
        ctx.ui.say(.info, "global setup is not installed.", .{});
        return 0;
    }

    const state = if (try readMaybe(ctx, state_path)) |text| parseState(text) else State{};
    if (state.previous_hooks_path) |p| {
        if (!try ctx.git.succeeds(&.{ "config", "--global", "core.hooksPath", p })) {
            ctx.ui.say(.err, "could not restore the global core.hooksPath.", .{});
            return 1;
        }
    } else {
        if (!try ctx.git.succeeds(&.{ "config", "--global", "--unset", "core.hooksPath" })) {
            ctx.ui.say(.err, "could not unset the global core.hooksPath.", .{});
            return 1;
        }
        if (!try ctx.git.succeeds(&.{ "config", "--global", "--get-regexp", "^core\\." })) {
            _ = try ctx.git.run(&.{ "config", "--global", "--remove-section", "core" });
        }
    }

    Dir.cwd().deleteTree(ctx.io, hooks_dir) catch {};
    Dir.cwd().deleteFile(ctx.io, state_path) catch {};
    Dir.cwd().deleteDir(ctx.io, home) catch {};

    if (state.previous_hooks_path) |p| {
        ctx.ui.say(.info, "removed; global core.hooksPath restored to {s}.", .{p});
    } else {
        ctx.ui.say(.info, "removed the global setup.", .{});
    }
    return 0;
}

const testing = std.testing;

test "shellQuote escapes single quotes" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectEqualStrings("'/usr/bin/pullguard'", try shellQuote(a, "/usr/bin/pullguard"));
    try testing.expectEqualStrings("'it'\\''s'", try shellQuote(a, "it's"));
    try testing.expectEqualStrings("''", try shellQuote(a, ""));
}

test "forwardSlashes converts Windows paths" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try testing.expectEqualStrings("C:/Users/me/pullguard.exe", try forwardSlashes(arena.allocator(), "C:\\Users\\me\\pullguard.exe"));
}

test "repo hook script is managed, chains to the original and quotes the binary" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const s = try repoHookScript(arena.allocator(), "/opt/my tools/pullguard");
    try testing.expect(std.mem.startsWith(u8, s, "#!/bin/sh\n"));
    try testing.expect(isManaged(s));
    try testing.expect(std.mem.indexOf(u8, s, "PULLGUARD='/opt/my tools/pullguard'") != null);
    try testing.expect(std.mem.indexOf(u8, s, "pre-commit.pullguard-orig") != null);
    try testing.expect(std.mem.indexOf(u8, s, "check --chain") != null);
}

test "global hook chains to the repository hooks by default" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const s = try globalHookScript(arena.allocator(), "/bin/pullguard", null);
    try testing.expect(isManaged(s));
    try testing.expect(std.mem.indexOf(u8, s, "--git-common-dir") != null);
    try testing.expect(std.mem.indexOf(u8, s, "\"$CHAIN_DIR/pre-commit\"") != null);
}

test "chainDirLine keeps a previous hooksPath, expanding ~" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectEqualStrings("CHAIN_DIR='/etc/githooks'\n", try chainDirLine(a, "/etc/githooks"));
    try testing.expectEqualStrings("CHAIN_DIR=\"$HOME\"/'.githooks'\n", try chainDirLine(a, "~/.githooks"));
    try testing.expectEqualStrings("CHAIN_DIR='C:/hooks'\n", try chainDirLine(a, "C:\\hooks"));
}

test "shim passes the hook through" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const s = try shimScript(arena.allocator(), "commit-msg", null);
    try testing.expect(isManaged(s));
    try testing.expect(std.mem.indexOf(u8, s, "exec \"$CHAIN_DIR/commit-msg\" \"$@\"") != null);
    try testing.expect(std.mem.endsWith(u8, s, "exit 0\n"));
}

test "isManaged ignores foreign hooks" {
    try testing.expect(!isManaged("#!/bin/sh\nnpm test\n"));
}

test "state round-trips" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const with = try formatState(a, .{ .previous_hooks_path = "/etc/hooks" });
    try testing.expectEqualStrings("/etc/hooks", parseState(with).previous_hooks_path.?);
    try testing.expect(parseState(try formatState(a, .{})).previous_hooks_path == null);
    try testing.expectEqualStrings("C:/h", parseState("previous_hooks_path=C:/h\r\n").previous_hooks_path.?);
}

test "homeDir prefers PULLGUARD_HOME, then XDG, then HOME" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var env = Map.init(a);
    try env.put("HOME", "/home/me");
    try testing.expectEqualStrings("/home/me/.config/pullguard", try homeDir(a, &env));
    try env.put("XDG_CONFIG_HOME", "/xdg/");
    try testing.expectEqualStrings("/xdg/pullguard", try homeDir(a, &env));
    try env.put("PULLGUARD_HOME", "/pg");
    try testing.expectEqualStrings("/pg", try homeDir(a, &env));
    var empty = Map.init(a);
    try testing.expectError(error.NoHomeDirectory, homeDir(a, &empty));
}

test "samePath normalises slashes and trailing separators" {
    try testing.expect(samePath("/a/b", "/a/b/"));
    try testing.expect(samePath("C:\\a\\b", "C:/a/b"));
    try testing.expect(!samePath("/a/b", "/a/c"));
    try testing.expect(!samePath("/a/b", "/a/bc"));
}

test "every hook name is unique and pre-commit is included" {
    var found = false;
    for (hook_names, 0..) |x, i| {
        if (std.mem.eql(u8, x, "pre-commit")) found = true;
        for (hook_names[i + 1 ..]) |y| try testing.expect(!std.mem.eql(u8, x, y));
    }
    try testing.expect(found);
}
