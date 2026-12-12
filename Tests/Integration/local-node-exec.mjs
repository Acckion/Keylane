// Only bundle into the sealed local trial. /assets/sample.sqlite contains sample(id, label) with (1, '中文'), (2, NULL).
import cp, { execSync } from 'child_process';
import { exec } from 'node:child_process';
import { promisify } from 'util';
import { Buffer } from 'buffer';

function expect(ok, label) { if (!ok) throw Error(label); }

export async function check() {
  expect(typeof cp.fork === 'undefined' && Object.isFrozen(cp), 'requires virtual children');
  expect(cp.exec === exec && cp.execSync === execSync, 'module aliases');
  const prefix = "sqlite3 --init /dev/null '/assets/sample.sqlite' ";
  const query = prefix + "'SELECT label FROM sample ORDER BY id'";
  const filtered = prefix + '"SELECT id FROM sample WHERE label = \'中文\'"';
  const labels = '中文\n\n';
  expect(execSync(query) === labels, 'ordered text and null');
  expect(execSync(filtered, { encoding: 'utf8' }) === '1\n', 'quoted SQL');
  expect(execSync(prefix + "'SELECT id FROM sample WHERE id = 3'") === '', 'empty');
  const bytes = execSync(query, { encoding: null });
  expect(Buffer.isBuffer(bytes) && bytes.toString() === labels, 'sync bytes');
  const invalid = [
    query.replace('sqlite3', 'other'), query.replace('--init', '-init'),
    query.replace('/dev/null', '/assets/other'), query.replace('/assets/', '/support/'),
    query.replace('/assets/', '/assets/../assets/'), query.slice(0,-1),
    query + ' extra', query + '\n', prefix + "'DELETE FROM sample'",
    prefix + "'SELECT ?'", prefix + "'SELECT id, label FROM sample'",
    prefix + "'SELECT 1; SELECT 2'", prefix + "'SELECT 1'\u0000",
    ...['$', String.fromCharCode(96), '\\', '|', '&', '<', '>', ';'].map(mark =>
      prefix + '"SELECT \'' + mark + '\'"')
  ];
  for (const [i, command] of invalid.entries()) {
    let failure;
    try { execSync(command); } catch (error) { failure = error; }
    expect(failure?.code === 'EACCES', 'command denial ' + i);
  }
  for (const options of [{shell:true},{cwd:'/assets'},{env:{}},{encoding:'hex'}]) {
    let failure;
    try { execSync(query, options); } catch (error) { failure = error; }
    expect(failure?.code === 'EACCES', 'option denial ' + Object.keys(options)[0]);
  }

  const child = exec(query);
  expect(child.stdout === null && child.stderr === null, 'no exposed streams');
  const completed = await child;
  expect(completed.stdout === labels && completed.stderr === '' &&
    completed.status === 0 && completed.signal === null, 'thenable result');
  const argv = ['--init', '/dev/null', '/assets/sample.sqlite',
    'SELECT id FROM sample ORDER BY id'];
  const options = { encoding: 'utf8' };
  const request = cp.execFile('sqlite3', argv, options);
  argv[3] = 'DELETE FROM sample';
  options.encoding = 'buffer';
  const direct = await request;
  expect(direct.stdout === '1\n2\n' && direct.stderr === '' &&
    direct.status === 0 && direct.signal === null, 'direct file result');

  let calls = 0;
  async function callback(command) {
    let returned = false;
    const result = new Promise(resolve => {
      exec(command, (error, stdout, stderr) => {
        calls++;
        resolve({ error, stdout, stderr, returned });
      });
      returned = true;
    });
    const value = await result;
    expect(value.returned, 'callback delivery must be deferred');
    return value;
  }
  const good = await callback(query);
  expect(!good.error && good.stdout === labels && good.stderr === '', 'callback output');
  const bad = await callback(invalid[0]);
  expect(bad.error?.code === 'EACCES' && !bad.stdout && !bad.stderr, 'callback denial');
  const run = promisify(exec);
  const result = await run(filtered);
  expect(result.stdout === '1\n' && result.stderr === '', 'promise output');
  const binary = await run(query, {encoding:'buffer'});
  expect(Buffer.isBuffer(binary.stdout) && binary.stdout.toString() === labels &&
    Buffer.isBuffer(binary.stderr) && !binary.stderr.length, 'promise bytes');
  let denied;
  try { await run(invalid[3]); } catch (error) { denied = error; }
  expect(denied?.code === 'EACCES', 'promise denial');
  const pending = run(query);
  expect(pending.child.kill() && !pending.child.kill(), 'single cancellation');
  let cancelled;
  try { await pending; } catch (error) { cancelled = error; }
  expect(cancelled?.code === 'ECANCELED' && cancelled.killed && cancelled.signal === 'SIGTERM', 'promise cancellation');
  expect(calls === 2 && execSync(query) === labels, 'single callbacks and unchanged data');
}
