import { executeSQL } from "@raycast/utils";
export default async function ({ arguments: { mode } }) {
  if (mode === "denied") {
    let denied = false;
    try { await executeSQL("/assets/sample.sqlite", "SELECT 1"); } catch { denied = true; }
    if (!denied) throw Error("Missing capability did not deny query");
    return;
  }
  const rows = await executeSQL("/assets/sample.sqlite", "SELECT title, bytes FROM records");
  if (rows.length !== 1 || rows[0].title !== "测试" || rows[0].bytes.join(",") !== "0,128,255") {
    throw Error("Unexpected SQL projection");
  }
}
