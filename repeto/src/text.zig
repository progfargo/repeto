//! Pure logic for displaying memo text on screen (UI-independent).

const std = @import("std");
const db = @import("db");

/// A piece of text to display on screen.
pub const Seg = struct {
    text: []const u8,
    /// Part matching the search key
    find: bool = false,
    /// The "prefix: " part (hidden by default)
    prefix: bool = false,
    /// URL to open if this is a link
    url: ?[]const u8 = null,
};

/// `(?i)^(\s*)([a-zA-Z][a-zA-Z0-9_-]*):\s+(.+)$`
pub const HintLine = struct {
    indent: []const u8,
    prefix: []const u8,
    /// Text after the prefix, with leading and trailing whitespace trimmed.
    rest: []const u8,
};

fn isSpace(ch: u8) bool {
    // \s in RE2: [\t\n\f\r ]
    return ch == ' ' or ch == '\t' or ch == '\n' or ch == '\r' or ch == 0x0c;
}

pub fn parseHintLine(line: []const u8) ?HintLine {
    var i: usize = 0;
    while (i < line.len and isSpace(line[i])) i += 1;
    const indent = line[0..i];

    const p_start = i;
    if (i >= line.len or !std.ascii.isAlphabetic(line[i])) return null;
    i += 1;
    while (i < line.len and (std.ascii.isAlphanumeric(line[i]) or line[i] == '_' or line[i] == '-')) i += 1;
    const prefix = line[p_start..i];

    if (i >= line.len or line[i] != ':') return null;
    i += 1;
    // \s+ followed by at least one character (.+)
    const after = line[i..];
    if (after.len < 2 or !isSpace(after[0])) return null;
    // '.' doesn't match newline; lines are already split on \n.
    return .{
        .indent = indent,
        .prefix = prefix,
        .rest = std.mem.trim(u8, after, " \t\n\r\x0c"),
    };
}

pub fn findHint(prefix: []const u8, hints: []const db.Hint) ?db.Hint {
    for (hints) |h| {
        if (std.ascii.eqlIgnoreCase(h.prefix, prefix)) return h;
    }
    return null;
}

fn appendQueryEscape(gpa: std.mem.Allocator, out: *std.ArrayList(u8), s: []const u8) !void {
    const hex = "0123456789ABCDEF";
    for (s) |ch| {
        if (std.ascii.isAlphanumeric(ch) or ch == '-' or ch == '_' or ch == '.' or ch == '~') {
            try out.append(gpa, ch);
        } else if (ch == ' ') {
            try out.append(gpa, '+');
        } else {
            try out.appendSlice(gpa, &.{ '%', hex[ch >> 4], hex[ch & 15] });
        }
    }
}

fn replaceAll(gpa: std.mem.Allocator, s: []const u8, needle: []const u8, with: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var i: usize = 0;
    while (std.mem.indexOfPos(u8, s, i, needle)) |j| {
        try out.appendSlice(gpa, s[i..j]);
        try out.appendSlice(gpa, with);
        i = j + needle.len;
    }
    try out.appendSlice(gpa, s[i..]);
    return out.toOwnedSlice(gpa);
}

/// {q} -> URL-encoded text, {raw} -> the text as is.
pub fn resolveHref(gpa: std.mem.Allocator, template: []const u8, q: []const u8) ![]u8 {
    var esc: std.ArrayList(u8) = .empty;
    defer esc.deinit(gpa);
    try appendQueryEscape(gpa, &esc, q);
    const step1 = try replaceAll(gpa, template, "{q}", esc.items);
    defer gpa.free(step1);
    return replaceAll(gpa, step1, "{raw}", q);
}

pub fn isSafeHref(href: []const u8) bool {
    return std.mem.startsWith(u8, href, "http://") or std.mem.startsWith(u8, href, "https://");
}

/// Marks the parts matching the key as `find`.
/// Case-insensitivity applies to ASCII letters only
/// (SQLite's LIKE search works the same way).
fn appendHighlighted(gpa: std.mem.Allocator, out: *std.ArrayList(Seg), text: []const u8, key: []const u8, base: Seg) !void {
    if (text.len == 0) return;
    if (key.len == 0) {
        var s = base;
        s.text = text;
        return out.append(gpa, s);
    }
    var start: usize = 0;
    var i: usize = 0;
    while (i + key.len <= text.len) {
        if (std.ascii.eqlIgnoreCase(text[i .. i + key.len], key)) {
            if (i > start) {
                var s = base;
                s.text = text[start..i];
                try out.append(gpa, s);
            }
            var f = base;
            f.text = text[i .. i + key.len];
            f.find = true;
            try out.append(gpa, f);
            i += key.len;
            start = i;
        } else {
            i += 1;
        }
    }
    if (start < text.len) {
        var s = base;
        s.text = text[start..];
        try out.append(gpa, s);
    }
}

/// Splits memo text into display segments.
/// The returned segments point into `body` and into URLs allocated with `gpa`;
/// passing an arena allocator is recommended so everything can be freed at once.
pub fn buildSegments(gpa: std.mem.Allocator, body: []const u8, key: []const u8, hints: []const db.Hint) ![]Seg {
    var out: std.ArrayList(Seg) = .empty;
    errdefer out.deinit(gpa);

    var it = std.mem.splitScalar(u8, body, '\n');
    var first = true;
    while (it.next()) |line| {
        if (!first) try out.append(gpa, .{ .text = "\n" });
        first = false;

        if (hints.len > 0) {
            if (parseHintLine(line)) |m| {
                if (findHint(m.prefix, hints)) |h| {
                    const href = try resolveHref(gpa, h.url_template, m.rest);
                    if (isSafeHref(href)) {
                        if (m.indent.len > 0) try out.append(gpa, .{ .text = m.indent });
                        // "prefix: " — the prefix is shown as written in the memo text
                        try out.append(gpa, .{ .text = m.prefix, .prefix = true });
                        try out.append(gpa, .{ .text = ": ", .prefix = true });
                        try appendHighlighted(gpa, &out, m.rest, key, .{ .text = "", .url = href });
                        continue;
                    }
                    gpa.free(href);
                }
            }
        }
        try appendHighlighted(gpa, &out, line, key, .{ .text = "" });
    }
    return out.toOwnedSlice(gpa);
}

/// Text to show in the notification (prefixes removed) and the first link, if any.
pub const Reminder = struct { text: []const u8, url: ?[]const u8 };

pub fn reminderText(a: std.mem.Allocator, body: []const u8, hints: []const db.Hint) !Reminder {
    const segs = try buildSegments(a, body, "", hints);
    var out: std.ArrayList(u8) = .empty;
    var url: ?[]const u8 = null;
    for (segs) |s| {
        if (s.prefix) continue;
        try out.appendSlice(a, s.text);
        if (url == null) url = s.url;
    }
    return .{ .text = out.items, .url = url };
}

/// Reminders are sent only during the day (local time 09:00–22:00).
pub fn inReminderHours(hour: i32) bool {
    return hour >= 9 and hour < 22;
}

/// Review days, counted from the day the memo is added.
pub const review_days = [_]i64{ 3, 9, 30, 60 };

/// Encounters so far: the day the memo was added, plus each review day passed.
pub fn dotCount(record_date: i64, now: i64) usize {
    var n: usize = 1;
    for (review_days) |th| {
        if (record_date <= db.localDayStartBefore(now, th)) n += 1;
    }
    return n;
}

/// "dd.mm.yyyy" (local time)
pub fn formatDate(buf: []u8, t: i64) []const u8 {
    const d = db.localDate(t);
    return std.fmt.bufPrint(buf, "{d:0>2}.{d:0>2}.{d}", .{ d.day, d.month, d.year }) catch "";
}

// ---------------------------------------------------------------------------
// Tests

const testing = std.testing;

test "parseHintLine" {
    const m = parseHintLine("  wiki: Zig language ").?;
    try testing.expectEqualStrings("  ", m.indent);
    try testing.expectEqualStrings("wiki", m.prefix);
    try testing.expectEqualStrings("Zig language", m.rest);

    try testing.expect(parseHintLine("wiki:Zig") == null); // whitespace after ':' is required
    try testing.expect(parseHintLine("wiki: ") == null); // at least one character after the whitespace
    try testing.expect(parseHintLine("1wiki: x") == null);
    try testing.expect(parseHintLine("wi ki: x") == null);
    try testing.expect(parseHintLine("https://x.com") == null);
    try testing.expectEqualStrings("a-b_1", parseHintLine("a-b_1: x").?.prefix);
}

test "resolveHref and QueryEscape" {
    const gpa = testing.allocator;
    const a = try resolveHref(gpa, "https://en.wikipedia.org/w?search={q}", "café naïve & co");
    defer gpa.free(a);
    try testing.expectEqualStrings("https://en.wikipedia.org/w?search=caf%C3%A9+na%C3%AFve+%26+co", a);

    const b = try resolveHref(gpa, "{raw}", "https://ziglang.org");
    defer gpa.free(b);
    try testing.expectEqualStrings("https://ziglang.org", b);
    try testing.expect(isSafeHref(b));
    try testing.expect(!isSafeHref("javascript:alert(1)"));
}

test "buildSegments: link, prefix, highlight" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const hints = [_]db.Hint{
        .{ .id = 1, .prefix = "wiki", .url_template = "https://w/{q}", .exp = "" },
        .{ .id = 2, .prefix = "raw", .url_template = "{raw}", .exp = "" },
    };

    const segs = try buildSegments(a, "Hello ZIG\nWIKI: zig language\nraw: ftp://x", "zig", &hints);
    // Line 1: "Hello ", "ZIG"(find)
    try testing.expectEqualStrings("Hello ", segs[0].text);
    try testing.expect(segs[1].find);
    try testing.expectEqualStrings("\n", segs[2].text);
    // Line 2: prefix (uppercase spelling is kept) + link
    try testing.expect(segs[3].prefix);
    try testing.expectEqualStrings("WIKI", segs[3].text);
    try testing.expect(segs[4].prefix);
    try testing.expectEqualStrings("zig", segs[5].text);
    try testing.expect(segs[5].find);
    try testing.expectEqualStrings("https://w/zig+language", segs[5].url.?);
    try testing.expectEqualStrings(" language", segs[6].text);
    try testing.expectEqualStrings("https://w/zig+language", segs[6].url.?);
    // Line 3: unsafe URL -> plain text
    try testing.expectEqualStrings("raw: ftp://x", segs[8].text);
    try testing.expect(segs[8].url == null);
    try testing.expectEqual(9, segs.len);
}

test "buildSegments: plain text without hints" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const segs = try buildSegments(arena.allocator(), "wiki: zig", "", &.{});
    try testing.expectEqual(1, segs.len);
    try testing.expectEqualStrings("wiki: zig", segs[0].text);
}

test "reminderText: prefix removed, first link taken" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const hints = [_]db.Hint{.{ .id = 1, .prefix = "wiki", .url_template = "https://w/{q}", .exp = "" }};
    const r = try reminderText(arena.allocator(), "serendipity\nwiki: zig language", &hints);
    try testing.expectEqualStrings("serendipity\nzig language", r.text);
    try testing.expectEqualStrings("https://w/zig+language", r.url.?);
    const r2 = try reminderText(arena.allocator(), "plain text", &hints);
    try testing.expectEqualStrings("plain text", r2.text);
    try testing.expect(r2.url == null);
}

test "dotCount" {
    const now = db.now();
    const ago = struct {
        fn f(t: i64, days: i64) i64 {
            return db.localDayStartBefore(t, days);
        }
    }.f;
    try testing.expectEqual(1, dotCount(ago(now, 0), now));
    try testing.expectEqual(1, dotCount(ago(now, 2), now));
    try testing.expectEqual(2, dotCount(ago(now, 3), now));
    try testing.expectEqual(2, dotCount(ago(now, 8), now));
    try testing.expectEqual(3, dotCount(ago(now, 9), now));
    try testing.expectEqual(4, dotCount(ago(now, 30), now));
    try testing.expectEqual(4, dotCount(ago(now, 59), now));
    try testing.expectEqual(5, dotCount(ago(now, 60), now));
}
