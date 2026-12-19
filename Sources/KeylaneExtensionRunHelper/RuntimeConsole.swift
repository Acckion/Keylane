import Foundation
import JavaScriptCore
import OSLog

// One bounded diagnostic buffer per JS context. Only a fixed event level
// reaches unified logging. Guest strings stay in memory until context teardown.
final class RuntimeConsoleCollector {
    private(set) var records: [(level: String, message: String)] = []
    private static let logger = Logger(subsystem: "Keylane.ExtensionRunHelper", category: "RuntimeConsole")
    private var bytes = 0
    func append(level: String, message: String) {
        let size = message.utf8.count
        guard records.count < 64, size <= 4096, bytes + size <= 16384 else { return }
        records.append((level, message))
        bytes += size
        switch level {
        case "error": Self.logger.debug("Extension console error")
        case "warn": Self.logger.debug("Extension console warning")
        case "info": Self.logger.debug("Extension console info")
        default: Self.logger.debug("Extension console log")
        }
    }
}

@discardableResult
func installRuntimeConsole(in context: JSContext, collector: RuntimeConsoleCollector = RuntimeConsoleCollector()) -> RuntimeConsoleCollector {
    let callback: @convention(block) (String, String) -> Void = { level, message in
        collector.append(level: level, message: message)
    }
    context.setObject(callback, forKeyedSubscript: "__keylaneConsoleSink" as NSString)
    context.evaluateScript(#"""
(() => {
  const sink = globalThis.__keylaneConsoleSink;
  delete globalThis.__keylaneConsoleSink;
  // Keep formatting independent of changes to guest prototypes.
  const slice = Function.prototype.call.bind(String.prototype.slice);
  const format = String, isArray = Array.isArray;
  const make = level => function() {
    const args = arguments;
    let text = "";
    for (let i = 0; i < args.length && i < 32 && text.length < 4096; i++) {
      const value = args[i];
      let part;
      if (value === null) part = 'null';
      else if (typeof value === 'string') part = slice(value, 0, 1024);
      else if (typeof value !== "object" && typeof value !== "function") part = format(value);
      else if (typeof value === 'function') part = '[Function]';
      else { try { part = isArray(value) ? '[Array]' : '[Object]'; } catch (_) { part = '[Object]'; } }
      text += (i ? " " : "") + part;
    }
    sink(level, slice(text, 0, 4096));
  };
  const object = {};
  for (const level of ['log', 'info', 'warn', 'error', 'debug', 'trace'])
    object[level] = make(level === 'debug' || level === 'trace' ? 'log' : level);
  for (const level of ['group', 'groupEnd', 'table', 'time', 'timeEnd', 'dir', 'assert', 'count'])
    object[level] = function() {};
  Object.defineProperty(globalThis, 'console', { value: object, configurable: true, writable: true });
})();
"""#)
    return collector
}
