//! Screens (LVGL).
//! Texts are in English. The look follows LVGL's "Widgets" demo:
//! Montserrat font, tab bar on top, white cards with shadows,
//! title + muted description, icons in the primary color.
//!
//! Each tab has its own arena: when a tab is redrawn, its LVGL objects
//! are deleted first, then the arena is reset. Data that objects hold as
//! user_data (link addresses etc.) lives in this arena.

const std = @import("std");
const lv = @import("lvgl");
const sdl = @import("sdl3");
const dbm = @import("db");
const text = @import("text");
const info = @import("info");

const Allocator = std.mem.Allocator;

// src/lv_helpers.c
extern fn repeto_font_set_fallback(font: ?*lv.lv_font_t, fallback: ?*const lv.lv_font_t) void;

// ---------------------------------------------------------------------------
// Appearance constants

const color_primary = 0x2196F3;
const color_danger = 0xF44336;
const color_text = 0x212121;
const color_link = 0x1565C0;
const color_find = 0xE65100;
const color_prefix = 0x9E9E9E;

const MsgKind = enum { success, warning, info };

fn msgColors(kind: MsgKind) struct { bg: u32, fg: u32, icon: [*:0]const u8 } {
    return switch (kind) {
        .success => .{ .bg = 0xE8F5E9, .fg = 0x1B5E20, .icon = lv.LV_SYMBOL_OK },
        .warning => .{ .bg = 0xFFF3E0, .fg = 0xBF360C, .icon = lv.LV_SYMBOL_WARNING },
        .info => .{ .bg = 0xE3F2FD, .fg = 0x0D47A1, .icon = lv.LV_SYMBOL_BELL },
    };
}

// Sizes are pixels at 1x; dp() converts them to the screen scale.
const pad = 12; // card and tab padding
const gap = 12; // gap between cards
const icon_btn = 40; // icon button size

/// Screen scale (1.0 = 1x). > 1 on high-DPI screens and phones.
var scale: f32 = 1.0;

/// Converts a 1x pixel value to the screen scale.
fn dp(v: i32) i32 {
    if (v == 0) return 0;
    return @max(1, @as(i32, @intFromFloat(@round(@as(f32, @floatFromInt(v)) * scale))));
}

var font_normal: ?*lv.lv_font_t = null;
var font_small: ?*lv.lv_font_t = null;
var font_bold: ?*lv.lv_font_t = null;
var font_title: ?*lv.lv_font_t = null;
/// Icon (Font Awesome) fallback for each text font
var icon_fonts: [4]?*lv.lv_font_t = @splat(null);

// ---------------------------------------------------------------------------
// State

var gpa: Allocator = undefined;
var db: *dbm.Db = undefined;

const Tab = enum(u32) { today = 0, memo = 1, hint = 2, info = 3 };
const tab_count = 4;
pub const TabId = Tab;

var tabview: ?*lv.lv_obj_t = null;
var tabs: [tab_count]?*lv.lv_obj_t = @splat(null);
var arenas: [tab_count]std.heap.ArenaAllocator = undefined;
/// Message box of each tab (null if none)
var msg_boxes: [tab_count]?*lv.lv_obj_t = @splat(null);
var msg_labels: [tab_count]?*lv.lv_obj_t = @splat(null);
var msg_timers: [tab_count]?*lv.lv_timer_t = @splat(null);
/// Each tab's "back to top" button (shown once the page is scrolled down)
var top_btns: [tab_count]?*lv.lv_obj_t = @splat(null);
/// Event messages disappear after this time; messages describing the page state stay (showStickyMsg).
pub var msg_timeout_ms: u32 = 10_000;

/// Tabs visited before the current one, oldest first: the back button returns
/// to them in reverse order. When full, the oldest is dropped.
var tab_history: [32]Tab = undefined;
var tab_history_len: usize = 0;
/// The tab last shown; set on every tab change.
var shown_tab: Tab = .memo;

/// Whether "prefix: " parts are shown (hidden by default)
var hints_visible = false;

// Memo tab
const MemoMode = enum { list, insert };
var memo_mode: MemoMode = .list;
var search_key_buf: [256]u8 = undefined;
var search_key: []const u8 = "";
var page_no: i64 = 1;
var pending_delete_memo: i64 = 0;

// Hint tab
const HintMode = enum { list, form };
var hint_mode: HintMode = .list;
var hint_edit_id: i64 = 0; // 0: new record
var pending_delete_hint: i64 = 0;

// Message to show when the tab is redrawn
const PendingMsg = struct { kind: MsgKind, text: []const u8 };
var pending_msg: [tab_count]?PendingMsg = @splat(null);

// Objects the tests interact with (for test mode)
pub const Refs = struct {
    today_first_card: ?*lv.lv_obj_t = null,
    memo_new_btn: ?*lv.lv_obj_t = null,
    memo_paste_btn: ?*lv.lv_obj_t = null,
    memo_search_ta: ?*lv.lv_obj_t = null,
    memo_search_btn: ?*lv.lv_obj_t = null,
    memo_next_btn: ?*lv.lv_obj_t = null,
    memo_first_delete_btn: ?*lv.lv_obj_t = null,
    memo_first_body: ?*lv.lv_obj_t = null,
    insert_ta: ?*lv.lv_obj_t = null,
    insert_asis_btn: ?*lv.lv_obj_t = null,
    insert_first_prefix_btn: ?*lv.lv_obj_t = null,
    insert_back_btn: ?*lv.lv_obj_t = null,
    hint_new_btn: ?*lv.lv_obj_t = null,
    hint_first_edit_btn: ?*lv.lv_obj_t = null,
    hint_first_delete_btn: ?*lv.lv_obj_t = null,
    hint_prefix_ta: ?*lv.lv_obj_t = null,
    hint_url_ta: ?*lv.lv_obj_t = null,
    hint_exp_ta: ?*lv.lv_obj_t = null,
    hint_submit_btn: ?*lv.lv_obj_t = null,
    confirm_yes_btn: ?*lv.lv_obj_t = null,
    hints_toggle_btn: ?*lv.lv_obj_t = null,
    edit_select_all_btn: ?*lv.lv_obj_t = null,
    edit_cut_btn: ?*lv.lv_obj_t = null,
    edit_copy_btn: ?*lv.lv_obj_t = null,
    edit_paste_btn: ?*lv.lv_obj_t = null,
};
pub var refs: Refs = .{};

/// Last link requested to open (checked by tests)
pub var last_opened_url_buf: [512]u8 = undefined;
pub var last_opened_url: []const u8 = "";

// ---------------------------------------------------------------------------
// Setup

const font_regular_data = @embedFile("font_regular");
const font_semibold_data = @embedFile("font_semibold");
const font_icons_data = @embedFile("font_icons");

/// Creates a TTF font for the scale; attaches the Font Awesome fallback for icons.
fn makeFont(data: []const u8, size: i32, icon_slot: usize) ?*lv.lv_font_t {
    const px = dp(size);
    const f = lv.lv_tiny_ttf_create_data(data.ptr, data.len, px);
    const icons = lv.lv_tiny_ttf_create_data(font_icons_data.ptr, font_icons_data.len, px);
    icon_fonts[icon_slot] = icons;
    repeto_font_set_fallback(f, icons);
    return f;
}

fn destroyFonts() void {
    for ([_]*?*lv.lv_font_t{ &font_normal, &font_small, &font_bold, &font_title }) |f| {
        if (f.*) |ff| lv.lv_tiny_ttf_destroy(ff);
        f.* = null;
    }
    for (&icon_fonts) |*f| {
        if (f.*) |ff| lv.lv_tiny_ttf_destroy(ff);
        f.* = null;
    }
}

pub fn init(allocator: Allocator, database: *dbm.Db, ui_scale: f32) !void {
    gpa = allocator;
    db = database;
    for (&arenas) |*a| a.* = std.heap.ArenaAllocator.init(gpa);
    try build(ui_scale, .memo);
}

/// When the screen scale changes (window moved to a monitor with a different DPI etc.)
/// rebuilds the UI at the new scale; the active tab and state are kept.
pub fn setScale(ui_scale: f32) !void {
    if (@abs(ui_scale - scale) < 0.01) return;
    const active = activeTab();
    lv.lv_obj_delete(tabview);
    lv.lv_obj_clean(lv.lv_layer_top()); // open confirm dialog, if any
    refs = .{};
    destroyFonts();
    try build(ui_scale, active);
}

fn build(ui_scale: f32, active: Tab) !void {
    scale = ui_scale;
    font_normal = makeFont(font_regular_data, 16, 0);
    font_small = makeFont(font_regular_data, 13, 1);
    font_bold = makeFont(font_semibold_data, 16, 2);
    font_title = makeFont(font_semibold_data, 22, 3);
    if (font_normal == null or font_small == null or font_bold == null or font_title == null)
        return error.FontLoadFailed;

    // The font is given to the theme, so all widgets (tabs, text areas,
    // confirm dialogs) use the same font.
    const disp = lv.lv_display_get_default();
    const theme = lv.lv_theme_default_init(disp, lv.lv_color_hex(color_primary), lv.lv_color_hex(color_danger), false, font_normal);
    lv.lv_display_set_theme(disp, theme);

    const scr = lv.lv_screen_active();
    lv.lv_obj_set_style_text_font(scr, font_normal, 0);
    lv.lv_obj_set_style_text_font(lv.lv_layer_top(), font_normal, 0); // confirm dialogs open here

    tabview = lv.lv_tabview_create(scr);
    lv.lv_obj_set_size(tabview, lv.lv_pct(100), lv.lv_pct(100));
    lv.lv_tabview_set_tab_bar_size(tabview, dp(48));
    lv.lv_obj_set_style_text_font(lv.lv_tabview_get_tab_bar(tabview), font_bold, 0);
    // Swiping between tabs is off (so it doesn't clash with list scrolling)
    lv.lv_obj_set_scrollable(lv.lv_tabview_get_content(tabview), false);

    tabs[0] = lv.lv_tabview_add_tab(tabview, "Today");
    tabs[1] = lv.lv_tabview_add_tab(tabview, "Memo");
    tabs[2] = lv.lv_tabview_add_tab(tabview, "Hints");
    tabs[3] = lv.lv_tabview_add_tab(tabview, "Info");
    for (tabs) |t| {
        lv.lv_obj_set_flex_flow(t, lv.LV_FLEX_FLOW_COLUMN);
        lv.lv_obj_set_style_pad_all(t, dp(pad), 0);
        lv.lv_obj_set_style_pad_row(t, dp(gap), 0);
        _ = lv.lv_obj_add_event_cb(t, onTabScroll, lv.LV_EVENT_SCROLL, null);
    }
    _ = lv.lv_obj_add_event_cb(tabview, onTabChanged, lv.LV_EVENT_VALUE_CHANGED, null);

    lv.lv_tabview_set_active(tabview, @intFromEnum(active), false);
    shown_tab = active;
    renderTab(active);
}

pub fn deinit() void {
    for (&arenas) |*a| a.deinit();
    destroyFonts();
}

fn activeTab() Tab {
    return @enumFromInt(lv.lv_tabview_get_tab_active(tabview));
}

pub fn tabButton(tab: Tab) ?*lv.lv_obj_t {
    return lv.lv_tabview_get_tab_button(tabview, @intCast(@intFromEnum(tab)));
}

fn renderTab(tab: Tab) void {
    switch (tab) {
        .today => renderToday(),
        .memo => renderMemo(),
        .hint => renderHint(),
        .info => renderInfo(),
    }
}

fn onTabChanged(_: ?*lv.lv_event_t) callconv(.c) void {
    const tab = activeTab();
    if (tab != shown_tab) {
        if (tab_history_len == tab_history.len) {
            std.mem.copyForwards(Tab, tab_history[0 .. tab_history.len - 1], tab_history[1..]);
            tab_history_len -= 1;
        }
        tab_history[tab_history_len] = shown_tab;
        tab_history_len += 1;
        shown_tab = tab;
    }
    renderTab(tab);
}

/// Test mode: the active tab
pub fn currentTab() Tab {
    return activeTab();
}

// ---------------------------------------------------------------------------
// Basic components

/// Clears the tab, resets its arena and returns the arena allocator.
fn beginTab(tab: Tab) Allocator {
    const i = @intFromEnum(tab);
    lv.lv_obj_clean(tabs[i]);
    msg_boxes[i] = null;
    msg_labels[i] = null;
    stopMsgTimer(i);
    _ = arenas[i].reset(.retain_capacity);
    // Reset the tab's test references
    switch (tab) {
        .today => refs.today_first_card = null,
        .memo => {
            refs.memo_new_btn = null;
            refs.memo_paste_btn = null;
            refs.memo_search_ta = null;
            refs.memo_search_btn = null;
            refs.memo_next_btn = null;
            refs.memo_first_delete_btn = null;
            refs.memo_first_body = null;
            refs.insert_ta = null;
            refs.insert_asis_btn = null;
            refs.insert_first_prefix_btn = null;
            refs.insert_back_btn = null;
        },
        .hint => {
            refs.hint_new_btn = null;
            refs.hint_first_edit_btn = null;
            refs.hint_first_delete_btn = null;
            refs.hint_prefix_ta = null;
            refs.hint_url_ta = null;
            refs.hint_exp_ta = null;
            refs.hint_submit_btn = null;
        },
        .info => {},
    }
    lv.lv_obj_scroll_to_y(tabs[i], 0, false);
    top_btns[i] = makeTopButton(tabs[i]);
    return arenas[i].allocator();
}

// ---------------------------------------------------------------------------
// Back to top

/// Round up-arrow button floating at the bottom right of the page; hidden
/// until the page is scrolled down.
fn makeTopButton(page: ?*lv.lv_obj_t) ?*lv.lv_obj_t {
    const b = lv.lv_button_create(page);
    lv.lv_obj_add_flag(b, lv.LV_OBJ_FLAG_FLOATING);
    lv.lv_obj_set_size(b, dp(44), dp(44));
    lv.lv_obj_set_style_radius(b, lv.LV_RADIUS_CIRCLE, 0);
    lv.lv_obj_set_style_bg_color(b, lv.lv_color_hex(color_primary), 0);
    lv.lv_obj_set_style_shadow_width(b, dp(12), 0);
    lv.lv_obj_set_style_shadow_opa(b, lv.LV_OPA_30, 0);
    const icon = lv.lv_label_create(b);
    lv.lv_label_set_text(icon, lv.LV_SYMBOL_UP);
    lv.lv_obj_set_style_text_color(icon, lv.lv_color_hex(0xFFFFFF), 0);
    lv.lv_obj_center(icon);
    _ = lv.lv_obj_add_event_cb(b, onTopClicked, lv.LV_EVENT_CLICKED, null);
    // Not in the focus group: a focused object is scrolled into view, which
    // would fight the scroll to the top.
    lv.lv_group_remove_obj(b);
    lv.lv_obj_set_hidden(b, true);
    return b;
}

/// Bottom right, above the status bar when it shows.
fn placeTopButton(i: usize) void {
    const b = top_btns[i] orelse return;
    var y: i32 = 0;
    if (msg_boxes[i]) |bar| {
        if (!lv.lv_obj_is_hidden(bar)) y = -(lv.lv_obj_get_style_height(bar, 0) + dp(8));
    }
    lv.lv_obj_align(b, lv.LV_ALIGN_BOTTOM_RIGHT, 0, y);
}

fn onTabScroll(e: ?*lv.lv_event_t) callconv(.c) void {
    const page = lv.lv_event_get_target_obj(e);
    for (tabs, 0..) |t, i| {
        if (t != page) continue;
        const b = top_btns[i] orelse return;
        // Shown once the page has scrolled by about a screen's third.
        const away = lv.lv_obj_get_scroll_y(page) > @divTrunc(lv.lv_obj_get_height(page), 3);
        if (away == lv.lv_obj_is_hidden(b)) {
            lv.lv_obj_set_hidden(b, !away);
            if (away) placeTopButton(i);
        }
        return;
    }
}

fn onTopClicked(_: ?*lv.lv_event_t) callconv(.c) void {
    lv.lv_obj_scroll_to_y(tabs[@intFromEnum(activeTab())], 0, true);
}

/// Test: the tab's back-to-top button, when it shows.
pub fn topButton(tab: Tab) ?*lv.lv_obj_t {
    const b = top_btns[@intFromEnum(tab)] orelse return null;
    return if (lv.lv_obj_is_hidden(b)) null else b;
}

fn tabObj(tab: Tab) ?*lv.lv_obj_t {
    return tabs[@intFromEnum(tab)];
}

fn zfmt(a: Allocator, comptime fmt: []const u8, args: anytype) [*:0]const u8 {
    return (a.printSentinel(fmt, args, 0) catch return "").ptr;
}

/// Borderless, transparent container (for layout)
fn box(parent: ?*lv.lv_obj_t, flow: lv.lv_flex_flow_t) ?*lv.lv_obj_t {
    const b = lv.lv_obj_create(parent);
    lv.lv_obj_remove_style_all(b);
    lv.lv_obj_set_size(b, lv.lv_pct(100), lv.LV_SIZE_CONTENT);
    lv.lv_obj_set_flex_flow(b, flow);
    lv.lv_obj_set_flex_align(b, lv.LV_FLEX_ALIGN_START, lv.LV_FLEX_ALIGN_CENTER, lv.LV_FLEX_ALIGN_CENTER);
    lv.lv_obj_set_style_pad_column(b, dp(8), 0);
    lv.lv_obj_set_style_pad_row(b, dp(6), 0);
    return b;
}

/// White card with shadow (vertical)
fn card(parent: ?*lv.lv_obj_t) ?*lv.lv_obj_t {
    const c = lv.lv_obj_create(parent);
    lv.lv_obj_set_size(c, lv.lv_pct(100), lv.LV_SIZE_CONTENT);
    lv.lv_obj_set_flex_flow(c, lv.LV_FLEX_FLOW_COLUMN);
    lv.lv_obj_set_style_pad_all(c, dp(pad + 2), 0);
    lv.lv_obj_set_style_pad_row(c, dp(8), 0);
    lv.lv_obj_set_style_radius(c, dp(12), 0);
    lv.lv_obj_set_style_border_width(c, 0, 0);
    lv.lv_obj_set_style_shadow_width(c, dp(16), 0);
    lv.lv_obj_set_style_shadow_offset_y(c, dp(3), 0);
    lv.lv_obj_set_style_shadow_opa(c, lv.LV_OPA_10, 0);
    lv.lv_obj_set_scrollable(c, false);
    return c;
}

fn label(parent: ?*lv.lv_obj_t, s: [*:0]const u8) ?*lv.lv_obj_t {
    const l = lv.lv_label_create(parent);
    lv.lv_label_set_text(l, s);
    lv.lv_label_set_long_mode(l, lv.LV_LABEL_LONG_MODE_WRAP);
    lv.lv_obj_set_width(l, lv.lv_pct(100));
    return l;
}

fn title(parent: ?*lv.lv_obj_t, s: [*:0]const u8) ?*lv.lv_obj_t {
    const l = label(parent, s);
    lv.lv_obj_set_style_text_font(l, font_title, 0);
    lv.lv_obj_set_style_text_color(l, lv.lv_color_hex(color_text), 0);
    return l;
}

fn bold(parent: ?*lv.lv_obj_t, s: [*:0]const u8) ?*lv.lv_obj_t {
    const l = label(parent, s);
    lv.lv_obj_set_style_text_font(l, font_bold, 0);
    return l;
}

/// Muted, small text (like style_text_muted in the Widgets demo)
fn muted(parent: ?*lv.lv_obj_t, s: [*:0]const u8) ?*lv.lv_obj_t {
    const l = label(parent, s);
    lv.lv_obj_set_style_text_font(l, font_small, 0);
    lv.lv_obj_set_style_text_opa(l, lv.LV_OPA_60, 0);
    return l;
}

/// Primary (filled, blue) button; uses the theme style.
fn button(parent: ?*lv.lv_obj_t, s: [*:0]const u8, cb: lv.lv_event_cb_t, user_data: ?*anyopaque) ?*lv.lv_obj_t {
    const b = lv.lv_button_create(parent);
    const l = lv.lv_label_create(b);
    lv.lv_label_set_text(l, s);
    lv.lv_obj_center(l);
    lv.lv_obj_set_style_radius(b, dp(10), 0);
    _ = lv.lv_obj_add_event_cb(b, cb, lv.LV_EVENT_CLICKED, user_data);
    return b;
}

/// Outlined (secondary) button. danger: red.
fn outlineButton(parent: ?*lv.lv_obj_t, s: [*:0]const u8, cb: lv.lv_event_cb_t, user_data: ?*anyopaque, danger: bool) ?*lv.lv_obj_t {
    const b = button(parent, s, cb, user_data);
    const color = lv.lv_color_hex(if (danger) color_danger else color_primary);
    lv.lv_obj_set_style_bg_color(b, lv.lv_color_hex(0xFFFFFF), 0);
    lv.lv_obj_set_style_border_color(b, color, 0);
    lv.lv_obj_set_style_border_width(b, dp(2), 0);
    lv.lv_obj_set_style_text_color(b, color, 0);
    lv.lv_obj_set_style_shadow_width(b, 0, 0);
    return b;
}

/// Square icon button (LV_SYMBOL_* only)
fn iconButton(parent: ?*lv.lv_obj_t, symbol: [*:0]const u8, cb: lv.lv_event_cb_t, user_data: ?*anyopaque, danger: bool) ?*lv.lv_obj_t {
    const b = outlineButton(parent, symbol, cb, user_data, danger);
    lv.lv_obj_set_size(b, dp(icon_btn), dp(icon_btn));
    lv.lv_obj_set_style_pad_all(b, 0, 0);
    return b;
}

fn textarea(parent: ?*lv.lv_obj_t, one_line: bool, max_len: u32, initial: []const u8, a: Allocator) ?*lv.lv_obj_t {
    const ta = lv.lv_textarea_create(parent);
    lv.lv_obj_set_width(ta, lv.lv_pct(100));
    lv.lv_textarea_set_one_line(ta, one_line);
    lv.lv_textarea_set_max_length(ta, max_len);
    lv.lv_obj_set_style_radius(ta, dp(10), 0);
    lv.lv_textarea_set_text(ta, (a.dupeSentinel(u8, initial, 0) catch return ta).ptr);
    // Drag to select; Copy/Paste menu on long press / when selection ends
    lv.lv_textarea_set_text_selection(ta, true);
    _ = lv.lv_obj_add_event_cb(ta, onTaPointer, lv.LV_EVENT_ALL, null);
    _ = lv.lv_obj_add_event_cb(ta, onTaKey, lv.LV_EVENT_KEY | lv.LV_EVENT_PREPROCESS, null);
    return ta;
}

// ---------------------------------------------------------------------------
// Text area: selection and Select all / Copy / Cut / Paste menu

const no_sel: u32 = 0xFFFF; // LV_LABEL_TEXT_SELECTION_OFF

/// The text area the menu belongs to, and the menu itself (on layer_top)
var edit_ta: ?*lv.lv_obj_t = null;
var edit_menu: ?*lv.lv_obj_t = null;
var long_pressed = false;

const EditAction = enum(usize) { select_all = 1, copy, cut, paste };

const Sel = struct { start: u32, end: u32 };

/// Selected character range [start, end); null if no selection.
fn selection(ta: ?*lv.lv_obj_t) ?Sel {
    const lbl = lv.lv_textarea_get_label(ta);
    const s = lv.lv_label_get_text_selection_start(lbl);
    const e = lv.lv_label_get_text_selection_end(lbl);
    if (s == no_sel or e == no_sel or s == e) return null;
    return .{ .start = @min(s, e), .end = @max(s, e) };
}

/// Converts a character index to a UTF-8 byte offset.
fn byteOffset(s: []const u8, char_idx: u32) usize {
    var n: u32 = 0;
    for (s, 0..) |b, i| {
        if (b & 0xC0 != 0x80) {
            if (n == char_idx) return i;
            n += 1;
        }
    }
    return s.len;
}

fn charCount(s: []const u8) u32 {
    var n: u32 = 0;
    for (s) |b| {
        if (b & 0xC0 != 0x80) n += 1;
    }
    return n;
}

fn selectedText(ta: ?*lv.lv_obj_t, sel: Sel) []const u8 {
    const t = taText(ta);
    return t[byteOffset(t, sel.start)..byteOffset(t, sel.end)];
}

/// Deletes the selected text and puts the cursor at the selection start.
fn deleteSelection(ta: ?*lv.lv_obj_t, sel: Sel) void {
    const t = taText(ta);
    const b0 = byteOffset(t, sel.start);
    const b1 = byteOffset(t, sel.end);
    const joined = std.mem.concatWithSentinel(gpa, u8, &.{ t[0..b0], t[b1..] }, 0) catch return;
    defer gpa.free(joined);
    lv.lv_textarea_clear_selection(ta);
    lv.lv_textarea_set_text(ta, joined.ptr);
    lv.lv_textarea_set_cursor_pos(ta, @intCast(sel.start));
}

fn copyToClipboard(s: []const u8) void {
    const z = gpa.dupeSentinel(u8, s, 0) catch return;
    defer gpa.free(z);
    _ = sdl.SDL_SetClipboardText(z.ptr);
}

fn paste(ta: ?*lv.lv_obj_t) void {
    const clip = sdl.SDL_GetClipboardText() orelse return;
    defer sdl.SDL_free(clip);
    const s = std.mem.span(clip);
    if (s.len == 0) return;
    if (selection(ta)) |sel| deleteSelection(ta, sel);
    if (lv.lv_textarea_get_one_line(ta)) {
        // no line breaks in a one-line text area
        for (s) |*ch| {
            if (ch.* == '\n' or ch.* == '\r' or ch.* == '\t') ch.* = ' ';
        }
    }
    lv.lv_textarea_add_text(ta, clip);
}

/// With a selection, a typed character replaces it; delete keys remove it.
fn onTaKey(e: ?*lv.lv_event_t) callconv(.c) void {
    const ta = lv.lv_event_get_target_obj(e);
    if (edit_ta == ta) closeEditMenu(false); // typing closes the menu
    const sel = selection(ta) orelse return;
    const key = lv.lv_event_get_key(e);
    switch (key) {
        lv.LV_KEY_BACKSPACE, lv.LV_KEY_DEL => {
            deleteSelection(ta, sel);
            lv.lv_event_stop_processing(e);
        },
        lv.LV_KEY_ENTER => deleteSelection(ta, sel),
        else => if (key >= 0x20) deleteSelection(ta, sel) else lv.lv_textarea_clear_selection(ta),
    }
}

fn onTaPointer(e: ?*lv.lv_event_t) callconv(.c) void {
    const ta = lv.lv_event_get_target_obj(e);
    switch (lv.lv_event_get_code(e)) {
        lv.LV_EVENT_PRESSED => long_pressed = false,
        lv.LV_EVENT_LONG_PRESSED => long_pressed = true,
        lv.LV_EVENT_RELEASED => {
            if (long_pressed or selection(ta) != null) openEditMenu(ta);
            long_pressed = false;
        },
        lv.LV_EVENT_DELETE => if (edit_ta == ta) closeEditMenu(false),
        else => {},
    }
}

fn closeEditMenu(clear_sel: bool) void {
    if (clear_sel) {
        if (edit_ta) |ta| lv.lv_textarea_clear_selection(ta);
    }
    edit_ta = null;
    if (edit_menu) |m| {
        edit_menu = null;
        refs.edit_select_all_btn = null;
        refs.edit_cut_btn = null;
        refs.edit_copy_btn = null;
        refs.edit_paste_btn = null;
        lv.lv_obj_add_flag(m, lv.LV_OBJ_FLAG_HIDDEN); // stop taking touches right away
        lv.lv_obj_delete_async(m); // also called from its own button's event
    }
}

fn onEditMenuDeleted(e: ?*lv.lv_event_t) callconv(.c) void {
    // if layer_top is cleaned elsewhere (back key, scale change)
    if (lv.lv_event_get_target_obj(e) != edit_menu) return; // delayed deletion of an old menu
    edit_menu = null;
    edit_ta = null;
    refs.edit_select_all_btn = null;
    refs.edit_cut_btn = null;
    refs.edit_copy_btn = null;
    refs.edit_paste_btn = null;
}

fn onEditBackdrop(_: ?*lv.lv_event_t) callconv(.c) void {
    closeEditMenu(true);
}

fn onEditItem(e: ?*lv.lv_event_t) callconv(.c) void {
    const ta = edit_ta orelse return;
    const action: EditAction = @enumFromInt(@intFromPtr(lv.lv_event_get_user_data(e)));
    switch (action) {
        .select_all => {
            const lbl = lv.lv_textarea_get_label(ta);
            lv.lv_label_set_text_selection_start(lbl, 0);
            lv.lv_label_set_text_selection_end(lbl, charCount(taText(ta)));
            openEditMenu(ta); // show Copy / Cut
            return;
        },
        .copy => if (selection(ta)) |sel| copyToClipboard(selectedText(ta, sel)),
        .cut => if (selection(ta)) |sel| {
            copyToClipboard(selectedText(ta, sel));
            deleteSelection(ta, sel);
        },
        .paste => paste(ta),
    }
    closeEditMenu(true);
}

/// Opens a dark menu above the text area (below it if there's no room).
fn openEditMenu(ta: ?*lv.lv_obj_t) void {
    closeEditMenu(false);
    const has_sel = selection(ta) != null;
    const has_text = taText(ta).len > 0;
    const has_clip = sdl.SDL_HasClipboardText();
    if (!has_sel and !has_text and !has_clip) return;

    // Transparent full-screen layer: tapping outside closes the menu
    const backdrop = lv.lv_obj_create(lv.lv_layer_top());
    lv.lv_obj_remove_style_all(backdrop);
    lv.lv_obj_set_size(backdrop, lv.lv_pct(100), lv.lv_pct(100));
    _ = lv.lv_obj_add_event_cb(backdrop, onEditBackdrop, lv.LV_EVENT_PRESSED, null);
    _ = lv.lv_obj_add_event_cb(backdrop, onEditMenuDeleted, lv.LV_EVENT_DELETE, null);

    const bar = lv.lv_obj_create(backdrop);
    lv.lv_obj_remove_style_all(bar);
    lv.lv_obj_set_size(bar, lv.LV_SIZE_CONTENT, lv.LV_SIZE_CONTENT);
    lv.lv_obj_set_style_bg_color(bar, lv.lv_color_hex(0x303030), 0);
    lv.lv_obj_set_style_bg_opa(bar, lv.LV_OPA_COVER, 0);
    lv.lv_obj_set_style_radius(bar, dp(8), 0);
    lv.lv_obj_set_style_shadow_width(bar, dp(12), 0);
    lv.lv_obj_set_style_shadow_opa(bar, lv.LV_OPA_30, 0);
    lv.lv_obj_set_style_pad_hor(bar, dp(4), 0);
    lv.lv_obj_set_flex_flow(bar, lv.LV_FLEX_FLOW_ROW);
    lv.lv_obj_remove_flag(bar, lv.LV_OBJ_FLAG_SCROLLABLE);

    const Item = struct { name: [*:0]const u8, action: EditAction, show: bool };
    const items = [_]Item{
        .{ .name = "Select all", .action = .select_all, .show = has_text and !has_sel },
        .{ .name = "Cut", .action = .cut, .show = has_sel },
        .{ .name = "Copy", .action = .copy, .show = has_sel },
        .{ .name = "Paste", .action = .paste, .show = has_clip },
    };
    for (items) |it| {
        if (!it.show) continue;
        const l = lv.lv_label_create(bar);
        lv.lv_label_set_text(l, it.name);
        lv.lv_obj_set_style_text_color(l, lv.lv_color_hex(0xFFFFFF), 0);
        lv.lv_obj_set_style_text_font(l, font_bold, 0);
        lv.lv_obj_set_style_pad_hor(l, dp(12), 0);
        lv.lv_obj_set_style_pad_ver(l, dp(12), 0);
        lv.lv_obj_add_flag(l, lv.LV_OBJ_FLAG_CLICKABLE);
        lv.lv_obj_set_style_bg_color(l, lv.lv_color_hex(0x505050), lv.LV_STATE_PRESSED);
        lv.lv_obj_set_style_bg_opa(l, lv.LV_OPA_COVER, lv.LV_STATE_PRESSED);
        _ = lv.lv_obj_add_event_cb(l, onEditItem, lv.LV_EVENT_CLICKED, @ptrFromInt(@intFromEnum(it.action)));
        if (it.action == .paste) refs.edit_paste_btn = l;
        if (it.action == .copy) refs.edit_copy_btn = l;
        if (it.action == .select_all) refs.edit_select_all_btn = l;
        if (it.action == .cut) refs.edit_cut_btn = l;
    }

    // Position: above the box, below if it doesn't fit; clamp horizontally to the screen
    lv.lv_obj_update_layout(bar);
    var area: lv.lv_area_t = undefined;
    lv.lv_obj_get_coords(ta, &area);
    const w = lv.lv_obj_get_width(bar);
    const h = lv.lv_obj_get_height(bar);
    const scr_w = lv.lv_display_get_horizontal_resolution(null);
    const top_inset = lv.lv_obj_get_style_pad_top(lv.lv_screen_active(), 0);
    var y = area.y1 - h - dp(6);
    if (y < top_inset) y = area.y2 + dp(6);
    const x = std.math.clamp(area.x1, dp(4), @max(dp(4), scr_w - w - dp(4)));
    lv.lv_obj_set_pos(bar, x, y);

    edit_ta = ta;
    edit_menu = backdrop;
}

fn taText(ta: ?*lv.lv_obj_t) []const u8 {
    return std.mem.span(lv.lv_textarea_get_text(ta));
}

/// Form field: bold label, text area, optional description
fn field(parent: ?*lv.lv_obj_t, a: Allocator, name: [*:0]const u8, max_len: u32, initial: []const u8, help: ?[*:0]const u8) ?*lv.lv_obj_t {
    _ = bold(parent, name);
    const ta = textarea(parent, true, max_len, initial, a);
    if (help) |h| _ = muted(parent, h);
    return ta;
}

/// Header card at the top of a tab: title, description and actions on the right.
/// Use the returned container for action buttons.
const Header = struct { card: ?*lv.lv_obj_t, actions: ?*lv.lv_obj_t, subtitle: ?*lv.lv_obj_t };

fn header(parent: ?*lv.lv_obj_t, title_text: [*:0]const u8, subtitle: [*:0]const u8) Header {
    const c = card(parent);
    const top = box(c, lv.LV_FLEX_FLOW_ROW);
    const texts = box(top, lv.LV_FLEX_FLOW_COLUMN);
    lv.lv_obj_set_width(texts, 1);
    lv.lv_obj_set_flex_grow(texts, 1);
    lv.lv_obj_set_style_pad_row(texts, dp(2), 0);
    _ = title(texts, title_text);
    const sub = muted(texts, subtitle);
    const actions = box(top, lv.LV_FLEX_FLOW_ROW);
    lv.lv_obj_set_width(actions, lv.LV_SIZE_CONTENT);
    return .{ .card = c, .actions = actions, .subtitle = sub };
}

/// Event message: disappears after a while.
fn showMsg(tab: Tab, kind: MsgKind, msg: []const u8) void {
    putMsg(tab, kind, msg);
    const i = @intFromEnum(tab);
    msg_timers[i] = lv.lv_timer_create(onMsgTimeout, msg_timeout_ms, @ptrFromInt(i + 1));
}

/// Message describing the page state: stays until the page changes.
fn showStickyMsg(tab: Tab, kind: MsgKind, msg: []const u8) void {
    putMsg(tab, kind, msg);
}

fn stopMsgTimer(i: usize) void {
    if (msg_timers[i]) |t| lv.lv_timer_delete(t);
    msg_timers[i] = null;
}

fn onMsgTimeout(t: ?*lv.lv_timer_t) callconv(.c) void {
    const i = @intFromPtr(lv.lv_timer_get_user_data(t)) - 1;
    stopMsgTimer(i);
    hideMsg(i);
}

fn hideMsg(i: usize) void {
    if (msg_boxes[i]) |b| {
        lv.lv_obj_set_hidden(b, true);
        lv.lv_label_set_text(msg_labels[i], "");
    }
    placeTopButton(i);
}

fn putMsg(tab: Tab, kind: MsgKind, msg: []const u8) void {
    const i = @intFromEnum(tab);
    stopMsgTimer(i);
    const a = arenas[i].allocator();
    const colors = msgColors(kind);
    if (msg_boxes[i] == null) {
        // Status bar: two lines floating at the bottom of the page, outside the layout;
        // the page doesn't shift as messages come and go.
        const line_h = lv.lv_font_get_line_height(font_normal);
        const b = lv.lv_obj_create(tabs[i]);
        lv.lv_obj_add_flag(b, lv.LV_OBJ_FLAG_FLOATING);
        lv.lv_obj_set_size(b, lv.lv_pct(100), 2 * line_h + 2 * dp(10));
        lv.lv_obj_align(b, lv.LV_ALIGN_BOTTOM_MID, 0, 0);
        lv.lv_obj_set_style_pad_hor(b, dp(pad), 0);
        lv.lv_obj_set_style_pad_ver(b, dp(10), 0);
        lv.lv_obj_set_style_radius(b, dp(12), 0);
        lv.lv_obj_set_style_border_width(b, 0, 0);
        lv.lv_obj_set_style_shadow_width(b, dp(12), 0);
        lv.lv_obj_set_style_shadow_opa(b, lv.LV_OPA_20, 0);
        lv.lv_obj_set_scrollable(b, false);
        // Covers the bottom of the page: tap to close.
        _ = lv.lv_obj_add_event_cb(b, onMsgTap, lv.LV_EVENT_CLICKED, @ptrFromInt(i + 1));
        lv.lv_obj_set_flex_flow(b, lv.LV_FLEX_FLOW_ROW);
        lv.lv_obj_set_flex_align(b, lv.LV_FLEX_ALIGN_START, lv.LV_FLEX_ALIGN_CENTER, lv.LV_FLEX_ALIGN_CENTER);
        lv.lv_obj_set_style_pad_column(b, dp(10), 0);
        _ = lv.lv_label_create(b); // icon
        const l = label(b, "");
        lv.lv_obj_set_width(l, 1);
        lv.lv_obj_set_flex_grow(l, 1);
        // At most two lines; longer text ends with "...".
        lv.lv_obj_set_style_max_height(l, 2 * line_h, 0);
        lv.lv_label_set_long_mode(l, lv.LV_LABEL_LONG_MODE_DOTS);
        msg_boxes[i] = b;
        msg_labels[i] = l;
    }
    const b = msg_boxes[i];
    lv.lv_obj_move_foreground(b);
    lv.lv_obj_set_hidden(b, false);
    lv.lv_obj_set_style_bg_color(b, lv.lv_color_hex(colors.bg), 0);
    lv.lv_obj_set_style_text_color(b, lv.lv_color_hex(colors.fg), 0);
    lv.lv_label_set_text(lv.lv_obj_get_child(b, 0), colors.icon);
    lv.lv_label_set_text(msg_labels[i], zfmt(a, "{s}", .{msg}));
    placeTopButton(i);
}

fn onMsgTap(e: ?*lv.lv_event_t) callconv(.c) void {
    const i = @intFromPtr(lv.lv_event_get_user_data(e)) - 1;
    stopMsgTimer(i);
    hideMsg(i);
}

/// Test mode: the tab's status bar (null if not visible)
pub fn msgBar(tab: Tab) ?*lv.lv_obj_t {
    const b = msg_boxes[@intFromEnum(tab)] orelse return null;
    return if (lv.lv_obj_is_hidden(b)) null else b;
}

fn setPendingMsg(tab: Tab, kind: MsgKind, msg: []const u8) void {
    pending_msg[@intFromEnum(tab)] = .{ .kind = kind, .text = msg };
}

/// Puts the status bar and the back-to-top button in front of the page's
/// content (later children draw on top).
fn raiseMsg(tab: Tab) void {
    const i = @intFromEnum(tab);
    if (top_btns[i]) |b| lv.lv_obj_move_foreground(b);
    if (msg_boxes[i]) |b| lv.lv_obj_move_foreground(b);
}

fn flushPendingMsg(tab: Tab) void {
    const i = @intFromEnum(tab);
    if (pending_msg[i]) |m| {
        pending_msg[i] = null;
        showMsg(tab, m.kind, m.text);
    }
}

fn dbError(tab: Tab) void {
    showStickyMsg(tab, .warning, "Database error.");
}

/// Icon button that toggles hint prefix visibility (on Today and Memo).
fn hintsToggle(parent: ?*lv.lv_obj_t) void {
    refs.hints_toggle_btn = iconButton(parent, if (hints_visible) lv.LV_SYMBOL_EYE_OPEN else lv.LV_SYMBOL_EYE_CLOSE, onHintsToggle, null, false);
}

fn onHintsToggle(_: ?*lv.lv_event_t) callconv(.c) void {
    hints_visible = !hints_visible;
    renderTab(activeTab());
}

// ---------------------------------------------------------------------------
// Memo text display (spangroup + links)

const LinkMap = struct {
    /// URL to open for each span in the spangroup (null if not a link)
    urls: []?[:0]const u8,
};

fn memoBody(parent: ?*lv.lv_obj_t, a: Allocator, body: []const u8, key: []const u8, hints: []const dbm.Hint) ?*lv.lv_obj_t {
    const sg = lv.lv_spangroup_create(parent);
    // Width must be fixed (percent); with LV_SIZE_CONTENT lines don't wrap.
    lv.lv_obj_set_width(sg, lv.lv_pct(100));
    lv.lv_obj_set_height(sg, lv.LV_SIZE_CONTENT);
    lv.lv_obj_set_style_text_line_space(sg, dp(4), 0);

    const segs = text.buildSegments(a, body, key, hints) catch {
        const sp = lv.lv_spangroup_add_span(sg);
        lv.lv_span_set_text(sp, "?");
        return sg;
    };

    var urls: std.ArrayList(?[:0]const u8) = .empty;
    var has_link = false;
    for (segs) |s| {
        if (s.prefix and !hints_visible) continue;
        const sp = lv.lv_spangroup_add_span(sg);
        lv.lv_span_set_text(sp, (a.dupeSentinel(u8, s.text, 0) catch continue).ptr);
        const st = lv.lv_span_get_style(sp);
        // Spans don't draw a background color; highlight with bold, colored text.
        if (s.find) {
            lv.lv_style_set_text_font(st, font_bold);
            lv.lv_style_set_text_color(st, lv.lv_color_hex(color_find));
        }
        if (s.prefix) lv.lv_style_set_text_color(st, lv.lv_color_hex(color_prefix));
        var url: ?[:0]const u8 = null;
        if (s.url) |u| {
            if (!s.find) lv.lv_style_set_text_color(st, lv.lv_color_hex(color_link));
            lv.lv_style_set_text_decor(st, lv.LV_TEXT_DECOR_UNDERLINE);
            url = a.dupeSentinel(u8, u, 0) catch null;
            has_link = true;
        }
        urls.append(a, url) catch {};
    }
    lv.lv_spangroup_refresh(sg);

    if (has_link) {
        const map = a.create(LinkMap) catch return sg;
        map.* = .{ .urls = urls.items };
        lv.lv_obj_set_clickable(sg, true);
        _ = lv.lv_obj_add_event_cb(sg, onBodyClicked, lv.LV_EVENT_CLICKED, map);
    }
    return sg;
}

fn onBodyClicked(e: ?*lv.lv_event_t) callconv(.c) void {
    const sg = lv.lv_event_get_target_obj(e);
    const map: *LinkMap = @ptrCast(@alignCast(lv.lv_event_get_user_data(e) orelse return));
    var p: lv.lv_point_t = undefined;
    lv.lv_indev_get_point(lv.lv_indev_active(), &p);
    const span = lv.lv_spangroup_get_span_by_point(sg, &p) orelse return;
    const n = lv.lv_spangroup_get_span_count(sg);
    var i: u32 = 0;
    while (i < n and i < map.urls.len) : (i += 1) {
        if (lv.lv_spangroup_get_child(sg, @intCast(i)) == span) {
            if (map.urls[i]) |url| openUrl(url);
            return;
        }
    }
}

fn openUrl(url: [:0]const u8) void {
    const n = @min(url.len, last_opened_url_buf.len);
    @memcpy(last_opened_url_buf[0..n], url[0..n]);
    last_opened_url = last_opened_url_buf[0..n];
    // No browser in test mode
    if (sdl.SDL_getenv("REPETO_TEST") != null) return;
    if (is_android) {
        // Uses the open browser (see RepetoActivity.openUrl)
        if (!repeto_android_open_url(url.ptr)) _ = sdl.SDL_OpenURL(url.ptr);
    } else {
        _ = sdl.SDL_OpenURL(url.ptr);
    }
}

const is_android = @import("builtin").abi.isAndroid();
extern fn repeto_android_open_url(url: [*:0]const u8) bool;

/// Encounter dots: the day the memo was added, then each review day.
/// All five are shown; ones not yet reached are faded.
fn dots(parent: ?*lv.lv_obj_t, record_date: i64, now: i64) void {
    const n = text.dotCount(record_date, now);
    const total = text.review_days.len + 1;
    // One dot per encounter on a small circle, clockwise from the top (like a progress icon)
    const size = dp(24);
    const dot = dp(7);
    const r = lv.lv_obj_create(parent);
    lv.lv_obj_remove_style_all(r);
    lv.lv_obj_set_size(r, size, size);
    lv.lv_obj_remove_flag(r, lv.LV_OBJ_FLAG_SCROLLABLE);
    const center: f32 = @as(f32, @floatFromInt(size - dot)) / 2.0;
    const step: f32 = 360.0 / @as(f32, @floatFromInt(total));
    for (0..total) |i| {
        const angle = (-90.0 + @as(f32, @floatFromInt(i)) * step) * std.math.pi / 180.0;
        const d = lv.lv_obj_create(r);
        lv.lv_obj_remove_style_all(d);
        lv.lv_obj_set_size(d, dot, dot);
        lv.lv_obj_set_pos(d, @intFromFloat(@round(center + center * @cos(angle))), @intFromFloat(@round(center + center * @sin(angle))));
        lv.lv_obj_set_style_radius(d, lv.LV_RADIUS_CIRCLE, 0);
        lv.lv_obj_set_style_bg_color(d, lv.lv_color_hex(color_primary), 0);
        lv.lv_obj_set_style_bg_opa(d, if (i < n) lv.LV_OPA_COVER else lv.LV_OPA_20, 0);
    }
}

// ---------------------------------------------------------------------------
// Today

fn renderToday() void {
    const a = beginTab(.today);
    // The page is built after a pending message is shown: keep the bar on top.
    defer raiseMsg(.today);
    const tab = tabObj(.today);
    const now = dbm.now();

    const list = db.memoToday(a, now) catch return dbError(.today);
    const hints = db.hintList(a) catch return dbError(.today);

    var dbuf: [16]u8 = undefined;
    const h = header(tab, "Today", zfmt(a, "{s}  ·  {d} review{s}", .{
        text.formatDate(&dbuf, now),
        list.len,
        if (list.len == 1) "" else "s",
    }));
    hintsToggle(h.actions);

    flushPendingMsg(.today);
    if (list.len == 0) {
        showStickyMsg(.today, .info, "No reviews for today.");
        return;
    }
    // Tightly stacked one-line cards like in the Memo list: text | dots
    const rows = box(tab, lv.LV_FLEX_FLOW_COLUMN);
    lv.lv_obj_set_style_pad_row(rows, dp(6), 0);
    for (list) |m| {
        const c = card(rows);
        lv.lv_obj_set_flex_flow(c, lv.LV_FLEX_FLOW_ROW);
        lv.lv_obj_set_flex_align(c, lv.LV_FLEX_ALIGN_START, lv.LV_FLEX_ALIGN_CENTER, lv.LV_FLEX_ALIGN_CENTER);
        lv.lv_obj_set_style_pad_ver(c, dp(10), 0);
        lv.lv_obj_set_style_pad_column(c, dp(10), 0);
        const body = memoBody(c, a, m.body, "", hints);
        lv.lv_obj_set_width(body, 1); // fixed width; flex_grow sets the real width
        lv.lv_obj_set_flex_grow(body, 1);
        dots(c, m.record_date, now);
        // Tapping the card (or a link in it) counts as a review: no reminder today.
        lv.lv_obj_add_flag(body, lv.LV_OBJ_FLAG_EVENT_BUBBLE);
        _ = lv.lv_obj_add_event_cb(c, onTodayCardClicked, lv.LV_EVENT_CLICKED, @ptrFromInt(@as(usize, @intCast(m.id))));
        if (refs.today_first_card == null) refs.today_first_card = c;
    }
}

fn onTodayCardClicked(e: ?*lv.lv_event_t) callconv(.c) void {
    const id: i64 = @intCast(@intFromPtr(lv.lv_event_get_user_data(e)));
    db.memoMarkReviewed(id, dbm.now()) catch dbError(.today);
}

// ---------------------------------------------------------------------------
// Memo list

fn renderMemo() void {
    switch (memo_mode) {
        .list => renderMemoList(),
        .insert => renderMemoInsert(),
    }
}

fn renderMemoList() void {
    const a = beginTab(.memo);
    // The page is built after a pending message is shown: keep the bar on top.
    defer raiseMsg(.memo);
    const tab = tabObj(.memo);

    const total = db.memoCount(search_key) catch return dbError(.memo);
    const total_pages = @max(1, @divTrunc(total + dbm.page_len - 1, dbm.page_len));
    if (page_no > total_pages) page_no = total_pages;
    if (page_no < 1) page_no = 1;
    const list = db.memoPage(a, search_key, page_no) catch return dbError(.memo);
    const hints = db.hintList(a) catch return dbError(.memo);

    const total_all = db.memoCount("") catch return dbError(.memo);
    const h = header(tab, "Memos", zfmt(a, "Total memos: {d}", .{total_all}));
    hintsToggle(h.actions);
    refs.memo_paste_btn = iconButton(h.actions, lv.LV_SYMBOL_PASTE, onMemoPaste, null, false);
    refs.memo_new_btn = button(h.actions, lv.LV_SYMBOL_PLUS ++ " New", onMemoNew, null);

    const search = box(h.card, lv.LV_FLEX_FLOW_ROW);
    const ta = textarea(search, true, 100, search_key, a);
    lv.lv_obj_set_width(ta, 1);
    lv.lv_obj_set_flex_grow(ta, 1);
    lv.lv_textarea_set_placeholder_text(ta, "Search");
    _ = lv.lv_obj_add_event_cb(ta, onMemoSearch, lv.LV_EVENT_READY, null);
    refs.memo_search_ta = ta;
    refs.memo_search_btn = outlineButton(search, "Search", onMemoSearch, null, false);

    flushPendingMsg(.memo);
    if (list.len == 0) {
        showStickyMsg(.memo, .warning, "Empty list.");
        return;
    }

    const now = dbm.now();
    // Records are stacked tightly: less gap than between header cards.
    const rows = box(tab, lv.LV_FLEX_FLOW_COLUMN);
    lv.lv_obj_set_style_pad_row(rows, dp(6), 0);
    for (list, 0..) |m, idx| {
        // One line: text | date | dots | delete
        const c = card(rows);
        lv.lv_obj_set_flex_flow(c, lv.LV_FLEX_FLOW_ROW);
        lv.lv_obj_set_flex_align(c, lv.LV_FLEX_ALIGN_START, lv.LV_FLEX_ALIGN_CENTER, lv.LV_FLEX_ALIGN_CENTER);
        lv.lv_obj_set_style_pad_ver(c, dp(8), 0);
        lv.lv_obj_set_style_pad_column(c, dp(10), 0);

        const body = memoBody(c, a, m.body, search_key, hints);
        lv.lv_obj_set_width(body, 1); // fixed width; flex_grow sets the real width
        lv.lv_obj_set_flex_grow(body, 1);

        // Date is shown with the eye icon, like prefixes (hidden by default)
        if (hints_visible) {
            var dbuf: [16]u8 = undefined;
            const date = muted(c, zfmt(a, "{s}", .{text.formatDate(&dbuf, m.record_date)}));
            lv.lv_obj_set_width(date, lv.LV_SIZE_CONTENT);
        }
        dots(c, m.record_date, now);
        const del = iconButton(c, lv.LV_SYMBOL_TRASH, onMemoDelete, @ptrFromInt(@as(usize, @intCast(m.id))), true);
        lv.lv_obj_set_size(del, dp(30), dp(30));
        lv.lv_obj_set_style_border_width(del, dp(1), 0);
        lv.lv_obj_set_style_radius(del, dp(8), 0);
        if (idx == 0) {
            refs.memo_first_delete_btn = del;
            refs.memo_first_body = body;
        }
    }

    if (total_pages > 1) {
        const pager = box(tab, lv.LV_FLEX_FLOW_ROW);
        lv.lv_obj_set_flex_align(pager, lv.LV_FLEX_ALIGN_CENTER, lv.LV_FLEX_ALIGN_CENTER, lv.LV_FLEX_ALIGN_CENTER);
        lv.lv_obj_set_style_pad_column(pager, dp(16), 0);
        const prev = iconButton(pager, lv.LV_SYMBOL_LEFT, onMemoPrev, null, false);
        if (page_no <= 1) lv.lv_obj_add_state(prev, lv.LV_STATE_DISABLED);
        const pl = lv.lv_label_create(pager);
        lv.lv_label_set_text(pl, zfmt(a, "{d} / {d}", .{ page_no, total_pages }));
        const next = iconButton(pager, lv.LV_SYMBOL_RIGHT, onMemoNext, null, false);
        if (page_no >= total_pages) lv.lv_obj_add_state(next, lv.LV_STATE_DISABLED);
        refs.memo_next_btn = next;
    }
}

fn onMemoSearch(_: ?*lv.lv_event_t) callconv(.c) void {
    const k = taText(refs.memo_search_ta);
    const n = @min(k.len, search_key_buf.len);
    @memcpy(search_key_buf[0..n], k[0..n]);
    search_key = search_key_buf[0..n];
    page_no = 1;
    renderMemoList();
}

fn onMemoPrev(_: ?*lv.lv_event_t) callconv(.c) void {
    page_no -= 1;
    renderMemoList();
}

fn onMemoNext(_: ?*lv.lv_event_t) callconv(.c) void {
    page_no += 1;
    renderMemoList();
}

fn onMemoNew(_: ?*lv.lv_event_t) callconv(.c) void {
    memo_mode = .insert;
    renderMemoInsert();
}

/// Saves the clipboard text as a new memo with the "define:" hint.
fn onMemoPaste(_: ?*lv.lv_event_t) callconv(.c) void {
    const clip = sdl.SDL_GetClipboardText() orelse return showMsg(.memo, .warning, "The clipboard is empty.");
    defer sdl.SDL_free(clip);
    const pasted = std.mem.trim(u8, std.mem.span(clip), " \t\r\n");
    if (pasted.len == 0) return showMsg(.memo, .warning, "The clipboard is empty.");
    var body_buf: [1024]u8 = undefined;
    const body = if (std.mem.startsWith(u8, pasted, "define:"))
        pasted
    else
        std.fmt.bufPrint(&body_buf, "define: {s}", .{pasted}) catch pasted;
    db.memoInsert(body) catch |err| {
        switch (err) {
            error.Empty => showMsg(.memo, .warning, "The clipboard is empty."),
            error.SqliteError => dbError(.memo),
        }
        return;
    };
    setPendingMsg(.memo, .success, "Record has been saved.");
    page_no = 1;
    renderMemoList();
}

// --- Delete confirmation ---

fn onMemoDelete(e: ?*lv.lv_event_t) callconv(.c) void {
    const id: i64 = @intCast(@intFromPtr(lv.lv_event_get_user_data(e)));
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const m = (db.memoGet(a, id) catch return dbError(.memo)) orelse {
        setPendingMsg(.memo, .warning, "Record could not be found.");
        return renderMemoList();
    };
    pending_delete_memo = id;
    var dbuf: [16]u8 = undefined;
    confirm(
        "Do you really want to delete this record?",
        zfmt(a, "{s}\n{s}", .{ text.formatDate(&dbuf, m.record_date), m.body }),
        onMemoDeleteYes,
    );
}

fn onMemoDeleteYes(e: ?*lv.lv_event_t) callconv(.c) void {
    closeConfirm(e);
    const ok = db.memoDelete(pending_delete_memo) catch return dbError(.memo);
    if (ok) {
        setPendingMsg(.memo, .success, "Record has been deleted.");
    } else {
        setPendingMsg(.memo, .warning, "Record could not be found.");
    }
    renderMemoList();
}

/// Modal confirm dialog. Texts are copied by LVGL.
fn confirm(question: [*:0]const u8, detail: [*:0]const u8, on_yes: lv.lv_event_cb_t) void {
    const mb = lv.lv_msgbox_create(null);
    lv.lv_obj_set_width(mb, lv.lv_pct(88));
    lv.lv_obj_set_style_radius(mb, dp(14), 0);
    lv.lv_obj_set_style_pad_all(mb, dp(6), 0);
    const t = lv.lv_msgbox_add_title(mb, "Please Confirm:");
    lv.lv_obj_set_style_text_font(t, font_bold, 0);
    const q = lv.lv_msgbox_add_text(mb, question);
    lv.lv_label_set_long_mode(q, lv.LV_LABEL_LONG_MODE_WRAP);
    const d = lv.lv_msgbox_add_text(mb, detail);
    lv.lv_label_set_long_mode(d, lv.LV_LABEL_LONG_MODE_WRAP);
    lv.lv_obj_set_style_text_opa(d, lv.LV_OPA_60, 0);
    lv.lv_obj_set_style_text_font(d, font_small, 0);

    const cancel = lv.lv_msgbox_add_footer_button(mb, "Cancel");
    lv.lv_obj_set_style_bg_color(cancel, lv.lv_color_hex(0xEEEEEE), 0);
    lv.lv_obj_set_style_text_color(cancel, lv.lv_color_hex(color_text), 0);
    _ = lv.lv_obj_add_event_cb(cancel, onConfirmCancel, lv.LV_EVENT_CLICKED, mb);
    const yes = lv.lv_msgbox_add_footer_button(mb, "Yes");
    lv.lv_obj_set_style_bg_color(yes, lv.lv_color_hex(color_danger), 0);
    _ = lv.lv_obj_add_event_cb(yes, on_yes, lv.LV_EVENT_CLICKED, mb);
    refs.confirm_yes_btn = yes;

    // The footer height is fixed in LVGL; buttons don't fit with a large font.
    const footer = lv.lv_msgbox_get_footer(mb);
    lv.lv_obj_set_height(footer, lv.LV_SIZE_CONTENT);
    lv.lv_obj_set_style_pad_all(footer, dp(10), 0);
    lv.lv_obj_set_style_pad_column(footer, dp(12), 0);
    for ([_]?*lv.lv_obj_t{ cancel, yes }) |b| {
        lv.lv_obj_set_height(b, lv.LV_SIZE_CONTENT);
        lv.lv_obj_set_style_pad_ver(b, dp(10), 0);
        lv.lv_obj_set_style_radius(b, dp(10), 0);
    }
}

fn closeConfirm(e: ?*lv.lv_event_t) void {
    const mb: ?*lv.lv_obj_t = @ptrCast(@alignCast(lv.lv_event_get_user_data(e)));
    lv.lv_msgbox_close_async(mb);
    refs.confirm_yes_btn = null;
}

fn onConfirmCancel(e: ?*lv.lv_event_t) callconv(.c) void {
    closeConfirm(e);
}

// ---------------------------------------------------------------------------
// Memo insert

var insert_counter: ?*lv.lv_obj_t = null;
var insert_hints: []const dbm.Hint = &.{};

/// Back button + title row (for forms)
fn formHeader(parent: ?*lv.lv_obj_t, title_text: [*:0]const u8, on_back: lv.lv_event_cb_t) struct { card: ?*lv.lv_obj_t, back: ?*lv.lv_obj_t } {
    const c = card(parent);
    const top = box(c, lv.LV_FLEX_FLOW_ROW);
    lv.lv_obj_set_style_pad_column(top, dp(12), 0);
    const back_btn = iconButton(top, lv.LV_SYMBOL_LEFT, on_back, null, false);
    const t = title(top, title_text);
    lv.lv_obj_set_width(t, 1);
    lv.lv_obj_set_flex_grow(t, 1);
    return .{ .card = c, .back = back_btn };
}

fn renderMemoInsert() void {
    const a = beginTab(.memo);
    // The page is built after a pending message is shown: keep the bar on top.
    defer raiseMsg(.memo);
    const tab = tabObj(.memo);

    const h = formHeader(tab, "New Memo", onInsertBack);
    refs.insert_back_btn = h.back;

    const ta = textarea(h.card, false, dbm.memo_max_runes, "", a);
    lv.lv_obj_set_height(ta, dp(160));
    lv.lv_textarea_set_placeholder_text(ta, "Write something to remember...");
    _ = lv.lv_obj_add_event_cb(ta, onInsertChanged, lv.LV_EVENT_VALUE_CHANGED, null);
    refs.insert_ta = ta;
    insert_counter = muted(h.card, "");
    lv.lv_obj_set_style_text_align(insert_counter, lv.LV_TEXT_ALIGN_RIGHT, 0);
    updateCounter();

    insert_hints = db.hintList(a) catch &.{};
    const btns = box(h.card, lv.LV_FLEX_FLOW_ROW_WRAP);
    refs.insert_asis_btn = button(btns, lv.LV_SYMBOL_OK ++ " as is", onInsertSubmit, null);
    for (insert_hints, 0..) |hint, i| {
        const b = outlineButton(btns, zfmt(a, "{s}:", .{hint.prefix}), onInsertSubmit, @ptrFromInt(i + 1), false);
        if (i == 0) refs.insert_first_prefix_btn = b;
    }
    _ = outlineButton(btns, "Reset", onInsertReset, null, true);
    if (insert_hints.len > 0) {
        _ = muted(h.card, "\"as is\" saves the text unchanged; a prefix button saves it as \"prefix: text\".");
    }

    flushPendingMsg(.memo);
    lv.lv_group_focus_obj(ta);
}

fn updateCounter() void {
    const n = std.unicode.utf8CountCodepoints(taText(refs.insert_ta)) catch 0;
    var buf: [32]u8 = undefined;
    const s = std.mem.printSentinel(&buf, "{d} / {d}", .{ n, dbm.memo_max_runes }, 0) catch return;
    lv.lv_label_set_text(insert_counter, s.ptr);
}

fn onInsertChanged(_: ?*lv.lv_event_t) callconv(.c) void {
    updateCounter();
}

fn onInsertReset(_: ?*lv.lv_event_t) callconv(.c) void {
    lv.lv_textarea_set_text(refs.insert_ta, "");
    lv.lv_group_focus_obj(refs.insert_ta);
}

fn onInsertBack(_: ?*lv.lv_event_t) callconv(.c) void {
    memo_mode = .list;
    renderMemoList();
}

/// "as is" (user_data 0) or "prefix:" buttons (user_data = hint index + 1)
fn onInsertSubmit(e: ?*lv.lv_event_t) callconv(.c) void {
    const idx = @intFromPtr(lv.lv_event_get_user_data(e));
    const typed = taText(refs.insert_ta);
    var body_buf: [1024]u8 = undefined;
    const body: []const u8 = if (idx > 0 and idx <= insert_hints.len)
        std.fmt.bufPrint(&body_buf, "{s}: {s}", .{ insert_hints[idx - 1].prefix, typed }) catch typed
    else
        typed;

    db.memoInsert(body) catch |err| {
        switch (err) {
            error.Empty => showMsg(.memo, .warning, "You have left one or more fields empty."),
            error.SqliteError => dbError(.memo),
        }
        lv.lv_group_focus_obj(refs.insert_ta);
        return;
    };
    setPendingMsg(.memo, .success, "Record has been saved.");
    memo_mode = .list;
    renderMemoList();
}

// ---------------------------------------------------------------------------
// Hint

fn renderHint() void {
    switch (hint_mode) {
        .list => renderHintList(),
        .form => renderHintForm(),
    }
}

fn renderHintList() void {
    const a = beginTab(.hint);
    // The page is built after a pending message is shown: keep the bar on top.
    defer raiseMsg(.hint);
    const tab = tabObj(.hint);

    const list = db.hintList(a) catch return dbError(.hint);
    const h = header(tab, "Hints", "A memo line \"prefix: text\" becomes a link.");
    refs.hint_new_btn = button(h.actions, lv.LV_SYMBOL_PLUS ++ " New", onHintNew, null);

    flushPendingMsg(.hint);
    if (list.len == 0) {
        showStickyMsg(.hint, .warning, "Empty list.");
        return;
    }
    for (list, 0..) |hint, i| {
        const c = card(tab);
        const top = box(c, lv.LV_FLEX_FLOW_ROW);
        const texts = box(top, lv.LV_FLEX_FLOW_COLUMN);
        lv.lv_obj_set_width(texts, 1);
        lv.lv_obj_set_flex_grow(texts, 1);
        lv.lv_obj_set_style_pad_row(texts, dp(2), 0);
        const p = bold(texts, zfmt(a, "{s}:", .{hint.prefix}));
        lv.lv_obj_set_style_text_color(p, lv.lv_color_hex(color_primary), 0);
        if (hint.exp.len > 0) _ = label(texts, zfmt(a, "{s}", .{hint.exp}));
        _ = muted(texts, zfmt(a, "{s}", .{hint.url_template}));

        const id_ptr: ?*anyopaque = @ptrFromInt(@as(usize, @intCast(hint.id)));
        const edit = iconButton(top, lv.LV_SYMBOL_EDIT, onHintEdit, id_ptr, false);
        const del = iconButton(top, lv.LV_SYMBOL_TRASH, onHintDelete, id_ptr, true);
        if (i == 0) {
            refs.hint_first_edit_btn = edit;
            refs.hint_first_delete_btn = del;
        }
    }
}

fn onHintNew(_: ?*lv.lv_event_t) callconv(.c) void {
    hint_mode = .form;
    hint_edit_id = 0;
    renderHintForm();
}

fn onHintEdit(e: ?*lv.lv_event_t) callconv(.c) void {
    hint_mode = .form;
    hint_edit_id = @intCast(@intFromPtr(lv.lv_event_get_user_data(e)));
    renderHintForm();
}

fn renderHintForm() void {
    const a = beginTab(.hint);
    // The page is built after a pending message is shown: keep the bar on top.
    defer raiseMsg(.hint);
    const tab = tabObj(.hint);

    var prefix: []const u8 = "";
    var url: []const u8 = "";
    var exp: []const u8 = "";
    if (hint_edit_id != 0) {
        const h = (db.hintGet(a, hint_edit_id) catch return dbError(.hint)) orelse {
            hint_mode = .list;
            setPendingMsg(.hint, .warning, "Record could not be found.");
            return renderHintList();
        };
        prefix = h.prefix;
        url = h.url_template;
        exp = h.exp;
    }

    const h = formHeader(tab, if (hint_edit_id == 0) "New Hint" else "Edit Hint", onHintCancel);
    refs.hint_prefix_ta = field(h.card, a, "Prefix", 50, prefix, "Letters, digits, underscore, dash. Used as 'prefix: text' in memo.");
    refs.hint_url_ta = field(h.card, a, "URL Template", 500, url, "Use {q} for URL-encoded text after prefix, or {raw} for raw URL.");
    refs.hint_exp_ta = field(h.card, a, "Explanation", 250, exp, null);

    const btns = box(h.card, lv.LV_FLEX_FLOW_ROW);
    lv.lv_obj_set_style_pad_top(btns, dp(6), 0);
    refs.hint_submit_btn = button(btns, lv.LV_SYMBOL_OK ++ " Submit", onHintSubmit, null);
    _ = outlineButton(btns, "Cancel", onHintCancel, null, false);

    flushPendingMsg(.hint);
    lv.lv_group_focus_obj(refs.hint_prefix_ta);
}

fn onHintCancel(_: ?*lv.lv_event_t) callconv(.c) void {
    hint_mode = .list;
    renderHintList();
}

fn onHintSubmit(_: ?*lv.lv_event_t) callconv(.c) void {
    const prefix = taText(refs.hint_prefix_ta);
    const url = taText(refs.hint_url_ta);
    const exp = taText(refs.hint_exp_ta);
    const result = if (hint_edit_id == 0)
        db.hintInsert(prefix, url, exp)
    else
        db.hintUpdate(hint_edit_id, prefix, url, exp);
    result catch |err| {
        const msg: []const u8 = switch (err) {
            error.Empty => "You have left one or more fields empty.",
            error.InvalidPrefix => "Prefix must start with a letter and contain only letters, digits, underscore or dash.",
            error.InvalidUrlTemplate => "URL template must start with http:// or https://, or be exactly {raw}.",
            error.Duplicate => "You already have a hint with this prefix.",
            error.NotFound => "Record could not be found.",
            error.NoChange => "You have not changed the record.",
            error.SqliteError => "Database error.",
        };
        showMsg(.hint, .warning, msg);
        return;
    };
    setPendingMsg(.hint, .success, if (hint_edit_id == 0) "Record has been saved." else "Record has been changed.");
    hint_mode = .list;
    renderHintList();
}

fn onHintDelete(e: ?*lv.lv_event_t) callconv(.c) void {
    const id: i64 = @intCast(@intFromPtr(lv.lv_event_get_user_data(e)));
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const h = (db.hintGet(a, id) catch return dbError(.hint)) orelse {
        setPendingMsg(.hint, .warning, "Record could not be found.");
        return renderHintList();
    };
    pending_delete_hint = id;
    confirm(
        "Do you really want to delete this hint?",
        zfmt(a, "{s}:  {s}", .{ h.prefix, h.url_template }),
        onHintDeleteYes,
    );
}

fn onHintDeleteYes(e: ?*lv.lv_event_t) callconv(.c) void {
    closeConfirm(e);
    const ok = db.hintDelete(pending_delete_hint) catch return dbError(.hint);
    if (ok) {
        setPendingMsg(.hint, .success, "Record has been deleted.");
    } else {
        setPendingMsg(.hint, .warning, "Record could not be found.");
    }
    renderHintList();
}

// ---------------------------------------------------------------------------
// Info

fn renderInfo() void {
    _ = beginTab(.info);
    defer raiseMsg(.info);
    const tab = tabObj(.info);

    const about = card(tab);
    lv.lv_obj_set_style_pad_row(about, dp(10), 0);
    _ = title(about, info.about_title);
    for (info.about) |p| _ = label(about, p);

    const faq = card(tab);
    lv.lv_obj_set_style_pad_row(faq, dp(4), 0);
    _ = title(faq, "FAQ");
    for (info.faq, 0..) |item, i| {
        const q = bold(faq, item.q);
        if (i > 0) lv.lv_obj_set_style_pad_top(q, dp(12), 0);
        const ans = label(faq, item.a);
        lv.lv_obj_set_style_text_opa(ans, lv.LV_OPA_80, 0);
    }
}

/// Back key: closes an open confirm dialog, returns from a form to its list,
/// switches from other tabs to Today. Returns false if there is nothing to do.
pub fn back() bool {
    if (lv.lv_obj_get_child_count(lv.lv_layer_top()) > 0) {
        lv.lv_obj_clean(lv.lv_layer_top());
        refs.confirm_yes_btn = null;
        return true;
    }
    switch (activeTab()) {
        .memo => if (memo_mode == .insert) {
            memo_mode = .list;
            renderMemoList();
            return true;
        },
        .hint => if (hint_mode == .form) {
            hint_mode = .list;
            renderHintList();
            return true;
        },
        else => {},
    }
    // Back to the tab this one was opened from
    if (tab_history_len > 0) {
        tab_history_len -= 1;
        const tab = tab_history[tab_history_len];
        lv.lv_tabview_set_active(tabview, @intFromEnum(tab), false);
        shown_tab = tab;
        renderTab(tab);
        return true;
    }
    return false;
}

/// Padding at screen edges for system bars and the notch (pixels).
pub fn setInsets(top: i32, bottom: i32, left: i32, right: i32) void {
    const scr = lv.lv_screen_active();
    lv.lv_obj_set_style_pad_top(scr, top, 0);
    lv.lv_obj_set_style_pad_bottom(scr, bottom, 0);
    lv.lv_obj_set_style_pad_left(scr, left, 0);
    lv.lv_obj_set_style_pad_right(scr, right, 0);
}

/// Test mode: text of the current message box ("" if none)
pub fn currentMsg(tab: Tab) []const u8 {
    const l = msg_labels[@intFromEnum(tab)] orelse return "";
    if (msg_boxes[@intFromEnum(tab)]) |b| {
        if (lv.lv_obj_is_hidden(b)) return "";
    }
    return std.mem.span(lv.lv_label_get_text(l));
}
