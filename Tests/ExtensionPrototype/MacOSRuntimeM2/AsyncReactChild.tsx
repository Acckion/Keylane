import React, {useEffect, useState} from 'react';
import {jsx} from 'react/jsx-dev-runtime';
import {Detail, MenuBarExtra, environment} from '@raycast/api';

let renders = 0;
let release: () => void;
const gate = new Promise<void>(done => { release = done; });
async function Report({revision}: {revision: number}) {
  const [ready, setReady] = useState(false);
  useEffect(() => { setReady(true); }, []);
  const n = ++renders;
  if (!revision) {
    await gate;
    throw new Error('retired request');
  }
  await Promise.resolve();
  release();
  const result = ready && n <= 3 ? 'ok' : 'pending';
  return environment.commandMode === 'menu-bar' ? <MenuBarExtra title={result}/> : <Detail markdown={result}/>;
}

export default function Command() {
  const [revision, setRevision] = useState(0);
  useEffect(() => { setRevision(1); }, []);
  const element = <Report revision={revision}/>;
  if (element.type !== React.createElement(Report, {revision}).type ||
      element.type !== jsx(Report, {revision}).type) throw new Error('unstable async component');
  return element;
}
