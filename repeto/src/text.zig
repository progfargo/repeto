//! Memo metninin ekranda gösterimi için saf mantık (arayüzden bağımsız).

const std = @import("std");
const db = @import("db");

/// Ekranda gösterilecek metin parçası.
pub const Seg = struct {
    text: []const u8,
    /// Arama anahtarıyla eşleşen kısım
    find: bool = false,
    /// "önek: " kısmı (varsayılan gizli)
    prefix: bool = false,
    /// Link ise açılacak adres
    url: ?[]const u8 = null,
};

/// `(?i)^(\s*)([a-zA-Z][a-zA-Z0-9_-]*):\s+(.+)$`
pub const HintLine = struct {
    indent: []const u8,
    prefix: []const u8,
    /// Önekten sonraki metin, baştaki ve sondaki boşluklar atılmış.
    rest: []const u8,
};

fn isSpace(ch: u8) bool {
    // RE2'deki \s: [\t\n\f\r ]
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
    // \s+ ve ardından en az bir karakter (.+)
    const after = line[i..];
    if (after.len < 2 or !isSpace(after[0])) return null;
    // '.' yeni satırla eşleşmez; satırlar zaten \n ile bölünmüş durumda.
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

/// {q} -> URL kodlanmış metin, {raw} -> metnin kendisi.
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

/// Anahtarla eşleşen yerleri `find` olarak işaretler.
/// Büyük/küçük harf duyarsızlığı yalnızca ASCII harfler için geçerli
/// (SQLite'ın LIKE araması da böyle çalışıyor).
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

/// Memo metnini gösterim parçalarına böler.
/// Dönen parçalar `body`'yi ve `gpa` ile ayrılan URL'leri gösterir;
/// tek seferde serbest bırakmak için bir arena allocator verilmesi önerilir.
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
                        // "önek: " — önek memo metnindeki yazılışıyla gösterilir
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

/// 1, 3, 7, 14 ve 30 günlük eşiklerden kaçının geçildiği.
pub fn dotCount(record_date: i64, now: i64) usize {
    const days = @divTrunc(now - record_date, 86400);
    const thresholds = [_]i64{ 1, 3, 7, 14, 30 };
    var n: usize = 0;
    for (thresholds) |th| {
        if (days >= th) n += 1;
    }
    return n;
}

/// "dd.mm.yyyy" (yerel saat)
pub fn formatDate(buf: []u8, t: i64) []const u8 {
    const d = db.localDate(t);
    return std.fmt.bufPrint(buf, "{d:0>2}.{d:0>2}.{d}", .{ d.day, d.month, d.year }) catch "";
}

// ---------------------------------------------------------------------------
// Testler

const testing = std.testing;

test "parseHintLine" {
    const m = parseHintLine("  wiki: Zig dili ").?;
    try testing.expectEqualStrings("  ", m.indent);
    try testing.expectEqualStrings("wiki", m.prefix);
    try testing.expectEqualStrings("Zig dili", m.rest);

    try testing.expect(parseHintLine("wiki:Zig") == null); // ':' sonrası boşluk şart
    try testing.expect(parseHintLine("wiki: ") == null); // boşluktan sonra en az bir karakter
    try testing.expect(parseHintLine("1wiki: x") == null);
    try testing.expect(parseHintLine("wi ki: x") == null);
    try testing.expect(parseHintLine("https://x.com") == null);
    try testing.expectEqualStrings("a-b_1", parseHintLine("a-b_1: x").?.prefix);
}

test "resolveHref ve QueryEscape" {
    const gpa = testing.allocator;
    const a = try resolveHref(gpa, "https://tr.wikipedia.org/w?search={q}", "çok güzel & iyi");
    defer gpa.free(a);
    try testing.expectEqualStrings("https://tr.wikipedia.org/w?search=%C3%A7ok+g%C3%BCzel+%26+iyi", a);

    const b = try resolveHref(gpa, "{raw}", "https://ziglang.org");
    defer gpa.free(b);
    try testing.expectEqualStrings("https://ziglang.org", b);
    try testing.expect(isSafeHref(b));
    try testing.expect(!isSafeHref("javascript:alert(1)"));
}

test "buildSegments: link, önek, vurgu" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const hints = [_]db.Hint{
        .{ .id = 1, .prefix = "wiki", .url_template = "https://w/{q}", .exp = "" },
        .{ .id = 2, .prefix = "raw", .url_template = "{raw}", .exp = "" },
    };

    const segs = try buildSegments(a, "Merhaba ZIG\nWIKI: zig dili\nraw: ftp://x", "zig", &hints);
    // Satır 1: "Merhaba ", "ZIG"(find)
    try testing.expectEqualStrings("Merhaba ", segs[0].text);
    try testing.expect(segs[1].find);
    try testing.expectEqualStrings("\n", segs[2].text);
    // Satır 2: önek (büyük harfli yazılış korunur) + link
    try testing.expect(segs[3].prefix);
    try testing.expectEqualStrings("WIKI", segs[3].text);
    try testing.expect(segs[4].prefix);
    try testing.expectEqualStrings("zig", segs[5].text);
    try testing.expect(segs[5].find);
    try testing.expectEqualStrings("https://w/zig+dili", segs[5].url.?);
    try testing.expectEqualStrings(" dili", segs[6].text);
    try testing.expectEqualStrings("https://w/zig+dili", segs[6].url.?);
    // Satır 3: güvenli olmayan adres -> düz metin
    try testing.expectEqualStrings("raw: ftp://x", segs[8].text);
    try testing.expect(segs[8].url == null);
    try testing.expectEqual(9, segs.len);
}

test "buildSegments: hint yoksa düz metin" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const segs = try buildSegments(arena.allocator(), "wiki: zig", "", &.{});
    try testing.expectEqual(1, segs.len);
    try testing.expectEqualStrings("wiki: zig", segs[0].text);
}

test "dotCount" {
    const d = 86400;
    try testing.expectEqual(0, dotCount(100 * d, 100 * d));
    try testing.expectEqual(1, dotCount(99 * d, 100 * d));
    try testing.expectEqual(2, dotCount(97 * d, 100 * d));
    try testing.expectEqual(3, dotCount(93 * d, 100 * d));
    try testing.expectEqual(4, dotCount(86 * d, 100 * d));
    try testing.expectEqual(5, dotCount(70 * d, 100 * d));
}
