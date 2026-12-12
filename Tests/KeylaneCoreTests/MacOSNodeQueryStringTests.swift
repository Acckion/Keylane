import Foundation
import JavaScriptCore
import XCTest
@testable import KeylaneCore

final class MacOSNodeQueryStringTests: XCTestCase {
    func testNodeQueryStringInJavaScriptCore() throws {
        let context = try XCTUnwrap(JSContext())
        let source = try XCTUnwrap(String(data: MacOSNodeQueryString.file.body, encoding: .utf8))
            .replacingOccurrences(of: "export function ", with: "function ")
            .replacingOccurrences(of: "export default Object.freeze({ parse, stringify, escape, unescape });", with: "")
        context.evaluateScript(source)
        XCTAssertNil(context.exception)
        let edgeCases = context.evaluateScript("""
          (() => {
            if (parse('aaab','aab').aaab !== '' || parse('abaaba','&','aab').ab !== 'a') return false;
            const a = [1, 2];
            const fixed = stringify({a}, '&', '=', {
              encodeURIComponent(x) { if (x === '1') a.push(3); return x; }
            });
            if (fixed !== 'a=1&a=2') return false;
            const calls = [];
            const text = stringify({x:['a','b'],y:[]}, '&', '=', {
              encodeURIComponent(s) { calls.push(s); return s }
            });
            try { unescape(Symbol()) } catch(e) {
              return e instanceof TypeError && parse('中%=字+%zz')['中%'] === '字 %zz' &&
                parse('中%==字+%zz&&x==😀%', '&&', '==')['中%'] === '字 %zz' &&
                parse('中%==字+%zz&&x==😀%', '&&', '==').x === '😀%' &&
                parse('中%a&!', '&&', '==')['中%a&!'] === '' &&
                parse('中%a=2', '&&', '==')['-%a=2'] === '' &&
                parse('中%+20')['中% 20'] === '' && parse('x==中%+20', '&&', '==').x === '-% 20' &&
                parse('a3x1b3y', 1, 3).b === 'y' && stringify({a:'x',b:'y'},1,3) === 'a3x1b3y' &&
                unescape('%2+%20', true) === '%2  ' &&
                text === 'x=a&x=b' && calls.join() === 'x,a,b,y';
            }
            return false;
          })()
          """)
        XCTAssertNil(context.exception)
        XCTAssertEqual(edgeCases?.toBool(), true)
        let result = context.evaluateScript("""
        JSON.stringify([parse('a=1&a=2&x=a+b'),parse('__proto__=x&constructor=y'),
          parse('?a=1'),parse('a:1;b:2',';',':'),parse('a=1&b=2','&','=',{maxKeys:1}),
          parse('x=%zz&y=%E0%A4%A'),stringify({a:['a b','+'],b:null,c:true}),
          escape("!*'()~"),unescape('%E2%28%A1'),Object.getPrototypeOf(parse('a=1'))===null])
        """)?.toString()
        XCTAssertNil(context.exception)
        XCTAssertEqual(result, #"[{"a":["1","2"],"x":"a b"},{"__proto__":"x","constructor":"y"},{"?a":"1"},{"a":"1","b":"2"},{"a":"1"},{"x":"%zz","y":"�%A"},"a=a%20b&a=%2B&b=&c=true","!*'()~","�(�",true]"#)
    }
}
