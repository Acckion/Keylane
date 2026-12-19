import Foundation
import JavaScriptCore
import XCTest
@testable import KeylaneCore

final class MacOSNodeReadableEventTests: XCTestCase {
    func testReadableDemandAndDeferredDelivery() throws {
        let js = try XCTUnwrap(JSContext())
        func body(_ data: Data) -> String {
            String(decoding: data, as: UTF8.self).split(separator: "\n")
                .filter { !$0.hasPrefix("import ") && !$0.hasPrefix("export default ") }.joined(separator: "\n")
                .replacingOccurrences(of: "export ", with: "")
        }
        js.evaluateScript("""
        (() => {
          const module = {};
          const Buffer = (() => { \(body(MacOSNodeBuffer.file.body))
            return Buffer; })();
          const EventEmitter = (() => { \(body(MacOSNodeEvents.file.body))
            return module.exports; })();
          \(body(MacOSNodeReadableStream.file.body))
          const trace = globalThis.trace = { values: [], pulls: 0, ends: 0, outstanding: 0, late: [], order: [] };
          const src = new Readable({objectMode: true, highWaterMark: 1, read() {
            this.push(++trace.pulls === 3 ? null : trace.pulls);
          }});
          src.on('readable', () => {
            let value;
            while ((value = src.read()) !== null) trace.values.push(value);
          }).on('end', () => trace.ends++);
          const pending = new Readable({objectMode: true, read() { trace.outstanding++; }});
          pending.read(); pending.read(); pending.resume();
          const late = new Readable({objectMode: true});
          late.push(7);
          Promise.resolve().then(() => late.once('readable', () => trace.late.push(late.read())));
          const ordered = new Readable({objectMode: true});
          ordered.on('readable', () => trace.order.push(ordered.read()));
          ordered.push(8);
          trace.order.push('after');
          const empty = new Readable();
          empty.on('end', () => trace.empty = empty.readableEnded && !empty.readable);
          empty.on('close', () => trace.closed = (trace.closed || 0) + 1);
          empty.push(null);

          const encoded = new Readable({encoding:'base64'});
          encoded.push('ff', 'hex');
          encoded.setEncoding('BASE64');
          encoded.push('00', 'hex');
          encoded.push(null);
          trace.encoded = encoded.read();
          const wide = new Readable({encoding:'ucs-2'});
          wide.push('3dd803', 'hex');
          trace.waiting = wide.readableLength === 0;
          wide.push('de', 'hex');
          trace.wide = wide.read();
          const binary = new Readable();
          binary.push(Buffer.alloc(131073));
          try { binary.setEncoding('hex'); }
          catch (error) { trace.bounded = error.code === 'ERR_BUFFER_TOO_LARGE' && binary.read().length === 131073; }

          const failed = new Readable(), reason = new Error('synthetic');
          trace.forwarded = [];
          for (const id of ['attached','detached']) {
            const dest = new Stream();
            dest.write = () => true;
            dest.destroy = err => trace.forwarded.push(err === reason ? id : 'wrong error');
            failed.pipe(dest);
            if (id === 'detached') failed.unpipe(dest);
          }
          failed.destroy(reason);
          failed.destroy(reason);
        })()
        """)
        XCTAssertNil(js.exception, js.exception?.toString() ?? "")
        XCTAssertEqual(js.evaluateScript("trace.values.join()")?.toString(), "1,2")
        XCTAssertEqual(js.evaluateScript("trace.pulls")?.toInt32(), 3)
        XCTAssertEqual(js.evaluateScript("trace.ends")?.toInt32(), 1)
        XCTAssertEqual(js.evaluateScript("trace.outstanding")?.toInt32(), 1)
        XCTAssertEqual(js.evaluateScript("trace.late.join()")?.toString(), "7")
        XCTAssertEqual(js.evaluateScript("trace.order.join()")?.toString(), "after,8")
        XCTAssertEqual(js.evaluateScript("trace.closed")?.toInt32(), 1)
        XCTAssertEqual(js.evaluateScript("trace.encoded")?.toString(), "/wA=")
        XCTAssertEqual(js.evaluateScript("trace.waiting")?.toBool(), true)
        XCTAssertEqual(js.evaluateScript("trace.wide")?.toString(), "😃")
        XCTAssertEqual(js.evaluateScript("trace.bounded")?.toBool(), true)
        XCTAssertEqual(js.evaluateScript("trace.forwarded.join()")?.toString(), "attached")
        XCTAssertEqual(js.evaluateScript("trace.empty")?.toBool(), true)
    }
}
