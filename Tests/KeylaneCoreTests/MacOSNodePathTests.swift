import XCTest
import JavaScriptCore
@testable import KeylaneCore

final class MacOSNodePathTests: XCTestCase {
    func testPOSIXOperationsInJavaScriptCore() throws {
        let context = try XCTUnwrap(JSContext())
        let source = try XCTUnwrap(String(data: MacOSNodePath.file.body, encoding: .utf8))
        context.evaluateScript("var module = { exports: {} };\n" + source + "\nvar p = module.exports;")
        XCTAssertNil(context.exception)
        let cases: [(String, String)] = [
            ("p.win32.join('C:/Windows', 'temp', '..', 'System32')", "C:\\Windows\\System32"),
            ("p.win32.join('//host/share', '..', 'folder/')", "\\\\host\\share\\folder\\"),
            ("p.win32.join('C:relative', 'file')", "C:relative\\file"),
            ("p.win32.join()", "."),
            ("String(p.win32.isAbsolute('C:relative'))", "false"),
            ("p.normalize('/a//b/../c/')", "/a/c/"), ("p.normalize('../../a')", "../../a"),
            ("p.join('', 'a', '..', 'b')", "b"), ("p.resolve('a', '../b')", "/b"),
            ("p.resolve('/one', '/two', '../three')", "/three"),
            ("p.relative('/a/b', '/a/c/d')", "../c/d"), ("p.basename('/a/file.txt', '.txt')", "file"),
            ("p.basename('/foo/foo', 'foo')", "foo"), ("p.basename('foo/', 'foo')", "foo"),
            ("p.basename('/foo', '/foo')", ""), ("p.basename('foo', 'foo')", ""),
            ("p.dirname('//a')", "//"), ("p.extname('.profile')", ""), ("p.extname('file.tar.gz')", ".gz"),
            ("JSON.stringify(p.parse('/..'))", "{\"root\":\"/\",\"dir\":\"/\",\"base\":\"..\",\"ext\":\".\",\"name\":\".\"}"),
            ("p.format({dir:'/a', name:'x', ext:'txt'})", "/a/x.txt"),
            ("(()=>{const x={};return String(p.toNamespacedPath(x)===x)})()", "true"),
            ("String(p.isAbsolute('/a'))", "true"), ("String(p.posix === p)", "true"),
            ("(()=>{try { p.join('a', 2); return 'bad' } catch(e) { return e.name }})()", "TypeError")
        ]
        for (expression, expected) in cases {
            XCTAssertEqual(context.evaluateScript(expression)?.toString(), expected, expression)
            XCTAssertNil(context.exception, expression)
        }
    }
}
