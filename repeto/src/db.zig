//! Data layer: memo and hint operations on SQLite.
//! Single-user, so there is no userId column.

const std = @import("std");
const c = @import("c");

pub const Error = error{SqliteError};

pub const memo_max_runes = 250;
pub const page_len = 30;
const day: i64 = 86400;
const expire_seconds: i64 = 61 * day;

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

pub const MemoInsertError = error{Empty} || Error;
pub const HintError = error{ Empty, InvalidPrefix, InvalidUrlTemplate, Duplicate, NotFound, NoChange } || Error;

/// "Copy the text" marker for sqlite3_bind_text (SQLITE_TRANSIENT in C),
/// from src/sqlite_helpers.c.
extern fn repeto_sqlite_transient() c.sqlite3_destructor_type;

// ---------------------------------------------------------------------------
// Time

/// Current time (unix seconds).
pub fn now() i64 {
    return @intCast(c.time(null));
}

/// Start of the local day containing the given time (unix seconds).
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

/// Start of the local day `days` calendar days before the day containing t.
/// Counted on the calendar, not in 24-hour steps: a day with a daylight
/// saving change is 23 or 25 hours long.
pub fn localDayStartBefore(t: i64, days: i64) i64 {
    var tt: c.time_t = @intCast(t);
    var tm: c.struct_tm = undefined;
    _ = c.localtime_r(&tt, &tm);
    tm.tm_mday -= @intCast(days);
    tm.tm_hour = 0;
    tm.tm_min = 0;
    tm.tm_sec = 0;
    tm.tm_isdst = -1;
    return @intCast(c.mktime(&tm));
}

pub const Date = struct { day: u8, month: u8, year: i32 };

/// Local hour of the given time (0–23).
pub fn localHour(t: i64) i32 {
    var tt: c.time_t = @intCast(t);
    var tm: c.struct_tm = undefined;
    _ = c.localtime_r(&tt, &tm);
    return tm.tm_hour;
}

/// Local date of the given time.
pub fn localDate(t: i64) Date {
    var tt: c.time_t = @intCast(t);
    var tm: c.struct_tm = undefined;
    _ = c.localtime_r(&tt, &tm);
    return .{ .day = @intCast(tm.tm_mday), .month = @intCast(tm.tm_mon + 1), .year = tm.tm_year + 1900 };
}

// ---------------------------------------------------------------------------
// Validation

/// ^[a-zA-Z][a-zA-Z0-9_-]*$
pub fn isValidPrefix(s: []const u8) bool {
    if (s.len == 0 or !std.ascii.isAlphabetic(s[0])) return false;
    for (s[1..]) |ch| {
        if (!(std.ascii.isAlphanumeric(ch) or ch == '_' or ch == '-')) return false;
    }
    return true;
}

/// Must be "{raw}" or start with http:// or https://.
pub fn isValidUrlTemplate(s: []const u8) bool {
    return std.mem.eql(u8, s, "{raw}") or
        std.mem.startsWith(u8, s, "http://") or
        std.mem.startsWith(u8, s, "https://");
}

/// Truncates UTF-8 text to at most `max` characters (runes).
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

/// Strips % and ? characters from the search key.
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
// Database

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
        // The reminder opens the same file in a separate process: wait a bit if it is locked.
        try db.exec("PRAGMA busy_timeout = 3000");
        try db.initSchema();
        return db;
    }

    /// If an unfinalized statement remains, sqlite3_close returns
    /// SQLITE_BUSY; debug builds catch this as an error.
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
            \\    body TEXT NOT NULL,
            \\    remindedDay INTEGER NOT NULL DEFAULT 0
            \\)
        );
        // Old databases: the remindedDay column was added later.
        {
            var st = try Stmt.prepare(db, "select count(*) from pragma_table_info('memo') where name = 'remindedDay'");
            defer st.finalize();
            _ = try st.step();
            if (st.int(0) == 0) try db.exec("ALTER TABLE memo ADD COLUMN remindedDay INTEGER NOT NULL DEFAULT 0");
        }
        try db.exec(
            \\CREATE TABLE IF NOT EXISTS hint (
            \\    hintId INTEGER PRIMARY KEY,
            \\    prefix TEXT NOT NULL UNIQUE,
            \\    urlTemplate TEXT NOT NULL,
            \\    exp TEXT NOT NULL DEFAULT ''
            \\)
        );
    }

    /// Adds the default hints on first launch.
    /// Runs only if the database's user_version is 0 and sets it to 1; if the
    /// user deletes these hints they are not added again.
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

    /// Text longer than 250 characters is truncated.
    pub fn memoInsert(db: *Db, body: []const u8) MemoInsertError!void {
        return db.memoInsertAt(body, localDayStart(now()));
    }

    /// For tests: takes the record date as a parameter.
    pub fn memoInsertAt(db: *Db, body: []const u8, record_date: i64) MemoInsertError!void {
        if (body.len == 0) return error.Empty;

        var st = try Stmt.prepare(db, "insert into memo(recordDate, body) values(?, ?)");
        defer st.finalize();
        try st.bindInt(1, record_date);
        try st.bindText(2, truncateRunes(body, memo_max_runes));
        try st.done();
    }

    /// Returns false if the record does not exist.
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

    /// page_no starts at 1.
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

    /// Memos added 3, 9, 30 and 60 days ago.
    pub fn memoToday(db: *Db, gpa: std.mem.Allocator, t: i64) ![]Memo {
        var st = try Stmt.prepare(db,
            \\select memoId, recordDate, body from memo
            \\where recordDate in (?, ?, ?, ?)
            \\order by recordDate asc
        );
        defer st.finalize();
        const offsets = [_]i64{ 3, 9, 30, 60 };
        for (offsets, 1..) |n, i| try st.bindInt(@intCast(i), localDayStartBefore(t, n));
        return st.memoList(gpa);
    }

    /// Memo reviewed (tapped) in Today: no longer reminded today.
    pub fn memoMarkReviewed(db: *Db, id: i64, t: i64) Error!void {
        var st = try Stmt.prepare(db, "update memo set remindedDay = ? where memoId = ?");
        defer st.finalize();
        try st.bindInt(1, localDayStart(t));
        try st.bindInt(2, id);
        try st.done();
    }

    /// First memo due for review today that has not been reminded yet and not
    /// reviewed in Today. If found, it is marked as reminded today.
    pub fn memoNextReminder(db: *Db, gpa: std.mem.Allocator, t: i64) !?Memo {
        const today = localDayStart(t);
        try db.exec("BEGIN IMMEDIATE");
        errdefer db.exec("ROLLBACK") catch {};
        const m = blk: {
            var st = try Stmt.prepare(db,
                \\select memoId, recordDate, body from memo
                \\where recordDate in (?, ?, ?, ?) and remindedDay != ?
                \\order by recordDate asc, memoId asc
                \\limit 1
            );
            defer st.finalize();
            const offsets = [_]i64{ 3, 9, 30, 60 };
            for (offsets, 1..) |n, i| try st.bindInt(@intCast(i), localDayStartBefore(t, n));
            try st.bindInt(offsets.len + 1, today);
            if (!try st.step()) break :blk null;
            break :blk try st.memo(gpa);
        };
        if (m) |mm| {
            errdefer freeMemo(gpa, mm);
            try db.memoMarkReviewed(mm.id, t);
        }
        try db.exec("COMMIT");
        return m;
    }

    /// Deletes memos older than 61 days.
    pub fn memoDeleteExpired(db: *Db, t: i64) Error!void {
        var st = try Stmt.prepare(db, "delete from memo where recordDate < ?");
        defer st.finalize();
        try st.bindInt(1, t - expire_seconds);
        try st.done();
    }

    // --- hint --------------------------------------------------------------

    /// Ordered by prefix.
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

    /// Returns false if the record does not exist.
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

/// Thin wrapper around sqlite3_stmt.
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

    /// True if a row is available, false when done.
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
// Tests (zig build test)
// testing.allocator detects leaks: any memory not freed fails the test.

const testing = std.testing;

fn testDb() !Db {
    return Db.open(":memory:");
}

test "memo insert, empty text, 250-character truncation" {
    const gpa = testing.allocator;
    var db = try testDb();
    defer db.close();

    try testing.expectError(error.Empty, db.memoInsert(""));

    var long: [600]u8 = undefined; // 300 characters "é", 600 bytes
    for (0..300) |i| @memcpy(long[i * 2 ..][0..2], "é");
    try db.memoInsert(&long);
    const list = try db.memoPage(gpa, "", 1);
    defer freeMemos(gpa, list);
    try testing.expectEqual(1, list.len);
    try testing.expectEqual(250, try std.unicode.utf8CountCodepoints(list[0].body));
    try testing.expectEqual(localDayStart(now()), list[0].record_date);
}

test "memo search, paging, ordering" {
    const gpa = testing.allocator;
    var db = try testDb();
    defer db.close();

    for (0..35) |i| {
        var buf: [32]u8 = undefined;
        try db.memoInsertAt(try std.fmt.bufPrint(&buf, "memo {d}", .{i}), @intCast(i * day));
    }
    try db.memoInsertAt("apple pear", 0);

    try testing.expectEqual(36, try db.memoCount(""));
    try testing.expectEqual(1, try db.memoCount("PEAR")); // case-insensitive for ASCII
    try testing.expectEqual(36, try db.memoCount("%")); // % is stripped, everything matches

    const p1 = try db.memoPage(gpa, "", 1);
    defer freeMemos(gpa, p1);
    const p2 = try db.memoPage(gpa, "", 2);
    defer freeMemos(gpa, p2);
    try testing.expectEqual(30, p1.len);
    try testing.expectEqual(6, p2.len);
    try testing.expectEqualStrings("memo 34", p1[0].body); // newest first
}

test "memo delete and get" {
    const gpa = testing.allocator;
    var db = try testDb();
    defer db.close();

    try db.memoInsert("to delete");
    const id = c.sqlite3_last_insert_rowid(db.handle);
    const m = (try db.memoGet(gpa, id)).?;
    defer freeMemo(gpa, m);
    try testing.expectEqualStrings("to delete", m.body);
    try testing.expect(try db.memoDelete(id));
    try testing.expect(!try db.memoDelete(id));
    try testing.expect((try db.memoGet(gpa, id)) == null);
}

test "today list 3-9-30-60 days" {
    const gpa = testing.allocator;
    var db = try testDb();
    defer db.close();

    const t = now();
    const all_days = [_]i64{ 0, 1, 2, 3, 7, 9, 10, 14, 30, 31, 60, 61 };
    for (all_days) |n| {
        var buf: [16]u8 = undefined;
        try db.memoInsertAt(try std.fmt.bufPrint(&buf, "{d}", .{n}), localDayStartBefore(t, n));
    }
    const list = try db.memoToday(gpa, t);
    defer freeMemos(gpa, list);
    try testing.expectEqual(4, list.len);
    const expected = [_][]const u8{ "60", "30", "9", "3" }; // oldest to newest
    for (expected, list) |e, m| try testing.expectEqualStrings(e, m.body);
}

test "reminder: once a day, reviewed card is skipped" {
    const gpa = testing.allocator;
    var db = try testDb();
    defer db.close();
    const t = now();
    const today = localDayStart(t);
    try db.memoInsertAt("three", today - 3 * day);
    try db.memoInsertAt("nine", today - 9 * day);
    try db.memoInsertAt("one", today - 1 * day); // not a review day today

    // A card tapped in Today is not reminded.
    const list = try db.memoToday(gpa, t);
    defer freeMemos(gpa, list);
    try testing.expectEqualStrings("nine", list[0].body);
    try db.memoMarkReviewed(list[0].id, t);

    const m = (try db.memoNextReminder(gpa, t)).?;
    defer freeMemo(gpa, m);
    try testing.expectEqualStrings("three", m.body);
    try testing.expectEqual(null, try db.memoNextReminder(gpa, t));

    // Six days later "three" (day 9) is due again.
    const m2 = (try db.memoNextReminder(gpa, t + 6 * day)).?;
    defer freeMemo(gpa, m2);
    try testing.expectEqualStrings("three", m2.body);
}

test "remindedDay column is added to old database" {
    var db = try testDb();
    defer db.close();
    try db.exec("DROP TABLE memo");
    try db.exec("CREATE TABLE memo (memoId INTEGER PRIMARY KEY, recordDate INTEGER NOT NULL, body TEXT NOT NULL)");
    try db.exec("INSERT INTO memo(recordDate, body) VALUES (0, 'old')");
    try db.initSchema();
    try db.memoMarkReviewed(1, now());
}

/// Local midnight of the given date in the current time zone.
fn testMidnight(year: c_int, month: c_int, mday: c_int) i64 {
    var tm = std.mem.zeroes(c.struct_tm);
    tm.tm_year = year - 1900;
    tm.tm_mon = month - 1;
    tm.tm_mday = mday;
    tm.tm_isdst = -1;
    return @intCast(c.mktime(&tm));
}

test "review days across a daylight saving change" {
    const gpa = testing.allocator;
    var db = try testDb();
    defer db.close();
    const old_tz = c.getenv("TZ");
    const saved: ?[:0]u8 = if (old_tz) |p| try gpa.dupeSentinel(u8, std.mem.span(p), 0) else null;
    defer {
        if (saved) |s| {
            _ = c.setenv("TZ", s.ptr, 1);
            gpa.free(s);
        } else _ = c.unsetenv("TZ");
        c.tzset();
    }
    _ = c.setenv("TZ", "Europe/Berlin", 1);
    c.tzset();

    // Clocks went forward on 29.03.2026: that day had 23 hours.
    try db.memoInsertAt("spring", testMidnight(2026, 3, 27));
    // Clocks went back on 25.10.2026: that day had 25 hours.
    try db.memoInsertAt("autumn", testMidnight(2026, 10, 24));

    const noon_spring = testMidnight(2026, 3, 30) + 12 * 3600;
    const l1 = try db.memoToday(gpa, noon_spring);
    defer freeMemos(gpa, l1);
    try testing.expectEqual(1, l1.len);
    try testing.expectEqualStrings("spring", l1[0].body);

    const noon_autumn = testMidnight(2026, 10, 27) + 12 * 3600;
    const l2 = try db.memoToday(gpa, noon_autumn);
    defer freeMemos(gpa, l2);
    try testing.expectEqual(1, l2.len);
    try testing.expectEqualStrings("autumn", l2[0].body);
}

test "memos older than 61 days are deleted" {
    var db = try testDb();
    defer db.close();
    const t = now();
    try db.memoInsertAt("old", t - 62 * day);
    try db.memoInsertAt("new", t - 60 * day);
    try db.memoDeleteExpired(t);
    try testing.expectEqual(1, try db.memoCount(""));
}

test "hint validation" {
    try testing.expect(isValidPrefix("wiki"));
    try testing.expect(isValidPrefix("a_b-1"));
    try testing.expect(!isValidPrefix("1abc"));
    try testing.expect(!isValidPrefix("a b"));
    try testing.expect(!isValidPrefix(""));
    try testing.expect(isValidUrlTemplate("{raw}"));
    try testing.expect(isValidUrlTemplate("https://en.wikipedia.org/wiki/{q}"));
    try testing.expect(!isValidUrlTemplate("ftp://x"));
}

test "hint insert, duplicate, update, delete" {
    const gpa = testing.allocator;
    var db = try testDb();
    defer db.close();

    try testing.expectError(error.Empty, db.hintInsert("", "{raw}", ""));
    try testing.expectError(error.InvalidPrefix, db.hintInsert("1x", "{raw}", ""));
    try testing.expectError(error.InvalidUrlTemplate, db.hintInsert("x", "ftp://", ""));

    try db.hintInsert("wiki", "https://en.wikipedia.org/wiki/{q}", "Wikipedia");
    try db.hintInsert("search", "https://duckduckgo.com/?q={q}", "");
    try testing.expectError(error.Duplicate, db.hintInsert("wiki", "{raw}", ""));

    const list = try db.hintList(gpa);
    defer freeHints(gpa, list);
    try testing.expectEqual(2, list.len);
    try testing.expectEqualStrings("search", list[0].prefix); // ordered by prefix

    const id = list[1].id;
    try testing.expectError(error.NoChange, db.hintUpdate(id, "wiki", "https://en.wikipedia.org/wiki/{q}", "Wikipedia"));
    try testing.expectError(error.Duplicate, db.hintUpdate(id, "search", "{raw}", ""));
    try db.hintUpdate(id, "wp", "https://en.wikipedia.org/wiki/{q}", "Wikipedia");
    const h = (try db.hintGet(gpa, id)).?;
    defer freeHint(gpa, h);
    try testing.expectEqualStrings("wp", h.prefix);
    try testing.expectError(error.NotFound, db.hintUpdate(999, "x", "{raw}", ""));

    try testing.expect(try db.hintDelete(id));
    try testing.expect(!try db.hintDelete(id));
}

test "default hints are added only on first launch" {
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
    try db.seedDefaults(); // second time: must not add
    const list2 = try db.hintList(gpa);
    defer freeHints(gpa, list2);
    try testing.expectEqual(1, list2.len);
}

// --- Allocation failure paths -------------------------------------------------
// checkAllAllocationFailures first runs the function normally, then makes each
// allocation fail in turn. A leak on an error path fails the test.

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

test "no leaks on allocation failures" {
    var db = try testDb();
    defer db.close();
    const today = localDayStart(now());
    for (0..5) |i| try db.memoInsertAt("today's memo", localDayStartBefore(today, if (i % 2 == 0) 3 else 9));
    try db.hintInsert("a", "{raw}", "x");
    try db.hintInsert("b", "https://b/{q}", "y");
    try db.hintInsert("c", "https://c/{q}", "z");
    try testing.checkAllAllocationFailures(testing.allocator, readAllForAllocFailure, .{&db});
}

// --- SQLite side ---------------------------------------------------------------

test "SQLite memory is released on close" {
    const before = c.sqlite3_memory_used();
    {
        var db = try testDb();
        defer db.close(); // the assert fires here if a statement was left unfinalized
        for (0..200) |_| try db.memoInsert("x");
        _ = try db.memoCount("");
        const list = try db.memoPage(testing.allocator, "x", 1);
        freeMemos(testing.allocator, list);
    }
    const after = c.sqlite3_memory_used();
    try testing.expectEqual(before, after);
}
