import Foundation
import JavaScriptCore

// Compile with the production RuntimeConsole.swift and pass the staged node modules directory.
@main
struct RuntimeConsoleProbe {
    static func main() throws {
        weak var released: RuntimeConsoleCollector?
        try autoreleasepool {
            let context = JSContext()!
            let collector = installRuntimeConsole(in: context)
            released = collector
            context.evaluateScript("globalThis.__keylaneMonotonicNS = () => 0")
            let root = URL(fileURLWithPath: CommandLine.arguments[1])
            for name in ["node-process", "node-diagnostics"] {
                let source = try String(contentsOf: root.appendingPathComponent(name + "/index.js"), encoding: .utf8)
                let body = source.split(separator: "\n").filter { !$0.hasPrefix("export default") }
                    .joined(separator: "\n").replacingOccurrences(of: "export ", with: "")
                context.evaluateScript(body)
                precondition(context.exception == nil)
            }
            context.evaluateScript("""
              if (globalThis.__keylaneConsoleSink !== undefined) throw Error('exposed sink');
              for (const key of ['log','info','warn','error','debug','trace']) console[key]('fixture');
              emitWarning('warning');
              const ch = channel('audit');
              ch.subscribe(() => { throw Error('private marker'); });
              ch.subscribe(() => console.info('continued'));
              ch.publish(42);
              String.prototype.slice = () => {throw Error('modified')};
              console.log('safe', {get secret(){throw Error('getter')}});
            """)
            precondition(context.exception == nil)
            precondition(collector.records.map(\.level) == ["log","info","warn","error","log","log","warn","error","info","log"])
            precondition(collector.records.suffix(4).map(\.message) == ["warning","[Object]","continued","safe [Object]"])
            context.evaluateScript("for(let i=0;i<100;i++)console.log('a')")
            precondition(collector.records.count == 64)
            let another = JSContext()!
            let isolated = installRuntimeConsole(in: another)
            another.evaluateScript("for(let i=0;i<100;i++)console.log('x'.repeat(5000))")
            precondition(isolated.records.count == 16 && isolated.records.last?.message.count == 1024)
        }
        precondition(released == nil)
        print("PASS native console, warnings, channel failure isolation, bounds and teardown")
    }
}
