import JavaScriptCore
import XCTest

@testable import KeylaneCore

final class MacOSNodeUtilTypesTests: XCTestCase {
    func testBrandsAcrossRealmsAndSpoofResistance() throws {
        let vm = try XCTUnwrap(JSVirtualMachine())
        let a = try XCTUnwrap(JSContext(virtualMachine: vm))
        let b = try XCTUnwrap(JSContext(virtualMachine: vm))
        let source = try XCTUnwrap(String(data: MacOSNodeUtil.file.body, encoding: .utf8)).replacingOccurrences(
            of: "export function ", with: "function "
        ).replacingOccurrences(of: "export const ", with: "const ").components(separatedBy: "\n").filter {
            !$0.hasPrefix("export default ")
        }.joined(separator: "\n")
        a.evaluateScript(source)
        XCTAssertNil(a.exception)
        let values = try XCTUnwrap(
            b.evaluateScript(
                "({date:new Date(0), map:new Map(), bytes:new Uint16Array(2), view:new DataView(new ArrayBuffer(4)), number:new Number(4), fake:{[Symbol.toStringTag]:'Number'}})"
            ))
        a.setObject(values, forKeyedSubscript: "foreign" as NSString)
        let result = a.evaluateScript(
            #"JSON.stringify([types.isDate(foreign.date),types.isMap(foreign.map),types.isUint16Array(foreign.bytes),types.isTypedArray(foreign.bytes),types.isDataView(foreign.view),types.isNumberObject(foreign.number),types.isNumberObject(foreign.fake),types.isDate(Object.create(Date.prototype)),types.isMap(Object.create(Map.prototype))])"#
        )?.toString()
        XCTAssertNil(a.exception)
        XCTAssertEqual(result, #"[true,true,true,true,true,true,false,false,false]"#)
        let detached = a.evaluateScript(
            #"(()=>{let b=new ArrayBuffer(4),v=new DataView(b),t=new Uint8Array(b);b.transfer();return JSON.stringify([types.isArrayBuffer(b),types.isDataView(v),types.isTypedArray(t),types.isUint8Array(t)])})()"#
        )?.toString()
        XCTAssertNil(a.exception)
        XCTAssertEqual(detached, #"[true,true,true,true]"#)
        let mutation = a.evaluateScript(
            #"(()=>{let calls=0;const date=new Date(0);Date.prototype.getTime=()=>{calls++;return 0};Map.prototype.has=()=>{calls++;return true};ArrayBuffer.isView=()=>{calls++;return true};Reflect.apply=()=>{calls++;return true};return JSON.stringify([types.isDate(date),types.isDate({}),types.isMap({}),types.isTypedArray({}),calls])})()"#
        )?.toString()
        XCTAssertNil(a.exception)
        XCTAssertEqual(mutation, #"[true,false,false,false,0]"#)
    }
}
