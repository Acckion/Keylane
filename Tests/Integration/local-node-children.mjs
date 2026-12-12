// Local trial only. Supply a synthetic, authorized /assets/sample.sqlite with table sample.
import { spawn } from 'node:child_process';
import proc, { kill } from 'node:process';
import bare from 'process';

export async function check() {
  const expect = (ok, label) => { if (!ok) throw Error(label); };
  function fails(fn, code) {
    try { fn(); } catch (error) { if (error.code === code) return; throw error; }
    throw Error('Expected ' + code);
  }
  expect(proc === bare && proc.kill === kill && process.kill === kill, 'process aliases');
  for (const id of [-2, -1, 0, 1]) fails(() => kill(id), 'EPERM');
  fails(() => kill(NaN), 'EINVAL');
  fails(() => kill(2147483647), 'ESRCH');
  const start = () => spawn('sqlite3', ['--init', '/dev/null', '/assets/sample.sqlite', 'SELECT 42']);
  function observe(child) {
    const events = [];
    child.stdout.on('data', data => events.push(String(data)));
    child.on('exit', (code, signal) => events.push(['exit', code, signal]));
    child.on('spawn', () => events.push('spawn'));
    return new Promise((resolve, reject) => {
      child.on('error', reject);
      child.on('close', (code, signal) => {
        events.push(['close', code, signal]);
        resolve(events);
      });
    });
  }
  const a = start(), b = start(), c = start();
  const all = Promise.all([observe(a), observe(b), observe(c)]);
  expect(a.pid > 1 && a.pid !== b.pid && b.pid !== c.pid, 'virtual ids');
  expect(kill(String(a.pid), 0) && !a.killed, 'probe');
  fails(() => kill(a.pid, 'INVALID'), 'ERR_UNKNOWN_SIGNAL');
  fails(() => kill(a.pid, 999), 'EINVAL');
  expect(kill(a.pid) && !a.kill() && a.killed && a.signalCode === 'SIGTERM', 'single cancellation');
  fails(() => kill(a.pid, 0), 'ESRCH');
  c.once('spawn', () => expect(c.kill(2), 'cancel at spawn'));
  const [early, normal, late] = await all;
  await Promise.resolve();
  const interrupted = name => [['exit', null, name], ['close', null, name]];
  expect(JSON.stringify(early) === JSON.stringify(interrupted('SIGTERM')), 'early');
  expect(JSON.stringify(late) === JSON.stringify(['spawn', ...interrupted('SIGINT')]), 'late');
  expect(JSON.stringify(normal) === JSON.stringify(['spawn','42\n',['exit',0,null],['close',0,null]]), 'unaffected sibling');
  expect(!b.killed && !b.kill() && b.exitCode === 0, 'completed');
  fails(() => kill(b.pid), 'ESRCH');
}
