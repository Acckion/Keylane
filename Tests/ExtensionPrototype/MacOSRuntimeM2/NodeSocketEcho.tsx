import net from 'net';
import tls from 'tls';
import WebSocket from 'ws';
import React, { useEffect, useState } from 'react';
import { Detail } from '@raycast/api';

export default function Command() {
  const [status, setStatus] = useState('WAIT');
  useEffect(() => {
    for (const module of [net, tls]) {
      try {
        module.connect({ host: 'socket.example.test', port: 443 });
        setStatus('FAIL raw connect');
        return;
      } catch (error) {
        if (error.message !== 'Raw sockets unavailable') throw error;
      }
    }
    let rejected = 0;
    for (const client of [
      new WebSocket('ws://socket.example.test/feed'),
      new WebSocket('wss://socket.example.test/feed', { headers: { Authorization: 'synthetic' } })
    ]) {
      client.on('open', () => setStatus('FAIL unreviewed upgrade'));
      client.on('error', () => { rejected++; });
    }
    const socket = new WebSocket('wss://socket.example.test/feed', ['chat']);
    let step = 0;
    const fail = () => {
      step = -1;
      setStatus('FAIL');
      socket.close();
    };
    socket.on('error', fail);
    socket.on('open', () => {
      if (step !== 0 || socket.protocol !== 'chat') return fail();
      step = 1;
      socket.send('hello');
      socket.send(Uint8Array.of(1, 2));
    });
    socket.on('message', (data, binary) => {
      if (step === 1 && binary === false && data.toString() === 'hello') {
        step = 2;
      } else if (step === 2 && binary === true && data.length === 2 && data[0] === 1 && data[1] === 2) {
        step = 3;
        socket.close(1000, 'done');
      } else fail();
    });
    socket.on('close', (code, reason) => {
      setStatus(rejected === 2 && step === 3 && code === 1000 && reason.toString() === 'done' ? 'PASS' : 'FAIL');
    });
    return () => { socket.removeAllListeners(); socket.close(); };
  }, []);
  return <Detail markdown={status} />;
}
