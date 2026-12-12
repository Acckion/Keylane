import Foundation
import JavaScriptCore
import XCTest
@testable import KeylaneCore

final class MacOSNodeEventsTests: XCTestCase {
    func testOrderedDispatchAndRemoval() throws {
        let c = try XCTUnwrap(JSContext())
        let js = try XCTUnwrap(String(data: MacOSNodeEvents.file.body, encoding: .utf8))
        c.evaluateScript("var module={exports:{}};\n" + js + "\nglobalThis.TestEmitter=module.exports;")
        XCTAssertNil(c.exception)
        let actual = c.evaluateScript("""
        (()=>{const e=new TestEmitter(),out=[];function f(x){out.push('f'+x);e.off('x',g)}function g(x){out.push('g'+x)};
         e.on('x',f).on('x',g).on('x',g).prependListener('x',x=>out.push('p'+x));e.once('x',x=>out.push('o'+x));
         out.push(e.emit('x',1),e.listenerCount('x'));e.emit('x',2);out.push(e.listenerCount('x'),e.emit('missing'),e.getMaxListeners());
         e.removeAllListeners('x');out.push(e.eventNames().length,new TestEmitter().listenerCount('x'));return JSON.stringify(out)})()
        """)?.toString()
        XCTAssertNil(c.exception)
        XCTAssertEqual(actual, #"["p1","f1","g1","g1","o1",true,3,"p2","f2","g2",2,false,10,0,0]"#)
    }
}
