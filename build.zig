const std = @import("std");

const linux_targets = [_][]const u8{ "x86_64-linux-musl", "aarch64-linux-musl", "riscv64-linux-musl" };
const windows_targets = [_][]const u8{ "x86_64-windows-gnu", "aarch64-windows-gnu", "x86-windows-gnu" };
const mac_targets = [_][]const u8{ "x86_64-macos.11.0", "aarch64-macos.11.0" };
const docs = [_][]const u8{ "README.md", "LICENSE.txt", "package/COPYING.txt", "fonts/OFL.txt" };

const version = blk: {
    const text = @embedFile("build.zig.zon");
    const from = std.mem.indexOf(u8, text, ".version = \"").? + 12;
    break :blk text[from..std.mem.indexOfScalarPos(u8, text, from, '"').?];
};

var freetype: []const u8 = "";

pub fn build(b: *std.Build) void {
    const optimize = b.option(std.builtin.OptimizeMode, "optimize", "ReleaseSafe by default") orelse .ReleaseSafe;
    freetype = b.option([]const u8, "freetype", "FreeType sources, for Windows and macOS ($ZDOS_PORTS_SRC/freetype by default)") orelse
        b.pathJoin(&.{ b.graph.env_map.get("ZDOS_PORTS_SRC") orelse "..", "freetype" });
    const own = b.dest_dir == null and std.mem.eql(u8, b.install_prefix, b.pathFromRoot("zig-out"));
    if (own) b.resolveInstallPrefix(b.pathFromRoot("build"), .{});
    const packer = Packer.init(b, if (own) "../dist" else "dist");
    const dist = b.step("dist", "Packages for every system, into dist/");
    dist.dependOn(packer.sumsFile());

    const native = b.step("native", "Only for this system, into build/");
    const host = b.graph.host;
    const ends = if (host.result.os.tag == .windows) ".exe" else "";
    native.dependOn(&b.addInstallFile(server(b, host, optimize), b.fmt("p9srv{s}", .{ends})).step);
    native.dependOn(&b.addInstallFile(client(b, host, optimize), b.fmt("p9client{s}", .{ends})).step);
    if (host.result.os.tag == .linux) native.dependOn(&b.addInstallFile(mount(b, host, optimize), "p9mount").step);
    b.getInstallStep().dependOn(native);

    const linux = b.step("linux", "All three for Linux (x86-64, ARM, RISC-V)");
    for (linux_targets) |t| {
        const target = parse(b, t);
        const system = t[0 .. t.len - "-musl".len];
        const pack = packer.pack(system);
        packer.place(linux, pack, server(b, target, optimize), "p9srv", system);
        packer.place(linux, pack, mount(b, target, optimize), "p9mount", system);
        const gnu = parse(b, b.fmt("{s}-gnu.2.28", .{system}));
        packer.place(linux, pack, client(b, gnu, optimize), "p9client", system);
    }

    const windows = b.step("windows", "Both for Windows (x86-64, ARM, x86)");
    for (windows_targets) |t| {
        const target = parse(b, t);
        const system = t[0 .. t.len - "-gnu".len];
        const pack = packer.pack(system);
        packer.place(windows, pack, server(b, target, optimize), "p9srv.exe", system);
        packer.place(windows, pack, client(b, target, optimize), "p9client.exe", system);
    }

    const mac = b.step("mac", "Both for macOS (Intel, Apple silicon)");
    for (mac_targets) |t| {
        const target = parse(b, t);
        const system = t[0 .. t.len - ".11.0".len];
        const pack = packer.pack(system);
        packer.place(mac, pack, server(b, target, optimize), "p9srv", system);
        const exe = client(b, target, optimize);
        bundle(b, mac, exe, system);
        bundle(b, pack, exe, packer.path(system));
    }
    for ([_]*std.Build.Step{ linux, windows, mac }) |s| b.getInstallStep().dependOn(s);
}

fn parse(b: *std.Build, target: []const u8) std.Build.ResolvedTarget {
    return b.resolveTargetQuery(std.Target.Query.parse(.{ .arch_os_abi = target }) catch unreachable);
}

fn server(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) std.Build.LazyPath {
    const os = target.result.os.tag;
    const m = module(b, "src/p9srv.zig", target, optimize);
    if (os != .linux and os != .windows) m.link_libc = true;
    return b.addExecutable(.{ .name = "p9srv", .root_module = m }).getEmittedBin();
}

fn mount(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) std.Build.LazyPath {
    return b.addExecutable(.{ .name = "p9mount", .root_module = module(b, "src/p9mount.zig", target, optimize) }).getEmittedBin();
}

fn client(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) std.Build.LazyPath {
    const m = module(b, "src/p9client.zig", target, optimize);
    m.link_libc = true;
    m.addAnonymousImport("abi", .{ .root_source_file = b.path("src/zdos/abi.zig") });
    m.addAnonymousImport("app_icon", .{ .root_source_file = b.path("icon/p9client.bgra") });
    m.addAnonymousImport("inter", .{ .root_source_file = b.path("fonts/Inter-var_opsz_wght.ttf") });
    m.addAnonymousImport("inter_italic", .{ .root_source_file = b.path("fonts/Inter-Italic-var_opsz_wght.ttf") });
    const exe = b.addExecutable(.{ .name = "p9client", .root_module = m });
    switch (target.result.os.tag) {
        .windows => {
            exe.subsystem = .Windows;
            const files = b.addWriteFiles();
            _ = files.addCopyFile(b.path("icon/p9client.ico"), "p9client.ico");
            exe.addWin32ResourceFile(.{ .file = files.add("p9client.rc", "1 ICON \"p9client.ico\"\n") });
            for ([_][]const u8{ "user32", "gdi32", "shell32", "advapi32", "ole32", "dwmapi", "ws2_32" }) |l| m.linkSystemLibrary(l, .{});
            addFreeType(b, m);
        },
        .macos => addFreeType(b, m),
        else => |os| if (os == .linux and !target.query.isNative()) {
            for ([_][]const u8{ "X11", "Xext" }) |l| m.addObjectFile(standIn(b, target, l));
        } else {
            for ([_][]const u8{ "libX11.so", "libXext.so" }) |l| {
                const path = library(b, l);
                m.addObjectFile(.{ .cwd_relative = path });
                if (os != .linux) if (std.fs.path.dirname(path)) |d| m.addRPath(.{ .cwd_relative = d });
            }
            exe.linker_allow_shlib_undefined = true; // libX11 is of the newer glibc
        },
    }
    return exe.getEmittedBin();
}

fn module(b: *std.Build, root: []const u8, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Module {
    const m = b.createModule(.{ .root_source_file = b.path(root), .target = target, .optimize = optimize, .strip = optimize != .Debug });
    const options = b.addOptions();
    options.addOption([]const u8, "version", version);
    m.addOptions("build_options", options);
    return m;
}

fn bundle(b: *std.Build, step: *std.Build.Step, bin: std.Build.LazyPath, folder: []const u8) void {
    const app: std.Build.InstallDir = .{ .custom = b.fmt("{s}/P9client.app/Contents", .{folder}) };
    const list = std.mem.replaceOwned(u8, b.allocator, @embedFile("icon/Info.plist"), "$VERSION", version) catch @panic("OOM");
    step.dependOn(&b.addInstallFileWithDir(b.addWriteFiles().add("Info.plist", list), app, "Info.plist").step);
    step.dependOn(&b.addInstallFileWithDir(b.path("icon/p9client.icns"), app, "Resources/p9client.icns").step);
    step.dependOn(&b.addInstallFileWithDir(bin, app, "MacOS/p9client").step);
}

// PACKAGES

const Packer = struct {
    b: *std.Build,
    folder: []const u8,
    sums: *std.Build.Step.Run,

    fn init(b: *std.Build, folder: []const u8) Packer {
        const sums = b.addSystemCommand(if (b.graph.host.result.os.tag == .macos) &.{ "shasum", "-a", "256" } else &.{"sha256sum"});
        sums.setCwd(.{ .cwd_relative = b.getInstallPath(.{ .custom = folder }, "") });
        sums.has_side_effects = true; // its arguments don't show changed archives
        return .{ .b = b, .folder = folder, .sums = sums };
    }
    fn path(p: Packer, system: []const u8) []const u8 {
        return p.b.fmt("{s}/p9stack-{s}-{s}", .{ p.folder, version, system });
    }
    fn place(p: Packer, step: *std.Build.Step, packed_: *std.Build.Step, bin: std.Build.LazyPath, name: []const u8, system: []const u8) void {
        step.dependOn(&p.b.addInstallFile(bin, p.b.fmt("{s}/{s}", .{ system, name })).step);
        packed_.dependOn(&p.b.addInstallFile(bin, p.b.fmt("{s}/{s}", .{ p.path(system), name })).step);
    }
    fn pack(p: Packer, system: []const u8) *std.Build.Step {
        const b = p.b;
        const package = std.fs.path.basename(p.path(system));
        const windows = std.mem.endsWith(u8, system, "windows");
        const archive = b.fmt("{s}{s}", .{ package, if (windows) ".zip" else ".tar.gz" });
        // macOS and the BSDs have BSD tar; -FS also removes entries that are gone from the folder:
        const run = b.addSystemCommand(if (windows)
            &.{ "zip", "-qrFS", archive, package }
        else if (b.graph.host.result.os.tag != .linux)
            &.{ "tar", "--uid", "0", "--gid", "0", "--numeric-owner", "-czf", archive, package }
        else
            &.{ "tar", "--owner=0", "--group=0", "--numeric-owner", "-czf", archive, package });
        run.setCwd(.{ .cwd_relative = b.getInstallPath(.{ .custom = p.folder }, "") });
        for (docs) |d| run.step.dependOn(&b.addInstallFile(b.path(d), b.fmt("{s}/{s}", .{ p.path(system), std.fs.path.basename(d) })).step);
        p.sums.addArg(archive);
        const remove = b.addRemoveDirTree(.{ .cwd_relative = b.getInstallPath(.{ .custom = p.folder }, package) });
        remove.step.dependOn(&run.step);
        p.sums.step.dependOn(&remove.step);
        return &run.step;
    }
    fn sumsFile(p: Packer) *std.Build.Step {
        return &p.b.addInstallFileWithDir(p.sums.captureStdOut(), .{ .custom = p.folder }, "SHA256SUMS").step;
    }
};

// LIBRARIES

fn addFreeType(b: *std.Build, m: *std.Build.Module) void {
    const names = b.addWriteFiles();
    m.addIncludePath(names.add("freetype_names.h", typeNames(b)).dirname());
    _ = names.add("own_modules.h", "FT_USE_MODULE( FT_Module_Class, autofit_module_class )\nFT_USE_MODULE( FT_Driver_ClassRec, tt_driver_class )\nFT_USE_MODULE( FT_Driver_ClassRec, cff_driver_class )\nFT_USE_MODULE( FT_Module_Class, psaux_module_class )\nFT_USE_MODULE( FT_Module_Class, psnames_module_class )\nFT_USE_MODULE( FT_Module_Class, pshinter_module_class )\nFT_USE_MODULE( FT_Module_Class, sfnt_module_class )\nFT_USE_MODULE( FT_Renderer_Class, ft_smooth_renderer_class )\nFT_USE_MODULE( FT_Renderer_Class, ft_raster1_renderer_class )\n");
    m.addCSourceFile(.{ .file = b.path("src/freetype.c"), .flags = &.{"-w"} });
    m.addIncludePath(.{ .cwd_relative = b.pathJoin(&.{ freetype, "include" }) });
    const flags = [_][]const u8{ "-O2", "-DFT2_BUILD_LIBRARY", "-DFT_CONFIG_MODULES_H=<own_modules.h>", "-w" };
    const parts = [_][]const u8{ "autofit/autofit", "base/ftbase", "base/ftbbox", "base/ftbitmap", "base/ftdebug", "base/ftfstype", "base/ftgasp", "base/ftglyph", "base/ftinit", "base/ftmm", "base/ftpatent", "base/ftstroke", "base/ftsynth", "base/ftsystem", "base/fttype1", "base/ftwinfnt", "base/ftgxval", "base/ftotval", "base/ftcid", "base/ftbdf", "base/ftpfr", "sfnt/sfnt", "truetype/truetype", "cff/cff", "psaux/psaux", "psnames/psnames", "pshinter/pshinter", "smooth/smooth", "raster/raster", "type1/type1", "cid/type1cid", "pfr/pfr", "type42/type42", "winfonts/winfnt", "pcf/pcf", "bdf/bdf", "sdf/sdf", "svg/svg", "gzip/ftgzip", "lzw/ftlzw", "bzip2/ftbzip2", "cache/ftcache" };
    for (parts) |p| m.addCSourceFile(.{ .file = .{ .cwd_relative = b.fmt("{s}/src/{s}.c", .{ freetype, p }) }, .flags = &flags });
}

fn typeNames(b: *std.Build) []const u8 {
    const text = @embedFile("src/zdos/freetype.zig");
    const from = std.mem.indexOf(u8, text, "pub const names = ").?;
    const list = text[from..std.mem.indexOfPos(u8, text, from, "};").?];
    var out = std.ArrayList(u8).init(b.allocator);
    var it = std.mem.tokenizeScalar(u8, list, '"');
    while (it.next()) |w| if (std.mem.startsWith(u8, w, "FT")) out.writer().print("T({s})\n", .{w}) catch @panic("OOM");
    return out.items;
}

// Only the names, to link with: the system has the library
fn standIn(b: *std.Build, target: std.Build.ResolvedTarget, name: []const u8) std.Build.LazyPath {
    var out = std.ArrayList(u8).init(b.allocator);
    var it = std.mem.splitSequence(u8, @embedFile("src/zdos/x11.zig"), "extern fn ");
    _ = it.next();
    while (it.next()) |f| {
        const n = f[0..std.mem.indexOfScalar(u8, f, '(').?];
        if (n[0] != 'X' or std.mem.startsWith(u8, n, "XShm") != std.mem.eql(u8, name, "Xext")) continue;
        out.writer().print("export fn {s}() void {{}}\n", .{n}) catch @panic("OOM");
    }
    const lib = b.addSharedLibrary(.{ .name = name, .root_source_file = b.addWriteFiles().add("names.zig", out.items), .target = target, .optimize = .ReleaseSmall, .version = .{ .major = 6, .minor = 0, .patch = 0 } });
    return lib.getEmittedBin();
}

fn library(b: *std.Build, name: []const u8) []const u8 {
    const arch = @tagName(b.graph.host.result.cpu.arch);
    for ([_][]const u8{ "", ".6" }) |end| for ([_][]const u8{ "/usr/lib64", b.fmt("/usr/lib/{s}-linux-gnu", .{arch}), "/usr/lib", "/usr/local/lib", "/usr/X11R7/lib" }) |d| {
        const p = b.fmt("{s}/{s}{s}", .{ d, name, end });
        if (std.fs.cwd().access(p, .{})) |_| return p else |_| {}
    };
    // OpenBSD has only names like libX11.so.18.0:
    const x11 = "/usr/X11R6/lib";
    var d = std.fs.cwd().openDir(x11, .{ .iterate = true }) catch return name;
    defer d.close();
    var it = d.iterate();
    while (it.next() catch null) |e| if (std.mem.startsWith(u8, e.name, name)) return b.pathJoin(&.{ x11, e.name });
    return name;
}
