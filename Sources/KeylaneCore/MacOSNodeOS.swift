import Darwin
import Foundation

/// Virtual defaults, with independently authorized host observations.
enum MacOSNodeOS {
    static let file = MacOSExtensionBuild.File(path: "node_modules/@keylane/node-os/index.js", body: Data(source.utf8))
    // API data only. This table does not expose process signaling or read host metadata.
    private static let darwinSignalTable: [(String, Int32)] = [
        ("SIGHUP", SIGHUP), ("SIGINT", SIGINT), ("SIGQUIT", SIGQUIT), ("SIGILL", SIGILL),
        ("SIGTRAP", SIGTRAP), ("SIGABRT", SIGABRT), ("SIGIOT", SIGIOT), ("SIGFPE", SIGFPE),
        ("SIGKILL", SIGKILL), ("SIGBUS", SIGBUS), ("SIGSEGV", SIGSEGV), ("SIGSYS", SIGSYS),
        ("SIGPIPE", SIGPIPE), ("SIGALRM", SIGALRM), ("SIGTERM", SIGTERM), ("SIGURG", SIGURG),
        ("SIGSTOP", SIGSTOP), ("SIGTSTP", SIGTSTP), ("SIGCONT", SIGCONT), ("SIGCHLD", SIGCHLD),
        ("SIGTTIN", SIGTTIN), ("SIGTTOU", SIGTTOU), ("SIGIO", SIGIO), ("SIGXCPU", SIGXCPU),
        ("SIGXFSZ", SIGXFSZ), ("SIGVTALRM", SIGVTALRM), ("SIGPROF", SIGPROF), ("SIGWINCH", SIGWINCH),
        ("SIGINFO", SIGINFO), ("SIGUSR1", SIGUSR1), ("SIGUSR2", SIGUSR2)
    ]
    private static let jsSignals = darwinSignalTable.map { "\($0.0):\($0.1)" }.joined(separator: ",")
    private static let source = #"""
'use strict';
// These are virtual names in the extension sandbox, not paths granting host access.
const boot = JSON.parse(globalThis.keylane?.osProfile ?? '{}');
function homedir() { return boot.homedir ?? '/'; }
function tmpdir() { return boot.tmpdir ?? '/tmp'; }
function hostname() { return boot.hostname || 'localhost'; }
function userInfo() {
  return { username: boot.username ?? 'keylane', uid: boot.uid ?? -1, gid: boot.gid ?? -1,
    shell: boot.shell ?? null, homedir: homedir() };
}
function sample(read) {
  if (typeof read !== 'function') throw Object.assign(new Error('OS permission denied'), { code: 'EPERM' });
  const data = read();
  if (typeof data !== 'string') throw Object.assign(new Error('OS sample unavailable'), { code: 'EIO' });
  return JSON.parse(data);
}
function cpus() { return sample(globalThis.keylane?.osCPU); }
function networkInterfaces() {
  const byName = new Map();
  for (const row of sample(globalThis.keylane?.osInterfaces)) {
    const name = row.name;
    delete row.name;
    if (!byName.has(name)) byName.set(name, []);
    byName.get(name).push(row);
  }
  return Object.fromEntries(byName);
}
// The reviewed build recipe targets darwin-arm64, not the builder host.
function arch() { return 'arm64'; }
function platform() { return 'darwin'; }
function type() { return 'Darwin'; }
function endianness() { return 'LE'; }
function metric(name) {
  const bridge = globalThis.keylane?.osMetrics;
  if (typeof bridge !== 'function') { const error = new Error('OS metrics permission denied'); error.code = 'EPERM'; throw error; }
  const result = bridge(name);
  if (typeof result !== 'string') { const error = new Error('OS metric unavailable'); error.code = 'EIO'; throw error; }
  return JSON.parse(result)[0];
}
function release() { return metric('release'); }
function totalmem() { return metric('totalmem'); }
function freemem() { return metric('freemem'); }
function uptime() { return metric('uptime'); }
function loadavg() { return metric('loadavg'); }
const constants = { signals: {\#(jsSignals)}, errno: {} };
module.exports = Object.freeze({ homedir, tmpdir, hostname, userInfo, cpus, networkInterfaces, platform, type, endianness, arch, release, totalmem, freemem, uptime, loadavg, constants, EOL: '\n', devNull: '/dev/null' });
"""#
}
