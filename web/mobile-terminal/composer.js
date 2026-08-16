/* ttyd-mobile-composer:script */
(function (root, factory) {
  const api = factory();

  if (typeof module === "object" && module.exports) {
    module.exports = api;
  }

  if (root && root.document) {
    api.install(root);
  }
})(typeof globalThis !== "undefined" ? globalThis : this, function () {
  "use strict";

  const TERMINAL_SHORTCUTS = Object.freeze([
    { id: "escape", label: "Esc", bytes: "\x1b", title: "发送 Escape" },
    { id: "ctrlC", label: "Ctrl+C", bytes: "\x03", title: "中断当前命令" },
    { id: "tab", label: "Tab", bytes: "\t", title: "发送 Tab" },
    { id: "arrowUp", label: "↑", bytes: "\x1b[A", title: "向上" },
    { id: "arrowDown", label: "↓", bytes: "\x1b[B", title: "向下" },
    { id: "arrowLeft", label: "←", bytes: "\x1b[D", title: "向左" },
    { id: "arrowRight", label: "→", bytes: "\x1b[C", title: "向右" }
  ]);

  function sendTerminalBytes(terminal, bytes) {
    if (!terminal || typeof terminal.input !== "function" || typeof bytes !== "string" || bytes.length === 0) {
      return false;
    }
    terminal.input(bytes, true);
    return true;
  }

  function normalizeComposerText(value) {
    return String(value ?? "")
      .replace(/\r\n?|\n|\t/g, " ")
      .replace(/[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]/g, "");
  }

  function submitComposerValue(terminal, value) {
    const text = normalizeComposerText(value);
    if (text.length > 0) {
      return sendTerminalBytes(terminal, text)
        ? { kind: "staged", clear: true }
        : { kind: "unavailable", clear: false };
    }
    return sendTerminalBytes(terminal, "\r")
      ? { kind: "enter", clear: false }
      : { kind: "unavailable", clear: false };
  }

  function insertTextAtSelection(input, text) {
    const value = String(input.value ?? "");
    const start = Number.isInteger(input.selectionStart) ? input.selectionStart : value.length;
    const end = Number.isInteger(input.selectionEnd) ? input.selectionEnd : start;
    const inserted = normalizeComposerText(text);
    input.value = value.slice(0, start) + inserted + value.slice(end);
    const cursor = start + inserted.length;
    if (typeof input.setSelectionRange === "function") {
      input.setSelectionRange(cursor, cursor);
    }
    return input.value;
  }

  async function pasteClipboardIntoInput(navigatorObject, input) {
    if (!navigatorObject.clipboard || typeof navigatorObject.clipboard.readText !== "function") {
      return false;
    }
    try {
      const text = await navigatorObject.clipboard.readText();
      insertTextAtSelection(input, text);
      return true;
    } catch (_) {
      return false;
    }
  }

  function install(windowObject) {
    const document = windowObject.document;
    let fitTimer = null;

    function terminal() {
      return windowObject.term && typeof windowObject.term.input === "function"
        ? windowObject.term
        : null;
    }

    function requestFit() {
      if (fitTimer !== null) {
        windowObject.clearTimeout(fitTimer);
      }
      fitTimer = windowObject.setTimeout(function () {
        fitTimer = null;
        const current = terminal();
        if (current && typeof current.fit === "function") {
          current.fit();
        }
      }, 120);
    }

    function buildUi() {
      if (document.getElementById("ttyd-mobile-console")) {
        return;
      }

      const consoleBar = document.createElement("section");
      consoleBar.id = "ttyd-mobile-console";
      consoleBar.className = "ttyd-mobile-console";
      consoleBar.setAttribute("aria-label", "Codex 输入");

      const shortcuts = document.createElement("div");
      shortcuts.className = "ttyd-mobile-console__shortcuts";
      shortcuts.setAttribute("role", "group");
      shortcuts.setAttribute("aria-label", "Codex 快捷键");

      const composerRow = document.createElement("div");
      composerRow.className = "ttyd-mobile-console__composer-row";

      const input = document.createElement("input");
      input.type = "text";
      input.id = "ttyd-mobile-console-input";
      input.className = "ttyd-mobile-console__input";
      input.autocomplete = "off";
      input.autocapitalize = "none";
      input.spellcheck = false;
      input.placeholder = "输入内容";
      input.setAttribute("aria-label", "Codex 输入内容");

      const submit = document.createElement("button");
      submit.type = "button";
      submit.className = "ttyd-mobile-console__submit";
      submit.textContent = "↵";
      submit.setAttribute("aria-label", "回车");

      const status = document.createElement("div");
      status.className = "ttyd-mobile-console__status";
      status.setAttribute("role", "status");
      status.setAttribute("aria-live", "polite");
      status.textContent = "";

      function focusInput() {
        windowObject.setTimeout(function () { input.focus(); }, 0);
      }

      function updateSubmitLabel() {
        submit.textContent = "↵";
      }

      function resizeInput() {
        updateSubmitLabel();
        requestFit();
      }

      function submitValue() {
        const result = submitComposerValue(terminal(), input.value);
        if (result.kind === "staged") {
          input.value = "";
          updateSubmitLabel();
          status.textContent = "已输入";
          resizeInput();
        } else if (result.kind === "enter") {
          status.textContent = "已确认";
        } else {
          status.textContent = "Codex 尚未就绪";
        }
        focusInput();
        return result;
      }

      input.addEventListener("input", resizeInput);
      input.addEventListener("keydown", function (event) {
        if (event.key !== "Enter" || event.isComposing || event.keyCode === 229) {
          return;
        }
        event.preventDefault();
        submitValue();
      });
      submit.addEventListener("pointerdown", function (event) { event.preventDefault(); });
      submit.addEventListener("click", submitValue);

      TERMINAL_SHORTCUTS.forEach(function (shortcut) {
        const button = document.createElement("button");
        button.type = "button";
        button.className = "ttyd-mobile-console__key";
        button.dataset.keyId = shortcut.id;
        button.textContent = shortcut.label;
        button.title = shortcut.title;
        button.setAttribute("aria-label", shortcut.title);
        button.addEventListener("pointerdown", function (event) { event.preventDefault(); });
        button.addEventListener("click", function () {
          if (sendTerminalBytes(terminal(), shortcut.bytes)) {
            status.textContent = "已发送 " + shortcut.label;
          } else {
            status.textContent = "Codex 尚未就绪";
          }
          focusInput();
        });
        shortcuts.append(button);
      });

      const paste = document.createElement("button");
      paste.type = "button";
      paste.className = "ttyd-mobile-console__key";
      paste.dataset.keyId = "ctrlV";
      paste.textContent = "Ctrl+V";
      paste.title = "把手机剪贴板内容放入输入框";
      paste.setAttribute("aria-label", paste.title);
      paste.addEventListener("pointerdown", function (event) { event.preventDefault(); });
      paste.addEventListener("click", async function () {
        const pasted = await pasteClipboardIntoInput(windowObject.navigator, input);
        status.textContent = pasted
          ? "已粘贴"
          : "无法读取剪贴板；请长按输入框粘贴";
        resizeInput();
        focusInput();
      });
      shortcuts.insertBefore(paste, shortcuts.children[2]);

      composerRow.append(input, submit);
      consoleBar.append(shortcuts, composerRow, status);
      document.body.append(consoleBar);

      if (typeof windowObject.ResizeObserver === "function") {
        new windowObject.ResizeObserver(requestFit).observe(consoleBar);
      }
      windowObject.addEventListener("orientationchange", requestFit);
      requestFit();
    }

    if (document.readyState === "loading") {
      document.addEventListener("DOMContentLoaded", buildUi, { once: true });
    } else {
      buildUi();
    }
  }

  return {
    TERMINAL_SHORTCUTS: TERMINAL_SHORTCUTS,
    insertTextAtSelection: insertTextAtSelection,
    install: install,
    normalizeComposerText: normalizeComposerText,
    pasteClipboardIntoInput: pasteClipboardIntoInput,
    sendTerminalBytes: sendTerminalBytes,
    submitComposerValue: submitComposerValue
  };
});
