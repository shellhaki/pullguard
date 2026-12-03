const std = @import("std");
const builtin = @import("builtin");

const Allocator = std.mem.Allocator;
const Io = std.Io;
const Map = std.process.Environ.Map;

pub const Result = struct {
    code: u8,
    stdout: []const u8,
    stderr: []const u8,

    pub fn ok(self: Result) bool {
        return self.code == 0;
    }
};

pub const FetchOutcome = enum { ok, failed, timed_out };

pub const Git = struct {
    allocator: Allocator,
    io: Io,
    cwd: ?[]const u8 = null,
    env: *const Map,

    pub fn run(self: Git, args: []const []const u8) !Result {
        const r = try std.process.run(self.allocator, self.io, .{
            .argv = try self.argv(args),
            .cwd = self.childCwd(),
            .environ_map = self.env,
        });
        return .{ .code = exitCode(r.term), .stdout = r.stdout, .stderr = r.stderr };
    }

    pub fn output(self: Git, args: []const []const u8) !?[]const u8 {
        const r = try self.run(args);
        if (!r.ok()) return null;
        return trimLine(r.stdout);
    }

    pub fn value(self: Git, args: []const []const u8) !?[]const u8 {
        const out = (try self.output(args)) orelse return null;
        return if (out.len == 0) null else out;
    }

    pub fn succeeds(self: Git, args: []const []const u8) !bool {
        return (try self.run(args)).ok();
    }

    pub fn fetch(self: Git, remote: []const u8, refspec: ?[]const u8, timeout_ms: u64) !FetchOutcome {
        var env = try self.env.clone(self.allocator);
        const silent = if (builtin.os.tag == .windows) "echo" else "true";
        try env.put("GIT_TERMINAL_PROMPT", "0");
        try env.put("GCM_INTERACTIVE", "never");
        try env.put("GIT_ASKPASS", silent);
        try env.put("SSH_ASKPASS", silent);
        if (env.get("GIT_SSH_COMMAND") == null) {
            try env.put("GIT_SSH_COMMAND", "ssh -o BatchMode=yes -o ConnectTimeout=5");
        }

        var args: std.ArrayList([]const u8) = .empty;
        try args.appendSlice(self.allocator, &.{ "fetch", "--quiet", "--no-tags", "--no-write-fetch-head", remote });
        if (refspec) |r| try args.append(self.allocator, r);

        const r = std.process.run(self.allocator, self.io, .{
            .argv = try self.argv(args.items),
            .cwd = self.childCwd(),
            .environ_map = &env,
            .timeout = .{ .duration = .{ .raw = .fromMilliseconds(@intCast(timeout_ms)), .clock = .awake } },
        }) catch |err| switch (err) {
            error.Timeout => return .timed_out,
            else => return .failed,
        };
        return if (exitCode(r.term) == 0) .ok else .failed;
    }

    fn childCwd(self: Git) std.process.Child.Cwd {
        return if (self.cwd) |p| .{ .path = p } else .inherit;
    }

    fn argv(self: Git, args: []const []const u8) ![]const []const u8 {
        const out = try self.allocator.alloc([]const u8, args.len + 1);
        out[0] = "git";
        @memcpy(out[1..], args);
        return out;
    }
};

pub fn exitCode(term: std.process.Child.Term) u8 {
    return switch (term) {
        .exited => |c| c,
        else => 255,
    };
}

pub fn trimLine(s: []const u8) []const u8 {
    return std.mem.trimEnd(u8, s, "\r\n");
}

pub fn parseCount(s: []const u8) !u32 {
    return std.fmt.parseInt(u32, std.mem.trim(u8, s, " \t\r\n"), 10);
}

pub const Scoped = struct { scope: []const u8, value: []const u8 };

pub fn parseScoped(s: []const u8) ?Scoped {
    const line = trimLine(s);
    const tab = std.mem.indexOfScalar(u8, line, '\t') orelse return null;
    return .{ .scope = line[0..tab], .value = line[tab + 1 ..] };
}

test "trimLine strips newlines only" {
    try std.testing.expectEqualStrings("main", trimLine("main\n"));
    try std.testing.expectEqualStrings("main", trimLine("main\r\n"));
    try std.testing.expectEqualStrings(" a b ", trimLine(" a b \n\n"));
    try std.testing.expectEqualStrings("", trimLine(""));
}

test "parseCount reads rev-list output" {
    try std.testing.expectEqual(@as(u32, 0), try parseCount("0\n"));
    try std.testing.expectEqual(@as(u32, 42), try parseCount("42\r\n"));
    try std.testing.expectError(error.InvalidCharacter, parseCount("x"));
}

test "parseScoped splits scope and value" {
    const r = parseScoped("global\t/home/me/.config/pullguard/hooks\n").?;
    try std.testing.expectEqualStrings("global", r.scope);
    try std.testing.expectEqualStrings("/home/me/.config/pullguard/hooks", r.value);
    try std.testing.expect(parseScoped("nonsense") == null);
}

test "Git.run reports exit codes" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const env = try std.testing.environ.createMap(arena.allocator());
    const git = Git{ .allocator = arena.allocator(), .io = std.testing.io, .env = &env };
    const v = try git.run(&.{"--version"});
    try std.testing.expect(v.ok());
    try std.testing.expect(std.mem.startsWith(u8, v.stdout, "git version"));
    const bad = try git.run(&.{"definitely-not-a-git-command"});
    try std.testing.expect(!bad.ok());
}
