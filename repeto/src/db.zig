//! Veri katmanı: SQLite üzerinde memo ve hint işlemleri.
//! Tek kullanıcılı olduğu için userId sütunu yoktur.

const std = @import("std");
const c = @import("c");

pub const Error = error{SqliteError};

pub const memo_max_runes = 250;
pub const memo_max_count = 1000;
pub const page_len = 30;
const day: i64 = 86400;
const expire_seconds: i64 = 31 * day;

pub const Memo = struct {
    id: i64,
    record_date: i64,
    body: []const u8,
};

pub const Hint = struct {
    id: i64,
    prefix: []const u8,
    url_template: []const u8,
    exp: []const u8,
};

pub fn freeMemo(gpa: std.mem.Allocator, m: Memo) void {
    gpa.free(m.body);
}

pub fn freeMemos(gpa: std.mem.Allocator, list: []const Memo) void {
    for (list) |m| freeMemo(gpa, m);
    gpa.free(list);
}

pub fn freeHint(gpa: std.mem.Allocator, h: Hint) void {
    gpa.free(h.prefix);
    gpa.free(h.url_template);
    gpa.free(h.exp);
}

pub fn freeHints(gpa: std.mem.Allocator, list: []const Hint) void {
    for (list) |h| freeHint(gpa, h);
    gpa.free(list);
}

pub const MemoInsertError = error{ Empty, LimitReached } || Error;
pub const HintError = error{ Empty, InvalidPrefix, InvalidUrlTemplate, Duplicate, NotFound, NoChange } || Error;

/// sqlite3_bind_text için "metni kopyala" işareti (C'deki SQLITE_TRANSIENT),
/// src/sqlite_helpers.c'den.
extern fn repeto_sqlite_transient() c.sqlite3_destructor_type;

// ---------------------------------------------------------------------------
// Zaman

/// Şu anki zaman (unix saniye).
pub fn now() i64 {
    return @intCast(c.time(null));
}

/// Verilen anın yerel saate göre gün başlangıcı (unix saniye).
pub fn localDayStart(t: i64) i64 {
    var tt: c.time_t = @intCast(t);
    var tm: c.struct_tm = undefined;
    _ = c.localtime_r(&tt, &tm);
    tm.tm_hour = 0;
    tm.tm_min = 0;
    tm.tm_sec = 0;
    tm.tm_isdst = -1;
    return @intCast(c.mktime(&tm));
}

pub const Date = struct { day: u8, month: u8, year: i32 };

/// Verilen anın yerel saate göre tarihi.
pub fn localDate(t: i64) Date {
    var tt: c.time_t = @intCast(t);
    var tm: c.struct_tm = undefined;
    _ = c.localtime_r(&tt, &tm);
    return .{ .day = @intCast(tm.tm_mday), .month = @intCast(tm.tm_mon + 1), .year = tm.tm_year + 1900 };
}

// ---------------------------------------------------------------------------
// Doğrulama

/// ^[a-zA-Z][a-zA-Z0-9_-]*$
pub fn isValidPrefix(s: []const u8) bool {
    if (s.len == 0 or !std.ascii.isAlphabetic(s[0])) return false;
    for (s[1..]) |ch| {
        if (!(std.ascii.isAlphanumeric(ch) or ch == '_' or ch == '-')) return false;
    }
    return true;
}

/// "{raw}" ya da http:// veya https:// ile başlamalı.
pub fn isValidUrlTemplate(s: []const u8) bool {
    return std.mem.eql(u8, s, "{raw}") or
        std.mem.startsWith(u8, s, "http://") or
        std.mem.startsWith(u8, s, "https://");
}

/// UTF-8 metni en fazla `max` karaktere (rune) kısaltır.
fn truncateRunes(s: []const u8, max: usize) []const u8 {
    var count: usize = 0;
    var i: usize = 0;
    while (i < s.len) {
        if (count == max) return s[0..i];
        const n = std.unicode.utf8ByteSequenceLength(s[i]) catch 1;
        i = @min(i + n, s.len);
        count += 1;
    }
    return s;
}

/// Arama anahtarından % ve ? karakterlerini atar.
fn cleanKey(buf: []u8, key: []const u8) []const u8 {
    var n: usize = 0;
    for (key) |ch| {
        if (ch == '%' or ch == '?') continue;
        if (n == buf.len) break;
        buf[n] = ch;
        n += 1;
    }
    return buf[0..n];
}

// ---------------------------------------------------------------------------
// Veritabanı

pub const Db = struct {
    handle: *c.sqlite3,

    pub fn open(path: [*:0]const u8) Error!Db {
        var h: ?*c.sqlite3 = null;
        if (c.sqlite3_open(path, &h) != c.SQLITE_OK) {
            if (h) |hh| _ = c.sqlite3_close(hh);
            return error.SqliteError;
        }
        var db: Db = .{ .handle = h.? };
        errdefer db.close();
        try db.exec("PRAGMA foreign_keys = ON");
        try db.initSchema();
        return db;
    }

    /// Kapatılmamış (finalize edilmemiş) sorgu kalırsa sqlite3_close
    /// SQLITE_BUSY döner; debug derlemede bu bir hata olarak yakalanır.
    pub fn close(db: *Db) void {
        const rc = c.sqlite3_close(db.handle);
        std.debug.assert(rc == c.SQLITE_OK);
    }

    fn exec(db: *Db, sql: [*:0]const u8) Error!void {
        if (c.sqlite3_exec(db.handle, sql, null, null, null) != c.SQLITE_OK) return error.SqliteError;
    }

    fn initSchema(db: *Db) Error!void {
        try db.exec(
            \\CREATE TABLE IF NOT EXISTS memo (
            \\    memoId INTEGER PRIMARY KEY,
            \\    recordDate INTEGER NOT NULL,
            \\    body TEXT NOT NULL
            \\)
        );
        try db.exec(
            \\CREATE TABLE IF NOT EXISTS hint (
            \\    hintId INTEGER PRIMARY KEY,
            \\    prefix TEXT NOT NULL UNIQUE,
            \\    urlTemplate TEXT NOT NULL,
            \\    exp TEXT NOT NULL DEFAULT ''
            \\)
        );
    }

    /// İlk açılışta hazır hint'leri ekler.
    /// Veritabanının user_version değeri 0 ise çalışır ve 1 yapar; kullanıcı
    /// bu hint'leri silerse tekrar eklenmez.
    pub fn seedDefaults(db: *Db) Error!void {
        var st = try Stmt.prepare(db, "PRAGMA user_version");
        defer st.finalize();
        _ = try st.step();
        if (st.int(0) != 0) return;

        try db.exec("BEGIN");
        errdefer db.exec("ROLLBACK") catch {};
        try db.exec(
            \\insert or ignore into hint(prefix, urlTemplate, exp) values
            \\('define', 'https://www.google.com/search?q=define+{q}', 'Look up a word''s definition on Google.'),
            \\('link', '{raw}', 'Render a URL as a clickable link.')
        );
        try db.exec("PRAGMA user_version = 1");
        try db.exec("COMMIT");
    }

    // --- memo --------------------------------------------------------------

    /// Metin 250 karakterden uzunsa kısaltılır.
    pub fn memoInsert(db: *Db, body: []const u8) MemoInsertError!void {
        return db.memoInsertAt(body, localDayStart(now()));
    }

    /// Testler için: kayıt tarihini dışarıdan alır.
    pub fn memoInsertAt(db: *Db, body: []const u8, record_date: i64) MemoInsertError!void {
        if (body.len == 0) return error.Empty;
        if (try db.memoCount("") >= memo_max_count) return error.LimitReached;

        var st = try Stmt.prepare(db, "insert into memo(recordDate, body) values(?, ?)");
        defer st.finalize();
        try st.bindInt(1, record_date);
        try st.bindText(2, truncateRunes(body, memo_max_runes));
        try st.done();
    }

    /// Kayıt yoksa false döner.
    pub fn memoDelete(db: *Db, id: i64) Error!bool {
        var st = try Stmt.prepare(db, "delete from memo where memoId = ?");
        defer st.finalize();
        try st.bindInt(1, id);
        try st.done();
        return c.sqlite3_changes(db.handle) > 0;
    }

    pub fn memoGet(db: *Db, gpa: std.mem.Allocator, id: i64) !?Memo {
        var st = try Stmt.prepare(db, "select memoId, recordDate, body from memo where memoId = ?");
        defer st.finalize();
        try st.bindInt(1, id);
        if (!try st.step()) return null;
        return try st.memo(gpa);
    }

    pub fn memoCount(db: *Db, key: []const u8) Error!i64 {
        var key_buf: [256]u8 = undefined;
        const k = cleanKey(&key_buf, key);
        var st = try Stmt.prepare(db, "select count(*) from memo where body like ('%' || ? || '%')");
        defer st.finalize();
        try st.bindText(1, k);
        _ = try st.step();
        return st.int(0);
    }

    /// pageNo 1'den başlar.
    pub fn memoPage(db: *Db, gpa: std.mem.Allocator, key: []const u8, page_no: i64) ![]Memo {
        var key_buf: [256]u8 = undefined;
        const k = cleanKey(&key_buf, key);
        var st = try Stmt.prepare(db,
            \\select memoId, recordDate, body from memo
            \\where body like ('%' || ? || '%')
            \\order by recordDate desc, memoId desc
            \\limit ? offset ?
        );
        defer st.finalize();
        try st.bindText(1, k);
        try st.bindInt(2, page_len);
        try st.bindInt(3, (page_no - 1) * page_len);
        return st.memoList(gpa);
    }

    /// 1, 3, 7, 14 ve 30 gün önce eklenen memolar.
    pub fn memoToday(db: *Db, gpa: std.mem.Allocator, t: i64) ![]Memo {
        const today = localDayStart(t);
        var st = try Stmt.prepare(db,
            \\select memoId, recordDate, body from memo
            \\where recordDate in (?, ?, ?, ?, ?)
            \\order by recordDate asc
        );
        defer st.finalize();
        const offsets = [_]i64{ 1, 3, 7, 14, 30 };
        for (offsets, 1..) |n, i| try st.bindInt(@intCast(i), today - n * day);
        return st.memoList(gpa);
    }

    /// 31 günden eski memoları siler.
    pub fn memoDeleteExpired(db: *Db, t: i64) Error!void {
        var st = try Stmt.prepare(db, "delete from memo where recordDate < ?");
        defer st.finalize();
        try st.bindInt(1, t - expire_seconds);
        try st.done();
    }

    // --- hint --------------------------------------------------------------

    /// Prefix sırasıyla.
    pub fn hintList(db: *Db, gpa: std.mem.Allocator) ![]Hint {
        var st = try Stmt.prepare(db, "select hintId, prefix, urlTemplate, exp from hint order by prefix");
        defer st.finalize();
        var list: std.ArrayList(Hint) = .empty;
        errdefer {
            for (list.items) |h| freeHint(gpa, h);
            list.deinit(gpa);
        }
        while (try st.step()) {
            const h = try st.hint(gpa);
            list.append(gpa, h) catch |err| {
                freeHint(gpa, h);
                return err;
            };
        }
        return list.toOwnedSlice(gpa);
    }

    pub fn hintGet(db: *Db, gpa: std.mem.Allocator, id: i64) !?Hint {
        var st = try Stmt.prepare(db, "select hintId, prefix, urlTemplate, exp from hint where hintId = ?");
        defer st.finalize();
        try st.bindInt(1, id);
        if (!try st.step()) return null;
        return try st.hint(gpa);
    }

    fn hintValidate(prefix: []const u8, url_template: []const u8) HintError!void {
        if (prefix.len == 0 or url_template.len == 0) return error.Empty;
        if (!isValidPrefix(prefix)) return error.InvalidPrefix;
        if (!isValidUrlTemplate(url_template)) return error.InvalidUrlTemplate;
    }

    pub fn hintInsert(db: *Db, prefix: []const u8, url_template: []const u8, exp: []const u8) HintError!void {
        try hintValidate(prefix, url_template);
        var st = try Stmt.prepare(db, "insert into hint(prefix, urlTemplate, exp) values(?, ?, ?)");
        defer st.finalize();
        try st.bindText(1, prefix);
        try st.bindText(2, url_template);
        try st.bindText(3, exp);
        st.done() catch |err| return db.mapUnique(err);
    }

    pub fn hintUpdate(db: *Db, id: i64, prefix: []const u8, url_template: []const u8, exp: []const u8) HintError!void {
        try hintValidate(prefix, url_template);
        if (!try db.hintExists(id)) return error.NotFound;
        var st = try Stmt.prepare(db,
            \\update hint set prefix = ?, urlTemplate = ?, exp = ?
            \\where hintId = ? and (prefix != ? or urlTemplate != ? or exp != ?)
        );
        defer st.finalize();
        try st.bindText(1, prefix);
        try st.bindText(2, url_template);
        try st.bindText(3, exp);
        try st.bindInt(4, id);
        try st.bindText(5, prefix);
        try st.bindText(6, url_template);
        try st.bindText(7, exp);
        st.done() catch |err| return db.mapUnique(err);
        if (c.sqlite3_changes(db.handle) == 0) return error.NoChange;
    }

    /// Kayıt yoksa false döner.
    pub fn hintDelete(db: *Db, id: i64) Error!bool {
        var st = try Stmt.prepare(db, "delete from hint where hintId = ?");
        defer st.finalize();
        try st.bindInt(1, id);
        try st.done();
        return c.sqlite3_changes(db.handle) > 0;
    }

    fn hintExists(db: *Db, id: i64) Error!bool {
        var st = try Stmt.prepare(db, "select 1 from hint where hintId = ?");
        defer st.finalize();
        try st.bindInt(1, id);
        return st.step();
    }

    fn mapUnique(db: *Db, err: Error) HintError {
        if (c.sqlite3_extended_errcode(db.handle) == c.SQLITE_CONSTRAINT_UNIQUE) return error.Duplicate;
        return err;
    }
};

/// sqlite3_stmt için ince sarmalayıcı.
const Stmt = struct {
    db: *Db,
    handle: *c.sqlite3_stmt,

    fn prepare(db: *Db, sql: [:0]const u8) Error!Stmt {
        var h: ?*c.sqlite3_stmt = null;
        if (c.sqlite3_prepare_v2(db.handle, sql.ptr, @intCast(sql.len + 1), &h, null) != c.SQLITE_OK)
            return error.SqliteError;
        return .{ .db = db, .handle = h.? };
    }

    fn finalize(st: *Stmt) void {
        _ = c.sqlite3_finalize(st.handle);
    }

    fn bindInt(st: *Stmt, idx: c_int, v: i64) Error!void {
        if (c.sqlite3_bind_int64(st.handle, idx, v) != c.SQLITE_OK) return error.SqliteError;
    }

    fn bindText(st: *Stmt, idx: c_int, v: []const u8) Error!void {
        if (c.sqlite3_bind_text(st.handle, idx, v.ptr, @intCast(v.len), repeto_sqlite_transient()) != c.SQLITE_OK)
            return error.SqliteError;
    }

    /// Satır varsa true, bittiyse false.
    fn step(st: *Stmt) Error!bool {
        return switch (c.sqlite3_step(st.handle)) {
            c.SQLITE_ROW => true,
            c.SQLITE_DONE => false,
            else => error.SqliteError,
        };
    }

    fn done(st: *Stmt) Error!void {
        if (try st.step()) return error.SqliteError;
    }

    fn int(st: *Stmt, col: c_int) i64 {
        return c.sqlite3_column_int64(st.handle, col);
    }

    fn text(st: *Stmt, gpa: std.mem.Allocator, col: c_int) ![]const u8 {
        const p = c.sqlite3_column_text(st.handle, col);
        const n: usize = @intCast(c.sqlite3_column_bytes(st.handle, col));
        if (p == null) return gpa.dupe(u8, "");
        return gpa.dupe(u8, p[0..n]);
    }

    fn memo(st: *Stmt, gpa: std.mem.Allocator) !Memo {
        return .{ .id = st.int(0), .record_date = st.int(1), .body = try st.text(gpa, 2) };
    }

    fn memoList(st: *Stmt, gpa: std.mem.Allocator) ![]Memo {
        var list: std.ArrayList(Memo) = .empty;
        errdefer {
            for (list.items) |m| freeMemo(gpa, m);
            list.deinit(gpa);
        }
        while (try st.step()) {
            const m = try st.memo(gpa);
            list.append(gpa, m) catch |err| {
                freeMemo(gpa, m);
                return err;
            };
        }
        return list.toOwnedSlice(gpa);
    }

    fn hint(st: *Stmt, gpa: std.mem.Allocator) !Hint {
        const prefix = try st.text(gpa, 1);
        errdefer gpa.free(prefix);
        const url_template = try st.text(gpa, 2);
        errdefer gpa.free(url_template);
        const exp = try st.text(gpa, 3);
        return .{ .id = st.int(0), .prefix = prefix, .url_template = url_template, .exp = exp };
    }
};


// ---------------------------------------------------------------------------
// Testler (zig build test)
// testing.allocator sızıntı yakalar: serbest bırakılmayan her bellek testi düşürür.

const testing = std.testing;

fn testDb() !Db {
    return Db.open(":memory:");
}

test "memo ekleme, boş metin, 250 karakter kısaltma" {
    const gpa = testing.allocator;
    var db = try testDb();
    defer db.close();

    try testing.expectError(error.Empty, db.memoInsert(""));

    var long: [600]u8 = undefined; // 300 karakter "ğ", 600 bayt
    for (0..300) |i| @memcpy(long[i * 2 ..][0..2], "ğ");
    try db.memoInsert(&long);
    const list = try db.memoPage(gpa, "", 1);
    defer freeMemos(gpa, list);
    try testing.expectEqual(1, list.len);
    try testing.expectEqual(250, try std.unicode.utf8CountCodepoints(list[0].body));
    try testing.expectEqual(localDayStart(now()), list[0].record_date);
}

test "memo sınırı 1000" {
    var db = try testDb();
    defer db.close();
    try db.exec("BEGIN");
    for (0..memo_max_count) |_| try db.memoInsertAt("x", 0);
    try db.exec("COMMIT");
    try testing.expectError(error.LimitReached, db.memoInsert("bir tane daha"));
}

test "memo arama, sayfalama, sıralama" {
    const gpa = testing.allocator;
    var db = try testDb();
    defer db.close();

    for (0..35) |i| {
        var buf: [32]u8 = undefined;
        try db.memoInsertAt(try std.fmt.bufPrint(&buf, "memo {d}", .{i}), @intCast(i * day));
    }
    try db.memoInsertAt("elma armut", 0);

    try testing.expectEqual(36, try db.memoCount(""));
    try testing.expectEqual(1, try db.memoCount("ARMUT")); // ASCII için büyük/küçük harf duyarsız
    try testing.expectEqual(36, try db.memoCount("%")); // % atılır, hepsi eşleşir

    const p1 = try db.memoPage(gpa, "", 1);
    defer freeMemos(gpa, p1);
    const p2 = try db.memoPage(gpa, "", 2);
    defer freeMemos(gpa, p2);
    try testing.expectEqual(30, p1.len);
    try testing.expectEqual(6, p2.len);
    try testing.expectEqualStrings("memo 34", p1[0].body); // en yeni önce
}

test "memo silme ve getirme" {
    const gpa = testing.allocator;
    var db = try testDb();
    defer db.close();

    try db.memoInsert("silinecek");
    const id = c.sqlite3_last_insert_rowid(db.handle);
    const m = (try db.memoGet(gpa, id)).?;
    defer freeMemo(gpa, m);
    try testing.expectEqualStrings("silinecek", m.body);
    try testing.expect(try db.memoDelete(id));
    try testing.expect(!try db.memoDelete(id));
    try testing.expect((try db.memoGet(gpa, id)) == null);
}

test "bugün listesi 1-3-7-14-30 gün" {
    const gpa = testing.allocator;
    var db = try testDb();
    defer db.close();

    const t = now();
    const today = localDayStart(t);
    const all_days = [_]i64{ 0, 1, 2, 3, 7, 10, 14, 30, 31 };
    for (all_days) |n| {
        var buf: [16]u8 = undefined;
        try db.memoInsertAt(try std.fmt.bufPrint(&buf, "{d}", .{n}), today - n * day);
    }
    const list = try db.memoToday(gpa, t);
    defer freeMemos(gpa, list);
    try testing.expectEqual(5, list.len);
    const expected = [_][]const u8{ "30", "14", "7", "3", "1" }; // eskiden yeniye
    for (expected, list) |e, m| try testing.expectEqualStrings(e, m.body);
}

test "31 günü geçen memolar silinir" {
    var db = try testDb();
    defer db.close();
    const t = now();
    try db.memoInsertAt("eski", t - 32 * day);
    try db.memoInsertAt("yeni", t - 30 * day);
    try db.memoDeleteExpired(t);
    try testing.expectEqual(1, try db.memoCount(""));
}

test "hint doğrulama" {
    try testing.expect(isValidPrefix("wiki"));
    try testing.expect(isValidPrefix("a_b-1"));
    try testing.expect(!isValidPrefix("1abc"));
    try testing.expect(!isValidPrefix("a b"));
    try testing.expect(!isValidPrefix(""));
    try testing.expect(isValidUrlTemplate("{raw}"));
    try testing.expect(isValidUrlTemplate("https://tr.wikipedia.org/wiki/{q}"));
    try testing.expect(!isValidUrlTemplate("ftp://x"));
}

test "hint ekleme, tekrar, güncelleme, silme" {
    const gpa = testing.allocator;
    var db = try testDb();
    defer db.close();

    try testing.expectError(error.Empty, db.hintInsert("", "{raw}", ""));
    try testing.expectError(error.InvalidPrefix, db.hintInsert("1x", "{raw}", ""));
    try testing.expectError(error.InvalidUrlTemplate, db.hintInsert("x", "ftp://", ""));

    try db.hintInsert("wiki", "https://tr.wikipedia.org/wiki/{q}", "Vikipedi");
    try db.hintInsert("ara", "https://duckduckgo.com/?q={q}", "");
    try testing.expectError(error.Duplicate, db.hintInsert("wiki", "{raw}", ""));

    const list = try db.hintList(gpa);
    defer freeHints(gpa, list);
    try testing.expectEqual(2, list.len);
    try testing.expectEqualStrings("ara", list[0].prefix); // prefix sırasıyla

    const id = list[1].id;
    try testing.expectError(error.NoChange, db.hintUpdate(id, "wiki", "https://tr.wikipedia.org/wiki/{q}", "Vikipedi"));
    try testing.expectError(error.Duplicate, db.hintUpdate(id, "ara", "{raw}", ""));
    try db.hintUpdate(id, "vp", "https://tr.wikipedia.org/wiki/{q}", "Vikipedi");
    const h = (try db.hintGet(gpa, id)).?;
    defer freeHint(gpa, h);
    try testing.expectEqualStrings("vp", h.prefix);
    try testing.expectError(error.NotFound, db.hintUpdate(999, "x", "{raw}", ""));

    try testing.expect(try db.hintDelete(id));
    try testing.expect(!try db.hintDelete(id));
}

test "hazır hint'ler yalnızca ilk açılışta eklenir" {
    const gpa = testing.allocator;
    var db = try testDb();
    defer db.close();
    try db.seedDefaults();
    const list = try db.hintList(gpa);
    defer freeHints(gpa, list);
    try testing.expectEqual(2, list.len);
    try testing.expectEqualStrings("define", list[0].prefix);
    try testing.expectEqualStrings("Look up a word's definition on Google.", list[0].exp);

    _ = try db.hintDelete(list[0].id);
    try db.seedDefaults(); // ikinci kez: eklenmemeli
    const list2 = try db.hintList(gpa);
    defer freeHints(gpa, list2);
    try testing.expectEqual(1, list2.len);
}

// --- Bellek hatası yolları ---------------------------------------------------
// checkAllAllocationFailures, fonksiyonu önce normal çalıştırır; sonra her
// bellek ayırmayı sırayla başarısız yapar. Hata yolunda sızıntı varsa test düşer.

fn readAllForAllocFailure(gpa: std.mem.Allocator, db: *Db) !void {
    const page = try db.memoPage(gpa, "", 1);
    defer freeMemos(gpa, page);
    const today = try db.memoToday(gpa, now());
    defer freeMemos(gpa, today);
    const hints = try db.hintList(gpa);
    defer freeHints(gpa, hints);
    if (try db.hintGet(gpa, hints[0].id)) |h| freeHint(gpa, h);
    if (try db.memoGet(gpa, page[0].id)) |m| freeMemo(gpa, m);
}

test "bellek ayırma hatalarında sızıntı yok" {
    var db = try testDb();
    defer db.close();
    const today = localDayStart(now());
    for (0..5) |i| try db.memoInsertAt("bugünün memosu", today - @as(i64, if (i % 2 == 0) 1 else 3) * day);
    try db.hintInsert("a", "{raw}", "x");
    try db.hintInsert("b", "https://b/{q}", "y");
    try db.hintInsert("c", "https://c/{q}", "z");
    try testing.checkAllAllocationFailures(testing.allocator, readAllForAllocFailure, .{&db});
}

// --- SQLite tarafı ------------------------------------------------------------

test "SQLite belleği kapanınca geri veriliyor" {
    const before = c.sqlite3_memory_used();
    {
        var db = try testDb();
        defer db.close(); // kapatılmamış sorgu varsa burada assert düşer
        for (0..200) |_| try db.memoInsert("x");
        _ = try db.memoCount("");
        const list = try db.memoPage(testing.allocator, "x", 1);
        freeMemos(testing.allocator, list);
    }
    const after = c.sqlite3_memory_used();
    try testing.expectEqual(before, after);
}
