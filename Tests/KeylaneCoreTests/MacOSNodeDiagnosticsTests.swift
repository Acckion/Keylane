import Foundation
import JavaScriptCore
import XCTest
@testable import KeylaneCore

final class MacOSNodeDiagnosticsTests: XCTestCase {
    func testDispatchSnapshotAndIsolation() throws {
        let c = try XCTUnwrap(JSContext())
        let js = try XCTUnwrap(String(data: MacOSNodeDiagnostics.file.body, encoding: .utf8))
            .replacingOccurrences(of: "export class ", with: "class ")
            .replacingOccurrences(of: "export function ", with: "function ")
            .replacingOccurrences(of: "export default Object.freeze({ Channel, channel, hasSubscribers, subscribe, unsubscribe });", with: "")
        c.evaluateScript("var console={error:()=>{}};\n" + js)
        XCTAssertNil(c.exception)
        let actual = c.evaluateScript("""
        (()=>{ const out=[], a=channel('a'), b=channel('b'); function first(v,n){out.push(n+v);a.unsubscribe(second)}
          function second(v,n){out.push(n+v+'2')};subscribe('a',first);subscribe('a',second);subscribe('a',second);
          a.publish(1);out.push(a.hasSubscribers,hasSubscribers('b'),unsubscribe('a',second),unsubscribe('a',second));
          b.subscribe(()=>{throw Error('x')});b.subscribe(()=>out.push('after'));b.publish(0);
          out.push(channel('a')===a,new Channel('a')!==a, a.runStores(3, function(x){return this.n+x},{n:2},4));return JSON.stringify(out)})()
        """)?.toString()
        XCTAssertNil(c.exception)
        XCTAssertEqual(actual, #"["a1","a12","a12",true,false,true,false,"after","a3",true,true,6]"#)
    }
}
