//! Platform layer: SDL3 window, LVGL display driver, mouse/keyboard input,
//! opening the database and test mode. Screens live in src/ui.zig.

const std = @import("std");
const builtin = @import("builtin");
const sdl = @import("sdl3");
const lv = @import("lvgl");
const dbm = @import("db");
const textm = @import("text");
const ui = @import("ui");

/// Default window size at 1x scale (phone aspect ratio)
const base_w = 480;
const base_h = 800;

var window: ?*sdl.SDL_Window = null;
var renderer: ?*sdl.SDL_Renderer = null;
var texture: ?*sdl.SDL_Texture = null;
/// Buffer LVGL draws into; same size as the window in pixels.
var frame: []u32 = &.{};
var frame_w: i32 = 0;
var frame_h: i32 = 0;
var display: ?*lv.lv_display_t = null;
var gpa: std.mem.Allocator = undefined;
/// Window coordinate -> pixel factor (> 1 on HiDPI)
var pixel_density: f32 = 1.0;
/// UI scale (can be overridden with REPETO_SCALE)
var scale_override: ?f32 = null;

// Mouse state (read by the pointer indev)
var mouse_x: i32 = 0;
var mouse_y: i32 = 0;
var mouse_down = false;
var pointer: ?*lv.lv_indev_t = null;

// Keyboard queue (read by the keypad indev). Each item is either a character whose
// UTF-8 bytes are packed little-endian into a u32, or an LV_KEY_* control key.
var key_queue: [64]u32 = undefined;
var key_count: usize = 0;
var key_release_pending = false;
var keypad: ?*lv.lv_indev_t = null;

var db: dbm.Db = undefined;

const is_android = builtin.abi.isAndroid();

// src/lv_helpers.c
extern fn repeto_is_textarea(obj: ?*const lv.lv_obj_t) bool;

/// Log message: goes to stderr on desktop, logcat on Android.
fn log(comptime fmt: []const u8, args: anytype) void {
    var buf: [512]u8 = undefined;
    const s = std.mem.printSentinel(&buf, fmt, args, 0) catch return;
    sdl.SDL_Log("repeto: %s", s.ptr);
}

/// Starts text input (the on-screen keyboard on phones) when focus moves to a
/// text area, and stops it when focus moves elsewhere.
fn onFocusChanged(g: ?*lv.lv_group_t) callconv(.c) void {
    if (repeto_is_textarea(lv.lv_group_get_focused(g))) {
        _ = sdl.SDL_StartTextInput(window);
    } else {
        _ = sdl.SDL_StopTextInput(window);
    }
}

/// Padding for system bars (status bar, navigation bar, notch).
fn syncSafeArea() void {
    var r: sdl.SDL_Rect = undefined;
    if (!sdl.SDL_GetWindowSafeArea(window, &r)) return;
    var w: c_int = 0;
    var h: c_int = 0;
    _ = sdl.SDL_GetWindowSize(window, &w, &h);
    const d = pixel_density;
    ui.setInsets(
        @intFromFloat(@as(f32, @floatFromInt(r.y)) * d),
        @intFromFloat(@as(f32, @floatFromInt(h - r.y - r.h)) * d),
        @intFromFloat(@as(f32, @floatFromInt(r.x)) * d),
        @intFromFloat(@as(f32, @floatFromInt(w - r.x - r.w)) * d),
    );
}

// On Android, SDL's Java side (SDLActivity) starts the app via SDL_main.
comptime {
    if (is_android) @export(&sdlMain, .{ .name = "SDL_main" });
}

fn sdlMain(_: c_int, _: [*c][*c]u8) callconv(.c) c_int {
    appMain() catch |err| {
        log("error: {s}", .{@errorName(err)});
        return 1;
    };
    return 0;
}

fn fail(msg: []const u8) noreturn {
    std.debug.panic("{s}: {s}", .{ msg, sdl.SDL_GetError() });
}

fn tickCb() callconv(.c) u32 {
    return @truncate(sdl.SDL_GetTicks());
}

fn flushCb(disp: ?*lv.lv_display_t, area: [*c]const lv.lv_area_t, px: [*c]u8) callconv(.c) void {
    _ = area;
    _ = px;
    if (lv.lv_display_flush_is_last(disp)) present();
    lv.lv_display_flush_ready(disp);
}

/// Presents the last frame in the draw buffer to the window.
fn present() void {
    _ = sdl.SDL_UpdateTexture(texture, null, frame.ptr, frame_w * 4);
    _ = sdl.SDL_RenderClear(renderer);
    _ = sdl.SDL_RenderTexture(renderer, texture, null, null);
    _ = sdl.SDL_RenderPresent(renderer);
}

fn pointerRead(_: ?*lv.lv_indev_t, data: [*c]lv.lv_indev_data_t) callconv(.c) void {
    data.*.point.x = mouse_x;
    data.*.point.y = mouse_y;
    data.*.state = if (mouse_down) lv.LV_INDEV_STATE_PRESSED else lv.LV_INDEV_STATE_RELEASED;
}

fn keypadRead(_: ?*lv.lv_indev_t, data: [*c]lv.lv_indev_data_t) callconv(.c) void {
    if (key_release_pending) {
        key_release_pending = false;
        data.*.state = lv.LV_INDEV_STATE_RELEASED;
        return;
    }
    if (key_count > 0) {
        data.*.key = key_queue[0];
        data.*.state = lv.LV_INDEV_STATE_PRESSED;
        std.mem.copyForwards(u32, key_queue[0 .. key_count - 1], key_queue[1..key_count]);
        key_count -= 1;
        key_release_pending = true;
    }
}

fn pushKey(key: u32) void {
    if (key_count < key_queue.len) {
        key_queue[key_count] = key;
        key_count += 1;
    }
}

/// Queues UTF-8 text one character at a time.
fn pushText(s: []const u8) void {
    var i: usize = 0;
    while (i < s.len) {
        const n = std.unicode.utf8ByteSequenceLength(s[i]) catch 1;
        const end = @min(i + n, s.len);
        var packed_key: u32 = 0;
        for (s[i..end], 0..) |byte, j| packed_key |= @as(u32, byte) << @intCast(j * 8);
        pushKey(packed_key);
        i = end;
    }
}

fn flushKeys() void {
    while (key_count > 0) {
        lv.lv_indev_read(keypad); // press
        lv.lv_indev_read(keypad); // release
    }
}

/// Sends long text in chunks so the queue does not overflow.
fn typeText(s: []const u8) void {
    var i: usize = 0;
    while (i < s.len) {
        var end = @min(i + 32, s.len);
        while (end < s.len and (s[end] & 0xC0) == 0x80) end += 1; // do not split a UTF-8 character
        pushText(s[i..end]);
        flushKeys();
        i = end;
    }
}

fn ctrlKey(key: sdl.SDL_Keycode) ?u32 {
    return switch (key) {
        sdl.SDLK_BACKSPACE => lv.LV_KEY_BACKSPACE,
        sdl.SDLK_DELETE => lv.LV_KEY_DEL,
        sdl.SDLK_RETURN, sdl.SDLK_KP_ENTER => lv.LV_KEY_ENTER,
        sdl.SDLK_LEFT => lv.LV_KEY_LEFT,
        sdl.SDLK_RIGHT => lv.LV_KEY_RIGHT,
        sdl.SDLK_UP => lv.LV_KEY_UP,
        sdl.SDLK_DOWN => lv.LV_KEY_DOWN,
        sdl.SDLK_HOME => lv.LV_KEY_HOME,
        sdl.SDLK_END => lv.LV_KEY_END,
        sdl.SDLK_ESCAPE => lv.LV_KEY_ESC,
        else => null,
    };
}

/// Sizes the draw buffer, SDL texture and LVGL resolution to the window's
/// pixel size.
fn resizeDisplay(w: i32, h: i32) !void {
    if (w == frame_w and h == frame_h) return;
    const new_frame = try gpa.alloc(u32, @intCast(w * h));
    @memset(new_frame, 0);
    if (texture) |t| sdl.SDL_DestroyTexture(t);
    texture = sdl.SDL_CreateTexture(renderer, sdl.SDL_PIXELFORMAT_ARGB8888, sdl.SDL_TEXTUREACCESS_STREAMING, w, h) orelse fail("SDL_CreateTexture");
    const old = frame;
    frame = new_frame;
    frame_w = w;
    frame_h = h;
    if (display == null) {
        display = lv.lv_display_create(w, h);
        lv.lv_display_set_flush_cb(display, flushCb);
    } else {
        lv.lv_display_set_resolution(display, w, h);
    }
    lv.lv_display_set_buffers(display, frame.ptr, null, @intCast(frame.len * 4), lv.LV_DISPLAY_RENDER_MODE_DIRECT);
    if (old.len > 0) gpa.free(old);
}

/// Reads the window's pixel size and resizes the display to match.
fn syncWindowSize() !void {
    var w: c_int = 0;
    var h: c_int = 0;
    _ = sdl.SDL_GetWindowSizeInPixels(window, &w, &h);
    pixel_density = sdl.SDL_GetWindowPixelDensity(window);
    if (pixel_density <= 0) pixel_density = 1;
    try resizeDisplay(w, h);
}

/// UI scale: the display's DPI scale (pixel density x content scale).
fn uiScale() f32 {
    if (scale_override) |s| return s;
    const s = sdl.SDL_GetWindowDisplayScale(window);
    return if (s > 0) s else 1.0;
}

fn applyScale(s: f32) !void {
    // The theme's own sizes (LV_DPX) are computed from the display DPI.
    lv.lv_display_set_dpi(display, @intFromFloat(@round(130.0 * s)));
    try ui.setScale(s);
}

/// Forwards an SDL event to LVGL (used by the main loop and test mode).
fn handleEvent(ev: *const sdl.SDL_Event) !void {
    switch (ev.type) {
        sdl.SDL_EVENT_WINDOW_PIXEL_SIZE_CHANGED => {
            try syncWindowSize();
            syncSafeArea();
        },
        sdl.SDL_EVENT_WINDOW_SAFE_AREA_CHANGED => syncSafeArea(),
        // On Android the window surface is blank when returning from background;
        // LVGL won't redraw since nothing changed, so present the last frame again.
        sdl.SDL_EVENT_WINDOW_EXPOSED, sdl.SDL_EVENT_WINDOW_RESTORED, sdl.SDL_EVENT_WINDOW_SHOWN, sdl.SDL_EVENT_DID_ENTER_FOREGROUND, sdl.SDL_EVENT_RENDER_TARGETS_RESET => present(),
        // If the GL context was lost, textures are gone too
        sdl.SDL_EVENT_RENDER_DEVICE_RESET => {
            texture = sdl.SDL_CreateTexture(renderer, sdl.SDL_PIXELFORMAT_ARGB8888, sdl.SDL_TEXTUREACCESS_STREAMING, frame_w, frame_h) orelse fail("SDL_CreateTexture");
            present();
        },
        sdl.SDL_EVENT_WINDOW_DISPLAY_SCALE_CHANGED => {
            try syncWindowSize();
            try applyScale(uiScale());
        },
        // Mouse events are read by LVGL immediately so that quick clicks
        // between two LVGL loop iterations are not lost.
        sdl.SDL_EVENT_MOUSE_MOTION => {
            mouse_x = @intFromFloat(ev.motion.x * pixel_density);
            mouse_y = @intFromFloat(ev.motion.y * pixel_density);
            lv.lv_indev_read(pointer);
        },
        sdl.SDL_EVENT_MOUSE_BUTTON_DOWN, sdl.SDL_EVENT_MOUSE_BUTTON_UP => {
            mouse_x = @intFromFloat(ev.button.x * pixel_density);
            mouse_y = @intFromFloat(ev.button.y * pixel_density);
            mouse_down = ev.type == sdl.SDL_EVENT_MOUSE_BUTTON_DOWN;
            lv.lv_indev_read(pointer);
        },
        sdl.SDL_EVENT_MOUSE_WHEEL => {
            // Scroll the first object under the cursor that can actually scroll
            // (the innermost object is usually a label or a card).
            const dy: i32 = @intFromFloat(ev.wheel.y * 40 * uiScale());
            var p: lv.lv_point_t = .{ .x = mouse_x, .y = mouse_y };
            var obj = lv.lv_indev_search_obj(lv.lv_screen_active(), &p);
            while (obj) |o| : (obj = lv.lv_obj_get_parent(o)) {
                if (lv.lv_obj_is_scrollable(o) and (lv.lv_obj_get_scroll_top(o) > 0 or lv.lv_obj_get_scroll_bottom(o) > 0)) {
                    lv.lv_obj_scroll_by_bounded(o, 0, dy, false);
                    break;
                }
            }
        },
        sdl.SDL_EVENT_TEXT_INPUT => {
            pushText(std.mem.span(ev.text.text));
            flushKeys();
        },
        sdl.SDL_EVENT_KEY_DOWN => {
            // Android back button: first go back within the app; if there is
            // nowhere to go, use Android's default behavior (exit the app).
            if (ev.key.key == sdl.SDLK_AC_BACK) {
                if (!ui.back() and is_android) sdl.SDL_SendAndroidBackButton();
                return;
            }
            if (ctrlKey(ev.key.key)) |k| {
                pushKey(k);
                flushKeys();
            }
        },
        else => {},
    }
}

pub fn main() !void {
    return appMain();
}

fn appMain() !void {
    // All Zig-side memory goes through this allocator; on shutdown any
    // unfreed memory is reported with its location.
    var debug_alloc: std.heap.DebugAllocator(.{}) = .init;
    defer if (debug_alloc.deinit() == .leak) std.debug.print("WARNING: memory leak found (see report above)\n", .{});
    gpa = debug_alloc.allocator();
    defer if (frame.len > 0) gpa.free(frame);

    // We handle the Android back button ourselves (form back to list, etc.)
    _ = sdl.SDL_SetHint(sdl.SDL_HINT_ANDROID_TRAP_BACK_BUTTON, "1");
    if (!sdl.SDL_Init(sdl.SDL_INIT_VIDEO)) fail("SDL_Init");
    defer sdl.SDL_Quit();

    if (sdl.SDL_getenv("REPETO_SCALE")) |v| scale_override = std.fmt.parseFloat(f32, std.mem.span(v)) catch null;

    window = sdl.SDL_CreateWindow("Repeto", base_w, base_h, sdl.SDL_WINDOW_RESIZABLE | sdl.SDL_WINDOW_HIGH_PIXEL_DENSITY) orelse fail("SDL_CreateWindow");
    // Enlarge the window by the part of the scale not covered by pixel density
    // (e.g. 1.5x display scale on X11: the window becomes 720x1200 pixels).
    if (!is_android) {
        const density = @max(sdl.SDL_GetWindowPixelDensity(window), 1.0);
        const extra = uiScale() / density;
        if (extra > 1.01) _ = sdl.SDL_SetWindowSize(window, @intFromFloat(base_w * extra), @intFromFloat(base_h * extra));
    }
    renderer = sdl.SDL_CreateRenderer(window, null) orelse fail("SDL_CreateRenderer");

    lv.lv_init();
    lv.lv_tick_set_cb(tickCb);
    try syncWindowSize();
    const ui_scale = uiScale();
    lv.lv_display_set_dpi(display, @intFromFloat(@round(130.0 * ui_scale)));

    pointer = lv.lv_indev_create();
    lv.lv_indev_set_type(pointer, lv.LV_INDEV_TYPE_POINTER);
    lv.lv_indev_set_read_cb(pointer, pointerRead);
    lv.lv_indev_set_mode(pointer, lv.LV_INDEV_MODE_EVENT);

    const group = lv.lv_group_create();
    lv.lv_group_set_default(group);
    keypad = lv.lv_indev_create();
    lv.lv_indev_set_type(keypad, lv.LV_INDEV_TYPE_KEYPAD);
    lv.lv_indev_set_read_cb(keypad, keypadRead);
    lv.lv_indev_set_mode(keypad, lv.LV_INDEV_MODE_EVENT);
    lv.lv_indev_set_group(keypad, group);
    lv.lv_group_set_focus_cb(group, onFocusChanged);

    // Database: in the platform's per-app data folder
    // (Linux: ~/.local/share/repeto/repeto/). REPETO_DB overrides the file.
    const pref = sdl.SDL_GetPrefPath("repeto", "repeto") orelse fail("SDL_GetPrefPath");
    defer sdl.SDL_free(pref);
    var path_buf: [1024]u8 = undefined;
    const db_path: [:0]const u8 = if (sdl.SDL_getenv("REPETO_DB")) |p|
        std.mem.span(p)
    else
        try std.mem.printSentinel(&path_buf, "{s}repeto.db", .{std.mem.span(pref)}, 0);
    db = try dbm.Db.open(db_path.ptr);
    defer db.close();
    try db.seedDefaults();
    try db.memoDeleteExpired(dbm.now());
    log("database: {s}, scale: {d:.2}", .{ db_path, ui_scale });

    try ui.init(gpa, &db, ui_scale);
    syncSafeArea();
    defer ui.deinit();

    if (sdl.SDL_getenv("REPETO_TEST") != null) return runTest();

    var running = true;
    while (running) {
        var ev: sdl.SDL_Event = undefined;
        while (sdl.SDL_PollEvent(&ev)) {
            if (ev.type == sdl.SDL_EVENT_QUIT) running = false;
            try handleEvent(&ev);
        }
        const wait_ms = lv.lv_timer_handler();
        sdl.SDL_Delay(@min(wait_ms, 10));
    }
}

// ---------------------------------------------------------------------------
// Test mode (REPETO_TEST=1)
// Input is fed from inside the app instead of the X server, through the same
// paths as real use (keypad and pointer indevs). The desktop is not touched.
// With REPETO_SHOT=<dir>, screenshots (BMP) are taken at certain steps.

/// Process memory usage (kB). Linux only (/proc); otherwise -1.
fn rssKb() i64 {
    // /proc files report size 0; read them directly with read().
    const fd = std.posix.openatZ(std.posix.AT.FDCWD, "/proc/self/status", .{}, 0) catch return -1;
    defer _ = std.c.close(fd);
    var buf: [4096]u8 = undefined;
    const size = std.posix.read(fd, &buf) catch return -1;
    const text = buf[0..size];
    const key = "VmRSS:";
    const start = std.mem.indexOf(u8, text, key) orelse return -1;
    var it = std.mem.tokenizeAny(u8, text[start + key.len ..], " \t\n");
    return std.fmt.parseInt(i64, it.next() orelse return -1, 10) catch -1;
}

/// Finishes LVGL's pending work (layout, async deletes, drawing).
fn settle() void {
    _ = lv.lv_timer_handler();
    lv.lv_refr_now(display);
}

/// Presses and releases the pointer at the center of an object.
fn tap(obj: ?*lv.lv_obj_t) !void {
    return tapAt(obj, null);
}

/// With dx, presses dx pixels in from the object's left edge, on the first line.
fn tapAt(obj: ?*lv.lv_obj_t, dx: ?i32) !void {
    if (obj == null) return error.TestObjectMissing;
    lv.lv_obj_scroll_to_view_recursive(obj, false);
    lv.lv_obj_update_layout(lv.lv_screen_active());
    var area: lv.lv_area_t = undefined;
    lv.lv_obj_get_coords(obj, &area);
    if (dx) |d| {
        mouse_x = area.x1 + d;
        mouse_y = area.y1 + 10;
    } else {
        mouse_x = @divTrunc(area.x1 + area.x2, 2);
        mouse_y = @divTrunc(area.y1 + area.y2, 2);
    }
    mouse_down = true;
    lv.lv_indev_read(pointer);
    mouse_down = false;
    lv.lv_indev_read(pointer);
    settle();
}

/// Drags left to right over a text area's text (text selection).
fn dragSelect(ta: ?*lv.lv_obj_t, px: i32) void {
    var area: lv.lv_area_t = undefined;
    lv.lv_obj_get_coords(lv.lv_textarea_get_label(ta), &area);
    mouse_y = area.y1 + 5;
    mouse_x = area.x1 + 2;
    mouse_down = true;
    lv.lv_indev_read(pointer);
    var x: i32 = area.x1 + 2;
    while (x < area.x1 + px) : (x += 10) {
        mouse_x = x;
        lv.lv_indev_read(pointer);
    }
    mouse_x = area.x1 + px;
    lv.lv_indev_read(pointer);
    mouse_down = false;
    lv.lv_indev_read(pointer);
    settle();
}

fn clipboard(buf: []u8) []const u8 {
    const c = sdl.SDL_GetClipboardText() orelse return "";
    defer sdl.SDL_free(c);
    const s = std.mem.span(c);
    const n = @min(s.len, buf.len);
    @memcpy(buf[0..n], s[0..n]);
    return buf[0..n];
}

/// Selection and the Copy / Cut / Paste menu; restores the text at the end.
fn testEditMenu(ta: ?*lv.lv_obj_t) !void {
    var orig_buf: [512]u8 = undefined;
    const orig = try std.fmt.bufPrintSentinel(&orig_buf, "{s}", .{std.mem.span(lv.lv_textarea_get_text(ta))}, 0);
    const txt = struct {
        fn get(t: ?*lv.lv_obj_t) []const u8 {
            return std.mem.span(lv.lv_textarea_get_text(t));
        }
    }.get;
    var cb: [512]u8 = undefined;

    // drag to select → menu opens → Copy
    dragSelect(ta, 60);
    if (ui.refs.edit_copy_btn == null) return error.TestEditMenuMissing;
    shot("05b_edit_menu");
    try tap(ui.refs.edit_copy_btn);
    if (ui.refs.edit_copy_btn != null) return error.TestEditMenuNotClosed;
    const copied = clipboard(&cb);
    if (copied.len == 0 or !std.mem.startsWith(u8, orig, copied)) return error.TestCopy;
    if (!std.mem.eql(u8, txt(ta), orig)) return error.TestCopyChangedText;

    // Cut: the copied part is removed from the start
    dragSelect(ta, 60);
    try tap(ui.refs.edit_cut_btn);
    if (!std.mem.eql(u8, txt(ta), orig[copied.len..])) return error.TestCut;

    // Paste: clipboard text replaces the selection
    dragSelect(ta, 60);
    try tap(ui.refs.edit_paste_btn);
    if (!std.mem.startsWith(u8, txt(ta), copied)) return error.TestPaste;

    // typing with a selection replaces it
    dragSelect(ta, 60);
    typeText("Q");
    if (txt(ta)[0] != 'Q') return error.TestTypeOverSelection;

    // backspace with a selection deletes only the selection
    lv.lv_textarea_set_text(ta, orig.ptr);
    dragSelect(ta, 60);
    pushKey(lv.LV_KEY_BACKSPACE);
    flushKeys();
    if (!std.mem.eql(u8, txt(ta), orig[copied.len..])) {
        log("backspace: [{s}] expected [{s}]", .{ txt(ta), orig[copied.len..] });
        return error.TestBackspaceSelection;
    }

    // tapping outside closes the menu
    lv.lv_textarea_set_text(ta, orig.ptr);
    dragSelect(ta, 60);
    if (ui.refs.edit_copy_btn == null) return error.TestEditMenuMissing;
    _ = ui.back();
    settle();
    if (ui.refs.edit_copy_btn != null) return error.TestEditMenuNotClosed;
    lv.lv_textarea_clear_selection(ta);
    lv.lv_textarea_set_text(ta, orig.ptr);
    log("copy/cut/paste test: ok ({d} bytes copied)", .{copied.len});
}
/// Taps a text area and types into it.
fn typeInto(ta: ?*lv.lv_obj_t, s: []const u8) !void {
    try tap(ta);
    typeText(s);
    settle();
}

fn shot(name: []const u8) void {
    const dir = sdl.SDL_getenv("REPETO_SHOT") orelse return;
    settle();
    var buf: [512]u8 = undefined;
    const path = std.mem.printSentinel(&buf, "{s}/{s}.bmp", .{ std.mem.span(dir), name }, 0) catch return;
    const surf = sdl.SDL_CreateSurfaceFrom(frame_w, frame_h, sdl.SDL_PIXELFORMAT_XRGB8888, frame.ptr, frame_w * 4) orelse return;
    defer sdl.SDL_DestroySurface(surf);
    _ = sdl.SDL_SaveBMP(surf, path.ptr);
}

fn expectMsg(tab: ui.TabId, want: []const u8) !void {
    const got = ui.currentMsg(tab);
    if (!std.mem.eql(u8, got, want)) {
        std.debug.print("test: FAIL, expected message '{s}', got '{s}'\n", .{ want, got });
        return error.TestFailed;
    }
    // A shown status bar must be in front of the page's content.
    if (ui.msgBar(tab)) |bar| {
        const page = lv.lv_obj_get_parent(bar);
        if (lv.lv_obj_get_index(bar) != @as(i32, @intCast(lv.lv_obj_get_child_count(page))) - 1) {
            std.debug.print("test: FAIL, status bar '{s}' is behind the content\n", .{got});
            return error.TestFailed;
        }
    }
}

fn expectCount(want: i64) !void {
    const got = try db.memoCount("");
    if (got != want) {
        std.debug.print("test: FAIL, expected memo count {d}, got {d}\n", .{ want, got });
        return error.TestFailed;
    }
}

fn runTest() !void {
    settle();
    const start = try db.memoCount("");
    std.debug.print("test: initial RSS {d} kB, memo {d}\n", .{ rssKb(), start });
    shot("01_start");

    // Back button: returns to the tab each one was opened from, then exits
    try tap(ui.tabButton(.hint));
    try tap(ui.tabButton(.info));
    try tap(ui.tabButton(.today));
    for ([_]ui.TabId{ .info, .hint, .memo }) |want| {
        if (!ui.back()) return error.TestBackNotHandled;
        settle();
        if (ui.currentTab() != want) {
            std.debug.print("test: FAIL, back went to {s}, expected {s}\n", .{ @tagName(ui.currentTab()), @tagName(want) });
            return error.TestFailed;
        }
    }
    if (ui.back()) return error.TestBackShouldExit;

    // --- Hint: add, add invalid, edit ---
    try tap(ui.tabButton(.hint));
    try tap(ui.refs.hint_new_btn);
    try typeInto(ui.refs.hint_prefix_ta, "wiki");
    try typeInto(ui.refs.hint_url_ta, "https://en.wikipedia.org/wiki/{q}");
    try typeInto(ui.refs.hint_exp_ta, "Wikipedia");
    shot("02_hint_form");
    try tap(ui.refs.hint_submit_btn);
    try expectMsg(.hint, "Record has been saved.");
    // Tapping the status bar closes it.
    try tap(ui.msgBar(.hint));
    try expectMsg(.hint, "");

    try tap(ui.refs.hint_new_btn);
    try typeInto(ui.refs.hint_prefix_ta, "1wrong");
    try typeInto(ui.refs.hint_url_ta, "{raw}");
    try tap(ui.refs.hint_submit_btn);
    try expectMsg(.hint, "Prefix must start with a letter and contain only letters, digits, underscore or dash.");
    shot("03_hint_error");
    try tap(ui.tabButton(.memo)); // leave the form for another tab
    try tap(ui.tabButton(.hint)); // still in form mode
    try tap(ui.refs.hint_prefix_ta);
    lv.lv_textarea_set_text(ui.refs.hint_prefix_ta, "");
    try typeInto(ui.refs.hint_prefix_ta, "ddg");
    lv.lv_textarea_set_text(ui.refs.hint_url_ta, "");
    try typeInto(ui.refs.hint_url_ta, "https://duckduckgo.com/?q={q}");
    try tap(ui.refs.hint_submit_btn);
    try expectMsg(.hint, "Record has been saved.");
    shot("04_hint_list");

    // --- Memo: add via the form ---
    try tap(ui.tabButton(.memo));
    try tap(ui.refs.memo_new_btn);
    try tap(ui.refs.insert_asis_btn); // empty text
    try expectMsg(.memo, "You have left one or more fields empty.");
    try typeInto(ui.refs.insert_ta, "Zig and LVGL trial: café naïve über ÉÏÜ");
    shot("05_memo_form");
    try testEditMenu(ui.refs.insert_ta);
    try tap(ui.refs.insert_asis_btn);
    try expectMsg(.memo, "Record has been saved.");

    // with the prefix button ("ddg:" is the first hint by prefix order)
    try tap(ui.refs.memo_new_btn);
    try typeInto(ui.refs.insert_ta, "zig lvgl");
    try tap(ui.refs.insert_first_prefix_btn);
    try expectMsg(.memo, "Record has been saved.");
    try expectCount(start + 2);

    // Paste: the clipboard text becomes a new memo; an empty clipboard does not
    _ = sdl.SDL_SetClipboardText("");
    try tap(ui.refs.memo_paste_btn);
    try expectMsg(.memo, "The clipboard is empty.");
    try expectCount(start + 2);
    _ = sdl.SDL_SetClipboardText("  pasted from the clipboard\n");
    try tap(ui.refs.memo_paste_btn);
    try expectMsg(.memo, "Record has been saved.");
    try expectCount(start + 3);
    {
        const page = try db.memoPage(std.heap.page_allocator, "", 1);
        defer dbm.freeMemos(std.heap.page_allocator, page);
        if (!std.mem.eql(u8, page[0].body, "define: pasted from the clipboard")) {
            std.debug.print("test: FAIL, pasted memo '{s}'\n", .{page[0].body});
            return error.TestFailed;
        }
        if (!try db.memoDelete(page[0].id)) return error.TestFailed;
    }
    try tap(ui.tabButton(.today));
    try tap(ui.tabButton(.memo));
    shot("05b_memo_paste");

    // link click: first record (newest) is "ddg: zig lvgl"
    try tapAt(ui.refs.memo_first_body, 15); // on the link text (left side)
    if (!std.mem.eql(u8, ui.last_opened_url, "https://duckduckgo.com/?q=zig+lvgl")) {
        std.debug.print("test: FAIL, link '{s}'\n", .{ui.last_opened_url});
        return error.TestFailed;
    }
    try tap(ui.refs.hints_toggle_btn); // show prefixes
    shot("06_memo_list");

    // --- Many records: paging, search, delete and memory measurement ---
    const rounds = 4;
    const per_round = 50;
    var n: usize = 0;
    for (0..rounds) |r| {
        for (0..per_round) |_| {
            n += 1;
            try tap(ui.refs.memo_new_btn);
            var buf: [64]u8 = undefined;
            try typeInto(ui.refs.insert_ta, try std.fmt.bufPrint(&buf, "memo café {d}", .{n}));
            try tap(ui.refs.insert_asis_btn);
            try expectMsg(.memo, "Record has been saved.");
        }
        // next page, search, clear search
        try tap(ui.refs.memo_next_btn);
        try typeInto(ui.refs.memo_search_ta, "café 1");
        try tap(ui.refs.memo_search_btn);
        if (r == 0) shot("07_memo_search");
        lv.lv_textarea_set_text(ui.refs.memo_search_ta, "");
        try tap(ui.refs.memo_search_btn);
        // delete one record
        try tap(ui.refs.memo_first_delete_btn);
        if (r == 0) shot("08_memo_delete_confirm");
        try tap(ui.refs.confirm_yes_btn);
        try expectMsg(.memo, "Record has been deleted.");
        // other tabs
        try tap(ui.tabButton(.today));
        try tap(ui.tabButton(.hint));
        try tap(ui.tabButton(.memo));

        const expected = start + 2 + @as(i64, @intCast(n)) - @as(i64, @intCast(r + 1));
        try expectCount(expected);
        std.debug.print("test: after round {d}: RSS {d} kB, memo {d}\n", .{ r + 1, rssKb(), expected });
    }

    // --- Hint: edit and delete ---
    try tap(ui.tabButton(.hint));
    try tap(ui.refs.hint_first_edit_btn);
    try tap(ui.refs.hint_submit_btn);
    try expectMsg(.hint, "You have not changed the record.");
    try typeInto(ui.refs.hint_exp_ta, " (search)");
    try tap(ui.refs.hint_submit_btn);
    try expectMsg(.hint, "Record has been changed.");
    try tap(ui.refs.hint_first_delete_btn);
    try tap(ui.refs.confirm_yes_btn);
    try expectMsg(.hint, "Record has been deleted.");
    shot("09_hint_deleted");

    // Today: records 3, 9, 30 and 60 days old (directly into the database)
    const today0 = dbm.localDayStart(dbm.now());
    const ages = [_]i64{ 3, 9, 30, 60, 1, 2 }; // the 1- and 2-day-old ones must not appear
    for (ages) |d| {
        var buf: [64]u8 = undefined;
        try db.memoInsertAt(try std.fmt.bufPrint(&buf, "{d} days ago: time to review", .{d}), dbm.localDayStartBefore(today0, d));
    }
    try db.memoInsertAt("wiki: Zig (programming language)", dbm.localDayStartBefore(today0, 3));
    try tap(ui.tabButton(.info));
    shot("11_info");
    try tap(ui.tabButton(.today));
    const today_list = try db.memoToday(std.heap.page_allocator, dbm.now());
    defer dbm.freeMemos(std.heap.page_allocator, today_list);
    if (today_list.len != 5) {
        std.debug.print("test: FAIL, today list has {d} records\n", .{today_list.len});
        return error.TestFailed;
    }
    shot("10_today");

    // A card tapped in Today is not reminded today; the next reminder is another card.
    try tap(ui.refs.today_first_card);
    if (try db.memoNextReminder(std.heap.page_allocator, dbm.now())) |m| {
        defer dbm.freeMemo(std.heap.page_allocator, m);
        if (m.id == today_list[0].id) {
            std.debug.print("test: FAIL, card reviewed in Today was reminded\n", .{});
            return error.TestFailed;
        }
    }

    // Mouse wheel: via synthetic SDL events (no input sent to the X server)
    try tap(ui.tabButton(.memo));
    {
        var area: lv.lv_area_t = undefined;
        lv.lv_obj_get_coords(ui.refs.memo_first_body, &area);
        var ev: sdl.SDL_Event = std.mem.zeroes(sdl.SDL_Event);
        ev.type = sdl.SDL_EVENT_MOUSE_MOTION;
        ev.motion.x = @floatFromInt(area.x1 + 5);
        ev.motion.y = @floatFromInt(area.y1 + 5);
        try handleEvent(&ev);
        // Scrolled object: the memo text's first scrollable ancestor (the tab)
        var tab = lv.lv_obj_get_parent(ui.refs.memo_first_body);
        while (tab != null and !(lv.lv_obj_is_scrollable(tab) and lv.lv_obj_get_scroll_bottom(tab) > 0)) tab = lv.lv_obj_get_parent(tab);
        const before = lv.lv_obj_get_scroll_y(tab);
        ev = std.mem.zeroes(sdl.SDL_Event);
        ev.type = sdl.SDL_EVENT_MOUSE_WHEEL;
        ev.wheel.y = -3; // down
        try handleEvent(&ev);
        settle();
        const after = lv.lv_obj_get_scroll_y(tab);
        if (after <= before) {
            std.debug.print("test: FAIL, wheel did not scroll ({d} -> {d})\n", .{ before, after });
            return error.TestFailed;
        }
        shot("11b_wheel");

        // Back to top: shows once scrolled down, a tap scrolls to the top.
        lv.lv_obj_scroll_to_y(tab, lv.lv_obj_get_height(tab), false);
        settle();
        const top_btn = ui.topButton(.memo) orelse {
            std.debug.print("test: FAIL, back-to-top button not shown\n", .{});
            return error.TestFailed;
        };
        shot("11c_back_to_top");
        try tap(top_btn);
        var waited: u32 = 0;
        while (lv.lv_obj_get_scroll_y(tab) > 0 and waited < 2000) : (waited += 20) {
            sdl.SDL_Delay(20);
            settle();
        }
        if (lv.lv_obj_get_scroll_y(tab) != 0 or ui.topButton(.memo) != null) {
            std.debug.print("test: FAIL, back to top (scroll {d})\n", .{lv.lv_obj_get_scroll_y(tab)});
            return error.TestFailed;
        }
    }

    // Window size and scale change
    try resizeDisplay(@intFromFloat(800 * uiScale()), @intFromFloat(500 * uiScale()));
    settle();
    shot("12_landscape");
    try resizeDisplay(@intFromFloat(base_w * uiScale()), @intFromFloat(base_h * uiScale()));
    try applyScale(uiScale() * 1.5);
    try tap(ui.tabButton(.memo));
    try tap(ui.refs.memo_new_btn);
    try typeInto(ui.refs.insert_ta, "scale changed");
    try tap(ui.refs.insert_asis_btn);
    try expectMsg(.memo, "Record has been saved.");
    shot("13_scale");
    std.debug.print("test: ok\n", .{});
}

// ---------------------------------------------------------------------------
// Reminder

/// Called by Android's ReminderReceiver (separate process, every 10 minutes)
/// via src/android_helpers.c. During daytime hours, takes the first memo due
/// for review today that has not been reminded yet and marks it as reminded.
/// The text and link ("" if none) are written to the buffers as
/// null-terminated strings. Returns 1 if there is a reminder, 0 if not, -1 on error.
export fn repeto_next_reminder(path: [*:0]const u8, id: *i64, text_buf: [*]u8, text_cap: usize, url_buf: [*]u8, url_cap: usize) c_int {
    const t = dbm.now();
    if (!textm.inReminderHours(dbm.localHour(t))) return 0;
    var arena = std.heap.ArenaAllocator.init(std.heap.c_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var rdb = dbm.Db.open(path) catch return -1;
    defer rdb.close();
    const m = (rdb.memoNextReminder(a, t) catch return -1) orelse return 0;
    const hints = rdb.hintList(a) catch return -1;
    const r = textm.reminderText(a, m.body, hints) catch return -1;
    id.* = m.id;
    copyUtf8Z(text_buf[0..text_cap], r.text);
    const url = r.url orelse "";
    // A link that does not fit is not truncated; it is omitted.
    copyUtf8Z(url_buf[0..url_cap], if (url.len < url_cap) url else "");
    return 1;
}

/// Copies at most dst.len - 1 bytes (cutting at a UTF-8 character boundary) and appends 0.
fn copyUtf8Z(dst: []u8, src: []const u8) void {
    var n = @min(src.len, dst.len - 1);
    if (n < src.len) {
        while (n > 0 and (src[n] & 0xC0) == 0x80) n -= 1;
    }
    @memcpy(dst[0..n], src[0..n]);
    dst[n] = 0;
}
