import KeylaneBootstrapWire
import Darwin
import Foundation

/// Read-only per-invocation projection of resources authenticated by the receipt.
package enum MacOSReviewedRaycastAssets {
    static let capability = "files.assets.read"
    static let supportCapability = "files.support.write"

    static func validateSupport(_ data: Data) throws {
        guard data.count <= 56 * 1024 else { throw CocoaError(.fileWriteOutOfSpace) }
        let files = try JSONDecoder().decode([String: Data].self, from: data)
        guard SupportFileMap.isValid(files) else { throw CocoaError(.fileReadCorruptFile) }
    }
    static let maximumFiles = 128
    static let maximumBytes = 512 * 1024

    static func contents(_ resources: [MacOSExtensionBuild.File]) throws -> [String: Data] {
        let assets = resources.filter { $0.path.hasPrefix("assets/") }
        guard assets.count <= maximumFiles else { throw MacOSExtensionBuild.Failure.limit }
        var result: [String: Data] = [:], bytes = 0
        for asset in assets {
            let components = asset.path.split(separator: "/", omittingEmptySubsequences: false)
            guard asset.path.utf8.count <= 1024, components.count > 1, components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
                  !asset.path.contains("\\"), !asset.path.contains("\0"),
                  asset.body.count <= maximumBytes - bytes,
                  result["/" + asset.path] == nil else { throw MacOSExtensionBuild.Failure.limit }
            result["/" + asset.path] = asset.body
            bytes += asset.body.count
        }
        return result
    }

    package static let files: [RaycastStoreBuildProject.File] = [
        .init(path: "node_modules/@keylane/reviewed-assets/index.js", body: Data(("const tinycastFS = false;\n" + source).utf8)),
        .init(path: "node_modules/@keylane/reviewed-assets/promises.js", body: Data(
            #"export { constants, asyncReadFile as readFile, asyncWriteFile as writeFile, asyncAppendFile as appendFile, asyncAccess as access, asyncRealpath as realpath, asyncReaddir as readdir, asyncOpendir as opendir, asyncCopyFile as copyFile, asyncRename as rename, asyncUnlink as unlink, asyncChmod as chmod, asyncUtimes as utimes, asyncMkdir as mkdir, asyncMkdtemp as mkdtemp, asyncRm as rm, asyncRmdir as rmdir, asyncStat as stat, asyncLstat as lstat } from "./index.js"; import { constants, asyncReadFile as readFile, asyncWriteFile as writeFile, asyncAppendFile as appendFile, asyncAccess as access, asyncRealpath as realpath, asyncReaddir as readdir, asyncOpendir as opendir, asyncCopyFile as copyFile, asyncRename as rename, asyncUnlink as unlink, asyncChmod as chmod, asyncUtimes as utimes, asyncMkdir as mkdir, asyncMkdtemp as mkdtemp, asyncRm as rm, asyncRmdir as rmdir, asyncStat as stat, asyncLstat as lstat } from "./index.js"; export default Object.freeze({ constants, readFile, writeFile, appendFile, access, realpath, readdir, opendir, copyFile, rename, unlink, chmod, utimes, mkdir, mkdtemp, rm, rmdir, stat, lstat });"#.utf8))
    ]

    private static let constantValues: [(String, Int32)] = [
        ("F_OK", F_OK), ("R_OK", R_OK), ("W_OK", W_OK), ("X_OK", X_OK),
        ("O_RDONLY", O_RDONLY), ("O_WRONLY", O_WRONLY), ("O_RDWR", O_RDWR),
        ("O_APPEND", O_APPEND), ("O_NOFOLLOW", O_NOFOLLOW), ("O_CREAT", O_CREAT),
        ("O_TRUNC", O_TRUNC), ("O_EXCL", O_EXCL)
    ]
    private static let jsConstants = constantValues.map { "\($0.0):\($0.1)" }.joined(separator: ",")
    static func files(for semantics: MacOSNodeSemantics) -> [RaycastStoreBuildProject.File] {
        #if KEYLANE_LOCAL_STORE_TEST
        if semantics == .tinycast {
            var staged = files
            staged[0] = .init(path: files[0].path, body: Data(("const tinycastFS = true;\n" + source).utf8))
            return staged
        }
        #endif
        return files
    }

    private static let source = #"""
    import * as keylaneAPI from "@raycast/api";
    import { Buffer } from "@keylane/node-buffer/index.js";
    import { Readable } from "@keylane/node-stream/readable.js";
    import { Writable } from "@keylane/node-stream/writable.js";
    const readAsset = globalThis.keylane.readAsset;
    const applications = new Set(globalThis.keylane.applicationPaths ?? []);
    const editorSnapshot = globalThis.keylane.editorSnapshot;
    // Only names already confirmed by the host are observable. These names
    // do not enter readFileSync, which accepts the projection file alone.
    const recentPaths = new Set();
    if (editorSnapshot) {
      for (const value of Object.values(editorSnapshot)) {
        try {
          for (const item of JSON.parse(value).backupWorkspaces.folders) {
            const url = new URL(item.folderUri ?? item.fileUri);
            recentPaths.add(decodeURIComponent(url.pathname));
          }
        } catch { /* A malformed projection exposes no additional paths. */ }
      }
    }
    function editorFile(path) {
      return editorSnapshot && typeof path === "string" && Object.prototype.hasOwnProperty.call(editorSnapshot, path)
        ? editorSnapshot[path] : undefined;
    }
    const readSupport = globalThis.keylane.readSupport;
    const readAssetRange = globalThis.keylane.readAssetRange;
    const readSupportRange = globalThis.keylane.readSupportRange;
    const writeSupport = globalThis.keylane.writeSupport;
    const writeSupportRange = globalThis.keylane.writeSupportRange;
    const renameSupport = globalThis.keylane.renameSupport;
    const setSupportAttributes = globalThis.keylane.setSupportAttributes;
    const mutateSupportDirectory = globalThis.keylane.mutateSupportDirectory;
    const unlinkSupport = globalThis.keylane.unlinkSupport;
    const canWriteSupport = globalThis.keylane.canWriteSupport;
    const listAssetDirectory = globalThis.keylane.listAssetDirectory;
    const listSupportDirectory = globalThis.keylane.listSupportDirectory;

    // Darwin ABI constants only; they do not confer filesystem permissions.
    export const constants = Object.freeze({ \#(jsConstants), COPYFILE_EXCL: 1 });

    function assetError(code) {
      const error = new Error(code === "ENOENT" ? "Packaged asset not found" : "Packaged asset read denied");
      error.code = code;
      return error;
    }

    const isSupportPath = path => path === "/support" || path.startsWith("/support/");

    // Resolve only the two installation roots projected by this invocation.
    // Never pass their physical names to a bridge. Keep validation and limits
    // on the virtual endpoint, including for byte paths and decoded file URLs.
    function installationRoot(virtual) {
      if (!tinycastFS) return virtual;
      const identity = keylaneAPI["environment"];
      return (virtual === "/assets" ? identity?.assetsPath : identity?.supportPath) ?? virtual;
    }
    function bridgePath(path) {
      if (tinycastFS) {
        for (const virtual of ["/assets", "/support"]) {
          const root = installationRoot(virtual);
          if (path === root || path.startsWith(root + "/")) return virtual + path.slice(root.length);
        }
      }
      return path;
    }
    function exposedPath(path) {
      const root = isSupportPath(path) ? "/support" : "/assets";
      return installationRoot(root) + path.slice(root.length);
    }

    // A remote workspace URL is not a missing local file. Preserve only our own
    // validation errors, without forwarding arbitrary exceptions from path getters.
    class FileURLFailure extends TypeError {
      constructor(code) { super("Invalid virtual file URL"); this.code = code; }
    }
    function checkedPath(parse, input, options) {
      try { return parse(input); }
      catch (error) {
        if (error instanceof FileURLFailure && options?.throwIfNoEntry !== false) throw error;
        return null;
      }
    }

    // Capture URL fields once and share validation across all virtual operations.
    function pathString(input) {
      let path = input;
      // Strict UTF-8 with no BOM stripping or lossy replacement of path bytes.
      if (path instanceof Uint8Array) {
        const size = path.length;
        if (!Number.isInteger(size) || size < 1 || size > (tinycastFS ? 2049 : 1025)) return null;
        let encoded = "";
        for (let i = 0; i < size; i++) encoded += "%" + path[i].toString(16).padStart(2, "0");
        path = decodeURIComponent(encoded);
      }
      if (typeof path !== "string") {
        if (typeof URL !== "function" || !(path instanceof URL)) return null;
        const protocol = path.protocol, hostname = path.hostname, pathname = path.pathname;
        if (protocol !== "file:" || hostname !== "" || /%2f/i.test(pathname)) {
          if (!tinycastFS) return null;
          if (protocol !== "file:") throw new FileURLFailure("ERR_INVALID_URL_SCHEME");
          if (hostname !== "") throw new FileURLFailure("ERR_INVALID_FILE_URL_HOST");
          throw new FileURLFailure("ERR_INVALID_FILE_URL_PATH");
        }
        path = decodeURIComponent(pathname);
      }
      return path;
    }

    function scopedPath(input) {
      let path = pathString(input);
      if (path === null) return null;
      path = bridgePath(path);
      const trailing = path.endsWith("/");
      if (trailing) path = path.slice(0, -1);
      const support = isSupportPath(path);
      if (!(support || path === "/assets" || path.startsWith("/assets/")) || path.includes("\\") || path.includes("\0")) return null;
      if (path.slice(1).split("/").some(part => part === "" || part === "." || part === "..")) return null;
      return new TextEncoder().encode(path).length <= (support ? 256 : 1025) ? { path, trailing } : null;
    }

    function virtualPath(input) {
      const target = scopedPath(input);
      if (!target || target.trailing || target.path === "/assets" || target.path === "/support") return null;
      return target.path;
    }

    function metadataAt(path) {
      const list = isSupportPath(path) ? listSupportDirectory : listAssetDirectory;
      return typeof list === "function" ? list(path) : null;
    }

    function existingTarget(input) {
      const target = scopedPath(input);
      if (!target) return null;
      const info = metadataAt(target.path);
      if (info?.kind === "directory" || (info?.kind === "file" && !target.trailing)) return target;
      if (!target.trailing && isSupportPath(target.path) && target.path.endsWith("/cache/entries.json") &&
          typeof keylaneAPI.__keylaneReadCacheIndex === "function" &&
          keylaneAPI.__keylaneReadCacheIndex(target.path) !== undefined) return target;
      return null;
    }

    // An observed name may be resolved, but carries no read/write permission.
    function lookupTarget(input, suppress = false) {
      try {
        const name = pathString(input);
        if (name === null) return null;
        if (applications.has(name) || editorFile(name) !== undefined || recentPaths.has(name)) return { path: name, observed: true };
        if (keylaneAPI["__keylaneHasQueriedDatabase"]?.(name)) return { path: name, observed: true };
        const directory = name.endsWith("/") ? name.slice(0, -1) : name;
        if (keylaneAPI["__keylaneIsSelectedDirectory"]?.(directory)) return { path: directory, observed: true };
        return existingTarget(name);
      } catch (error) {
        if (!suppress && error instanceof FileURLFailure) throw error;
        return null;
      }
    }
    export function existsSync(input) { return lookupTarget(input, true) !== null; }

    // Report current support write policy without attempting a write or predicting quota.
    export function accessSync(path, mode = 0) {
      // Only the public existence probe ignores mode. Internal reads retain all checks.
      return checkAccess(path, tinycastFS ? 0 : mode);
    }
    function checkAccess(path, mode) {
      if (!Number.isInteger(mode) || mode < 0 || mode > 7) throw new TypeError("Invalid access mode");
      const target = lookupTarget(path);
      if (!target) throw assetError("ENOENT");
      if ((target.observed && mode !== 0) || (mode & 1)) throw assetError("EACCES");
      if ((mode & 4) && isSupportPath(target.path)) {
        const permissions = metadataAt(target.path)?.mode;
        if (permissions !== undefined && !(permissions & 0o400)) throw assetError("EACCES");
      }
      if ((mode & 2) && (typeof canWriteSupport !== "function" || !canWriteSupport(target.path))) throw assetError("EACCES");
    }
    export function realpathSync(input, options) {
      const encoding = typeof options === "string" ? options : options?.encoding;
      if (encoding !== undefined && encoding !== "utf8" && encoding !== "utf-8") throw new TypeError("Only UTF-8 paths are available");
      const target = lookupTarget(input);
      if (!target) throw assetError("ENOENT");
      return target.observed ? target.path : exposedPath(target.path);
    }
    function callbackResult(operation, args) {
      const callback = args.pop();
      if (typeof callback !== "function") throw new TypeError("Expected callback");
      let result, error = null;
      try { result = operation(...args); } catch (caught) { error = caught; }
      queueMicrotask(() => callback(error, error ? undefined : result));
    }
    export function exists(input, callback) {
      if (typeof callback !== "function") throw new TypeError("Expected callback");
      queueMicrotask(() => {
        const present = existsSync(input);
        callback(present);
      });
    }
    export function access(...args) { callbackResult(accessSync, args); }
    export function realpath(...args) { callbackResult(realpathSync, args); }
    export const asyncAccess = async (path, mode = 0) => {
      // Existence of an installed app is observable through the app catalogue.
      // This never grants read access to the bundle or its contents.
      if (mode === 0 && applications.has(path)) return;
      if (mode === 0 && typeof path === 'string' && path.endsWith('.app') &&
          typeof keylaneAPI.getApplications === 'function' &&
          keylaneAPI.environment?.canAccess?.(keylaneAPI.getApplications)) {
        const apps = await keylaneAPI.getApplications();
        if (apps.some(app => app.path === path)) return;
      }
      return accessSync(path, mode);
    };
    export const asyncRealpath = async (path, options) => realpathSync(path, options);

    export class Dirent {
      constructor(entry) {
        this.name = entry.name;
        this.path = this.parentPath = entry.parentPath;
        this._isFile = !!entry._isFile;
        this._isDirectory = !!entry._isDirectory;
        this._isSymbolicLink = !!entry._isSymbolicLink;
      }
      isFile() { return this._isFile; }
      isDirectory() { return this._isDirectory; }
      isSymbolicLink() { return this._isSymbolicLink; }
      isBlockDevice() { return false; } isCharacterDevice() { return false; } isFIFO() { return false; } isSocket() { return false; }
    }
    function directoryEntry(entry, parentPath) {
      const directory = entry.directory === true;
      return new Dirent({name: entry.name, parentPath, _isDirectory: directory, _isFile: !directory});
    }
    function directoryListing(input, options) {
      const encoding = typeof options === "string" ? options : options?.encoding;
      if (encoding != null && encoding !== "utf8" && encoding !== "utf-8") throw new TypeError("Only UTF-8 directory names are available");
      if (options?.recursive) throw new TypeError("Recursive listing is unavailable");
      const target = checkedPath(scopedPath, input);
      if (!target) throw assetError("ENOENT");
      const {path} = target;
      const result = metadataAt(path);
      if (result?.kind === "file") { const error = new Error("Not a virtual directory"); error.code = "ENOTDIR"; throw error; }
      if (result?.kind === "directory" && result.mode !== undefined && !(result.mode & 0o400)) throw assetError("EACCES");
      if (result?.kind !== "directory" || !Array.isArray(result.entries)) throw assetError("ENOENT");
      return {path: exposedPath(path), trailing: target.trailing, entries: result.entries};
    }
    export function readdirSync(input, options) {
      const {path, entries} = directoryListing(input, options);
      const withTypes = !!options?.withFileTypes;
      return entries.map(entry => withTypes ? directoryEntry(entry, path) : entry.name);
    }
    export function readdir(...args) { callbackResult(readdirSync, args); }
    export const asyncReaddir = async (path, options) => readdirSync(path, options);

    export class Dir {
      #snapshot;
      #next = 0;
      constructor(path, entries) {
        this.path = path;
        this.#snapshot = entries;
      }
      #opened() {
        if (this.#snapshot === null) {
          const error = new Error("Virtual directory is closed");
          error.code = "ERR_DIR_CLOSED"; throw error;
        }
        return this.#snapshot;
      }
      readSync() {
        const entries = this.#opened();
        return this.#next < entries.length ? entries[this.#next++] : null;
      }
      read(callback) {
        if (callback == null) return (async () => this.readSync())();
        return callbackResult(() => this.readSync(), [callback]);
      }
      closeSync() { this.#opened(); this.#snapshot = null; }
      close(callback) {
        if (callback == null) return (async () => this.closeSync())();
        return callbackResult(() => this.closeSync(), [callback]);
      }
      async *[Symbol.asyncIterator]() {
        try {
          for (;;) {
            const entry = this.readSync();
            if (entry === null) break;
            yield entry;
          }
        } finally {
          if (this.#snapshot !== null) this.closeSync();
        }
      }
    }
    export function opendirSync(input, options) {
      const {path, trailing, entries} = directoryListing(input, options);
      return new Dir(trailing ? path + "/" : path, entries.map(entry => directoryEntry(entry, path)));
    }
    export function opendir(...args) { return callbackResult(opendirSync, args); }
    export const asyncOpendir = async (path, options) => opendirSync(path, options);

    function checkSupportEndpoint(path) {
      if (!path || !path.startsWith("/support/") || typeof writeSupport !== "function" ||
          (path.endsWith("/cache/entries.json") && typeof globalThis.keylane.updateCache === "function")) throw assetError("EACCES");
    }
    function checkSupportDestination(path) {
      checkSupportEndpoint(path);
      const kind = metadataAt(path)?.kind;
      if (kind === "directory") throw assetError("EISDIR");
      let ancestor = path.slice(0, path.lastIndexOf("/"));
      while (ancestor.length > "/support".length) {
        if (metadataAt(ancestor)?.kind === "file") throw assetError("ENOTDIR");
        ancestor = ancestor.slice(0, ancestor.lastIndexOf("/"));
      }
      return kind;
    }
    export function copyFileSync(source, destination, flags = 0) {
      if (flags !== 0 && flags !== constants.COPYFILE_EXCL) {
        const error = new TypeError("Unsupported virtual copy mode"); error.code = "ERR_INVALID_ARG_VALUE"; throw error;
      }
      const from = checkedPath(virtualPath, source), to = checkedPath(virtualPath, destination);
      if (!from) throw assetError("EACCES");
      const destinationKind = checkSupportDestination(to);
      const parent = to.slice(0, to.lastIndexOf("/"));
      if (parent !== "/support" && metadataAt(parent)?.kind !== "directory") throw assetError("ENOENT");
      if (metadataAt(from)?.kind === "directory") throw assetError("EISDIR");
      if (flags === constants.COPYFILE_EXCL && destinationKind === "file") throw assetError("EEXIST");
      const snapshot = readFileSync(from);
      if (from !== to) writeFileSync(to, snapshot);
    }
    export function copyFile(...args) { return callbackResult(copyFileSync, args); }
    export const asyncCopyFile = async (from, to, flags) => copyFileSync(from, to, flags);

    function setAttributes(op, input, first, second) {
      if (typeof setSupportAttributes !== "function") throw assetError("EACCES");
      const target = checkedPath(scopedPath, input);
      checkSupportEndpoint(target?.path);
      if (target.trailing && metadataAt(target.path)?.kind === "file") throw assetError("ENOTDIR");
      const code = setSupportAttributes(op, target.path, first, second);
      if (code === "EINVAL" || code === "ENOSPC") throw assetError(code);
      mutationResult(code);
    }
    export function chmodSync(input, mode) {
      if (typeof mode === "string" && /^[0-7]+$/.test(mode)) mode = Number.parseInt(mode, 8);
      if (!Number.isInteger(mode) || mode < 0 || mode > 0xffffffff)
        throw Object.assign(new TypeError("Invalid virtual file mode"), { code: "ERR_INVALID_ARG_VALUE" });
      setAttributes("chmod", input, mode & 0o7777, 0);
    }
    function timestampSeconds(value) {
      let seconds = value;
      if (value instanceof Date) seconds = Date.prototype.getTime.call(value) / 1000;
      else if (typeof value === "string" && value.trim()) seconds = Number(value);
      if (!Number.isFinite(seconds) || Math.abs(seconds) > 8640000000000)
        throw Object.assign(new TypeError("Invalid virtual timestamp"), { code: "ERR_INVALID_ARG_VALUE" });
      // Only a negative number requests the current time. Dates may precede the epoch.
      return typeof value === "number" && seconds < 0 ? Date.now() / 1000 : seconds;
    }
    export function utimesSync(input, atime, mtime) {
      setAttributes("utimes", input, timestampSeconds(atime), timestampSeconds(mtime));
    }
    export function chmod(...args) { return callbackResult(chmodSync, args); }
    export function utimes(...args) { return callbackResult(utimesSync, args); }
    export const asyncChmod = async (input, mode) => chmodSync(input, mode);
    export const asyncUtimes = async (input, atime, mtime) => utimesSync(input, atime, mtime);

    function directoryMutation(op, input, recursive = false, force = false) {
      if (typeof mutateSupportDirectory !== "function") throw assetError("EACCES");
      const target = checkedPath(scopedPath, input);
      if (!target) throw assetError("EACCES");
      const path = target.path + (op === "mkdtemp" && target.trailing ? "/" : "");
      checkSupportEndpoint(path);

      if (target.trailing && op !== "mkdtemp" && metadataAt(path)?.kind === "file") throw assetError("ENOTDIR");
      const pending = [];
      if (op === "rm" || op === "rmdir") {
        // Snapshot each shared file once. A refused removal must leave all descriptors attached.
        const paths = new Set();
        for (const handle of openSnapshots.values()) {
          const name = handle.file?.path;
          if (name === path || (recursive && name?.startsWith(path + "/"))) paths.add(name);
        }
        for (const name of paths) pending.push(prepareDetach(name));
      }
      const result = mutateSupportDirectory(op, path, recursive, force);
      if (op === "mkdtemp" && typeof result === "string" && result.startsWith(path)) return exposedPath(result);
      // Report only the validated virtual endpoint, never the original input or a host path.
      if (tinycastFS && result === "ENOENT" && (op === "rm" || op === "rmdir")) {
        const error = assetError(result);
        error.message = "ENOENT: no such file or directory, unlink '" + path + "'";
        throw error;
      }
      if (result != null || op === "mkdtemp") {
        const known = ["EACCES", "ENOENT", "EISDIR", "ENOTDIR", "EEXIST", "ENOTEMPTY", "ENOSPC"];
        throw assetError(known.includes(result) ? result : "EACCES");
      }
      for (const detach of pending) detach();
      if (op === "mkdir" && recursive) return exposedPath(path);
    }
    export function mkdirSync(input, options) {
      return directoryMutation("mkdir", input, options === true || options?.recursive === true);
    }
    export function mkdtempSync(prefix, options) {
      const encoding = typeof options === "string" ? options : options?.encoding;
      if (encoding !== undefined && encoding !== "utf8" && encoding !== "utf-8" && encoding !== "buffer")
        throw new TypeError("Unsupported temporary directory encoding");
      const path = directoryMutation("mkdtemp", prefix);
      return encoding === "buffer" ? Buffer.from(path) : path;
    }
    export function rmSync(input, options) {
      // Only the isolated support tree is writable. Tinycast uses a single
      // removal operation for both files and directory trees.
      return directoryMutation("rm", input, tinycastFS || options?.recursive === true, tinycastFS ? !!options?.force : options?.force === true);
    }
    export function rmdirSync(input, options) {
      return directoryMutation(tinycastFS ? "rm" : "rmdir", input, tinycastFS || options?.recursive === true);
    }
    export function mkdir(...args) { return callbackResult(mkdirSync, args); }
    export function mkdtemp(...args) { return callbackResult(mkdtempSync, args); }
    export function rm(...args) { return callbackResult(rmSync, args); }
    export function rmdir(...args) { return callbackResult(rmdirSync, args); }
    export const asyncMkdir = async (input, options) => mkdirSync(input, options);
    export const asyncMkdtemp = async (prefix, options) => mkdtempSync(prefix, options);
    export const asyncRm = async (input, options) => rmSync(input, options);
    export const asyncRmdir = async (input, options) => rmdirSync(input, options);

    function mutationPath(input) {
      const path = checkedPath(virtualPath, input);
      checkSupportEndpoint(path);
      return path;
    }
    function mutationResult(code) {
      if (code == null) return;
      if (["EACCES", "ENOENT", "EISDIR", "ENOTDIR"].includes(code)) throw assetError(code);
      throw assetError("EACCES");
    }
    export function renameSync(source, destination) {
      if (typeof renameSupport !== "function") throw assetError("EACCES");
      const from = mutationPath(source), to = mutationPath(destination);
      const displaced = from !== to ? prepareDetach(to) : null;
      mutationResult(renameSupport(from, to));
      if (displaced) displaced();
      for (const handle of openSnapshots.values()) {
        if (handle.file?.path === from) handle.file.path = to;
      }
    }
    export function unlinkSync(input) {
      if (typeof unlinkSupport !== "function") throw assetError("EACCES");
      const path = mutationPath(input), detach = prepareDetach(path);
      mutationResult(unlinkSupport(path));
      if (detach) detach();
    }
    export function rename(...args) { return callbackResult(renameSync, args); }
    export function unlink(...args) { return callbackResult(unlinkSync, args); }
    export const asyncRename = async (source, destination) => renameSync(source, destination);
    export const asyncUnlink = async input => unlinkSync(input);




    // Preserve absent metadata in projections that only supply type and size.
    export class Stats {
      constructor(record = {}) {
        this._isFile = Boolean(record._isFile);
        this._isDirectory = Boolean(record._isDirectory);
        this._isSymbolicLink = Boolean(record._isSymbolicLink);
        if (record.size !== undefined) this.size = record.size;
        for (const key of ["mode", "uid", "gid"]) {
          if (Number.isInteger(record[key])) this[key] = record[key];
        }
        for (const name of ["atime", "mtime", "ctime", "birthtime"]) {
          const ms = record[name + "Ms"];
          if (Number.isFinite(ms)) {
            this[name + "Ms"] = ms;
            this[name] = new Date(ms);
          }
        }
      }
      isFile() { return this._isFile; }
      isDirectory() { return this._isDirectory; }
      isSymbolicLink() { return this._isSymbolicLink; } isBlockDevice() { return false; } isCharacterDevice() { return false; }
      isFIFO() { return false; } isSocket() { return false; }
    }
    // Only scoped paths reach here. Virtual directories form a contiguous
    // prefix, so a deep miss costs at most nine additional bridge lookups.
    function hasFileAncestor(path) {
      const parts = path.split("/");
      let low = 2, high = parts.length - 1;
      while (low < high) {
        const mid = Math.floor((low + high) / 2);
        const kind = metadataAt(parts.slice(0, mid + 1).join("/"))?.kind;
        if (kind === "file") return true;
        if (kind === "directory") low = mid + 1;
        else high = mid;
      }
      return false;
    }

    export function statSync(input, options) { return inspectPath(input, options, false); }
    export function lstatSync(input, options) { return inspectPath(input, options, true); }

    function inspectPath(input, options, noFollow) {
      const name = checkedPath(pathString, input, options);
      if (applications.has(name)) return new Stats({ __proto__: null, _isDirectory: true });
      const target = name === null ? null : scopedPath(name);
      // Trial-only type probe. Never consult database/file grants or read the selected directory.
      if (!target && tinycastFS && name !== null && name.length <= 1026) {
        // Exact alias only. Never resolve a link or reuse its metadata as a file grant.
        if (noFollow && !name.endsWith("/")) {
          const link = keylaneAPI["__keylaneSelectedLinkInfo"]?.(name);
          if (link) return projectedStats(link, options, "link");
        }
        const directory = name.endsWith("/") ? name.slice(0, -1) : name;
        const parts = directory.slice(1).split("/");
        if (directory.startsWith("/") && !/[\\\x00-\x1f\x7f-\x9f]/.test(directory) &&
            !["assets","support","selection"].includes(parts[0].toLowerCase()) &&
            parts.every(p => p && p !== "." && p !== "..") && keylaneAPI["__keylaneIsSelectedDirectory"]?.(directory) === true) {
          return new Stats({ __proto__: null, _isDirectory: true });
        }
      }
      if (!target) { if (options?.throwIfNoEntry === false) return undefined; throw assetError("ENOENT"); }
      const {path, trailing} = target;
      const info = metadataAt(path);
      if (!info || (info.kind !== "file" && info.kind !== "directory")) {
        if (options?.throwIfNoEntry === false) return undefined;
        if (tinycastFS && hasFileAncestor(path)) throw assetError("ENOTDIR");
        throw assetError("ENOENT");
      }
      if (info.kind === "file" && trailing) { if (options?.throwIfNoEntry === false) return undefined; const error = new Error("Not a virtual directory"); error.code = "ENOTDIR"; throw error; }
      return projectedStats(info, options, info.kind);
    }
    function projectedStats(info, options, kind) {
      if ((kind !== "directory" || info.size !== undefined) && (!Number.isSafeInteger(info.size) || info.size < 0)) throw new Error("Invalid virtual metadata");
      const record = { __proto__: null, _isDirectory: kind === "directory", _isFile: kind === "file", _isSymbolicLink: kind === "link" };
      if (info.size !== undefined) record.size = options?.bigint === true ? BigInt(info.size) : info.size;
      for (const key of ["mode", "uid", "gid", "atimeMs", "mtimeMs", "ctimeMs", "birthtimeMs"]) {
        if (Object.prototype.hasOwnProperty.call(info, key)) record[key] = info[key];
      }
      return new Stats(record);
    }
    export function stat(...args) { callbackResult(statSync, args); }
    export function lstat(...args) { callbackResult(lstatSync, args); }
    export const asyncStat = async (path, options) => statSync(path, options);
    export const asyncLstat = async (path, options) => lstatSync(path, options);

    function readEncoding(options) {
      const encoding = typeof options === "string" ? options : options?.encoding;
      if (encoding == null || encoding === "") return null;
      if (!Buffer.isEncoding(encoding)) throw new TypeError("Unknown encoding");
      return encoding;
    }
    function readAsText(encoding) {
      return encoding !== null && /^(utf8|utf-8)$/i.test(encoding);
    }
    function decodeRead(value, encoding, textual) {
      if (textual) return value;
      const bytes = Buffer.from(value);
      return encoding === null ? bytes : bytes.toString(encoding);
    }
    export function readFileSync(path, options) {
      const encoding = readEncoding(options);
      if (options?.flag !== undefined && options.flag !== "r") throw assetError("EACCES");
      const snapshot = editorFile(path);
      if (snapshot !== undefined) return readAsText(encoding) ? snapshot : decodeRead(Buffer.from(snapshot, "utf8"), encoding, false);
      path = checkedPath(virtualPath, path);
      if (path === null) throw assetError("EACCES");
      if (path.startsWith("/support/") && path.endsWith("/cache/entries.json")) {
        const index = keylaneAPI.__keylaneReadCacheIndex(path);
        if (index !== undefined) return readAsText(encoding) ? index : decodeRead(Buffer.from(index, "utf8"), encoding, false);
      }
      const permissions = isSupportPath(path) ? metadataAt(path)?.mode : undefined;
      if (permissions !== undefined && !(permissions & 0o400)) throw assetError("EACCES");
      const read = path.startsWith("/support/") ? readSupport : readAsset;
      if (typeof read !== "function") throw assetError("EACCES");
      const textual = readAsText(encoding);
      const value = read(path, textual);
      if (value == null) throw assetError("ENOENT");
      return decodeRead(value, encoding, textual);
    }

    export async function asyncReadFile(path, options) {
      if (typeof path === "string" && path.startsWith("/selection/")) {
        const encoding = readEncoding(options);
        if (options?.flag !== undefined && options.flag !== "r") throw assetError("EACCES");
        const read = keylaneAPI["__keylaneReadSelectedFile"];
        if (typeof read !== "function") throw assetError("EACCES");
        const textual = readAsText(encoding);
        const value = await read(path, textual);
        return decodeRead(value, encoding, textual);
      }
      return readFileSync(path, options);
    }
    export function readFile(path, options, callback) {
      if (typeof options === "function") { callback = options; options = undefined; }
      if (callback === undefined) return asyncReadFile(path, options);
      if (typeof callback !== "function") throw new TypeError("Expected callback");
      asyncReadFile(path, options).then(value => callback(null, value), error => callback(error, undefined));
    }

    // Assets are immutable snapshots. Support handles share a virtual file
    // until its last close, including when its name is removed or replaced.
    // IDs are guest-local, never recycled or passed to the host.
    const openSnapshots = new Map();
    const typedViewPrototype = Object.getPrototypeOf(Uint8Array.prototype);
    const viewGetters = [typedViewPrototype, DataView.prototype].map(proto =>
      ["byteLength", "buffer", "byteOffset"].map(key => Object.getOwnPropertyDescriptor(proto, key).get));
    let nextSnapshotID = 3, snapshotBytes = 0;
    function badFD() { const error = new Error("Bad virtual file descriptor"); error.code = "EBADF"; return error; }
    function fileHandle(fd) {
      if (!Number.isSafeInteger(fd) || !openSnapshots.has(fd)) throw badFD();
      return openSnapshots.get(fd);
    }
    function sharedFile(path) {
      for (const handle of openSnapshots.values()) {
        if (handle.file?.path === path) return handle.file;
      }
    }
    function prepareDetach(path) {
      const file = sharedFile(path);
      if (!file) return null;
      const bytes = readFileSync(path);
      return () => { file.path = null; file.bytes = bytes; };
    }
    function currentBytes(entry) {
      return entry.file?.path ? readFileSync(entry.file.path) : entry.file?.bytes ?? entry.bytes;
    }
    function openFlags(flags) {
      const { O_CREAT: create, O_APPEND: append, O_TRUNC: truncate, O_EXCL: exclusive,
              O_RDWR: both, O_WRONLY: write } = constants;
      if (typeof flags === "string") {
        if (!/^(r|[wa]x?)\+?$/.test(flags)) throw new TypeError("Invalid file flags");
        const direction = flags.endsWith("+") ? both : flags[0] === "r" ? 0 : write;
        return direction | (flags[0] === "r" ? 0 : create | (flags[0] === "a" ? append : truncate)) |
          (flags.includes("x") ? exclusive : 0);
      }
      const mask = create | append | truncate | exclusive | both | write | constants.O_NOFOLLOW;
      if (!Number.isSafeInteger(flags) || flags < 0 || flags > mask || (flags & ~mask) ||
          (flags & 3) === 3 || ((flags & (truncate | append)) && !(flags & 3))) throw assetError("EACCES");
      return flags;
    }
    export function openSync(input, flags = "r", mode = 0o666) {
      const bits = openFlags(flags);
      if (typeof mode === "string") mode = Number.parseInt(mode, 8);
      if (!Number.isFinite(mode)) throw new TypeError("Invalid mode");
      const path = virtualPath(input);
      if (!path) throw assetError("EACCES");
      if (openSnapshots.size >= 16 || nextSnapshotID >= Number.MAX_SAFE_INTEGER) throw assetError("EMFILE");
      const writable = !!(bits & 3), readable = (bits & 3) !== constants.O_WRONLY;
      const create = !!(bits & constants.O_CREAT);
      let bytes, file;
      if (writable || create) {
        const kind = checkSupportDestination(path);
        if (!kind && !create) throw assetError("ENOENT");
        if (kind && create && (bits & constants.O_EXCL)) throw assetError("EEXIST");
        const modeBits = kind ? metadataAt(path)?.mode : undefined;
        if (modeBits !== undefined && ((readable && !(modeBits & 0o400)) || (writable && !(modeBits & 0o200)))) throw assetError("EACCES");
        if (!kind || (bits & constants.O_TRUNC)) writeFileSync(path, new Uint8Array());
        file = sharedFile(path) ?? { path };
      } else {
        bytes = readFileSync(path);
        if (isSupportPath(path) && typeof writeSupport === "function" && metadataAt(path)?.kind === "file") {
          file = sharedFile(path) ?? { path };
          bytes = undefined;
        } else {
          if (snapshotBytes + bytes.length > 1024 * 1024) throw assetError("EMFILE");
          snapshotBytes += bytes.length;
        }
      }
      const fd = nextSnapshotID++;
      openSnapshots.set(fd, { bytes, file, readable, writable, append: !!(bits & constants.O_APPEND), position: 0 });
      return fd;
    }
    export function closeSync(fd) {
      const entry = fileHandle(fd);
      if (entry.bytes) snapshotBytes -= entry.bytes.length;
      openSnapshots.delete(fd);
    }
    function transferView(buffer, offset, length, position) {
      if (!ArrayBuffer.isView(buffer)) throw new TypeError("Expected a buffer view");
      let size, backing, byteOffset, valid = false;
      for (const getters of viewGetters) {
        try {
          size = getters[0].call(buffer); backing = getters[1].call(buffer);
          byteOffset = getters[2].call(buffer); valid = true; break;
        } catch (_) {}
      }
      if (!valid) throw new TypeError("Expected a buffer view");
      if (length === undefined) length = size - offset;
      if (!Number.isSafeInteger(offset) || offset < 0 || !Number.isSafeInteger(length) || length < 0 || offset > size || length > size - offset ||
          (position !== null && (!Number.isSafeInteger(position) || position < 0))) throw new RangeError("Invalid transfer range");
      return new Uint8Array(backing, byteOffset + offset, length);
    }
    export function readSync(fd, buffer, offset = 0, length = undefined, position = null) {
      const entry = fileHandle(fd);
      if (!entry.readable) throw badFD();
      const dest = transferView(buffer, offset, length, position);
      const bytes = currentBytes(entry);
      const start = position === null ? entry.position : position;
      const count = Math.min(dest.length, Math.max(0, bytes.length - start));
      dest.set(bytes.subarray(start, start + count));
      if (position === null) entry.position += count;
      return count;
    }
    export function writeSync(fd, buffer, offset = 0, length = undefined, position = null) {
      const entry = fileHandle(fd);
      if (!entry.writable) throw badFD();
      const chunk = transferView(buffer, offset, length, position);
      if (!chunk.length) return 0;
      if (entry.file.path && typeof writeSupportRange === "function") {
        const offsetInFile = entry.append ? -1 : position ?? entry.position;
        const end = writeSupportRange(entry.file.path, Array.from(chunk), offsetInFile);
        if (!Number.isSafeInteger(end) || end < 0) throw assetError("EACCES");
        if (position === null) entry.position = end;
        return chunk.length;
      }
      const old = currentBytes(entry);
      const start = entry.append ? old.length : position ?? entry.position;
      if (start > 32768 - chunk.length) throw assetError("EACCES");
      const bytes = new Uint8Array(Math.max(old.length, start + chunk.length));
      bytes.set(old);
      bytes.set(chunk, start);
      if (entry.file.path) writeFileSync(entry.file.path, bytes);
      else entry.file.bytes = bytes;
      if (position === null) entry.position = start + chunk.length;
      return chunk.length;
    }
    export function write(fd, buffer, offset, length, position, callback) {
      deferredCall(writeSync, [fd, buffer, offset, length, position], callback, true);
    }
    function deferredCall(operation, args, callback, withBuffer) {
      if (typeof callback !== "function") throw new TypeError("Expected callback");
      let result, error = null;
      try { result = operation(...args); } catch (caught) { error = caught; }
      queueMicrotask(() => withBuffer ? callback(error, error ? undefined : result, args[1]) : callback(error, error ? undefined : result));
    }
    export function open(path, flags, mode, callback) {
      if (typeof flags === "function") { callback = flags; flags = "r"; mode = undefined; }
      else if (typeof mode === "function") { callback = mode; mode = undefined; }
      deferredCall(openSync, [path, flags, mode], callback, false);
    }
    export function close(fd, callback) { deferredCall(closeSync, [fd], callback, false); }
    export function read(fd, buffer, offset, length, position, callback) {
      deferredCall(readSync, [fd, buffer, offset, length, position], callback, true);
    }

    // Pull virtual bytes on demand. Only older helpers require a whole-file snapshot.
    // No real descriptor or file handle survives a guest invocation.
    export function createReadStream(input, options) {
      if (typeof options === "string") options = { encoding: options };
      if (options == null) options = {};
      if (typeof options !== "object") throw new TypeError("Expected stream options");
      if (options.fd != null || (options.flags !== undefined && options.flags !== "r")) throw assetError("EACCES");
      const start = options.start ?? 0, end = options.end ?? Infinity;
      const mark = options.highWaterMark ?? 65536;
      if (!Number.isSafeInteger(start) || start < 0 ||
          (end !== Infinity && (!Number.isSafeInteger(end) || end < start)) ||
          !Number.isSafeInteger(mark) || mark <= 0 || mark > 65536) {
        const error = new RangeError("Invalid virtual read range or chunk size");
        error.code = "ERR_OUT_OF_RANGE"; throw error;
      }
      const path = checkedPath(virtualPath, input);
      const support = path !== null && isSupportPath(path);
      const range = support ? readSupportRange : readAssetRange;
      let snapshot = null, position = start, byteCount = 0, initialized = false;
      let stop = end === Infinity ? Infinity : end + 1;
      const stream = new Readable({
        highWaterMark: mark, encoding: options.encoding,
        read() {
          if (!initialized) {
            if (path === null) throw assetError("EACCES");
            if (range === undefined) {
              snapshot = readFileSync(path);
            } else if (support && path.endsWith("/cache/entries.json")) {
              // The virtual cache index belongs to the API, outside support files.
              const index = keylaneAPI.__keylaneReadCacheIndex(path);
              if (index !== undefined) snapshot = Buffer.from(index, "utf8");
            }
            if (snapshot) stop = Math.min(stop, snapshot.length);
            initialized = true;
          }
          const previousLength = this.readableLength;
          // A tiny chunk can contain only a prefix of a UTF-8 character. Keep
          // moving until the shared decoder produces a value or reaches EOF.
          while (!this.destroyed && position < stop && this.readableLength === previousLength) {
            const count = Math.min(mark, stop - position);
            let part;
            if (snapshot) {
              part = snapshot.subarray(position, position + count);
            } else {
              const permissions = support ? metadataAt(path)?.mode : undefined;
              if (typeof range !== "function" || (permissions !== undefined && !(permissions & 0o400))) {
                throw assetError("EACCES");
              }
              const bytes = range(path, position, count);
              if (bytes == null) throw assetError("ENOENT");
              if (bytes.length > count) throw assetError("EACCES");
              if (!bytes.length) { stop = position; break; }
              part = Buffer.from(bytes);
            }
            position += part.length; byteCount += part.length;
            this.push(part);
          }
          if (!this.destroyed && position >= stop) {
            snapshot = null;
            this.push(null);
          }
        },
        destroy(reason, done) { snapshot = null; done(reason); }
      });
      Object.defineProperties(stream, {
        path: { value: path === null ? undefined : exposedPath(path), enumerable: true },
        bytesRead: { get: () => byteCount, enumerable: true }
      });
      stream.once("end", () => { Promise.resolve().then(() => stream.destroy()); });
      return stream;
    }

    function wholeFileBytes(value, options) {
      const encoding = readEncoding(options);
      if (typeof value === "string") {
        if (value.length > 65536) throw assetError("EACCES");
        value = Buffer.from(value, encoding || "utf8");
      } else if (value instanceof ArrayBuffer) {
        value = new Uint8Array(value);
      }
      if (!(value instanceof Uint8Array)) throw new TypeError("Expected text or bytes");
      if (value.length > 32768) throw assetError("EACCES");
      return value;
    }

    export function writeFileSync(input, value, options) {
      const path = checkedPath(virtualPath, input);
      if (!path || !path.startsWith("/support/") || (path.endsWith("/cache/entries.json") && typeof globalThis.keylane.updateCache === "function") || typeof writeSupport !== "function") {
        throw assetError("EACCES");
      }
      if (options?.flag !== undefined && options.flag !== "w") throw assetError("EACCES");
      const bytes = wholeFileBytes(value, options);
      if (!writeSupport(path, Array.from(bytes))) throw assetError("EACCES");
    }

    export function appendFileSync(input, value, options) {
      const path = checkedPath(virtualPath, input);
      if (!path || !path.startsWith("/support/") || typeof readSupport !== "function" || typeof writeSupport !== "function" ||
          (path.endsWith("/cache/entries.json") && typeof globalThis.keylane.updateCache === "function")) throw assetError("EACCES");
      if (options?.flag !== undefined && options.flag !== "a") throw assetError("EACCES");
      const suffix = wholeFileBytes(value, options);
      if (typeof writeSupportRange === "function") {
        if (writeSupportRange(path, Array.from(suffix), -1) < 0) throw assetError("EACCES");
        return;
      }
      if (metadataAt(path)?.kind === "file") checkAccess(path, 4);
      const current = readSupport(path, false), previous = current == null ? new Uint8Array() : Uint8Array.from(current);
      if (previous.length > 32768 - suffix.length) throw assetError("EACCES");
      const combined = new Uint8Array(previous.length + suffix.length); combined.set(previous); combined.set(suffix, previous.length);
      if (!writeSupport(path, Array.from(combined))) throw assetError("EACCES");
    }
    // Per-chunk support writes follow the same authorization and quotas as writeFile.
    export function createWriteStream(input, options) {
      if (typeof options === "string") options = { encoding: options };
      if (options == null) options = {};
      if (typeof options !== "object") throw new TypeError("Expected stream options");
      const flags = options.flags, defaultEncoding = options.encoding;
      if (options.fd != null || options.start != null || (flags !== undefined && flags !== "w" && flags !== "a" && flags !== "a+")) throw assetError("EACCES");
      if (defaultEncoding != null && !Buffer.isEncoding(defaultEncoding)) throw new TypeError("Unknown encoding");
      const path = checkedPath(virtualPath, input);
      let append = flags === "a" || flags === "a+", count = 0;
      const stream = new Writable({
        write(chunk, encoding, done) {
          try {
            checkSupportDestination(path);
            const [readSize, readBuffer, readOffset] = viewGetters[0];
            const size = readSize.call(chunk);
            if (size > 32768) throw assetError("EACCES");
            const bytes = new Uint8Array(readBuffer.call(chunk), readOffset.call(chunk), size);
            if (append) appendFileSync(path, bytes); else writeFileSync(path, bytes);
            append = true; count += size; done();
          } catch (error) { done(error); }
        },
        final(done) {
          try {
            checkSupportDestination(path);
            if (!append) writeFileSync(path, new Uint8Array(0));
            done();
          } catch (error) { done(error); }
        }
      });
      if (defaultEncoding != null) {
        const write = stream.write;
        stream.write = function(chunk, encoding, callback) {
          if (typeof encoding === "function") { callback = encoding; encoding = undefined; }
          return write.call(this, chunk, encoding ?? defaultEncoding, callback);
        };
      }
      Object.defineProperties(stream, {path: {value: path ?? undefined, enumerable: true}, bytesWritten: {get: () => count, enumerable: true}});
      stream.once("finish", () => { Promise.resolve().then(() => stream.destroy()); });
      return stream;
    }

    export async function asyncWriteFile(path, value, options) { writeFileSync(path, value, options); }
    export async function asyncAppendFile(path, value, options) { appendFileSync(path, value, options); }
    function writeCallback(operation, path, value, options, callback) {
      if (typeof options === "function") { callback = options; options = undefined; }
      if (callback === undefined) return operation(path, value, options);
      if (typeof callback !== "function") throw new TypeError("Expected callback");
      operation(path, value, options).then(() => callback(null), error => callback(error));
    }
    export function writeFile(path, value, options, callback) { return writeCallback(asyncWriteFile, path, value, options, callback); }
    export function appendFile(path, value, options, callback) { return writeCallback(asyncAppendFile, path, value, options, callback); }
    export const promises = Object.freeze({ constants, readFile: asyncReadFile, writeFile: asyncWriteFile, appendFile: asyncAppendFile, access: asyncAccess, realpath: asyncRealpath, readdir: asyncReaddir, opendir: asyncOpendir, copyFile: asyncCopyFile, rename: asyncRename, unlink: asyncUnlink, chmod: asyncChmod, utimes: asyncUtimes, mkdir: asyncMkdir, mkdtemp: asyncMkdtemp, rm: asyncRm, rmdir: asyncRmdir, stat: asyncStat, lstat: asyncLstat });
    export default Object.freeze({ constants, readFileSync, readFile, writeFileSync, writeFile, appendFileSync, appendFile, existsSync, exists, accessSync, access, realpathSync, realpath, readdirSync, readdir, statSync, stat, lstatSync, lstat, createReadStream, createWriteStream, Stats, Dir, Dirent, opendirSync, opendir, openSync, open, readSync, read, writeSync, write, closeSync, close, copyFileSync, copyFile, renameSync, rename, unlinkSync, unlink, chmodSync, chmod, utimesSync, utimes, mkdirSync, mkdir, mkdtempSync, mkdtemp, rmSync, rm, rmdirSync, rmdir, promises });
    """#
}
