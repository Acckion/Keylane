import React, { useEffect, useState } from "react";
import { AI, Action, ActionPanel, Detail, environment } from "@raycast/api";

export default function Fixture({ arguments: fixtureArgs }) {
  const [output, setOutput] = useState("mount-pending");
  const mode = fixtureArgs.mode;
  if (environment.canAccess(AI) !== (mode !== "no-bridge" && mode !== "no-grant"))
    throw new Error("AI access must reflect both the signed grant and the attached host");
  if (!Object.isFrozen(AI.Model) || Object.getPrototypeOf(AI.Model) !== null || Object.keys(AI.Model).length !== 182 ||
      AI.Model["OpenAI_GPT-4.1_mini"] !== "raycast-sdk:OpenAI_GPT-4.1_mini")
    throw new Error("Expected immutable SDK symbol projection");
  useEffect(() => {
    AI.ask("mount must not run").then(
      () => setOutput("mount-leaked"),
      () => setOutput("mount-denied"),
    );
  }, []);
  return <Detail markdown={output} actions={<ActionPanel>
    <Action title="Ask fixture" onAction={async () => {
      const options = mode.startsWith("mapped") ? { model: AI.Model["OpenAI_GPT-4.1_mini"] } :
        mode === "unmapped" ? { model: AI.Model["OpenAI_GPT-4o"] } :
        mode === "unknown" ? { model: "raycast-sdk:nonexistent-model" } :
        mode === "missing-symbol" ? { model: AI.Model["nonexistent-model"] } :
        mode === "override-target" ? { model: AI.Model["OpenAI_GPT-4.1_mini"], endpoint: "https://guest.fixture.invalid" } : undefined;
      try { setOutput(await AI.ask("synthetic prompt 中文", options)); }
      catch (error) {
        setOutput(error.message.includes("model-unavailable") || error.message === "Reviewed AI model unavailable"
          ? "model-unavailable" : "ask-denied");
      }
    }} />
  </ActionPanel>} />;
}
