const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // Android: -Dtarget=aarch64-linux-android.24 -Dndk=<NDK path> and --libc <file>
    // (see android/build_native.sh). The app becomes libmain.so, SDL becomes libSDL3.so.
    const is_android = target.result.abi.isAndroid();
    const android = if (is_android) androidPaths(b, target.result) else null;
    const pic: ?bool = if (is_android) true else null;

    // SDL3 (allyourcodebase/SDL package)
    const sdl_dep = if (android) |a| b.dependency("sdl", .{
        .target = target,
        .optimize = optimize,
        .linkage = std.builtin.LinkMode.dynamic,
        .include_path = a.include,
        .library_path = a.lib,
    }) else b.dependency("sdl", .{
        .target = target,
        .optimize = optimize,
    });
    if (android) |a| {
        // The SDL package doesn't link the Android system libraries itself.
        const sdl_lib = sdl_dep.artifact("SDL3");
        // Only files named lib*.so go into the Android APK, and SDL's Java
        // side loads "libSDL3.so"; there must be no version suffix (libSDL3.so.0).
        sdl_lib.version = null;
        sdl_lib.setLibCFile(a.libc_file);
        sdl_lib.link_z_max_page_size = 16384; // Android 15+ 16 KB memory pages
        sdl_lib.root_module.addLibraryPath(a.lib);
        for ([_][]const u8{ "log", "android", "EGL", "GLESv2", "OpenSLES", "dl", "m" }) |name|
            sdl_lib.root_module.linkSystemLibrary(name, .{});
    }

    // LVGL sources
    const lvgl_dep = b.dependency("lvgl", .{});

    const lvgl_lib = b.addLibrary(.{
        .name = "lvgl",
        .linkage = .static,
        .root_module = b.createModule(.{
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .pic = pic,
        }),
    });
    lvgl_lib.root_module.addIncludePath(b.path("lvconf"));
    lvgl_lib.root_module.addIncludePath(lvgl_dep.path(""));
    lvgl_lib.root_module.addCSourceFiles(.{
        .root = lvgl_dep.path(""),
        .files = findLvglSources(b, b.pathJoin(&.{
            lvgl_dep.builder.root.root_dir.path orelse ".",
            lvgl_dep.builder.root.sub_path,
            "src",
        })),
        .flags = &.{ "-std=gnu11", "-DLV_CONF_INCLUDE_SIMPLE", "-Wno-gcc-install-dir-libstdcxx" },
    });

    // C helpers for LVGL fields that Zig can't access
    lvgl_lib.root_module.addCSourceFile(.{
        .file = b.path("src/lv_helpers.c"),
        .flags = &.{ "-std=gnu11", "-DLV_CONF_INCLUDE_SIMPLE", "-Wno-gcc-install-dir-libstdcxx" },
    });

    // lvgl.h -> Zig (experiment: addTranslateC instead of @cImport)
    const lvgl_c = b.addTranslateC(.{
        .root_source_file = lvgl_dep.path("lvgl.h"),
        .target = translateTarget(b, target),
        .optimize = optimize,
    });
    lvgl_c.addIncludePath(b.path("lvconf"));
    lvgl_c.addIncludePath(lvgl_dep.path(""));
    lvgl_c.defineCMacro("LV_CONF_INCLUDE_SIMPLE", null);
    if (android) |a| lvgl_lib.setLibCFile(a.libc_file);

    // SQLite (amalgamation)
    const sqlite_dep = b.dependency("sqlite", .{});
    const sqlite_lib = b.addLibrary(.{
        .name = "sqlite3",
        .linkage = .static,
        .root_module = b.createModule(.{
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .pic = pic,
        }),
    });
    sqlite_lib.root_module.addCSourceFile(.{
        .file = sqlite_dep.path("sqlite3.c"),
        .flags = &.{
            "-DSQLITE_DQS=0",
            "-DSQLITE_THREADSAFE=0",
            "-DSQLITE_OMIT_LOAD_EXTENSION",
            "-DSQLITE_DEFAULT_FOREIGN_KEYS=1",
            "-Wno-gcc-install-dir-libstdcxx",
        },
    });
    sqlite_lib.root_module.addCSourceFile(.{ .file = b.path("src/sqlite_helpers.c"), .flags = &.{"-Wno-gcc-install-dir-libstdcxx"} });
    sqlite_lib.root_module.addIncludePath(sqlite_dep.path(""));

    // time.h + sqlite3.h -> Zig
    const c_mod = b.addTranslateC(.{
        .root_source_file = b.path("src/c.h"),
        .target = translateTarget(b, target),
        .optimize = optimize,
    });
    c_mod.addIncludePath(sqlite_dep.path(""));
    if (android) |a| sqlite_lib.setLibCFile(a.libc_file);
    const c_module = translatedModule(b, c_mod, target, optimize);

    // Data layer
    const db_module = b.createModule(.{
        .root_source_file = b.path("src/db.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{.{ .name = "c", .module = c_module }},
    });
    db_module.linkLibrary(sqlite_lib);

    // Display logic (hint links, highlighting, dates)
    const text_module = b.createModule(.{
        .root_source_file = b.path("src/text.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "db", .module = db_module }},
    });

    const db_tests = b.addTest(.{ .root_module = db_module });
    const text_tests = b.addTest(.{ .root_module = text_module });
    const test_step = b.step("test", "Run the tests");
    test_step.dependOn(&b.addRunArtifact(db_tests).step);
    test_step.dependOn(&b.addRunArtifact(text_tests).step);

    const lvgl_module = translatedModule(b, lvgl_c, target, optimize);
    const sdl_module = if (is_android) blk: {
        const tc = b.addTranslateC(.{
            .root_source_file = b.path("src/sdl_android.h"),
            .target = translateTarget(b, target),
            .optimize = optimize,
        });
        tc.addIncludePath(sdl_dep.builder.dependency("sdl", .{}).path("include"));
        // Android-specific SDL functions (SDL_SendAndroidBackButton etc.)
        tc.defineCMacro("__ANDROID__", "1");
        break :blk translatedModule(b, tc, target, optimize);
    } else sdl_dep.module("sdl3");

    // Screens
    const ui_module = b.createModule(.{
        .root_source_file = b.path("src/ui.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "lvgl", .module = lvgl_module },
            .{ .name = "sdl3", .module = sdl_module },
            .{ .name = "db", .module = db_module },
            .{ .name = "text", .module = text_module },
            .{ .name = "info", .module = b.createModule(.{ .root_source_file = b.path("src/info.zig"), .target = target, .optimize = optimize }) },
        },
    });

    ui_module.addAnonymousImport("font_regular", .{ .root_source_file = b.path("assets/Montserrat-Regular.ttf") });
    ui_module.addAnonymousImport("font_semibold", .{ .root_source_file = b.path("assets/Montserrat-SemiBold.ttf") });
    // Icons: LVGL's LV_SYMBOL_* codes match the Font Awesome codes
    ui_module.addAnonymousImport("font_icons", .{ .root_source_file = b.path("assets/FontAwesome-Solid-900.ttf") });

    const main_module = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .pic = pic,
        .imports = &.{
            .{ .name = "sdl3", .module = sdl_module },
            .{ .name = "lvgl", .module = lvgl_module },
            .{ .name = "db", .module = db_module },
            .{ .name = "text", .module = text_module },
            .{ .name = "ui", .module = ui_module },
        },
    });
    main_module.linkLibrary(lvgl_lib);
    if (is_android) {
        // linkLibrary writes the shared library's build folder (.zig-cache/...)
        // as RUNPATH; it is invalid on the phone, so the Android loader prints
        // a warning. Linking it as a file adds no RUNPATH.
        main_module.addObjectFile(sdl_dep.artifact("SDL3").getEmittedBin());
    } else {
        main_module.linkLibrary(sdl_dep.artifact("SDL3"));
    }

    if (android) |a| {
        // SDL's Java side (SDLActivity) loads libSDL3.so and libmain.so,
        // then calls SDL_main in libmain.so.
        main_module.addLibraryPath(a.lib);
        // JNI bridge to the Java side (RepetoActivity)
        main_module.addCSourceFile(.{ .file = b.path("src/android_helpers.c") });
        main_module.addIncludePath(sdl_dep.builder.dependency("sdl", .{}).path("include"));
        for ([_][]const u8{ "log", "android", "m" }) |name| main_module.linkSystemLibrary(name, .{});
        const lib = b.addLibrary(.{ .name = "main", .linkage = .dynamic, .root_module = main_module });
        lib.setLibCFile(a.libc_file);
        // Android 15+ 16 KB memory pages: x86_64 defaults to 4 KB alignment
        lib.link_z_max_page_size = 16384;
        b.installArtifact(lib);
        b.installArtifact(sdl_dep.artifact("SDL3"));
        return;
    }

    const exe = b.addExecutable(.{ .name = "repeto", .root_module = main_module });
    b.installArtifact(exe);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    const run_step = b.step("run", "Run the app");
    run_step.dependOn(&run_cmd.step);
}

const AndroidPaths = struct {
    include: std.Build.LazyPath,
    arch_include: std.Build.LazyPath,
    lib: std.Build.LazyPath,
    /// Config file pointing Zig at the NDK's C library (bionic)
    libc_file: std.Build.LazyPath,

};

/// Target for translating C headers to Zig.
///
/// On Android, headers are translated for the desktop (x86_64 Linux) target:
/// Zig's C translator (Aro) adds /usr/include (glibc) even for the Android
/// target, and there is no way to turn that off from build.zig. x86_64 Linux
/// and aarch64/x86_64 Android share the same data model (LP64), so struct
/// layouts and function signatures match; we don't use the functions that
/// differ (those taking va_list). The resulting Zig file is compiled for the
/// Android target.
fn translateTarget(b: *std.Build, target: std.Build.ResolvedTarget) std.Build.ResolvedTarget {
    return if (target.result.abi.isAndroid()) b.graph.host else target;
}

/// Creates a module from the translated headers, compiled for the real target.
fn translatedModule(b: *std.Build, tc: *std.Build.Step.TranslateC, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Module {
    if (!target.result.abi.isAndroid()) return tc.createModule();
    return b.createModule(.{ .root_source_file = tc.getOutput(), .target = target, .optimize = optimize });
}

/// Header and library folders in the NDK sysroot (-Dndk=<NDK path>).
fn androidPaths(b: *std.Build, t: std.Target) AndroidPaths {
    const ndk = b.option([]const u8, "ndk", "Android NDK path") orelse @panic("-Dndk=<NDK path> is required for Android");
    const sysroot = b.pathJoin(&.{ ndk, "toolchains/llvm/prebuilt/linux-x86_64/sysroot" });
    const triple = switch (t.cpu.arch) {
        .aarch64 => "aarch64-linux-android",
        .x86_64 => "x86_64-linux-android",
        else => @panic("unsupported Android architecture"),
    };
    const api = t.os.version_range.linux.android;
    const include = b.pathJoin(&.{ sysroot, "usr/include" });
    const arch_include = b.fmt("{s}/{s}", .{ include, triple });
    const lib = b.fmt("{s}/usr/lib/{s}/{d}", .{ sysroot, triple, api });
    const libc_txt = b.fmt(
        \\include_dir={s}
        \\sys_include_dir={s}
        \\crt_dir={s}
        \\msvc_lib_dir=
        \\kernel32_lib_dir=
        \\darwin_sdk_dir=
        \\cc_dir={s}
        \\
    , .{ include, arch_include, lib, lib });
    const wf = b.addWriteFiles();
    return .{
        .include = .{ .cwd_relative = include },
        .arch_include = .{ .cwd_relative = arch_include },
        .lib = .{ .cwd_relative = lib },
        .libc_file = wf.add("android-libc.txt", libc_txt),
    };
}

/// Finds all .c files under LVGL's src/.
fn findLvglSources(b: *std.Build, src_dir_path: []const u8) []const []const u8 {
    var dir = std.Io.Dir.cwd().openDir(b.graph.io, src_dir_path, .{ .iterate = true }) catch
        @panic("could not open LVGL src directory");
    defer dir.close(b.graph.io);

    var walker = dir.walk(b.graph.arena) catch @panic("OOM");
    defer walker.deinit();

    var list: std.ArrayList([]const u8) = .empty;
    while (walker.next(b.graph.io) catch @panic("could not scan LVGL src")) |entry| {
        if (entry.kind == .file and std.mem.endsWith(u8, entry.path, ".c")) {
            list.append(b.graph.arena, b.fmt("src/{s}", .{entry.path})) catch @panic("OOM");
        }
    }
    return list.items;
}
