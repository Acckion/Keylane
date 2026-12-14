import Foundation
import JavaScriptCore
import XCTest
@testable import KeylaneCore

final class MacOSReviewedAssetExistsTests: XCTestCase {
    private func scriptSource(_ semantics: MacOSNodeSemantics = .node) throws -> String {
        let file = try XCTUnwrap(MacOSReviewedRaycastAssets.files(for: semantics).first { $0.path.hasSuffix("reviewed-assets/index.js") })
        return try XCTUnwrap(String(data: file.body, encoding: .utf8))
            .split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.hasPrefix("import ") && !$0.hasPrefix("export default ") }
            .map { $0.hasPrefix("export ") ? String($0.dropFirst(7)) : String($0) }
            .joined(separator: "\n")
    }

    func testReadStreamPullsOnlyRequestedRangesAndStopsOnDestroy() throws {
        func script(_ data: Data) -> String {
            String(decoding: data, as: UTF8.self).split(separator: "\n")
                .filter { !$0.hasPrefix("import ") }.joined(separator: "\n")
                .replacingOccurrences(of: "export ", with: "")
        }
        let context = try XCTUnwrap(JSContext())
        let result = context.evaluateScript("""
        (() => {
          const module = {}, Buffer = Uint8Array;
          const TextEncoder = class { encode(s) { return Array.from(s) } };
          const EventEmitter = (() => { \(script(MacOSNodeEvents.file.body))
            return module.exports; })();
          const Readable = (() => { \(script(MacOSNodeReadableStream.file.body))
            return Readable; })();
          let full = 0, mode = 0o400;
          const calls = [];
          const whole = () => { full++; return [9]; };
          const pull = scope => (path, offset, count) => {
            calls.push([scope, path, offset, count]);
            return path.endsWith("denied") ? null : [1,2,3,4,5].slice(offset, offset + count);
          };
          globalThis.keylane = {
            readAsset: whole, readSupport: whole, listSupportDirectory: () => ({mode}),
            readAssetRange: pull("a"), readSupportRange: pull("s")
          };
          const load = () => {
            \(try scriptSource())
            return createReadStream;
          };
          const open = load();
          const a = open("/assets/a", {start:1,end:3,highWaterMark:2});
          if (calls.length || a.read().join() !== "2,3" || calls.length !== 1) return false;
          if (a.read().join() !== "4" || a.read() !== null || a.bytesRead !== 3) return false;
          const b = open("/support/b", {highWaterMark:1});
          if (b.read()[0] !== 1) return false;
          b.destroy();
          if (b.read() !== null || b.bytesRead !== 1) return false;
          const eof = open("/assets/a", {start:8,highWaterMark:2});
          if (eof.read() !== null || eof.destroyed || eof.bytesRead) return false;
          const refused = path => {
            const stream = open(path, {highWaterMark:1});
            stream.on("error", () => {});
            return stream.read() === null && stream.destroyed;
          };
          if (!refused("/support/denied") || !refused("/assets/../a")) return false;
          const revoked = open("/support/revoke", {highWaterMark:1});
          revoked.on("error", () => {});
          if (revoked.read()[0] !== 1) return false;
          mode = 0;
          if (revoked.read() !== null || !revoked.destroyed || revoked.bytesRead !== 1) return false;
          if (!refused("/support/b") || full !== 0) return false;
          if (JSON.stringify(calls) !== JSON.stringify([
            ["a","/assets/a",1,2], ["a","/assets/a",3,1], ["s","/support/b",0,1],
            ["a","/assets/a",8,2], ["s","/support/denied",0,1], ["s","/support/revoke",0,1]
          ])) return false;
          delete globalThis.keylane.readAssetRange;
          return load()("/assets/a").read()[0] === 9 && full === 1;
        })()
        """)
        XCTAssertNil(context.exception, context.exception?.toString() ?? "")
        XCTAssertEqual(result?.toBool(), true)
    }

    func testAppendPlusWritesEachChunkWithoutReadingExistingBytes() throws {
        let context = try XCTUnwrap(JSContext())
        context.evaluateScript("""
            const calls = [];
            class Writable {
              constructor(options) { this.options = options; }
              once() {}
            }
            var TextEncoder = class { encode(s) { return Array.from(s) } };
            var keylane = {
              readSupport() { throw Error("unexpected read"); },
              writeSupport() { throw Error("unexpected overwrite"); },
              writeSupportRange(path, bytes, offset) {
                calls.push([path, bytes, offset]);
                return bytes.length;
              }
            };
            """ + (try scriptSource()))
        XCTAssertNil(context.exception)
        let result = context.evaluateScript("""
            (() => {
              const stream = createWriteStream("/support/log", {flags:"a+"});
              const done = error => { if (error) throw error; };
              for (const bytes of [[1,2],[255]]) stream.options.write(Uint8Array.from(bytes), null, done);
              stream.options.final(done);
              return stream.bytesWritten === 3 && JSON.stringify(calls) === JSON.stringify([
                ["/support/log",[1,2],-1], ["/support/log",[255],-1]
              ]);
            })()
            """)
        XCTAssertNil(context.exception, context.exception?.toString() ?? "")
        XCTAssertEqual(result?.toBool(), true)
    }

    func testVirtualDirectoryStatsKeepOwnerAndZeroSize() throws {
        let context = try XCTUnwrap(JSContext())
        context.evaluateScript("""
            var TextEncoder = class { encode(s) { return Array.from(s) } };
            var keylane = { listSupportDirectory() {
              return {kind:"directory", size:0, mode:0o40700, uid:-1, gid:-1, birthtimeMs:0};
            }};
            """ + (try scriptSource()))
        XCTAssertNil(context.exception)
        let matches = context.evaluateScript("""
            [statSync, lstatSync].every(read => {
              const s = read("/support/test");
              return s.isDirectory() && !s.isSymbolicLink() && s.mode === 0o40700 &&
                s.uid === -1 && s.gid === -1 && s.size === 0 && s.birthtime.getTime() === 0 &&
                read("/support/test", {bigint:true}).size === 0n;
            })
            """)?.toBool()
        XCTAssertNil(context.exception)
        XCTAssertEqual(matches, true)
    }

    func testSupportAttributeConversionsAndWriteOnlyRange() throws {
        let context = try XCTUnwrap(JSContext())
        context.evaluateScript("""
            var TextEncoder = class { encode(s) { return Array.from(s) } };
            var calls = [], record = {kind:"file",size:1};
            var keylane = {
              listSupportDirectory() { return record },
              setSupportAttributes(op,p,x,y) {
                calls.push([op,x,y]);
                if (op==="chmod") record.mode=0o100000|x;
                else { record.atimeMs=x*1000; record.mtimeMs=y*1000 }
                return null;
              },
              readSupport() { throw Error("must not read original bytes") },
              writeSupport() { throw Error("must not overwrite") },
              writeSupportRange(path,data,start) { calls.push([data,start]); return 2 }
            };
            """ + (try scriptSource()))
        XCTAssertNil(context.exception)
        let result = context.evaluateScript("""
            (() => {
              const p="/support/a";
              chmodSync(p,"0200");
              utimesSync(p,new Date(-500),"1.25");
              const stat=lstatSync(p);
              appendFileSync(p,Uint8Array.of(42));
              try { readFileSync(p) } catch(e) {
                return JSON.stringify([stat.mode,stat.atime.getTime(),stat.mtimeMs,e.code,calls]);
              }
            })()
            """)?.toString()
        XCTAssertNil(context.exception)
        XCTAssertEqual(result, #"[32896,-500,1250,"EACCES",[["chmod",128,0],["utimes",-0.5,1.25],[[42],-1]]]"#)
    }

    func testSupportDescriptorsKeepTheirIdentityAndCursor() throws {
        let context = try XCTUnwrap(JSContext())
        context.evaluateScript("""
            var files = new Map();
            var TextEncoder = class { encode(s) { return Array.from(s) } };
            var Buffer = Uint8Array;
            var keylane = {
              listSupportDirectory(p) { return files.has(p) ? {kind:"file"} : null },
              readSupport(p) { return files.get(p) },
              writeSupport(p, b) { if (b.length > 4) return false; files.set(p, b); return true },
              renameSupport(a, b) { files.set(b, files.get(a)); files.delete(a) },
              unlinkSupport(p) { files.delete(p) }
            };
            """ + (try scriptSource()))
        XCTAssertNil(context.exception)
        let state = context.evaluateScript("""
            (() => {
              const p="/support/a", q="/support/b", bytes=Uint8Array.of(1,2,3);
              const a=openSync(p,"wx+"), b=openSync(p,"r+"), old=openSync(q,"w+");
              const errors=[];
              function expectError(fn) { try { fn() } catch(e) { errors.push(e.code) } }
              writeSync(a,bytes,1,2);
              expectError(()=>writeSync(a,bytes));
              writeSync(a,bytes,0,1);
              writeSync(old,bytes,0,1);
              renameSync(p,q);
              writeSync(old,bytes,2,1);
              const before=readFileSync(q).join();
              unlinkSync(q);
              writeFileSync(q,bytes);
              writeSync(b,bytes,2,1,0);
              const out=new Uint8Array(3);
              readSync(a,out,0,3,0);
              closeSync(a);
              expectError(()=>writeSync(a,bytes));
              expectError(()=>openSync("/assets/a","w"));
              closeSync(b);
              closeSync(old);
              return JSON.stringify([before,out.join(),readFileSync(q).join(),errors]);
            })()
            """)?.toString()
        XCTAssertNil(context.exception)
        XCTAssertEqual(state, #"["2,3,1","3,3,1","1,2,3",["EACCES","EBADF","EACCES"]]"#)
    }

    func testDirectoryListingDoesNotReadFileContents() throws {
        let context = try XCTUnwrap(JSContext())
        context.evaluateScript("""
            var readCount=0, listCalls=[];
            var TextEncoder=class { encode(value) { return Array.from(value) } };
            var keylane={
              readAsset(){ readCount++; throw new Error('directory test attempted to read'); },
              listAssetDirectory(path){
                listCalls.push(path);
                if (path === '/assets') return {kind:'directory',entries:[{name:'item',directory:false}]};
                if (path === '/assets/item') return {kind:'file'};
                return null;
              },
            };
            """ + (try scriptSource()))
        XCTAssertNil(context.exception)
        let state = context.evaluateScript("""
            (() => {
              const entries=readdirSync('/assets/', {withFileTypes:1});
              const dir=opendirSync('/assets/');
              if (!(entries[0] instanceof Dirent) || !(dir.readSync() instanceof Dirent) ||
                  dir.path !== '/assets/') throw Error("directory contract");
              dir.closeSync();
              let code; try { readdirSync('/assets/item') } catch (error) { code=error.code }
              return JSON.stringify([entries[0].name, entries[0].isFile(), code, listCalls, readCount]);
            })()
            """)?.toString()
        XCTAssertNil(context.exception)
        XCTAssertEqual(state, #"["item",true,"ENOTDIR",["/assets","/assets","/assets/item"],0]"#)
    }

    func testScopedPathsAndDenialsInJavaScriptCore() throws {
        let context = try XCTUnwrap(JSContext())
        let source = try scriptSource()
        context.evaluateScript("""
          var paths=[]; var keylaneAPI={__keylaneReadCacheIndex:p=>p==='/support/c/cache/entries.json' ? '{}' : undefined};
          var keylane={listAssetDirectory:(p)=>{if(p!=='/support/c/cache/entries.json')paths.push(p);return p==='/assets/empty' ? {kind:'file',size:0} : null},
            listSupportDirectory:(p)=>{if(p!=='/support/c/cache/entries.json')paths.push(p);return p==='/support/item' ? {kind:'file',size:1} : null}};
          var TextEncoder=class {encode(s){return Array.from(unescape(encodeURIComponent(s)))} };
          var URL=class {constructor(protocol,hostname,pathname){this.protocol=protocol;this.hostname=hostname;this.pathname=pathname}};
          """ + source)
        XCTAssertNil(context.exception)
        let actual = context.evaluateScript("""
          (()=>{ const checks=[existsSync('/assets/empty'),existsSync('/support/item'),
            existsSync('/support/c/cache/entries.json'), existsSync('/assets/missing'),
            existsSync('/assets/../private'),existsSync('/assets//empty'),existsSync('/assets/empty/'),
            existsSync('/private/data'),existsSync('/assets/a\\\\b'),existsSync('/assets/a\\0b'),
            existsSync(new URL('file:','','/assets/empty')),existsSync(new URL('https:','','/assets/empty')),
            existsSync(new URL('file:','example.test','/assets/empty')),
            existsSync(new URL('file:','','/assets/%2fprivate')),existsSync({pathname:'/assets/empty'}),existsSync(null)];
            return JSON.stringify({checks,paths}); })()
          """)?.toString()
        XCTAssertNil(context.exception)
        XCTAssertEqual(actual, #"{"checks":[true,true,true,false,false,false,false,false,false,false,true,false,false,false,false,false],"paths":["/assets/empty","/support/item","/assets/missing","/assets/empty","/assets/empty"]}"#)
    }
    func testDirectoryAliasHasNoDescendantOrReadAuthority() throws {
        let context = try XCTUnwrap(JSContext())
        context.evaluateScript("""
            var keylane={}, keylaneAPI={__keylaneIsSelectedDirectory:name=>name==='/synthetic/a b'};
            var URL=class {constructor(path){this.protocol='file:';this.hostname='';this.pathname=path}};
            """ + (try scriptSource()))
        XCTAssertNil(context.exception)
        let result = context.evaluateScript("""
            (() => {
                const name='/synthetic/a b';
                if (!existsSync(name) || !existsSync(name+'/') || !existsSync(new URL('/synthetic/a%20b'))) return false;
                if (existsSync('/synthetic') || existsSync(name+'/x') || existsSync(new URL('/synthetic%2fa%20b'))) return false;
                if (realpathSync(new URL('/synthetic/a%20b/')) !== name || accessSync(name) !== undefined) return false;
                for (const mode of [1, 2, 4]) {
                    try { accessSync(name, mode); return false; } catch (error) { if (error.code !== 'EACCES') throw error; }
                }
                for (const fn of [readdirSync, readFileSync, statSync]) {
                    try { fn(name); return false; } catch (error) { if (!error.code) throw error; }
                }
                return true;
            })()
            """)
        XCTAssertNil(context.exception)
        XCTAssertEqual(result?.toBool(), true)
    }

    #if KEYLANE_LOCAL_STORE_TEST
    func testTrialInstallationPathsStayInsideVirtualBridges() throws {
        let context = try XCTUnwrap(JSContext())
        context.evaluateScript("""
            const assets = "/fixture/one/My Assets", support = "/fixture/one/Support";
            const calls = [];
            const keylaneAPI = { environment: { assetsPath: assets, supportPath: support } };
            const TextEncoder = class { encode(s) { return Array.from(s); } };
            const Buffer = { isEncoding: s => s === "utf8" };
            const URL = class { constructor(pathname) {
              this.protocol = "file:"; this.hostname = ""; this.pathname = pathname;
            }};
            globalThis.keylane = {
              readAsset(p) { calls.push(p); return "ok"; },
              writeSupport(p) { calls.push(p); return true; },
              listSupportDirectory(p) { calls.push(p); return {kind:"directory",entries:[{name:"a"}]}; }
            };
            """ + (try scriptSource(.tinycast)))
        XCTAssertNil(context.exception, context.exception?.toString() ?? "")
        let result = context.evaluateScript("""
            (() => {
              const file = new URL("/fixture/one/My%20Assets/a");
              if (readFileSync(file, "utf8") !== "ok") return false;
              const bytes = Uint8Array.from(Array.from(support + "/b", c => c.charCodeAt(0)));
              writeFileSync(bytes, new Uint8Array([1]));
              if (realpathSync(support) !== support ||
                  readdirSync(support + "/", {withFileTypes:true})[0].parentPath !== support) return false;
              for (const bad of [support + "2/c", support + "/../c", support + "//c", assets + "/c",
                                  "/fixture/two/Support/c", new URL(support + "/a%2fb"),
                                  new URL(support + "/%2e%2e/c"), support + "/" + "a".repeat(248)]) {
                try { writeFileSync(bad, new Uint8Array([1])); return false; }
                catch (error) { if (!["EACCES","ERR_INVALID_FILE_URL_PATH"].includes(error.code)) throw error; }
              }
              return calls.join(",") === "/assets/a,/support/b,/support,/support";
            })()
            """)
        XCTAssertNil(context.exception, context.exception?.toString() ?? "")
        XCTAssertEqual(result?.toBool(), true)
    }

    func testTinycastStatsDistinguishFileAncestorsWithBoundedLookups() throws {
        let context = try XCTUnwrap(JSContext())
        context.evaluateScript("""
            let reads = 0;
            const file = '/assets' + '/d'.repeat(237) + '/item';
            var keylaneAPI = {}, TextEncoder = class { encode(s) { return s; } };
            var keylane = { listAssetDirectory(p) {
              reads++;
              if (p === file) return {kind:'file', size:0};
              return file.startsWith(p+'/') ? {kind:'directory'} : null;
            }};
            """ + (try scriptSource(.tinycast)))
        XCTAssertNil(context.exception)
        let result = context.evaluateScript("""
            (() => {
              for (const lookup of [statSync, lstatSync]) {
                const path = file + '/d'.repeat(265);
                reads = 0;
                try { lookup(path); return false; }
                catch (e) { if (e.code !== 'ENOTDIR' || reads > 10) throw e; }
                reads = 0;
                if (lookup(path, {throwIfNoEntry:false}) !== undefined || reads !== 1) return false;
                try { lookup(file + '2/child'); return false; }
                catch (e) { if (e.code !== 'ENOENT') throw e; }
              }
              return true;
            })()
            """)
        XCTAssertNil(context.exception, context.exception?.toString() ?? "")
        XCTAssertEqual(result?.toBool(), true)
    }

    func testTinycastSelectedDirectoryStatsOnlyExposeType() throws {
        let context = try XCTUnwrap(JSContext())
        context.evaluateScript("""
            const name = '/synthetic/a b';
            let calls = 0;
            const trap = () => { calls++; throw Error('unexpected IO'); };
            var keylane = {readAsset:trap, readSupport:trap, listAssetDirectory:trap, listSupportDirectory:trap};
            var keylaneAPI = {
              __keylaneIsSelectedDirectory:p=>p===name,
              __keylaneHasQueriedDatabase:p=>p==='/synthetic/db',
              __keylaneReadSelectedFile:trap
            };
            var URL=class {constructor(path){this.protocol='file:';this.hostname='';this.pathname=path}};
            """ + (try scriptSource(.tinycast)))
        XCTAssertNil(context.exception)
        let result = context.evaluateScript("""
            (() => {
              for (const probe of [statSync, lstatSync]) {
                for (const input of [name, name+'/', new URL('/synthetic/a%20b')]) {
                  const s = probe(input, {bigint:true});
                  if (!(s instanceof Stats) || !s.isDirectory() || s.isFile() || s.isSymbolicLink() ||
                      Object.getOwnPropertyNames(s).sort().join() !== '_isDirectory,_isFile,_isSymbolicLink') return false;
                }
                for (const input of ['/synthetic', name+'/x', name+'//', name+'/../a b', name+'\\0',
                                     '/selection/file', '/synthetic/db', new URL('/synthetic%2fa%20b')]) {
                  if (probe(input, {throwIfNoEntry:false}) !== undefined) return false;
                  try { probe(input); return false; }
                  catch (e) { if (!['ENOENT','ERR_INVALID_FILE_URL_PATH'].includes(e.code)) throw e; }
                }
              }
              for (const fn of [readFileSync, readdirSync]) {
                try { fn(name); return false; } catch (e) { if (!e.code) throw e; }
              }
              return calls === 0;
            })()
            """)
        XCTAssertNil(context.exception, context.exception?.toString() ?? "")
        XCTAssertEqual(result?.toBool(), true)
    }
    #endif

    func testNoCapabilityReturnsFalse() throws {
        let context = try XCTUnwrap(JSContext())
        let source = try scriptSource()
        context.evaluateScript("var keylane={}; var keylaneAPI={__keylaneReadCacheIndex:()=>undefined}; var TextEncoder=class {encode(s){return Array.from(s)}};" + source)
        XCTAssertNil(context.exception)
        XCTAssertEqual(context.evaluateScript("JSON.stringify([existsSync('/assets/file'), existsSync('/support/item')])")?.toString(), "[false,false]")
        XCTAssertNil(context.exception)
    }

}
