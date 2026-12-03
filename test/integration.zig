const std = @import("std");
const builtin = @import("builtin");
const build_options = @import("build_options");

const Io = std.Io;
const Dir = Io.Dir;
const Map = std.process.Environ.Map;
const testing = std.testing;

const Result = struct {
    code: u8,
    stdout: []const u8,
    stderr: []const u8,
};

const Sandbox = struct {
    arena: *std.heap.ArenaAllocator,
    a: std.mem.Allocator,
    io: Io,
    tmp: testing.TmpDir,
    root: []const u8,
    env: Map,
    exe: []const u8,

    fn init() !Sandbox {
        const arena = try testing.allocator.create(std.heap.ArenaAllocator);
        arena.* = .init(testing.allocator);
        const a = arena.allocator();
        const io = testing.io;
        var tmp = testing.tmpDir(.{});
        const root = try forward(a, try tmp.dir.realPathFileAlloc(io, ".", a));

        var env = try testing.environ.createMap(a);
        var drop: std.ArrayList([]const u8) = .empty;
        for (env.keys()) |k| {
            if (std.mem.startsWith(u8, k, "GIT_") or std.mem.startsWith(u8, k, "PULLGUARD_") or
                std.mem.eql(u8, k, "XDG_CONFIG_HOME") or std.mem.eql(u8, k, "NO_COLOR"))
            {
                try drop.append(a, try a.dupe(u8, k));
            }
        }
        for (drop.items) |k| _ = env.swapRemove(k);

        const home = try std.fmt.allocPrint(a, "{s}/home", .{root});
        try Dir.cwd().createDirPath(io, home);
        try env.put("HOME", home);
        try env.put("GIT_CONFIG_NOSYSTEM", "1");
        try env.put("GIT_CEILING_DIRECTORIES", std.fs.path.dirname(root) orelse root);
        try env.put("NO_COLOR", "1");
        try env.put("PULLGUARD_TTY", try std.fmt.allocPrint(a, "{s}/no-tty", .{root}));

        const exe = try Dir.cwd().realPathFileAlloc(io, build_options.exe_path, a);

        var sb = Sandbox{ .arena = arena, .a = a, .io = io, .tmp = tmp, .root = root, .env = env, .exe = exe };
        try sb.write("home/.gitconfig",
            \\[user]
            \\    name = Test
            \\    email = test@example.com
            \\[init]
            \\    defaultBranch = main
            \\[commit]
            \\    gpgsign = false
            \\[core]
            \\    autocrlf = false
            \\[advice]
            \\    detachedHead = false
            \\[protocol "ext"]
            \\    allow = always
            \\
        , false);
        return sb;
    }

    fn deinit(self: *Sandbox) void {
        self.tmp.cleanup();
        self.arena.deinit();
        testing.allocator.destroy(self.arena);
    }

    fn path(self: *Sandbox, sub: []const u8) []const u8 {
        return std.fmt.allocPrint(self.a, "{s}/{s}", .{ self.root, sub }) catch @panic("oom");
    }

    fn run(self: *Sandbox, cwd: []const u8, argv: []const []const u8) !Result {
        const r = try std.process.run(self.a, self.io, .{
            .argv = argv,
            .cwd = .{ .path = self.path(cwd) },
            .environ_map = &self.env,
        });
        const code: u8 = switch (r.term) {
            .exited => |c| c,
            else => 255,
        };
        return .{ .code = code, .stdout = r.stdout, .stderr = r.stderr };
    }

    fn git(self: *Sandbox, cwd: []const u8, args: []const []const u8) !Result {
        const argv = try self.a.alloc([]const u8, args.len + 1);
        argv[0] = "git";
        @memcpy(argv[1..], args);
        return self.run(cwd, argv);
    }

    fn gitOk(self: *Sandbox, cwd: []const u8, args: []const []const u8) !void {
        const r = try self.git(cwd, args);
        if (r.code != 0) {
            std.debug.print("git {s} failed in {s}:\n{s}\n", .{ args[0], cwd, r.stderr });
            return error.GitFailed;
        }
    }

    fn gitOut(self: *Sandbox, cwd: []const u8, args: []const []const u8) ![]const u8 {
        const r = try self.git(cwd, args);
        if (r.code != 0) return error.GitFailed;
        return std.mem.trimEnd(u8, r.stdout, "\r\n");
    }

    fn pullguard(self: *Sandbox, cwd: []const u8, args: []const []const u8) !Result {
        const argv = try self.a.alloc([]const u8, args.len + 1);
        argv[0] = self.exe;
        @memcpy(argv[1..], args);
        return self.run(cwd, argv);
    }

    fn pullguardOk(self: *Sandbox, cwd: []const u8, args: []const []const u8) !Result {
        const r = try self.pullguard(cwd, args);
        if (r.code != 0) {
            std.debug.print("pullguard failed in {s}:\n{s}\n", .{ cwd, r.stderr });
            return error.PullguardFailed;
        }
        return r;
    }

    fn write(self: *Sandbox, sub: []const u8, data: []const u8, executable: bool) !void {
        const perms: Io.File.Permissions = if (comptime Io.File.Permissions.has_executable_bit)
            (if (executable) .fromMode(0o755) else .fromMode(0o644))
        else
            .default_file;
        try self.tmp.dir.writeFile(self.io, .{ .sub_path = sub, .data = data, .flags = .{ .permissions = perms } });
    }

    fn read(self: *Sandbox, sub: []const u8) ![]const u8 {
        return self.tmp.dir.readFileAlloc(self.io, sub, self.a, .limited(1 << 20));
    }

    fn exists(self: *Sandbox, sub: []const u8) bool {
        self.tmp.dir.access(self.io, sub, .{}) catch return false;
        return true;
    }

    fn answer(self: *Sandbox, text: []const u8) !void {
        try self.write("answer", text, false);
        try self.env.put("PULLGUARD_TTY", self.path("answer"));
    }

    fn noTerminal(self: *Sandbox) !void {
        try self.env.put("PULLGUARD_TTY", self.path("no-tty"));
    }

    fn commit(self: *Sandbox, repo: []const u8, name: []const u8) !Result {
        const file = try std.fmt.allocPrint(self.a, "{s}/{s}.txt", .{ repo, name });
        try self.write(file, name, false);
        try self.gitOk(repo, &.{ "add", "." });
        return self.git(repo, &.{ "commit", "-q", "-m", name });
    }

    fn commitOk(self: *Sandbox, repo: []const u8, name: []const u8) !void {
        const r = try self.commit(repo, name);
        if (r.code != 0) {
            std.debug.print("commit {s} failed in {s}:\n{s}\n", .{ name, repo, r.stderr });
            return error.CommitFailed;
        }
    }

    fn head(self: *Sandbox, repo: []const u8) ![]const u8 {
        return self.gitOut(repo, &.{ "rev-parse", "HEAD" });
    }

    fn setup(self: *Sandbox) !void {
        try self.gitOk("", &.{ "init", "-q", "--bare", "-b", "main", "remote.git" });
        try self.gitOk("", &.{ "clone", "-q", "remote.git", "a" });
        try self.commitOk("a", "initial");
        try self.gitOk("a", &.{ "push", "-q", "-u", "origin", "main" });
        try self.gitOk("", &.{ "clone", "-q", "remote.git", "b" });
    }

    fn pushUpstream(self: *Sandbox, name: []const u8) !void {
        try self.commitOk("a", name);
        try self.gitOk("a", &.{ "push", "-q", "origin", "main" });
    }

    fn snapshot(self: *Sandbox, repo: []const u8) ![]const u8 {
        var out: std.ArrayList(u8) = .empty;
        const global = try self.git("", &.{ "config", "--global", "--list" });
        try out.print(self.a, "global:\n{s}\n", .{global.stdout});
        const local = try self.git(repo, &.{ "config", "--local", "--list" });
        try out.print(self.a, "local:\n{s}\n", .{local.stdout});

        const hooks_dir = try std.fmt.allocPrint(self.a, "{s}/.git/hooks", .{repo});
        var dir = try self.tmp.dir.openDir(self.io, hooks_dir, .{ .iterate = true });
        defer dir.close(self.io);
        var names: std.ArrayList([]const u8) = .empty;
        var it = dir.iterate();
        while (try it.next(self.io)) |e| try names.append(self.a, try self.a.dupe(u8, e.name));
        std.mem.sort([]const u8, names.items, {}, lessThan);
        for (names.items) |n| {
            const content = try self.read(try std.fmt.allocPrint(self.a, "{s}/{s}", .{ hooks_dir, n }));
            try out.print(self.a, "hook {s}:\n{s}\n", .{ n, content });
        }
        try out.print(self.a, "pullguard home exists: {}\n", .{self.exists("home/.config/pullguard")});
        return out.items;
    }
};

fn lessThan(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.lessThan(u8, x, y);
}

fn forward(a: std.mem.Allocator, s: []const u8) ![]const u8 {
    const out = try a.dupe(u8, s);
    std.mem.replaceScalar(u8, out, '\\', '/');
    return out;
}

fn contains(haystack: []const u8, needle: []const u8) bool {
    return std.mem.indexOf(u8, haystack, needle) != null;
}

fn expectContains(haystack: []const u8, needle: []const u8) !void {
    if (!contains(haystack, needle)) {
        std.debug.print("expected to find \"{s}\" in:\n{s}\n", .{ needle, haystack });
        return error.TestExpectedContains;
    }
}

const hook_fail =
    \\#!/bin/sh
    \\echo "original hook says no" >&2
    \\exit 1
    \\
;

const hook_pass =
    \\#!/bin/sh
    \\echo "original hook ran" >&2
    \\exit 0
    \\
;

test "up to date, no upstream and detached HEAD commit without a prompt" {
    var sb = try Sandbox.init();
    defer sb.deinit();
    try sb.setup();
    _ = try sb.pullguardOk("b", &.{"init"});
    try sb.noTerminal();

    const up_to_date = try sb.commit("b", "local-1");
    try testing.expectEqual(@as(u8, 0), up_to_date.code);
    try testing.expect(!contains(up_to_date.stderr, "Commit anyway"));
    try sb.gitOk("b", &.{ "push", "-q", "origin", "main" });
    try sb.gitOk("a", &.{ "pull", "-q", "--rebase" });

    try sb.pushUpstream("upstream-1");
    try sb.gitOk("b", &.{ "fetch", "-q" });

    try sb.gitOk("b", &.{ "checkout", "-q", "-b", "feature" });
    const no_upstream = try sb.commit("b", "feature-1");
    try testing.expectEqual(@as(u8, 0), no_upstream.code);
    try testing.expect(!contains(no_upstream.stderr, "behind"));

    try sb.gitOk("b", &.{ "checkout", "-q", "--detach", "main" });
    const detached = try sb.commit("b", "detached-1");
    try testing.expectEqual(@as(u8, 0), detached.code);
    try testing.expect(!contains(detached.stderr, "behind"));
}

test "behind and answering no or Enter aborts the commit" {
    var sb = try Sandbox.init();
    defer sb.deinit();
    try sb.setup();
    _ = try sb.pullguardOk("b", &.{"init"});
    try sb.pushUpstream("upstream-change");
    const before = try sb.head("b");

    try sb.answer("n\n");
    const no = try sb.commit("b", "local-no");
    try testing.expect(no.code != 0);
    try expectContains(no.stderr, "main is 1 commit behind origin/main");
    try expectContains(no.stderr, "upstream-change");
    try expectContains(no.stderr, "Commit anyway? [y/N]");
    try testing.expectEqualStrings(before, try sb.head("b"));

    try sb.answer("\n");
    const enter = try sb.commit("b", "local-enter");
    try testing.expect(enter.code != 0);
    try testing.expectEqualStrings(before, try sb.head("b"));
}

test "behind and answering yes completes the commit" {
    var sb = try Sandbox.init();
    defer sb.deinit();
    try sb.setup();
    _ = try sb.pullguardOk("b", &.{"init"});
    for (0..7) |i| try sb.pushUpstream(try std.fmt.allocPrint(sb.a, "upstream-{d}", .{i}));
    const before = try sb.head("b");

    try sb.answer("y\n");
    const yes = try sb.commit("b", "local-yes");
    try testing.expectEqual(@as(u8, 0), yes.code);
    try expectContains(yes.stderr, "7 commits behind");
    try expectContains(yes.stderr, "... and 2 more");
    try testing.expect(!std.mem.eql(u8, before, try sb.head("b")));
}

test "offline fetch warns and uses the last known state" {
    var sb = try Sandbox.init();
    defer sb.deinit();
    try sb.setup();
    _ = try sb.pullguardOk("b", &.{"init"});
    try sb.pushUpstream("upstream-change");
    try sb.gitOk("b", &.{ "fetch", "-q" });
    try sb.gitOk("b", &.{ "remote", "set-url", "origin", sb.path("missing.git") });

    try sb.answer("y\n");
    const r = try sb.commit("b", "offline");
    try testing.expectEqual(@as(u8, 0), r.code);
    try expectContains(r.stderr, "could not fetch from origin");
    try expectContains(r.stderr, "1 commit behind");
}

test "a fetch that hangs is cut off by the timeout" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    var sb = try Sandbox.init();
    defer sb.deinit();
    try sb.setup();
    _ = try sb.pullguardOk("b", &.{"init"});
    try sb.gitOk("b", &.{ "remote", "set-url", "origin", "ext::sleep 30" });
    try sb.env.put("PULLGUARD_FETCH_TIMEOUT", "1");

    const start = Io.Timestamp.now(sb.io, .awake);
    const r = try sb.commit("b", "slow-remote");
    const elapsed_ms = start.untilNow(sb.io, .awake).toMilliseconds();
    try testing.expectEqual(@as(u8, 0), r.code);
    try expectContains(r.stderr, "timed out after 1s");
    try testing.expect(elapsed_ms < 10_000);
}

test "no terminal blocks a commit that is behind, and --no-verify bypasses it" {
    var sb = try Sandbox.init();
    defer sb.deinit();
    try sb.setup();
    _ = try sb.pullguardOk("b", &.{"init"});
    try sb.pushUpstream("upstream-change");
    try sb.noTerminal();
    const before = try sb.head("b");

    const blocked = try sb.commit("b", "no-tty");
    try testing.expect(blocked.code != 0);
    try expectContains(blocked.stderr, "no terminal");
    try expectContains(blocked.stderr, "git commit --no-verify");
    try testing.expectEqualStrings(before, try sb.head("b"));

    try sb.gitOk("b", &.{ "commit", "-q", "--no-verify", "-m", "bypass" });
    try testing.expect(!std.mem.eql(u8, before, try sb.head("b")));
}

test "an existing pre-commit hook still runs, and its failure still blocks" {
    var sb = try Sandbox.init();
    defer sb.deinit();
    try sb.setup();
    try sb.write("b/.git/hooks/pre-commit", hook_fail, true);

    const init_out = try sb.pullguardOk("b", &.{"init"});
    try expectContains(init_out.stderr, "kept your existing pre-commit hook");
    try testing.expect(sb.exists("b/.git/hooks/pre-commit.pullguard-orig"));

    const failed = try sb.commit("b", "blocked-by-original");
    try testing.expect(failed.code != 0);
    try expectContains(failed.stderr, "original hook says no");

    try sb.write("b/.git/hooks/pre-commit.pullguard-orig", hook_pass, true);
    const passed = try sb.commit("b", "allowed-by-original");
    try testing.expectEqual(@as(u8, 0), passed.code);
    try expectContains(passed.stderr, "original hook ran");
}

test "the global setup keeps repository hooks working" {
    var sb = try Sandbox.init();
    defer sb.deinit();
    try sb.setup();
    _ = try sb.pullguardOk("", &.{ "init", "--global" });

    try sb.write("b/.git/hooks/commit-msg", hook_fail, true);
    const by_commit_msg = try sb.commit("b", "commit-msg-blocks");
    try testing.expect(by_commit_msg.code != 0);
    try expectContains(by_commit_msg.stderr, "original hook says no");
    try sb.tmp.dir.deleteFile(sb.io, "b/.git/hooks/commit-msg");

    try sb.write("b/.git/hooks/pre-commit", hook_fail, true);
    const by_pre_commit = try sb.commit("b", "pre-commit-blocks");
    try testing.expect(by_pre_commit.code != 0);
    try expectContains(by_pre_commit.stderr, "original hook says no");
    try sb.tmp.dir.deleteFile(sb.io, "b/.git/hooks/pre-commit");

    try sb.pushUpstream("upstream-change");
    try sb.answer("n\n");
    const guarded = try sb.commit("b", "guarded");
    try testing.expect(guarded.code != 0);
    try expectContains(guarded.stderr, "1 commit behind");
}

test "init then uninstall in a repository leaves config and hooks as they were" {
    var sb = try Sandbox.init();
    defer sb.deinit();
    try sb.setup();
    try sb.write("b/.git/hooks/pre-commit", hook_pass, true);
    const before = try sb.snapshot("b");

    _ = try sb.pullguardOk("b", &.{"init"});
    const again = try sb.pullguardOk("b", &.{"init"});
    try expectContains(again.stderr, "already installed");
    try testing.expect(!std.mem.eql(u8, before, try sb.snapshot("b")));

    _ = try sb.pullguardOk("b", &.{"uninstall"});
    try testing.expectEqualStrings(before, try sb.snapshot("b"));

    const not_installed = try sb.pullguardOk("b", &.{"uninstall"});
    try expectContains(not_installed.stderr, "not installed");
}

test "init then uninstall --global leaves config and hooks as they were" {
    var sb = try Sandbox.init();
    defer sb.deinit();
    try sb.setup();
    const before = try sb.snapshot("b");

    _ = try sb.pullguardOk("", &.{ "init", "--global" });
    const hooks_path = try sb.gitOut("", &.{ "config", "--global", "core.hooksPath" });
    try testing.expectEqualStrings(sb.path("home/.config/pullguard/hooks"), hooks_path);

    _ = try sb.pullguardOk("", &.{ "uninstall", "--global" });
    try testing.expectEqualStrings(before, try sb.snapshot("b"));
}

test "a previous global core.hooksPath is chained to and restored" {
    var sb = try Sandbox.init();
    defer sb.deinit();
    try sb.setup();
    try Dir.cwd().createDirPath(sb.io, sb.path("prev-hooks"));
    try sb.write("prev-hooks/commit-msg", hook_fail, true);
    try sb.gitOk("", &.{ "config", "--global", "core.hooksPath", sb.path("prev-hooks") });
    const before = try sb.snapshot("b");

    const out = try sb.pullguardOk("", &.{ "init", "--global" });
    try expectContains(out.stderr, "your global core.hooksPath was");

    const r = try sb.commit("b", "prev-commit-msg");
    try testing.expect(r.code != 0);
    try expectContains(r.stderr, "original hook says no");

    _ = try sb.pullguardOk("", &.{ "uninstall", "--global" });
    try testing.expectEqualStrings(before, try sb.snapshot("b"));
    try testing.expectEqualStrings(sb.path("prev-hooks"), try sb.gitOut("", &.{ "config", "--global", "core.hooksPath" }));
}

test "per-repository init under the global setup changes nothing" {
    var sb = try Sandbox.init();
    defer sb.deinit();
    try sb.setup();
    _ = try sb.pullguardOk("", &.{ "init", "--global" });

    const r = try sb.pullguardOk("b", &.{"init"});
    try expectContains(r.stderr, "global setup already covers");
    try testing.expect(!sb.exists("b/.git/hooks/pre-commit"));

    const u = try sb.pullguardOk("b", &.{"uninstall"});
    try expectContains(u.stderr, "covered by the global setup");
    try testing.expect(sb.exists("home/.config/pullguard/hooks/pre-commit"));
}

test "per-repository init refuses a foreign global core.hooksPath" {
    var sb = try Sandbox.init();
    defer sb.deinit();
    try sb.setup();
    try sb.gitOk("", &.{ "config", "--global", "core.hooksPath", sb.path("shared-hooks") });

    const r = try sb.pullguard("b", &.{"init"});
    try testing.expectEqual(@as(u8, 1), r.code);
    try expectContains(r.stderr, "pullguard init --global");
    try testing.expect(!sb.exists("shared-hooks"));
}

test "global and per-repository setups together ask only once" {
    var sb = try Sandbox.init();
    defer sb.deinit();
    try sb.setup();
    _ = try sb.pullguardOk("b", &.{"init"});
    _ = try sb.pullguardOk("", &.{ "init", "--global" });
    try sb.pushUpstream("upstream-change");

    try sb.answer("y\n");
    const r = try sb.commit("b", "asked-once");
    try testing.expectEqual(@as(u8, 0), r.code);
    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, r.stderr, "Commit anyway?"));
}

test "outside a repository init fails cleanly" {
    var sb = try Sandbox.init();
    defer sb.deinit();
    const r = try sb.pullguard("", &.{"init"});
    try testing.expectEqual(@as(u8, 1), r.code);
    try expectContains(r.stderr, "not inside a Git repository");
}

test "unknown commands are usage errors" {
    var sb = try Sandbox.init();
    defer sb.deinit();
    const r = try sb.pullguard("", &.{"frobnicate"});
    try testing.expectEqual(@as(u8, 2), r.code);
    try expectContains(r.stderr, "unknown command");
}
