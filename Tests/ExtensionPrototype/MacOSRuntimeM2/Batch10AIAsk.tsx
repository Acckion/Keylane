import React, { useEffect, useState } from "react";
import { AI, Action, ActionPanel, Detail } from "@raycast/api";

export default function Fixture() {
  const [output, setOutput] = useState("mount-pending");
  useEffect(() => {
    AI.ask("mount must not run").then(
      () => setOutput("mount-leaked"),
      () => setOutput("mount-denied"),
    );
  }, []);
  return <Detail markdown={output} actions={<ActionPanel>
    <Action title="Ask fixture" onAction={async () => {
      try { setOutput(await AI.ask("synthetic prompt 中文")); }
      catch { setOutput("ask-denied"); }
    }} />
  </ActionPanel>} />;
}
