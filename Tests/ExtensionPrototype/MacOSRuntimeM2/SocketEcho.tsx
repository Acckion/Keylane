import React, {useEffect, useState} from "react";
import {Detail} from "@raycast/api";

export default function Command() {
  const [status, setStatus] = useState("WAIT");
  useEffect(() => {
    let stage = 0;
    const ws = new WebSocket("wss://socket.example.test/feed", ["chat"]);
    const fail = () => { stage = -1; setStatus("FAIL"); ws.close(); };
    ws.onerror = fail;
    let observed = 0;
    const count = (event: MessageEvent) => {
      if (event.target !== ws) return fail();
      observed++;
    };
    ws.addEventListener("message", fail);
    ws.removeEventListener("message", fail);
    ws.addEventListener("message", count);
    ws.addEventListener("message", count);
    ws.onopen = () => {
      if (ws.protocol !== "chat" || stage !== 0) return fail();
      stage = 1;
      ws.send("hello");
      ws.send(Uint8Array.of(1, 2));
    };
    ws.onmessage = ({data}) => {
      if (stage === 1 && data === "hello") {
        stage = 2;
      } else if (stage === 2 && data instanceof ArrayBuffer && new Uint8Array(data).join(",") === "1,2") {
        stage = 3;
        ws.close(1000, "done");
      } else {
        fail();
      }
    };
    ws.onclose = e => setStatus(observed === 2 && stage === 3 && e.code === 1000 && e.wasClean ? "PASS" : "FAIL");
    return () => { ws.onclose = ws.onerror = null; ws.close(); };
  }, []);
  return <Detail markdown={status} />;
}
