import Foundation
import JavaScriptCore
import XCTest
@testable import KeylaneCore

final class MacOSNodeStreamContractTests: XCTestCase {
    func testCommonJSReceiverAndPipeBackpressure() throws {
        let js = try XCTUnwrap(JSContext())
        // Object mode exercises the real stream and event classes without byte codecs.
        func body(_ data: Data) -> String {
            String(decoding: data, as: UTF8.self).split(separator: "\n")
                .filter { !$0.hasPrefix("import ") }.joined(separator: "\n")
                .replacingOccurrences(of: "export ", with: "")
        }
        let result = js.evaluateScript("""
        (() => {
          const module = {};
          const EventEmitter = (() => { \(body(MacOSNodeEvents.file.body))
            return module.exports; })();
          const read = (() => { \(body(MacOSNodeReadableStream.file.body))
            return { Stream, Readable, initializeReadableReceiver }; })();
          const write = (({ Stream, Readable }) => { \(body(MacOSNodeWritableStream.file.body))
            return { Writable, Duplex, Transform, PassThrough, initializeWritableReceiver, initializeTransformReceiver }; })(read);
          const require = path => ({'./readable.js': read, './writable.js': write})[path];
          \(MacOSNodeStream.indexSource)
          const Base = module.exports;
          const pending = new EventEmitter();
          globalThis.completion = 'waiting';
          Base.finished(pending, error => { globalThis.completion = error?.message ?? 'early'; });
          Promise.resolve().then(() => pending.emit('error', new Error('delayed')));
          const closing = new EventEmitter();
          closing.destroyed = true;
          closing.closed = false;
          Base.finished(closing, error => { globalThis.closingCallback = error?.message ?? 'early'; });
          Base.promises.finished(closing).then(
            () => { globalThis.closingPromise = 'early'; },
            error => { globalThis.closingPromise = error.message; }
          );
          Promise.resolve().then(() => {
            closing.emit('error', new Error('destroy failure'));
            closing.emit('close');
          });
          const source = new Base.Readable({objectMode:true, read() {}});
          const a = new Base(), b = new Base();
          a.write = b.write = () => false;
          source.pipe(a); source.pipe(b);
          source.emit('data', 1);
          a.emit('drain');
          if (!source.isPaused()) return false;
          source.unpipe(b);
          if (source.isPaused()) return false;
          source.pause(); a.emit('drain');
          if (!source.isPaused()) return false;
          source.destroy();
          a.setMaxListeners(27).once('data', () => {});
          Base.call(a);
          let hits = 0;
          a.once('next', () => hits++);
          a.emit('next'); a.emit('next');
          return Base === Base.Stream && a instanceof Base && hits === 1 &&
            !a.listenerCount('data') && a.getMaxListeners() === new Base().getMaxListeners();
        })()
        """)
        XCTAssertNil(js.exception, js.exception?.toString() ?? "")
        XCTAssertEqual(result?.toBool(), true)
        XCTAssertEqual(js.evaluateScript("globalThis.completion")?.toString(), "delayed")
        XCTAssertEqual(js.evaluateScript("globalThis.closingCallback")?.toString(), "destroy failure")
        XCTAssertEqual(js.evaluateScript("globalThis.closingPromise")?.toString(), "destroy failure")
    }
}
