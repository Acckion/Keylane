import http from 'http';
import * as nodeHTTP from 'node:http';
import { Buffer } from 'node:buffer';

const socketPath = '/tmp/KEYLANE_FIXTURE.sock';

function receive(send) {
  return new Promise((resolve, reject) => {
    const req = send(res => {
      const chunks = [];
      res.on('error', reject);
      res.on('data', chunk => chunks.push(chunk));
      res.on('end', () => resolve({ res, body: Buffer.concat(chunks) }));
    });
    req.on('error', reject);
  });
}

export async function check() {
  const probe = await receive(cb => http.get({ socketPath, path: '/probe?a=1' }, cb));
  if (probe.res.statusCode !== 200 || probe.body.toString() !== 'hello') {
    throw Error('Unix HTTP GET status or text');
  }

  const echo = await receive(cb => nodeHTTP.request({
    socketPath, path: '/binary', method: 'POST', headers: { 'x-fixture': 'yes' }
  }, cb).end(Buffer.from([0, 1, 255])));
  if (echo.res.statusCode !== 201 || echo.res.headers['x-reply'] !== 'yes' ||
      echo.body.toString('hex') !== '0001ff') {
    throw Error('Unix HTTP POST status, header or bytes');
  }

  for (const invalid of [socketPath + '.wrong', '/' + 'x'.repeat(104)]) {
    await new Promise((resolve, reject) => {
      nodeHTTP.get({ socketPath: invalid, path: '/probe?a=1' },
        () => reject(Error('Unexpected response on wrong socket'))).on('error', resolve);
    });
  }
}
