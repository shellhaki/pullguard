const std = @import("std");
const builtin = @import("builtin");

const Io = std.Io;
const File = Io.File;

pub const Answer = enum { yes, no, no_terminal };

pub const Level = enum { info, warn, err };

pub const Ui = struct {
    io: Io,
    color: bool,

    pub fn detect(io: Io, env: *const std.process.Environ.Map) Ui {
        if (env.get("NO_COLOR")) |v| if (v.len > 0) return .{ .io = io, .color = false };
        const color = File.stderr().supportsAnsiEscapeCodes(io) catch false;
        return .{ .io = io, .color = color };
    }

    fn write(self: Ui, comptime fmt: []const u8, args: anytype) void {
        var buf: [1024]u8 = undefined;
        var fw: File.Writer = .init(.stderr(), self.io, &buf);
        fw.interface.print(fmt, args) catch {};
        fw.interface.flush() catch {};
    }

    pub fn say(self: Ui, level: Level, comptime fmt: []const u8, args: anytype) void {
        const tint = switch (level) {
            .info => "\x1b[36m",
            .warn => "\x1b[33m",
            .err => "\x1b[31m",
        };
        if (self.color) self.write("{s}pullguard:\x1b[0m ", .{tint}) else self.write("pullguard: ", .{});
        self.write(fmt ++ "\n", args);
    }

    pub fn detail(self: Ui, comptime fmt: []const u8, args: anytype) void {
        if (self.color) self.write("\x1b[2m    " ++ fmt ++ "\x1b[0m\n", args) else self.write("    " ++ fmt ++ "\n", args);
    }

    pub fn ask(self: Ui, question: []const u8, input_override: ?[]const u8) Answer {
        const input = openInput(self.io, input_override) orelse return .no_terminal;
        defer input.close(self.io);
        if (self.color) self.write("\x1b[1m{s}\x1b[0m ", .{question}) else self.write("{s} ", .{question});

        var buf: [128]u8 = undefined;
        const line = readLine(self.io, input, &buf);
        if (input_override != null) self.write("{s}\n", .{line});
        return if (isYes(line)) .yes else .no;
    }
};

pub fn isYes(line: []const u8) bool {
    const t = std.mem.trim(u8, line, " \t\r\n");
    return std.ascii.eqlIgnoreCase(t, "y") or std.ascii.eqlIgnoreCase(t, "yes");
}

fn readLine(io: Io, file: File, buf: []u8) []const u8 {
    var n: usize = 0;
    while (n < buf.len) {
        var byte: [1]u8 = undefined;
        var bufs = [_][]u8{&byte};
        const got = file.readStreaming(io, &bufs) catch break;
        if (got == 0 or byte[0] == '\n') break;
        buf[n] = byte[0];
        n += 1;
    }
    return buf[0..n];
}

fn openInput(io: Io, input_override: ?[]const u8) ?File {
    if (input_override) |path| return Io.Dir.cwd().openFile(io, path, .{}) catch null;
    if (builtin.os.tag == .windows) return openConsoleInput();
    return Io.Dir.openFileAbsolute(io, "/dev/tty", .{ .mode = .read_write }) catch null;
}

const windows = std.os.windows;

extern "kernel32" fn CreateFileW(
    lpFileName: [*:0]const u16,
    dwDesiredAccess: u32,
    dwShareMode: u32,
    lpSecurityAttributes: ?*anyopaque,
    dwCreationDisposition: u32,
    dwFlagsAndAttributes: u32,
    hTemplateFile: ?*anyopaque,
) callconv(.winapi) windows.HANDLE;

fn openConsoleInput() ?File {
    const generic_read: u32 = 0x80000000;
    const generic_write: u32 = 0x40000000;
    const share_read: u32 = 0x1;
    const share_write: u32 = 0x2;
    const open_existing: u32 = 3;
    const handle = CreateFileW(
        std.unicode.utf8ToUtf16LeStringLiteral("CONIN$"),
        generic_read | generic_write,
        share_read | share_write,
        null,
        open_existing,
        0,
        null,
    );
    if (handle == windows.INVALID_HANDLE_VALUE) return null;
    return .{ .handle = handle, .flags = .{ .nonblocking = false } };
}

test "isYes accepts only an explicit yes" {
    try std.testing.expect(isYes("y"));
    try std.testing.expect(isYes("Y"));
    try std.testing.expect(isYes("yes"));
    try std.testing.expect(isYes("  YES \r\n"));
    try std.testing.expect(!isYes(""));
    try std.testing.expect(!isYes("\n"));
    try std.testing.expect(!isYes("n"));
    try std.testing.expect(!isYes("no"));
    try std.testing.expect(!isYes("yep"));
}

test "ask reads the answer from an override file" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "answer", .data = "yes\n" });
    const path = try tmp.dir.realPathFileAlloc(io, "answer", std.testing.allocator);
    defer std.testing.allocator.free(path);

    const ui = Ui{ .io = io, .color = false };
    try std.testing.expectEqual(Answer.yes, ui.ask("Commit anyway? [y/N]", path));
    try tmp.dir.writeFile(io, .{ .sub_path = "answer", .data = "" });
    try std.testing.expectEqual(Answer.no, ui.ask("Commit anyway? [y/N]", path));
}

test "ask reports a missing terminal" {
    const ui = Ui{ .io = std.testing.io, .color = false };
    try std.testing.expectEqual(Answer.no_terminal, ui.ask("?", "/nonexistent/pullguard/tty"));
}
