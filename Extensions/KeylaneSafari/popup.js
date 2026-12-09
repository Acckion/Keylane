const status = document.getElementById("status");
const buttons = [...document.querySelectorAll("button")];
for (const button of buttons) {
  button.addEventListener("click", async () => {
    buttons.forEach(value => { value.disabled = true; });
    try {
      const reply = await browser.runtime.sendMessage({ kind: button.id });
      status.textContent = reply?.ok
        ? (button.id === "revoke" ? "已撤销读取。" : "已允许读取当前标签页。")
        : "未连接 Keylane，或当前标签页不可读取。";
    } catch {
      status.textContent = "未连接 Keylane，或当前标签页不可读取。";
    } finally {
      buttons.forEach(value => { value.disabled = false; });
    }
  });
}
