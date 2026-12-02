const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // Android: -Dtarget=aarch64-linux-android.24 -Dndk=<NDK yolu> ve --libc <dosya>
    // (bkz. android/build_native.sh). Uygulama libmain.so, SDL libSDL3.so olur.
    const is_android = target.result.abi.isAndroid();
    const android = if (is_android) androidPaths(b, target.result) else null;
    const pic: ?bool = if (is_android) true else null;

    // SDL3 (allyourcodebase/SDL paketi)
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
        // SDL paketi Android sistem kütüphanelerini kendisi bağlamıyor.
        const sdl_lib = sdl_dep.artifact("SDL3");
        // Android APK'ya yalnızca lib*.so adlı dosyalar girer ve SDL'in Java
        // tarafı "libSDL3.so" yükler; sürüm eki (libSDL3.so.0) olmamalı.
        sdl_lib.version = null;
        sdl_lib.setLibCFile(a.libc_file);
        sdl_lib.link_z_max_page_size = 16384; // Android 15+ 16 KB bellek sayfası
        sdl_lib.root_module.addLibraryPath(a.lib);
        for ([_][]const u8{ "log", "android", "EGL", "GLESv2", "OpenSLES", "dl", "m" }) |name|
            sdl_lib.root_module.linkSystemLibrary(name, .{});
    }

    // LVGL kaynakları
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

    // Zig'den erişilemeyen LVGL alanları için C yardımcıları
    lvgl_lib.root_module.addCSourceFile(.{
        .file = b.path("src/lv_helpers.c"),
        .flags = &.{ "-std=gnu11", "-DLV_CONF_INCLUDE_SIMPLE", "-Wno-gcc-install-dir-libstdcxx" },
    });

    // lvgl.h -> Zig (deneme: @cImport yerine addTranslateC)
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

    // Veri katmanı
    const db_module = b.createModule(.{
        .root_source_file = b.path("src/db.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{.{ .name = "c", .module = c_module }},
    });
    db_module.linkLibrary(sqlite_lib);

    // Gösterim mantığı (hint linkleri, vurgu, tarih)
    const text_module = b.createModule(.{
        .root_source_file = b.path("src/text.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "db", .module = db_module }},
    });

    const db_tests = b.addTest(.{ .root_module = db_module });
    const text_tests = b.addTest(.{ .root_module = text_module });
    const test_step = b.step("test", "Testleri çalıştır");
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
        // Android'e özgü SDL fonksiyonları (SDL_SendAndroidBackButton vb.)
        tc.defineCMacro("__ANDROID__", "1");
        break :blk translatedModule(b, tc, target, optimize);
    } else sdl_dep.module("sdl3");

    // Ekranlar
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
    // İkonlar: LVGL'nin LV_SYMBOL_* kodları Font Awesome kodlarıyla aynı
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
            .{ .name = "ui", .module = ui_module },
        },
    });
    main_module.linkLibrary(lvgl_lib);
    if (is_android) {
        // linkLibrary paylaşımlı kütüphanenin derleme klasörünü (.zig-cache/...)
        // RUNPATH olarak yazıyor; telefonda geçersiz olduğu için Android
        // yükleyicisi uyarı basıyor. Dosya olarak bağlanınca RUNPATH eklenmez.
        main_module.addObjectFile(sdl_dep.artifact("SDL3").getEmittedBin());
    } else {
        main_module.linkLibrary(sdl_dep.artifact("SDL3"));
    }

    if (android) |a| {
        // SDL'in Java tarafı (SDLActivity) libSDL3.so ve libmain.so'yu yükler,
        // sonra libmain.so içindeki SDL_main'i çağırır.
        main_module.addLibraryPath(a.lib);
        // Java tarafına (RepetoActivity) JNI köprüsü
        main_module.addCSourceFile(.{ .file = b.path("src/android_helpers.c") });
        main_module.addIncludePath(sdl_dep.builder.dependency("sdl", .{}).path("include"));
        for ([_][]const u8{ "log", "android", "m" }) |name| main_module.linkSystemLibrary(name, .{});
        const lib = b.addLibrary(.{ .name = "main", .linkage = .dynamic, .root_module = main_module });
        lib.setLibCFile(a.libc_file);
        // Android 15+ 16 KB bellek sayfası: x86_64'te varsayılan 4 KB hizalama
        lib.link_z_max_page_size = 16384;
        b.installArtifact(lib);
        b.installArtifact(sdl_dep.artifact("SDL3"));
        return;
    }

    const exe = b.addExecutable(.{ .name = "repeto", .root_module = main_module });
    b.installArtifact(exe);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    const run_step = b.step("run", "Uygulamayı çalıştır");
    run_step.dependOn(&run_cmd.step);
}

const AndroidPaths = struct {
    include: std.Build.LazyPath,
    arch_include: std.Build.LazyPath,
    lib: std.Build.LazyPath,
    /// Zig'e NDK'nın C kütüphanesini (bionic) gösteren ayar dosyası
    libc_file: std.Build.LazyPath,

};

/// C başlıklarını Zig'e çevirme hedefi.
///
/// Android'de başlıklar masaüstü (x86_64 Linux) hedefi için çevrilir: Zig'in
/// C çevirmeni (Aro) Android hedefinde de /usr/include'u (glibc) ekliyor ve
/// bunu build.zig'den kapatmanın yolu yok. x86_64 Linux ile aarch64/x86_64
/// Android aynı veri modelini (LP64) kullandığı için yapı düzenleri ve
/// fonksiyon imzaları aynıdır; farklı olan va_list alan fonksiyonları
/// kullanmıyoruz. Çıkan Zig dosyası Android hedefiyle derlenir.
fn translateTarget(b: *std.Build, target: std.Build.ResolvedTarget) std.Build.ResolvedTarget {
    return if (target.result.abi.isAndroid()) b.graph.host else target;
}

/// Çevrilmiş başlıklardan, asıl hedef için derlenecek bir modül oluşturur.
fn translatedModule(b: *std.Build, tc: *std.Build.Step.TranslateC, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Module {
    if (!target.result.abi.isAndroid()) return tc.createModule();
    return b.createModule(.{ .root_source_file = tc.getOutput(), .target = target, .optimize = optimize });
}

/// NDK sysroot'undaki başlık ve kütüphane klasörleri (-Dndk=<NDK yolu>).
fn androidPaths(b: *std.Build, t: std.Target) AndroidPaths {
    const ndk = b.option([]const u8, "ndk", "Android NDK yolu") orelse @panic("Android için -Dndk=<NDK yolu> gerekli");
    const sysroot = b.pathJoin(&.{ ndk, "toolchains/llvm/prebuilt/linux-x86_64/sysroot" });
    const triple = switch (t.cpu.arch) {
        .aarch64 => "aarch64-linux-android",
        .x86_64 => "x86_64-linux-android",
        else => @panic("desteklenmeyen Android mimarisi"),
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

/// LVGL'nin src/ altındaki tüm .c dosyalarını bulur.
fn findLvglSources(b: *std.Build, src_dir_path: []const u8) []const []const u8 {
    var dir = std.Io.Dir.cwd().openDir(b.graph.io, src_dir_path, .{ .iterate = true }) catch
        @panic("LVGL src dizini açılamadı");
    defer dir.close(b.graph.io);

    var walker = dir.walk(b.graph.arena) catch @panic("OOM");
    defer walker.deinit();

    var list: std.ArrayList([]const u8) = .empty;
    while (walker.next(b.graph.io) catch @panic("LVGL src taranamadı")) |entry| {
        if (entry.kind == .file and std.mem.endsWith(u8, entry.path, ".c")) {
            list.append(b.graph.arena, b.fmt("src/{s}", .{entry.path})) catch @panic("OOM");
        }
    }
    return list.items;
}
