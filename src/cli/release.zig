//! The runtimes and the SDKs of a release, in a cache of the user: the
//! download, the checks, and the cache that `ztcl runtime`, `ztcl sdk`,
//! `ztk runtime`, and `ztk sdk` share (ztcl#2066, from ztk#570).
//! `Release(cfg)` gives the functions for one program: its name, its
//! repository on GitHub, its version, its public key, and its targets.
//!
//! A runtime is one file for each target (such as `ztcl` or `ztcl.exe`),
//! or a folder in a zip, such as the web build of ztk or an SDK: the asset
//! of a target whose file ends with `.zip` is unpacked into the folder of
//! the target. The order of the places of a runtime is the business of
//! each command; this file gives the cache of the user (`cacheDir`).
//!
//! The release of each version has a manifest, `NAME-runtimes-VERSION.json`,
//! with the version and, for each target, the name of its file, the name of
//! its asset (the file in gzip), its size, and the SHA-256 of the file.
//! `NAME-runtimes-VERSION.json.sig` is the Ed25519 signature of the bytes of
//! the manifest, in hex. The public key is in the program, so a runtime
//! installs only when the signature checks, the version of the manifest is
//! the version of this program, and the SHA-256 of the file is the one of
//! the manifest. A build with no key installs no runtime.
//!
//! A download needs the consent of the user: an `install` command, the
//! answer y to the question on a terminal, `--yes`, or the environment
//! variable `PREFIX_RUNTIME_DOWNLOAD=1` (`Consent`). With none, the message
//! names the commands, and no download starts. `PREFIX_RUNTIME_URL` gives
//! another folder of the release, such as a mirror or a local server for
//! the tests; the signature still checks. PREFIX is the name of the
//! program in capitals.
//!
//! A build of a version with no release, such as a build from source of
//! main, finds no manifest of its version. For a target of
//! `cfg.fall_back` it then takes the newest release with the same major
//! and minor version from the list of the releases on GitHub, with a note
//! of one line (ztk#1418). The runtime goes into the folder of that
//! version in the cache, and the file `TARGET.from` in the folder of this
//! version names it, so the next run finds it with no request to the
//! network.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
pub const https = @import("https.zig");
const Io = std.Io;
const Ed25519 = std.crypto.sign.Ed25519;
const Sha256 = std.crypto.hash.sha2.Sha256;

/// A target of a release: its name, the file of its runtime (a folder
/// for a name that ends with `.zip`), and the kind of system, for a list.
/// `label` is the words of a message for a target that is no runtime, such
/// as "doc pack"; empty gives "runtime of NAME".
pub const Target = struct { name: []const u8, file: []const u8, kind: []const u8, label: []const u8 = "" };

/// The program of a release.
pub const Config = struct {
    /// The name of the program, in lowercase: `ztcl` or `ztk`.
    name: []const u8,
    /// The repository on GitHub: `beetlebugorg/ztcl`.
    repo: []const u8,
    /// The version of this program.
    version: []const u8,
    /// The Ed25519 public key of the manifests in hex, or "" for none.
    key_hex: []const u8,
    targets: []const Target,
    /// The targets that may come from another release of the same minor
    /// version when this version has no release.
    fall_back: []const []const u8 = &.{},
    /// The folder of the cache below the folder of the program: `runtime`
    /// for the runtimes, or `packages/NAME` for a package of `ztk get`,
    /// such as `packages/chromium` (ztk#1871).
    folder: []const u8 = "runtime",
    /// The start of the names of the environment variables, such as
    /// `ZTK_RUNTIME` for `ZTK_RUNTIME_URL` and `ZTK_RUNTIME_DOWNLOAD`.
    /// Empty: the name of the program in capitals, and `_RUNTIME`.
    env: []const u8 = "",
    /// The largest file of a download, before and after gzip: 256 MiB for
    /// a runtime; more for a large package, such as Chromium (ztk#1871).
    max_size: u64 = 256 << 20,
};

/// The functions of the release of the program of `cfg`.
pub fn Release(comptime cfg: Config) type {
    return struct {
        pub const version: []const u8 = cfg.version;

        /// The folder of the releases.
        const release_base = "https://github.com/" ++ cfg.repo ++ "/releases/download";

        /// The list of the releases, in the form of the API of GitHub.
        const releases_api = "https://api.github.com/repos/" ++ cfg.repo ++ "/releases?per_page=100";

        /// The largest runtime, manifest, and list of releases of a download.
        const max_runtime: u64 = cfg.max_size;
        const max_manifest: u64 = 256 << 10;
        const max_list: u64 = 8 << 20;

        /// The targets that can come from the release of another version, for a
        /// build of a version with no release: those of `cfg.fall_back`, such
        /// as the web build of ztk, which runs in a browser and not as a
        /// program of this computer.
        fn mayFallBack(name: []const u8) bool {
            for (cfg.fall_back) |f| if (std.mem.eql(u8, f, name)) return true;
            return false;
        }

        /// A target of a runtime and the name of its file.
        pub const targets = cfg.targets;

        pub fn find(name: []const u8) ?Target {
            for (targets) |t| if (std.mem.eql(u8, t.name, name)) return t;
            return null;
        }

        /// The public key of the signature of the manifests, or null for a build
        /// with no key.
        pub fn publicKey() ?Ed25519.PublicKey {
            const hex = std.mem.trim(u8, cfg.key_hex, " \t\r\n");
            if (hex.len != 64) return null;
            var bytes: [32]u8 = undefined;
            _ = std.fmt.hexToBytes(&bytes, hex) catch return null;
            return Ed25519.PublicKey.fromBytes(bytes) catch null;
        }

        /// The folder of the runtimes of this version in the cache of the user:
        /// `~/Library/Caches/ztk/runtime/VERSION` on macOS,
        /// `%LOCALAPPDATA%\ztk\runtime\VERSION` on Windows, and
        /// `$XDG_CACHE_HOME/ztk/runtime/VERSION` (or `~/.cache/...`) elsewhere.
        pub fn cacheDir(a: std.mem.Allocator, env: *const std.process.Environ.Map) ![]const u8 {
            const base = try cacheBase(a, env);
            return std.fs.path.join(a, &.{ base, version });
        }

        /// The folder of the runtimes of each version.
        pub fn cacheBase(a: std.mem.Allocator, env: *const std.process.Environ.Map) ![]const u8 {
            if (builtin.os.tag == .windows) {
                const local = env.get("LOCALAPPDATA") orelse return error.NoCacheFolder;
                return std.fs.path.join(a, &.{ local, cfg.name, cfg.folder });
            }
            if (builtin.os.tag == .macos) {
                const home = env.get("HOME") orelse return error.NoCacheFolder;
                return std.fs.path.join(a, &.{ home, "Library", "Caches", cfg.name, cfg.folder });
            }
            if (env.get("XDG_CACHE_HOME")) |x| if (x.len > 0) return std.fs.path.join(a, &.{ x, cfg.name, cfg.folder });
            const home = env.get("HOME") orelse return error.NoCacheFolder;
            return std.fs.path.join(a, &.{ home, ".cache", cfg.name, cfg.folder });
        }

        /// The path of the runtime of `t` in the cache, installed or not.
        pub fn cachedPath(a: std.mem.Allocator, env: *const std.process.Environ.Map, t: Target) ![]const u8 {
            return std.fs.path.join(a, &.{ try cacheDir(a, env), t.name, t.file });
        }

        /// A runtime of a target in the folder of another version of ztk in the
        /// cache. An upgrade of ztk keeps the folders of the old version, so
        /// `ztk runtime list` shows them and offers the update (ztk#823).
        pub const Other = struct {
            version: []const u8,
            path: []const u8,
            /// The version is older than this program.
            older: bool,
        };

        /// The runtime of `t` of the newest other version in the cache, or null.
        pub fn otherVersion(io: Io, a: std.mem.Allocator, env: *const std.process.Environ.Map, t: Target) !?Other {
            const base = cacheBase(a, env) catch return null;
            var dir = Io.Dir.cwd().openDir(io, base, .{ .iterate = true }) catch return null;
            defer dir.close(io);
            var best: ?Other = null;
            var it = dir.iterate();
            while (try it.next(io)) |v| {
                if (v.kind != .directory or std.mem.eql(u8, v.name, version)) continue;
                const p = try std.fs.path.join(a, &.{ base, v.name, t.name, t.file });
                if (!exists(io, p)) continue;
                if (best) |b| if (!newer(v.name, b.version)) continue;
                best = .{ .version = try a.dupe(u8, v.name), .path = p, .older = newer(version, v.name) };
            }
            return best;
        }

        /// True when version `x` is newer than `y`: by semantic version, or by
        /// the text for a name that is not one.
        pub fn newer(x: []const u8, y: []const u8) bool {
            const sx = std.SemanticVersion.parse(std.mem.trimStart(u8, x, "v")) catch return std.mem.order(u8, x, y) == .gt;
            const sy = std.SemanticVersion.parse(std.mem.trimStart(u8, y, "v")) catch return std.mem.order(u8, x, y) == .gt;
            return sx.order(sy) == .gt;
        }

        /// True when the file at `path` exists.
        pub fn exists(io: Io, path: []const u8) bool {
            Io.Dir.cwd().access(io, path, .{}) catch return false;
            return true;
        }

        /// Where the runtimes come from.
        pub const Source = struct {
            /// The key of the signature of the manifests, or null for none.
            key: ?Ed25519.PublicKey,
            /// The folder of the release of this version (`ZTK_RUNTIME_URL`).
            /// With it, no other release counts.
            fixed: ?[]const u8 = null,
            /// The folder of the releases: the release of version V is `BASE/vV`.
            base: []const u8 = release_base,
            /// The list of the releases, in the form of the API of GitHub.
            list: []const u8 = releases_api,
            /// The version of this program.
            version: []const u8 = version,
        };

        /// The source of this program: its key, and `ZTK_RUNTIME_URL`.
        pub fn sourceOf(env: *const std.process.Environ.Map) Source {
            var src: Source = .{ .key = publicKey() };
            if (env.get(env_url)) |u| if (u.len > 0) {
                src.fixed = std.mem.trimEnd(u8, u, "/");
            };
            return src;
        }

        /// The folder of the release of version `v`.
        pub fn folderOf(a: std.mem.Allocator, src: Source, v: []const u8) ![]const u8 {
            if (src.fixed) |f| return f;
            return std.fmt.allocPrint(a, "{s}/v{s}", .{ src.base, v });
        }

        fn schemeOf(url: []const u8) []const u8 {
            return if (std.ascii.startsWithIgnoreCase(url, "http://")) "http" else "https";
        }

        /// One runtime of a manifest.
        pub const Entry = struct {
            target: []const u8,
            file: []const u8,
            asset: []const u8,
            size: u64,
            sha256: []const u8,
        };

        pub const Manifest = struct {
            version: []const u8,
            runtimes: []const Entry,

            pub fn entry(m: Manifest, target: []const u8) ?Entry {
                for (m.runtimes) |e| if (std.mem.eql(u8, e.target, target)) return e;
                return null;
            }
        };

        pub const Error = error{
            NoKey,
            BadSignature,
            BadManifest,
            WrongVersion,
            NoSuchRuntime,
            BadChecksum,
            NoCacheFolder,
        } || https.Error;

        /// Checks the signature `sig_hex` of the bytes `text`, and reads the
        /// manifest in memory of `a`.
        pub fn verify(a: std.mem.Allocator, key: Ed25519.PublicKey, text: []const u8, sig_hex: []const u8) Error!Manifest {
            return verifyFor(a, key, text, sig_hex, version);
        }

        /// `verify` for the manifest of version `want`.
        fn verifyFor(a: std.mem.Allocator, key: Ed25519.PublicKey, text: []const u8, sig_hex: []const u8, want: []const u8) Error!Manifest {
            const hex = std.mem.trim(u8, sig_hex, " \t\r\n");
            if (hex.len != 128) return error.BadSignature;
            var sig_bytes: [64]u8 = undefined;
            _ = std.fmt.hexToBytes(&sig_bytes, hex) catch return error.BadSignature;
            const sig = Ed25519.Signature.fromBytes(sig_bytes);
            sig.verify(text, key) catch return error.BadSignature;
            const m = std.json.parseFromSliceLeaky(Manifest, a, text, .{ .ignore_unknown_fields = true }) catch return error.BadManifest;
            if (!std.mem.eql(u8, m.version, want)) return error.WrongVersion;
            return m;
        }

        /// Downloads and checks the manifest of this version.
        pub fn fetchManifest(io: Io, a: std.mem.Allocator, env: *const std.process.Environ.Map) Error!Manifest {
            return fetchFrom(io, a, sourceOf(env), version);
        }

        /// Downloads and checks the manifest of version `v` of `src`.
        pub fn fetchFrom(io: Io, a: std.mem.Allocator, src: Source, v: []const u8) Error!Manifest {
            const key = src.key orelse return error.NoKey;
            const base = try folderOf(a, src, v);
            const scheme = schemeOf(base);
            const name = try std.fmt.allocPrint(a, cfg.name ++ "-runtimes-{s}.json", .{v});
            const text = try https.get(io, a, try std.fmt.allocPrint(a, "{s}/{s}", .{ base, name }), scheme, max_manifest);
            const sig = try https.get(io, a, try std.fmt.allocPrint(a, "{s}/{s}.sig", .{ base, name }), scheme, 1024);
            return verifyFor(a, key, text, sig, v);
        }

        /// The newest release of `src` with the major and minor version of
        /// `src.version`, other than that version, or null. The list skips the
        /// drafts.
        fn newestRelease(io: Io, a: std.mem.Allocator, src: Source) ?[]const u8 {
            const own = std.SemanticVersion.parse(src.version) catch return null;
            const text = https.get(io, a, src.list, schemeOf(src.list), max_list) catch return null;
            const Rel = struct { tag_name: []const u8, draft: bool = false };
            const list = std.json.parseFromSliceLeaky([]const Rel, a, text, .{ .ignore_unknown_fields = true }) catch return null;
            var best: ?[]const u8 = null;
            var best_v: std.SemanticVersion = undefined;
            for (list) |r| {
                if (r.draft) continue;
                const name = std.mem.trimStart(u8, r.tag_name, "v");
                const v = std.SemanticVersion.parse(name) catch continue;
                if (v.major != own.major or v.minor != own.minor or v.order(own) == .eq) continue;
                if (best != null and v.order(best_v) != .gt) continue;
                best = name;
                best_v = v;
            }
            return best;
        }

        /// The newest release of `src` that is not a draft, of any version,
        /// or null: the version of a package with no version asked for
        /// (`ztk get NAME`). A pre-release counts only when `pre` is true.
        pub fn latestRelease(io: Io, a: std.mem.Allocator, src: Source, pre: bool) ?[]const u8 {
            const text = https.get(io, a, src.list, schemeOf(src.list), max_list) catch return null;
            return latestOf(a, text, pre);
        }

        /// `latestRelease` from the text of the list of the releases.
        pub fn latestOf(a: std.mem.Allocator, text: []const u8, pre: bool) ?[]const u8 {
            const Rel = struct { tag_name: []const u8, draft: bool = false, prerelease: bool = false };
            const list = std.json.parseFromSliceLeaky([]const Rel, a, text, .{ .ignore_unknown_fields = true }) catch return null;
            var best: ?[]const u8 = null;
            var best_v: std.SemanticVersion = undefined;
            for (list) |r| {
                if (r.draft or (r.prerelease and !pre)) continue;
                const name = std.mem.trimStart(u8, r.tag_name, "v");
                const v = std.SemanticVersion.parse(name) catch continue;
                if (best != null and v.order(best_v) != .gt) continue;
                best = name;
                best_v = v;
            }
            return best;
        }

        /// Downloads the runtime of `e`, checks it, and writes it to `dest`
        /// through a file next to it, so a stopped download leaves no file.
        pub fn install(io: Io, a: std.mem.Allocator, env: *const std.process.Environ.Map, e: Entry, dest: []const u8) Error!void {
            return installFrom(io, a, try folderOf(a, sourceOf(env), version), e, dest);
        }

        /// `install` from the folder of a release, `base`.
        pub fn installFrom(io: Io, a: std.mem.Allocator, base: []const u8, e: Entry, dest: []const u8) Error!void {
            const gz = try https.get(io, a, try std.fmt.allocPrint(a, "{s}/{s}", .{ base, e.asset }), schemeOf(base), max_runtime);
            const bytes = gunzip(a, gz, e.size) catch return error.BadChecksum;
            var digest: [Sha256.digest_length]u8 = undefined;
            Sha256.hash(bytes, &digest, .{});
            const hex = std.fmt.bytesToHex(digest, .lower);
            if (!std.ascii.eqlIgnoreCase(&hex, e.sha256) or bytes.len != e.size) return error.BadChecksum;
            if (std.mem.endsWith(u8, e.file, ".zip")) return unpack(io, a, bytes, dest);
            const dir = std.fs.path.dirname(dest) orelse return error.NoCacheFolder;
            Io.Dir.cwd().createDirPath(io, dir) catch return error.NoCacheFolder;
            const part = try std.fmt.allocPrint(a, "{s}.part", .{dest});
            Io.Dir.cwd().writeFile(io, .{ .sub_path = part, .data = bytes, .flags = .{ .permissions = .executable_file } }) catch return error.NoCacheFolder;
            Io.Dir.rename(.cwd(), part, .cwd(), dest, io) catch return error.NoCacheFolder;
        }

        /// Writes the folder of a runtime from its zip `bytes`: the folder of
        /// `dest`, through `FOLDER.part` next to it, so a stopped install leaves
        /// no folder.
        pub fn unpack(io: Io, a: std.mem.Allocator, bytes: []const u8, dest: []const u8) Error!void {
            const cwd = Io.Dir.cwd();
            const dir = std.fs.path.dirname(dest) orelse return error.NoCacheFolder;
            const part = try std.fmt.allocPrint(a, "{s}.part", .{dir});
            const zip_path = try std.fmt.allocPrint(a, "{s}.zip.part", .{dir});
            cwd.deleteTree(io, part) catch {};
            cwd.createDirPath(io, part) catch return error.NoCacheFolder;
            defer cwd.deleteFile(io, zip_path) catch {};
            cwd.writeFile(io, .{ .sub_path = zip_path, .data = bytes }) catch return error.NoCacheFolder;
            {
                var file = cwd.openFile(io, zip_path, .{}) catch return error.NoCacheFolder;
                defer file.close(io);
                var buf: [4096]u8 = undefined;
                var reader = file.reader(io, &buf);
                var out = cwd.openDir(io, part, .{}) catch return error.NoCacheFolder;
                defer out.close(io);
                std.zip.extract(out, &reader, .{}) catch {
                    cwd.deleteTree(io, part) catch {};
                    return error.BadChecksum;
                };
            }
            const rel = std.fs.path.basename(dest);
            if (!exists(io, try std.fs.path.join(a, &.{ part, rel }))) {
                cwd.deleteTree(io, part) catch {};
                return error.BadChecksum;
            }
            cwd.deleteTree(io, dir) catch return error.NoCacheFolder;
            Io.Dir.rename(.cwd(), part, .cwd(), dir, io) catch return error.NoCacheFolder;
        }

        /// The bytes of a gzip file, which must be `size` bytes.
        fn gunzip(a: std.mem.Allocator, gz: []const u8, size: u64) ![]u8 {
            if (size > max_runtime) return error.TooLarge;
            var in: Io.Reader = .fixed(gz);
            const window = try a.alloc(u8, std.compress.flate.max_window_len);
            var dec = std.compress.flate.Decompress.init(&in, .gzip, window);
            const out = try a.alloc(u8, @intCast(size));
            try dec.reader.readSliceAll(out);
            // No byte after the file.
            var extra: [1]u8 = undefined;
            if (dec.reader.readSliceShort(&extra) catch 0 != 0) return error.TooLarge;
            return out;
        }

        /// How a missing runtime may download.
        pub const Consent = enum {
            /// Ask on a terminal; with no terminal, name the commands.
            ask,
            /// `--yes`, or `ZTK_RUNTIME_DOWNLOAD=1`.
            yes,
            /// `--offline`: no download.
            never,
        };

        /// The consent of `ZTK_RUNTIME_DOWNLOAD`, with `yes` from `--yes`.
        pub fn consentOf(env: *const std.process.Environ.Map, yes: bool) Consent {
            if (yes) return .yes;
            if (env.get(env_download)) |v| if (std.mem.eql(u8, v, "1") or std.ascii.eqlIgnoreCase(v, "yes")) return .yes;
            return .ask;
        }

        /// The runtime of `name` in the cache, downloaded first with the consent of
        /// the user. Null when it stays missing: the reason is on `err`.
        pub fn obtain(io: Io, a: std.mem.Allocator, env: *const std.process.Environ.Map, name: []const u8, consent: Consent, err: *Io.Writer) ?[]const u8 {
            return obtainFrom(io, a, env, sourceOf(env), name, consent, err);
        }

        /// The path of the runtime of `t` that `web.from` in the cache of this
        /// version names (ztk#1418), or null.
        fn fallbackPath(io: Io, a: std.mem.Allocator, env: *const std.process.Environ.Map, src: Source, t: Target) ?Other {
            const base = cacheBase(a, env) catch return null;
            const marker = std.fs.path.join(a, &.{ base, src.version, fromName(a, t) catch return null }) catch return null;
            var buf: [64]u8 = undefined;
            const text = Io.Dir.cwd().readFile(io, marker, &buf) catch return null;
            const v = std.mem.trim(u8, text, " \t\r\n");
            if (v.len == 0 or std.mem.indexOfAny(u8, v, "/\\") != null or std.mem.startsWith(u8, v, ".")) return null;
            const p = std.fs.path.join(a, &.{ base, v, t.name, t.file }) catch return null;
            if (!exists(io, p)) return null;
            return .{ .version = a.dupe(u8, v) catch return null, .path = p, .older = true };
        }

        /// The name of the file that names the release of the runtime of `t`.
        pub fn fromName(a: std.mem.Allocator, t: Target) ![]const u8 {
            return std.fmt.allocPrint(a, "{s}.from", .{t.name});
        }

        /// The words of a target in a message: `runtime of NAME`, or its label.
        fn wordsOf(name: []const u8) struct { []const u8, []const u8 } {
            if (find(name)) |t| if (t.label.len > 0) return .{ t.label, "" };
            return .{ "runtime of ", name };
        }

        /// The note of a runtime of another release.
        fn noteOther(err: *Io.Writer, src: Source, name: []const u8, other: []const u8) void {
            const w = wordsOf(name);
            err.print(msg("ZTK: ZTK {s} has no release: this uses the {s}{s} of ZTK {s}.\n"), .{ src.version, w[0], w[1], other }) catch {};
        }

        /// `obtain` from `src`.
        pub fn obtainFrom(io: Io, a: std.mem.Allocator, env: *const std.process.Environ.Map, src: Source, name: []const u8, consent: Consent, err: *Io.Writer) ?[]const u8 {
            const t = find(name) orelse return null;
            const base = cacheBase(a, env) catch return null;
            const dest = std.fs.path.join(a, &.{ base, src.version, t.name, t.file }) catch return null;
            if (exists(io, dest)) return dest;
            if (mayFallBack(name)) if (fallbackPath(io, a, env, src, t)) |o| {
                noteOther(err, src, name, o.version);
                return o.path;
            };
            if (src.key == null or consent == .never) return null;
            const other = otherVersion(io, a, env, t) catch null;
            const w = wordsOf(name);
            if (consent == .ask) {
                const tty = Io.File.stdin().isTty(io) catch false;
                if (!tty) {
                    if (other) |o| {
                        err.print(msg("ZTK: the {s}{s} on this computer is for ZTK {s}, and this is ZTK {s}. Run `ZTK runtime update`, or give --yes or ZTK_RUNTIME_DOWNLOAD=1 to download it.\n"), .{ w[0], w[1], o.version, src.version }) catch {};
                    } else {
                        err.print(msg("ZTK: no {s}{s} on this computer. Run `ZTK runtime install {s}`, or give --yes or ZTK_RUNTIME_DOWNLOAD=1 to download it.\n"), .{ w[0], w[1], name }) catch {};
                    }
                    return null;
                }
                // The question comes before any request to the network.
                if (other) |o| err.print(msg("ZTK: the {s}{s} on this computer is for ZTK {s}.\n"), .{ w[0], w[1], o.version }) catch {};
                if (!ask(io, name, err)) return null;
            }
            // The release of this version, else for `web` the newest release of
            // the same major and minor version (ztk#1418).
            var rel = src.version;
            var target_path = dest;
            const m = fetchFrom(io, a, src, rel) catch |e| blk: {
                if (e == error.Status and src.fixed == null and mayFallBack(name)) if (newestRelease(io, a, src)) |v| {
                    noteOther(err, src, name, v);
                    rel = v;
                    target_path = std.fs.path.join(a, &.{ base, v, t.name, t.file }) catch return null;
                    if (exists(io, target_path)) {
                        writeFrom(io, a, base, src, t, v);
                        return target_path;
                    }
                    if (fetchFrom(io, a, src, v)) |m2| break :blk m2 else |e2| {
                        err.print(msg("ZTK: no {s}{s} on this computer, and the download failed: {s}.\n"), .{ w[0], w[1], describe(e2) }) catch {};
                        return null;
                    }
                };
                err.print(msg("ZTK: no {s}{s} on this computer, and the download failed: {s}.\n"), .{ w[0], w[1], describe(e) }) catch {};
                return null;
            };
            const e = m.entry(name) orelse {
                err.print(msg("ZTK: the release of ZTK {s} has no {s}{s}.\n"), .{ rel, w[0], w[1] }) catch {};
                return null;
            };
            err.print(msg("ZTK: downloading the {s}{s} ({d:.1} MB)\n"), .{ w[0], w[1], @as(f64, @floatFromInt(e.size)) / 1e6 }) catch {};
            err.flush() catch {};
            const folder = folderOf(a, src, rel) catch return null;
            installFrom(io, a, folder, e, target_path) catch |x| {
                err.print(msg("ZTK: the download of the {s}{s} failed: {s}.\n"), .{ w[0], w[1], describe(x) }) catch {};
                return null;
            };
            if (target_path.ptr != dest.ptr) writeFrom(io, a, base, src, t, rel);
            err.print(msg("ZTK: installed {s}\n"), .{target_path}) catch {};
            return target_path;
        }

        /// Writes `web.from` in the cache of this version: the version `v` of
        /// the release of the runtime of `t`.
        fn writeFrom(io: Io, a: std.mem.Allocator, base: []const u8, src: Source, t: Target, v: []const u8) void {
            const dir = std.fs.path.join(a, &.{ base, src.version }) catch return;
            Io.Dir.cwd().createDirPath(io, dir) catch return;
            const p = std.fs.path.join(a, &.{ dir, fromName(a, t) catch return }) catch return;
            Io.Dir.cwd().writeFile(io, .{ .sub_path = p, .data = v }) catch {};
        }

        /// Asks on the terminal before a download. True for y or yes.
        fn ask(io: Io, name: []const u8, err: *Io.Writer) bool {
            const w = wordsOf(name);
            err.print(msg("ZTK: the {s}{s} for ZTK {s} is not on this computer.\nDownload it from the release of ZTK on GitHub? [y/N] "), .{ w[0], w[1], version }) catch {};
            err.flush() catch {};
            var buf: [64]u8 = undefined;
            var r = Io.File.stdin().readerStreaming(io, &buf);
            const line = r.interface.takeDelimiterExclusive('\n') catch return false;
            const answer = std.mem.trim(u8, line, " \t\r");
            return std.ascii.eqlIgnoreCase(answer, "y") or std.ascii.eqlIgnoreCase(answer, "yes");
        }

        /// The text of an error for a person.
        pub fn describe(e: Error) []const u8 {
            return switch (e) {
                error.NoKey => msg("this build of ZTK has no key for the signature of the runtimes"),
                error.BadSignature => "the signature of the manifest of the runtimes does not check",
                error.BadManifest => "the manifest of the runtimes is not valid",
                error.WrongVersion => msg("the manifest of the runtimes is for another version of ZTK"),
                error.NoSuchRuntime => "the release has no such runtime",
                error.BadChecksum => "the SHA-256 of the runtime is not the one of the manifest",
                error.NoCacheFolder => "no folder for the cache of the user",
                error.NotHttps => "the URL is not https",
                error.Network => "no connection to the release",
                error.Status => "the release has no such file",
                error.TooLarge => "the file is too large",
                error.OutOfMemory => "out of memory",
            };
        }

        /// `PREFIX_RUNTIME_URL` and `PREFIX_RUNTIME_DOWNLOAD` of this program.
        const env_start = if (cfg.env.len > 0) cfg.env else upper(cfg.name) ++ "_RUNTIME";
        const env_url = env_start ++ "_URL";
        const env_download = env_start ++ "_DOWNLOAD";

        /// The text `s` with each ZTK as the name of the program, and each
        /// ZTK_ as the name in capitals.
        fn msg(comptime s: []const u8) []const u8 {
            return comptime replaced(replaced(s, "ZTK_", upper(cfg.name) ++ "_"), "ZTK", cfg.name);
        }
    };
}

/// `s` with each `old` as `new`, at compile time.
fn replaced(comptime s: []const u8, comptime old: []const u8, comptime new: []const u8) []const u8 {
    return comptime blk: {
        @setEvalBranchQuota(100_000);
        const n = std.mem.replacementSize(u8, s, old, new);
        var buf: [n]u8 = undefined;
        _ = std.mem.replace(u8, s, old, new, &buf);
        const out = buf;
        break :blk &out;
    };
}

/// `s` in capitals, at compile time.
fn upper(comptime s: []const u8) []const u8 {
    return comptime blk: {
        var buf: [s.len]u8 = undefined;
        for (s, 0..) |c, i| buf[i] = std.ascii.toUpper(c);
        const out = buf;
        break :blk &out;
    };
}

// ---- tests: a release of the form of ztk, so the tests of ztk#1370 and
// ztk#1418 run here as they ran in ztk.

const test_targets = [_]Target{
    .{ .name = "x86_64-linux", .file = "ztk", .kind = "Linux" },
    .{ .name = "aarch64-ios", .file = "ztk", .kind = "iOS" },
    .{ .name = "aarch64-ios-simulator", .file = "ztk", .kind = "iOS Simulator" },
    .{ .name = "web", .file = "ztk.wasm", .kind = "Web" },
};
const T = Release(.{ .name = "ztk", .repo = "beetlebugorg/ztk", .version = "1.4.0-beta.3", .key_hex = "", .targets = &test_targets, .fall_back = &.{"web"} });

test "runtimes: a signed manifest checks, and a changed one does not" {
    const a = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const kp = Ed25519.KeyPair.generateDeterministic(@as([32]u8, @splat(7))) catch unreachable;
    const text = try std.fmt.allocPrint(arena.allocator(), "{{\"version\":\"{s}\",\"runtimes\":[{{\"target\":\"aarch64-ios-simulator\",\"file\":\"ztk\",\"asset\":\"a.gz\",\"size\":3,\"sha256\":\"00\"}}]}}", .{T.version});
    const sig = try kp.sign(text, null);
    const hex = std.fmt.bytesToHex(sig.toBytes(), .lower);
    const m = try T.verify(arena.allocator(), kp.public_key, text, &hex);
    try std.testing.expectEqualStrings("a.gz", m.entry("aarch64-ios-simulator").?.asset);
    try std.testing.expect(m.entry("x86_64-linux") == null);
    // One byte changed: the signature fails.
    const bad = try arena.allocator().dupe(u8, text);
    bad[bad.len - 3] = '1';
    try std.testing.expectError(error.BadSignature, T.verify(arena.allocator(), kp.public_key, bad, &hex));
    // Another version, signed: refused.
    const other = "{\"version\":\"0.0.1\",\"runtimes\":[]}";
    const sig2 = std.fmt.bytesToHex((try kp.sign(other, null)).toBytes(), .lower);
    try std.testing.expectError(error.WrongVersion, T.verify(arena.allocator(), kp.public_key, other, &sig2));
}

test "runtimes: the zip of the web runtime replaces its folder (ztk#1370)" {
    const io = std.testing.io;
    const zipwrite = @import("../zipwrite.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realPathFileAlloc(io, ".", a);
    try std.testing.expectEqualStrings("ztk.wasm", T.find("web").?.file);
    // A folder of an earlier install goes.
    try tmp.dir.createDirPath(io, "web");
    try tmp.dir.writeFile(io, .{ .sub_path = "web/old.txt", .data = "x" });
    const zip = try zipwrite.write(a, &.{ .{ .name = "ztk.wasm", .data = "\x00asm" }, .{ .name = "ztk.js", .data = "js" }, .{ .name = "fonts/a.ttf", .data = "font" } }, true);
    const dest = try std.fs.path.join(a, &.{ root, "web", "ztk.wasm" });
    try T.unpack(io, a, zip, dest);
    var buf: [16]u8 = undefined;
    try std.testing.expectEqualStrings("\x00asm", try tmp.dir.readFile(io, "web/ztk.wasm", &buf));
    try std.testing.expectEqualStrings("js", try tmp.dir.readFile(io, "web/ztk.js", &buf));
    try std.testing.expectEqualStrings("font", try tmp.dir.readFile(io, "web/fonts/a.ttf", &buf));
    try std.testing.expectError(error.FileNotFound, tmp.dir.access(io, "web/old.txt", .{}));
    try std.testing.expectError(error.FileNotFound, tmp.dir.access(io, "web.part", .{}));
    try std.testing.expectError(error.FileNotFound, tmp.dir.access(io, "web.zip.part", .{}));
    // A zip with no ztk.wasm is an error, and the installed folder stays.
    const bad = try zipwrite.write(a, &.{.{ .name = "x.txt", .data = "x" }}, true);
    try std.testing.expectError(error.BadChecksum, T.unpack(io, a, bad, dest));
    try std.testing.expectEqualStrings("\x00asm", try tmp.dir.readFile(io, "web/ztk.wasm", &buf));
    try std.testing.expectError(error.FileNotFound, tmp.dir.access(io, "web.part", .{}));
}

/// A release server of the tests on 127.0.0.1: it gives the body of each
/// path of `routes`, and 404 for any other path. It counts the requests,
/// and stops at the first connection after `stop`.
pub const TestRelease = struct {
    server: Io.net.Server,
    routes: []const [2][]const u8 = &.{},
    requests: std.atomic.Value(u32) = .init(0),
    stop: std.atomic.Value(bool) = .init(false),

    pub fn run(t: *TestRelease) void {
        const io = std.testing.io;
        while (true) {
            const s = t.server.accept(io) catch return;
            defer s.close(io);
            if (t.stop.load(.acquire)) return;
            var buf: [4096]u8 = undefined;
            var r = s.reader(io, &buf);
            const first = r.interface.takeDelimiterInclusive('\n') catch continue;
            var words = std.mem.tokenizeScalar(u8, first, ' ');
            _ = words.next();
            const path = words.next() orelse continue;
            var path_copy: [256]u8 = undefined;
            const p = path_copy[0..@min(path.len, path_copy.len)];
            @memcpy(p, path[0..p.len]);
            while (true) {
                const line = r.interface.takeDelimiterInclusive('\n') catch break;
                if (line.len <= 2) break;
            }
            _ = t.requests.fetchAdd(1, .monotonic);
            var body: ?[]const u8 = null;
            for (t.routes) |rt| if (std.mem.eql(u8, rt[0], p)) {
                body = rt[1];
            };
            var wbuf: [256]u8 = undefined;
            var w = s.writer(io, &wbuf);
            if (body) |b| {
                w.interface.print("HTTP/1.1 200 OK\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n", .{b.len}) catch continue;
                w.interface.writeAll(b) catch continue;
            } else {
                w.interface.writeAll("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n") catch continue;
            }
            w.interface.flush() catch continue;
        }
    }

    pub fn finish(t: *TestRelease, th: std.Thread) void {
        const io = std.testing.io;
        t.stop.store(true, .release);
        if (t.server.socket.address.connect(io, .{ .mode = .stream })) |s| s.close(io) else |_| {}
        th.join();
        t.server.deinit(io);
    }
};

/// A gzip file of `data` in one stored block.
pub fn testGzip(a: std.mem.Allocator, data: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(a, &.{ 0x1f, 0x8b, 8, 0, 0, 0, 0, 0, 0, 0xff, 1 });
    const n: u16 = @intCast(data.len);
    try out.appendSlice(a, &std.mem.toBytes(std.mem.nativeToLittle(u16, n)));
    try out.appendSlice(a, &std.mem.toBytes(std.mem.nativeToLittle(u16, ~n)));
    try out.appendSlice(a, data);
    try out.appendSlice(a, &std.mem.toBytes(std.mem.nativeToLittle(u32, std.hash.Crc32.hash(data))));
    try out.appendSlice(a, &std.mem.toBytes(std.mem.nativeToLittle(u32, @as(u32, @intCast(data.len)))));
    return out.items;
}

test "runtimes: the web runtime of the newest release of the same minor version, its cache, and a bad SHA-256 (ztk#1418)" {
    const io = std.testing.io;
    const zipwrite = @import("../zipwrite.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realPathFileAlloc(io, ".", a);
    var env: std.process.Environ.Map = .init(a);
    try env.put("HOME", root);
    try env.put("XDG_CACHE_HOME", root);
    try env.put("LOCALAPPDATA", root);

    // The release 1.4.0-beta.2 with a signed manifest of the runtime web.
    const kp = Ed25519.KeyPair.generateDeterministic(@as([32]u8, @splat(9))) catch unreachable;
    const rel = "1.4.0-beta.2";
    const zip = try zipwrite.write(a, &.{ .{ .name = "ztk.wasm", .data = "\x00asm-web" }, .{ .name = "ztk.js", .data = "js" } }, false);
    var digest: [Sha256.digest_length]u8 = undefined;
    Sha256.hash(zip, &digest, .{});
    const manifest = try std.fmt.allocPrint(a, "{{\"version\":\"{s}\",\"runtimes\":[{{\"target\":\"web\",\"file\":\"web.zip\",\"asset\":\"ztk-runtime-{s}-web.gz\",\"size\":{d},\"sha256\":\"{s}\"}}]}}", .{ rel, rel, zip.len, std.fmt.bytesToHex(digest, .lower) });
    const sig = std.fmt.bytesToHex((try kp.sign(manifest, null)).toBytes(), .lower);
    const list =
        \\[{"tag_name":"v1.4.1-rc.1","draft":true},{"tag_name":"v1.5.0"},
        \\ {"tag_name":"v1.4.0-beta.1"},{"tag_name":"v1.4.0-beta.2","assets":[]},{"tag_name":"v1.3.9"}]
    ;
    const dir = "/dl/v" ++ rel;
    const good = [_][2][]const u8{
        .{ "/releases", list },
        .{ dir ++ "/ztk-runtimes-" ++ rel ++ ".json", manifest },
        .{ dir ++ "/ztk-runtimes-" ++ rel ++ ".json.sig", &sig },
        .{ dir ++ "/ztk-runtime-" ++ rel ++ "-web.gz", try testGzip(a, zip) },
    };
    var t: TestRelease = .{ .server = try (try Io.net.IpAddress.parseIp4("127.0.0.1", 0)).listen(io, .{ .reuse_address = true }) };
    t.routes = &good;
    const th = try std.Thread.spawn(.{}, TestRelease.run, .{&t});
    defer t.finish(th);
    const port = t.server.socket.address.getPort();
    // A dev build of 1.4.0-beta.3, which has no release.
    const src: T.Source = .{
        .key = kp.public_key,
        .base = try std.fmt.allocPrint(a, "http://127.0.0.1:{d}/dl", .{port}),
        .list = try std.fmt.allocPrint(a, "http://127.0.0.1:{d}/releases", .{port}),
        .version = "1.4.0-beta.3",
    };
    var msg: Io.Writer.Allocating = .init(a);

    // --offline: no request, no runtime.
    try std.testing.expect(T.obtainFrom(io, a, &env, src, "web", .never, &msg.writer) == null);
    try std.testing.expectEqual(@as(u32, 0), t.requests.load(.monotonic));

    // 1. The download: the release 1.4.0-beta.2, into its folder of the cache.
    const got = T.obtainFrom(io, a, &env, src, "web", .yes, &msg.writer) orelse {
        std.debug.print("{s}", .{msg.written()});
        return error.TestUnexpectedResult;
    };
    // The cache of each system, below the temp folder: ~/Library/Caches
    // on macOS, $XDG_CACHE_HOME on Linux.
    const cache = try T.cacheBase(a, &env);
    const sub = cache[root.len + 1 ..];
    const want = try std.fs.path.join(a, &.{ cache, rel, "web", "ztk.wasm" });
    try std.testing.expectEqualStrings(want, got);
    var buf: [64]u8 = undefined;
    try std.testing.expectEqualStrings("\x00asm-web", try Io.Dir.cwd().readFile(io, got, &buf));
    try std.testing.expect(std.mem.indexOf(u8, msg.written(), "ztk 1.4.0-beta.3 has no release: this uses the runtime of web of ztk 1.4.0-beta.2.") != null);
    try std.testing.expectEqualStrings(rel, try tmp.dir.readFile(io, try std.fs.path.join(a, &.{ sub, "1.4.0-beta.3", "web.from" }), &buf));

    // 2. The cache: the same path, with no request.
    const before = t.requests.load(.monotonic);
    try std.testing.expectEqualStrings(want, T.obtainFrom(io, a, &env, src, "web", .yes, &msg.writer).?);
    try std.testing.expectEqual(before, t.requests.load(.monotonic));

    // 3. A changed asset: the SHA-256 refuses it, and no runtime installs.
    try tmp.dir.deleteTree(io, sub);
    const changed = try zipwrite.write(a, &.{.{ .name = "ztk.wasm", .data = "\x00asm-bad" }}, false);
    var bad = good;
    bad[3][1] = try testGzip(a, changed);
    t.routes = &bad;
    msg.clearRetainingCapacity();
    try std.testing.expect(T.obtainFrom(io, a, &env, src, "web", .yes, &msg.writer) == null);
    try std.testing.expect(std.mem.indexOf(u8, msg.written(), "SHA-256") != null);
    try std.testing.expect(!T.exists(io, want));

    // 4. A target other than web gets no runtime of another release.
    t.routes = &good;
    msg.clearRetainingCapacity();
    try std.testing.expect(T.obtainFrom(io, a, &env, src, "aarch64-ios", .yes, &msg.writer) == null);
    try std.testing.expect(std.mem.indexOf(u8, msg.written(), "the release has no such file") != null);
}

test "release: a package has its own folder of the cache and its own variables (ztk#1871)" {
    const P = Release(.{ .name = "ztk", .repo = "beetlebugorg/ztk-chromium", .version = "", .key_hex = "", .targets = &test_targets, .folder = "packages/chromium", .env = "ZTK_PACKAGE" });
    const a = std.testing.allocator;
    var env: std.process.Environ.Map = .init(a);
    defer env.deinit();
    try env.put("XDG_CACHE_HOME", "/c");
    try env.put("HOME", "/h");
    try env.put("LOCALAPPDATA", "/l");
    try env.put("ZTK_PACKAGE_URL", "http://127.0.0.1:1/rel/");
    try env.put("ZTK_RUNTIME_URL", "http://127.0.0.1:2/");
    const base = try P.cacheBase(a, &env);
    defer a.free(base);
    try std.testing.expect(std.mem.endsWith(u8, base, "chromium") and std.mem.indexOf(u8, base, "packages") != null);
    try std.testing.expectEqualStrings("http://127.0.0.1:1/rel", P.sourceOf(&env).fixed.?);
    try std.testing.expectEqualStrings("https://github.com/beetlebugorg/ztk-chromium/releases/download", P.sourceOf(&env).base);
}

test "release: the newest release of any version, with or without the pre-releases" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const list =
        \\[{"tag_name":"v2.0.0-beta.1","prerelease":true},{"tag_name":"v1.10.0"},{"tag_name":"v1.9.3"},
        \\ {"tag_name":"v3.0.0","draft":true},{"tag_name":"latest"}]
    ;
    try std.testing.expectEqualStrings("1.10.0", T.latestOf(arena.allocator(), list, false).?);
    try std.testing.expectEqualStrings("2.0.0-beta.1", T.latestOf(arena.allocator(), list, true).?);
    try std.testing.expect(T.latestOf(arena.allocator(), "[]", false) == null);
}

test "release: a package can allow a larger file than a runtime" {
    const Big = Release(.{ .name = "ztk", .repo = "beetlebugorg/ztk-chromium", .version = "", .key_hex = "", .targets = &test_targets, .max_size = 1 << 30 });
    try std.testing.expectEqual(@as(u64, 1 << 30), Big.max_runtime);
    try std.testing.expectEqual(@as(u64, 256 << 20), T.max_runtime);
}
