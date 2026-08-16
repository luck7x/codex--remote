/* ttyd-mobile-session-sidebar:script */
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

  const API_URL = "/api/sessions";
  const CODEX_TITLE_SPINNER_PATTERN = /^[⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏]\s/;
  const CODEX_IDLE_DELAY_MS = 700;

  function sessionStateLabel(state) {
    return state === "running" ? "Codex 执行中" : "Codex 空闲";
  }

  function titleIndicatesCodexActivity(title) {
    return CODEX_TITLE_SPINNER_PATTERN.test(String(title || ""));
  }

  function canonicalPath(value) {
    const path = String(value || "/").split(/[?#]/, 1)[0];
    const absolute = path.startsWith("/") ? path : "/" + path;
    return absolute.replace(/\/+$/, "") || "/";
  }

  function normalizeSession(value) {
    return {
      id: String(value && value.id || ""),
      name: String(value && value.name || "未命名会话").trim() || "未命名会话",
      path: String(value && value.path || ""),
      url: String(value && value.url || "/"),
      state: "stopped",
      managed: Boolean(value && value.managed)
    };
  }

  function isSelectedSession(windowObject, session, activeUrl) {
    const current = canonicalPath(activeUrl || windowObject.location.pathname);
    return current === canonicalPath(session.url);
  }

  async function requestJson(windowObject, url, options) {
    const response = await windowObject.fetch(url, {
      cache: "no-store",
      credentials: "same-origin",
      headers: { "Content-Type": "application/json" },
      ...options
    });
    let result;
    try {
      result = await response.json();
    } catch (_) {
      result = {};
    }
    if (!response.ok) {
      throw new Error(result.error || "电脑端会话服务请求失败。");
    }
    return result;
  }

  function install(windowObject) {
    const document = windowObject.document;
    if (!document || windowObject.parent !== windowObject || document.getElementById("ttyd-session-sidebar-root")) {
      return;
    }

    const baseSessionUrl = canonicalPath(windowObject.location.pathname);
    const sessionViews = new Map();
    const activityStates = new Map();
    const idleTimers = new Map();
    const observedTerminals = new WeakSet();
    let activeSessionUrl = baseSessionUrl;
    let sessions = [];
    let refreshTimer = null;
    if (canonicalPath(windowObject.location.pathname) !== "/") {
      windowObject.history.replaceState({ ttydShell: true }, "", "/");
    }

    const root = document.createElement("aside");
    root.id = "ttyd-session-sidebar-root";
    root.className = "ttyd-session-sidebar";
    root.setAttribute("aria-label", "Codex 会话");
    root.innerHTML = `
      <button class="ttyd-session-sidebar__backdrop" type="button" aria-label="关闭会话侧边栏"></button>
      <div class="ttyd-session-sidebar__panel" role="dialog" aria-modal="true" aria-labelledby="ttyd-session-sidebar-title">
        <header class="ttyd-session-sidebar__header">
          <div>
            <p class="ttyd-session-sidebar__kicker">REMOTE WORKSPACE</p>
            <h2 id="ttyd-session-sidebar-title">Codex 会话</h2>
          </div>
          <button class="ttyd-session-sidebar__close" type="button" aria-label="关闭会话侧边栏">×</button>
        </header>
        <div class="ttyd-session-sidebar__summary" role="status" aria-live="polite">
          <span class="ttyd-session-sidebar__summary-dot" aria-hidden="true"></span>
          <span class="ttyd-session-sidebar__summary-text">正在连接电脑端会话服务</span>
        </div>
        <div class="ttyd-session-sidebar__list" role="list" aria-label="Codex 会话列表">
          <p class="ttyd-session-sidebar__empty">正在读取会话…</p>
        </div>
        <button class="ttyd-session-sidebar__add" type="button">
          <span aria-hidden="true">＋</span>
          <span>新建 Codex 会话</span>
        </button>
      </div>
      <section class="ttyd-session-sidebar__sheet" role="dialog" aria-modal="true" aria-labelledby="ttyd-session-form-title" hidden>
        <div class="ttyd-session-sidebar__sheet-card">
          <div class="ttyd-session-sidebar__sheet-heading">
            <div>
              <p class="ttyd-session-sidebar__kicker">DESKTOP CONTROL</p>
              <h2 id="ttyd-session-form-title">新建 Codex 会话</h2>
            </div>
            <button class="ttyd-session-sidebar__form-close" type="button" aria-label="关闭新建会话表单">×</button>
          </div>
          <form class="ttyd-session-sidebar__form">
            <label>会话名称<input name="name" type="text" maxlength="48" placeholder="例如：前端重构" required /></label>
            <label>工作目录<input name="path" type="text" maxlength="1024" placeholder="电脑上的绝对路径" required /></label>
            <p class="ttyd-session-sidebar__form-error" role="alert" hidden></p>
            <div class="ttyd-session-sidebar__form-actions">
              <button class="ttyd-session-sidebar__cancel" type="button">取消</button>
              <button class="ttyd-session-sidebar__create" type="submit">创建并打开</button>
            </div>
          </form>
        </div>
      </section>
    `;

    const list = root.querySelector(".ttyd-session-sidebar__list");
    const summary = root.querySelector(".ttyd-session-sidebar__summary");
    const summaryText = root.querySelector(".ttyd-session-sidebar__summary-text");
    const addButton = root.querySelector(".ttyd-session-sidebar__add");
    const formSheet = root.querySelector(".ttyd-session-sidebar__sheet");
    const form = root.querySelector(".ttyd-session-sidebar__form");
    const formError = root.querySelector(".ttyd-session-sidebar__form-error");
    const createButton = root.querySelector(".ttyd-session-sidebar__create");
    const pathInput = form.elements.path;

    const toggle = document.createElement("button");
    toggle.type = "button";
    toggle.id = "ttyd-session-sidebar-toggle";
    toggle.className = "ttyd-session-sidebar__toggle";
    toggle.setAttribute("aria-label", "打开 Codex 会话列表");
    toggle.setAttribute("aria-expanded", "false");
    toggle.innerHTML = '<span aria-hidden="true">☰</span><span class="ttyd-session-sidebar__toggle-label">会话</span>';

    function setOpen(open) {
      root.classList.toggle("is-open", open);
      toggle.setAttribute("aria-expanded", String(open));
      if (open) {
        root.querySelector(".ttyd-session-sidebar__close").focus();
        refreshSessions();
      } else {
        toggle.focus();
      }
    }

    function setFormOpen(open) {
      formSheet.hidden = !open;
      root.classList.toggle("is-form-open", open);
      formError.hidden = true;
      if (open) {
        form.querySelector("input").focus();
      }
    }

    function updateSummary() {
      const running = sessions.filter(function (session) { return session.state === "running"; }).length;
      summary.classList.remove("is-error");
      summary.classList.toggle("is-stopped", running === 0);
      summaryText.textContent = sessions.length + " 个真实会话 · " + running + " 个 Codex 执行中";
    }

    function setSessionState(url, state) {
      const target = canonicalPath(url);
      if (activityStates.get(target) === state) {
        return;
      }
      activityStates.set(target, state);
      sessions = sessions.map(function (session) {
        return canonicalPath(session.url) === target ? { ...session, state: state } : session;
      });
      renderSessions();
      updateSummary();
    }

    function observeCodexActivity(url, title) {
      const target = canonicalPath(url);
      const pending = idleTimers.get(target);
      if (pending !== undefined) {
        windowObject.clearTimeout(pending);
        idleTimers.delete(target);
      }
      if (titleIndicatesCodexActivity(title)) {
        setSessionState(target, "running");
        return;
      }
      idleTimers.set(target, windowObject.setTimeout(function () {
        idleTimers.delete(target);
        setSessionState(target, "stopped");
      }, CODEX_IDLE_DELAY_MS));
    }

    function observeTerminal(viewWindow, url, attempts) {
      const remaining = attempts === undefined ? 120 : attempts;
      let terminal = null;
      try {
        terminal = viewWindow.term;
      } catch (_) {
        return;
      }
      if (!terminal || typeof terminal.onTitleChange !== "function") {
        if (remaining > 0) {
          windowObject.setTimeout(function () { observeTerminal(viewWindow, url, remaining - 1); }, 100);
        }
        return;
      }
      if (observedTerminals.has(terminal)) {
        return;
      }
      observedTerminals.add(terminal);
      terminal.onTitleChange(function (title) { observeCodexActivity(url, title); });
      if (typeof terminal.onBell === "function") {
        terminal.onBell(function () { observeCodexActivity(url, ""); });
      }
      observeCodexActivity(url, terminal.title || "");
    }

    function startCodex(viewWindow, frame, attempts) {
      const remaining = attempts === undefined ? 120 : attempts;
      let terminal = null;
      try {
        terminal = viewWindow.term;
      } catch (_) {
        return;
      }
      if (!terminal || typeof terminal.input !== "function") {
        if (remaining > 0) {
          windowObject.setTimeout(function () { startCodex(viewWindow, frame, remaining - 1); }, 100);
        }
        return;
      }
      if (frame.dataset.codexAutoStarted === "true") {
        return;
      }
      frame.dataset.codexAutoStarted = "true";
      windowObject.setTimeout(function () {
        terminal.input("codex", true);
        terminal.input("\r", true);
      }, 500);
    }

    function activateSession(session) {
      const target = canonicalPath(session.url);
      sessionViews.forEach(function (frame) { frame.hidden = true; });
      if (target !== baseSessionUrl) {
        let frame = sessionViews.get(target);
        if (!frame) {
          frame = document.createElement("iframe");
          frame.className = "ttyd-session-view";
          frame.title = session.name;
          frame.addEventListener("load", function () {
            observeTerminal(frame.contentWindow, target);
            startCodex(frame.contentWindow, frame);
          });
          frame.src = session.url;
          document.body.append(frame);
          sessionViews.set(target, frame);
        }
        frame.hidden = false;
      }
      activeSessionUrl = target;
      document.body.classList.toggle("ttyd-session-view-active", target !== baseSessionUrl);
      renderSessions();
      setOpen(false);
    }

    async function renameSession(session) {
      const name = windowObject.prompt("修改会话名称", session.name);
      if (name === null || name.trim() === session.name) {
        return;
      }
      try {
        await requestJson(windowObject, API_URL + "/" + encodeURIComponent(session.id), {
          method: "PATCH",
          body: JSON.stringify({ name: name.trim() })
        });
        await refreshSessions();
      } catch (error) {
        windowObject.alert(error.message);
      }
    }

    async function closeSession(session) {
      if (!windowObject.confirm("关闭 Codex 会话“" + session.name + "”？")) {
        return;
      }
      const selected = isSelectedSession(windowObject, session, activeSessionUrl);
      try {
        await requestJson(windowObject, API_URL + "/" + encodeURIComponent(session.id), { method: "DELETE" });
        const target = canonicalPath(session.url);
        const frame = sessionViews.get(target);
        if (frame) {
          frame.hidden = true;
        }
        activityStates.delete(target);
        const pending = idleTimers.get(target);
        if (pending !== undefined) {
          windowObject.clearTimeout(pending);
          idleTimers.delete(target);
        }
        if (selected) {
          const rootSession = sessions.find(function (item) { return item.id === "current-terminal"; });
          if (rootSession) {
            activateSession(rootSession);
          }
        }
        await refreshSessions();
      } catch (error) {
        windowObject.alert(error.message);
      }
    }

    function renderSessions() {
      list.innerHTML = "";
      sessions.forEach(function (session) {
        const selected = isSelectedSession(windowObject, session, activeSessionUrl);
        const row = document.createElement("div");
        row.className = "ttyd-session-sidebar__session" + (selected ? " is-selected" : "");
        row.dataset.state = session.state;
        row.setAttribute("role", "listitem");

        const open = document.createElement("button");
        open.type = "button";
        open.className = "ttyd-session-sidebar__session-open";
        if (selected) {
          open.setAttribute("aria-current", "page");
        }
        open.innerHTML = `
          <span class="ttyd-session-sidebar__session-mark" aria-hidden="true"></span>
          <span class="ttyd-session-sidebar__session-copy">
            <strong></strong>
            <small></small>
            <span class="ttyd-session-sidebar__session-status"><i aria-hidden="true"></i><span></span></span>
          </span>
          <span class="ttyd-session-sidebar__session-check" aria-hidden="true">✓</span>
        `;
        open.querySelector("strong").textContent = session.name;
        open.querySelector("small").textContent = session.path;
        open.querySelector(".ttyd-session-sidebar__session-status span").textContent = sessionStateLabel(session.state);
        open.addEventListener("click", function () {
          if (!selected) {
            activateSession(session);
          } else {
            setOpen(false);
          }
        });
        row.append(open);

        if (session.managed) {
          const actions = document.createElement("div");
          actions.className = "ttyd-session-sidebar__session-actions";
          const rename = document.createElement("button");
          rename.type = "button";
          rename.textContent = "改名";
          rename.addEventListener("click", function () { renameSession(session); });
          const close = document.createElement("button");
          close.type = "button";
          close.textContent = "关闭";
          close.addEventListener("click", function () { closeSession(session); });
          actions.append(rename, close);
          row.append(actions);
        }
        list.append(row);
      });
    }

    async function refreshSessions() {
      try {
        const result = await requestJson(windowObject, API_URL);
        sessions = Array.isArray(result.sessions) ? result.sessions.map(normalizeSession) : [];
        const rootSession = sessions.find(function (session) { return session.id === "current-terminal"; });
        pathInput.placeholder = rootSession && rootSession.path.startsWith("/")
          ? "/Users/name/project"
          : "D:\\work\\project";
        const known = new Set(sessions.map(function (session) { return canonicalPath(session.url); }));
        activityStates.forEach(function (_, url) {
          if (!known.has(url)) {
            activityStates.delete(url);
          }
        });
        sessions = sessions.map(function (session) {
          return { ...session, state: activityStates.get(canonicalPath(session.url)) || "stopped" };
        });
        const activeExists = sessions.some(function (session) {
          return canonicalPath(session.url) === activeSessionUrl;
        });
        if (!activeExists) {
          const rootSession = sessions.find(function (session) { return session.id === "current-terminal"; });
          if (rootSession) {
            activateSession(rootSession);
          }
        }
        renderSessions();
        updateSummary();
        addButton.disabled = false;
      } catch (_) {
        sessions = [];
        list.innerHTML = '<p class="ttyd-session-sidebar__empty">会话管理器未启用</p>';
        summary.classList.remove("is-stopped");
        summary.classList.add("is-error");
        summaryText.textContent = "请在电脑启动 Remote Codex Host";
        addButton.disabled = true;
      }
    }

    toggle.addEventListener("click", function () { setOpen(true); });
    root.querySelector(".ttyd-session-sidebar__backdrop").addEventListener("click", function () { setOpen(false); });
    root.querySelector(".ttyd-session-sidebar__close").addEventListener("click", function () { setOpen(false); });
    addButton.addEventListener("click", function () { setFormOpen(true); });
    root.querySelector(".ttyd-session-sidebar__form-close").addEventListener("click", function () { setFormOpen(false); });
    root.querySelector(".ttyd-session-sidebar__cancel").addEventListener("click", function () { setFormOpen(false); });
    form.addEventListener("submit", async function (event) {
      event.preventDefault();
      formError.hidden = true;
      createButton.disabled = true;
      createButton.textContent = "正在创建…";
      try {
        const data = new windowObject.FormData(form);
        const result = await requestJson(windowObject, API_URL, {
          method: "POST",
          body: JSON.stringify({ name: data.get("name"), path: data.get("path") })
        });
        const session = normalizeSession(result.session);
        sessions.push(session);
        setFormOpen(false);
        form.reset();
        activateSession(session);
        await refreshSessions();
      } catch (error) {
        formError.hidden = false;
        formError.textContent = error.message;
      } finally {
        createButton.disabled = false;
        createButton.textContent = "创建并打开";
      }
    });
    document.addEventListener("keydown", function (event) {
      if (event.key === "Escape" && root.classList.contains("is-form-open")) {
        setFormOpen(false);
      } else if (event.key === "Escape" && root.classList.contains("is-open")) {
        setOpen(false);
      }
    });
    document.body.append(toggle, root);
    refreshSessions();
    observeTerminal(windowObject, baseSessionUrl);
    if (document.querySelector('meta[name="remote-codex-auto-start-root"][content="true"]')) {
      startCodex(windowObject, document.documentElement);
    }
    refreshTimer = windowObject.setInterval(refreshSessions, 5000);
    windowObject.addEventListener("beforeunload", function () {
      if (refreshTimer !== null) {
        windowObject.clearInterval(refreshTimer);
      }
    }, { once: true });
  }

  return {
    API_URL: API_URL,
    canonicalPath: canonicalPath,
    install: install,
    isSelectedSession: isSelectedSession,
    normalizeSession: normalizeSession,
    requestJson: requestJson,
    sessionStateLabel: sessionStateLabel,
    titleIndicatesCodexActivity: titleIndicatesCodexActivity
  };
});
