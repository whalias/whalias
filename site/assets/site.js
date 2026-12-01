(function () {
  'use strict';

  var docEl = document.documentElement;
  docEl.classList.add('js-ready');

  /* ------------------------------------------------------------------------
     1. Storage & History Helpers (100% file:// SecurityError-safe)
     ------------------------------------------------------------------------ */
  function safeGetStorage(key) {
    try {
      return window.localStorage.getItem(key);
    } catch (e) {
      return null;
    }
  }

  function safeSetStorage(key, value) {
    try {
      window.localStorage.setItem(key, value);
    } catch (e) {}
  }

  function safeReplaceHash(hash) {
    try {
      if (window.history && typeof window.history.replaceState === 'function') {
        var cleanHash = hash.charAt(0) === '#' ? hash : '#' + hash;
        window.history.replaceState(null, '', cleanHash);
      }
    } catch (e) {}
  }

  /* Normalizes file:///.../site/install.html, https://whalias.dev/install.html,
     Cloudflare Pages pretty URLs (/install, /install/) and / to "install.html" / "index.html". */
  function pageFileFromPath(pathname) {
    var path = String(pathname || '').replace(/\/+$/, '');
    var last = path.slice(path.lastIndexOf('/') + 1);
    try {
      last = decodeURIComponent(last);
    } catch (e) {}
    last = last.toLowerCase();
    if (!last) return 'index.html';
    if (/\.html?$/.test(last)) return last.replace(/\.htm$/, '.html');
    if (last.indexOf('.') === -1) return last + '.html';
    return last;
  }

  function getCurrentPageFile() {
    return pageFileFromPath(window.location.pathname);
  }

  /* Returns the page file an href points at, or '' for same-document "#hash" hrefs. */
  function pageFileFromHref(href) {
    var raw = String(href || '');
    var hashIdx = raw.indexOf('#');
    var pathPart = hashIdx === -1 ? raw : raw.slice(0, hashIdx);
    var queryIdx = pathPart.indexOf('?');
    if (queryIdx !== -1) pathPart = pathPart.slice(0, queryIdx);
    if (!pathPart) return '';
    if (/^[a-z][a-z0-9+.-]*:/i.test(pathPart) || pathPart.indexOf('//') === 0) {
      try {
        var resolved = new URL(raw, window.location.href);
        if (resolved.protocol !== window.location.protocol || resolved.host !== window.location.host) {
          return null;
        }
        return pageFileFromPath(resolved.pathname);
      } catch (e) {
        return null;
      }
    }
    return pageFileFromPath(pathPart);
  }

  function isSamePageHref(href) {
    var page = pageFileFromHref(href);
    return page === '' || page === getCurrentPageFile();
  }

  /* ------------------------------------------------------------------------
     2. Color Theme Toggle ([data-theme-toggle])
     ------------------------------------------------------------------------ */
  function getEffectiveTheme() {
    var explicit = docEl.getAttribute('data-theme');
    if (explicit === 'light' || explicit === 'dark') {
      return explicit;
    }
    try {
      if (window.matchMedia && window.matchMedia('(prefers-color-scheme: dark)').matches) {
        return 'dark';
      }
    } catch (e) {}
    return 'light';
  }

  function updateThemeToggleLabels() {
    var current = getEffectiveTheme();
    var nextLabel = current === 'dark' ? 'Switch to light theme' : 'Switch to dark theme';
    var buttons = document.querySelectorAll('[data-theme-toggle]');
    for (var i = 0; i < buttons.length; i++) {
      buttons[i].setAttribute('aria-label', nextLabel);
      buttons[i].setAttribute('title', nextLabel);
    }
  }

  function toggleTheme() {
    var next = getEffectiveTheme() === 'dark' ? 'light' : 'dark';
    docEl.setAttribute('data-theme', next);
    safeSetStorage('whalias-theme', next);
    updateThemeToggleLabels();
  }

  /* ------------------------------------------------------------------------
     3. Mobile Navigation Drawer ([data-nav-toggle]) & Mobile Docs Sidebar
     ------------------------------------------------------------------------ */
  function setNavOpen(isOpen) {
    var header = document.querySelector('.site-header');
    var nav = document.getElementById('site-nav');
    var toggles = document.querySelectorAll('[data-nav-toggle]');

    docEl.classList.toggle('nav-open', isOpen);
    if (header) header.classList.toggle('nav-open', isOpen);
    if (nav) nav.classList.toggle('nav-open', isOpen);

    for (var i = 0; i < toggles.length; i++) {
      toggles[i].setAttribute('aria-expanded', isOpen ? 'true' : 'false');
    }
  }

  function isNavOpen() {
    return docEl.classList.contains('nav-open');
  }

  function initMobileDocsSidebar() {
    var shell = document.querySelector('.docs-shell');
    var sidebar = shell ? shell.querySelector('.docs-sidebar') : null;
    if (!shell || !sidebar || shell.querySelector('.docs-sidebar-toggle')) {
      return;
    }

    var activeLink = sidebar.querySelector('.sidebar-link[aria-current="page"]');
    var labelText = activeLink ? 'Docs: ' + activeLink.textContent.trim() : 'Documentation menu';

    var btn = document.createElement('button');
    btn.type = 'button';
    btn.className = 'docs-sidebar-toggle';
    btn.setAttribute('aria-expanded', 'false');
    if (!sidebar.id) sidebar.id = 'docs-sidebar';
    btn.setAttribute('aria-controls', sidebar.id);

    var span = document.createElement('span');
    span.textContent = labelText;

    var iconWrap = document.createElement('span');
    iconWrap.setAttribute('aria-hidden', 'true');
    iconWrap.innerHTML = '<svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="m6 9 6 6 6-6"/></svg>';

    btn.appendChild(span);
    btn.appendChild(iconWrap);
    shell.insertBefore(btn, sidebar);

    btn.addEventListener('click', function () {
      var open = !sidebar.classList.contains('is-open');
      sidebar.classList.toggle('is-open', open);
      btn.setAttribute('aria-expanded', open ? 'true' : 'false');
    });

    sidebar.addEventListener('click', function (ev) {
      var link = ev.target && ev.target.closest ? ev.target.closest('a') : null;
      if (link && window.innerWidth <= 860) {
        sidebar.classList.remove('is-open');
        btn.setAttribute('aria-expanded', 'false');
      }
    });
  }

  /* ------------------------------------------------------------------------
     4. Copy-to-Clipboard ([data-copy]) with file:// Textarea Fallback
     ------------------------------------------------------------------------ */
  var copyStateMap = typeof WeakMap === 'function' ? new WeakMap() : null;

  function fallbackCopyText(text) {
    var previousFocus = document.activeElement;
    var ta = document.createElement('textarea');
    ta.value = text;
    ta.setAttribute('readonly', '');
    ta.style.position = 'fixed';
    ta.style.top = '-9999px';
    ta.style.left = '-9999px';
    ta.style.opacity = '0';
    document.body.appendChild(ta);

    var ok = false;
    try {
      ta.focus();
      ta.select();
      ta.setSelectionRange(0, ta.value.length);
      ok = document.execCommand('copy');
    } catch (e) {
      ok = false;
    }

    document.body.removeChild(ta);
    if (previousFocus && typeof previousFocus.focus === 'function') {
      try {
        previousFocus.focus({ preventScroll: true });
      } catch (e) {
        previousFocus.focus();
      }
    }
    return ok;
  }

  function writeClipboard(text, onDone) {
    if (
      navigator.clipboard &&
      typeof navigator.clipboard.writeText === 'function' &&
      window.isSecureContext
    ) {
      navigator.clipboard.writeText(text).then(
        function () {
          onDone(true);
        },
        function () {
          onDone(fallbackCopyText(text));
        }
      );
      return;
    }
    onDone(fallbackCopyText(text));
  }

  function resolveCopyText(btn) {
    if (btn.hasAttribute('data-copy-text')) {
      return btn.getAttribute('data-copy-text') || '';
    }

    var targetSel = btn.getAttribute('data-copy-target');
    if (targetSel) {
      try {
        var targetEl = document.querySelector(targetSel);
        if (targetEl) return targetEl.textContent || '';
      } catch (e) {}
    }

    var block = btn.closest('.code-block');
    if (block) {
      var codeEl = block.querySelector('pre code') || block.querySelector('pre');
      if (codeEl) return codeEl.textContent || '';
    }

    var term = btn.closest('.terminal-mock');
    if (term) {
      var termCode = term.querySelector('pre code') || term.querySelector('pre') || term.querySelector('.terminal-body');
      if (termCode) return termCode.textContent || '';
    }

    var parent = btn.parentElement;
    if (parent) {
      var sibCode = parent.querySelector('pre code, pre, code');
      if (sibCode && sibCode !== btn) return sibCode.textContent || '';
    }

    return '';
  }

  function showCopiedFeedback(btn) {
    var record = copyStateMap ? copyStateMap.get(btn) : btn.__whaliasCopyState;
    if (!record) {
      record = {
        originalText: btn.textContent,
        timer: null
      };
      if (copyStateMap) {
        copyStateMap.set(btn, record);
      } else {
        btn.__whaliasCopyState = record;
      }
    }

    if (record.timer) {
      window.clearTimeout(record.timer);
    }

    btn.classList.add('is-copied');
    btn.textContent = 'Copied!';

    record.timer = window.setTimeout(function () {
      btn.classList.remove('is-copied');
      btn.textContent = record.originalText;
      record.timer = null;
    }, 2500);
  }

  /* ------------------------------------------------------------------------
     5. Accessible Tabs ([data-tabs]) + URL Hash & Sidebar Sublink Sync
     ------------------------------------------------------------------------ */
  var tabGroups = [];
  var rebuildAutoToc = null;
  var refreshScrollSpy = null;

  function getDirectTabButtons(tabsEl) {
    var list = tabsEl.querySelector('.tab-list');
    if (!list) return [];
    return Array.prototype.slice.call(list.querySelectorAll('[data-tab]'));
  }

  function getDirectTabPanels(tabsEl) {
    var all = tabsEl.querySelectorAll('[data-panel]');
    var out = [];
    for (var i = 0; i < all.length; i++) {
      if (all[i].closest('[data-tabs]') === tabsEl) {
        out.push(all[i]);
      }
    }
    return out;
  }

  function activateTabInGroup(group, tabKey, options) {
    var opts = options || {};
    var matched = false;

    for (var i = 0; i < group.buttons.length; i++) {
      var btn = group.buttons[i];
      var isTarget = btn.getAttribute('data-tab') === tabKey;
      if (isTarget) matched = true;
      btn.classList.toggle('is-active', isTarget);
      btn.setAttribute('aria-selected', isTarget ? 'true' : 'false');
      btn.setAttribute('tabindex', isTarget ? '0' : '-1');
      if (isTarget && opts.focusTab) {
        btn.focus();
      }
    }

    if (!matched) return false;

    for (var j = 0; j < group.panels.length; j++) {
      var panel = group.panels[j];
      var active = panel.getAttribute('data-panel') === tabKey || panel.id === tabKey;
      panel.classList.toggle('is-active', active);
      panel.hidden = !active;
    }

    if (opts.updateHash && group.syncHash) {
      safeReplaceHash('#' + tabKey);
      updateSidebarSublinkHighlight(tabKey);
    }

    if (typeof rebuildAutoToc === 'function') {
      rebuildAutoToc();
    }

    return true;
  }

  function initTabs() {
    var nodes = document.querySelectorAll('[data-tabs]');
    for (var idx = 0; idx < nodes.length; idx++) {
      (function (tabsEl, groupIndex) {
        var buttons = getDirectTabButtons(tabsEl);
        var panels = getDirectTabPanels(tabsEl);
        if (!buttons.length || !panels.length) return;

        var group = {
          el: tabsEl,
          buttons: buttons,
          panels: panels,
          syncHash: tabsEl.getAttribute('data-sync-hash') === 'true'
        };

        var initialKey = null;

        for (var i = 0; i < buttons.length; i++) {
          var btn = buttons[i];
          var key = btn.getAttribute('data-tab');
          if (!btn.id) {
            btn.id = 'whalias-tab-' + groupIndex + '-' + key;
          }
          btn.setAttribute('role', 'tab');

          if (
            initialKey === null &&
            (btn.classList.contains('is-active') || btn.getAttribute('aria-selected') === 'true')
          ) {
            initialKey = key;
          }
        }

        if (initialKey === null) {
          initialKey = buttons[0].getAttribute('data-tab');
        }

        for (var j = 0; j < panels.length; j++) {
          var panel = panels[j];
          var pKey = panel.getAttribute('data-panel');
          if (!panel.id) {
            panel.id = pKey ? 'whalias-panel-' + groupIndex + '-' + pKey : 'whalias-panel-' + groupIndex + '-' + j;
          }
          panel.setAttribute('role', 'tabpanel');

          for (var b = 0; b < buttons.length; b++) {
            if (buttons[b].getAttribute('data-tab') === pKey) {
              buttons[b].setAttribute('aria-controls', panel.id);
              if (!panel.hasAttribute('aria-labelledby')) {
                panel.setAttribute('aria-labelledby', buttons[b].id);
              }
            }
          }
        }

        activateTabInGroup(group, initialKey, { updateHash: false, focusTab: false });

        for (var k = 0; k < buttons.length; k++) {
          (function (btn) {
            btn.addEventListener('click', function () {
              var key = btn.getAttribute('data-tab');
              activateTabInGroup(group, key, { updateHash: true, focusTab: false });
            });

            btn.addEventListener('keydown', function (ev) {
              var currentIdx = group.buttons.indexOf(btn);
              if (currentIdx === -1) return;

              var nextIdx = -1;
              if (ev.key === 'ArrowRight' || ev.key === 'ArrowDown') {
                nextIdx = (currentIdx + 1) % group.buttons.length;
              } else if (ev.key === 'ArrowLeft' || ev.key === 'ArrowUp') {
                nextIdx = (currentIdx - 1 + group.buttons.length) % group.buttons.length;
              } else if (ev.key === 'Home') {
                nextIdx = 0;
              } else if (ev.key === 'End') {
                nextIdx = group.buttons.length - 1;
              }

              if (nextIdx !== -1) {
                ev.preventDefault();
                var targetBtn = group.buttons[nextIdx];
                activateTabInGroup(group, targetBtn.getAttribute('data-tab'), {
                  updateHash: true,
                  focusTab: true
                });
              }
            });
          })(buttons[k]);
        }

        tabGroups.push(group);
      })(nodes[idx], idx);
    }
  }

  function decodeHash(rawHash) {
    if (!rawHash) return '';
    var clean = rawHash.charAt(0) === '#' ? rawHash.slice(1) : rawHash;
    try {
      return decodeURIComponent(clean);
    } catch (e) {
      return clean;
    }
  }

  /* Accepts one id or an array of ids (e.g. the scroll-spy heading plus its parent h2 section) */
  function updateSidebarSublinkHighlight(activeIdOrIds) {
    var sublinks = document.querySelectorAll('.sidebar-sublink');
    if (!sublinks.length) return;

    /* Scroll-spy ids must not erase the highlight of the selected hash-synced tab (#macos/#linux/#windows) */
    var activeIds = {};
    var idList = Object.prototype.toString.call(activeIdOrIds) === '[object Array]' ? activeIdOrIds : [activeIdOrIds];
    for (var n = 0; n < idList.length; n++) {
      if (idList[n]) activeIds[idList[n]] = true;
    }
    for (var g = 0; g < tabGroups.length; g++) {
      if (!tabGroups[g].syncHash) continue;
      for (var p = 0; p < tabGroups[g].panels.length; p++) {
        var panel = tabGroups[g].panels[p];
        if (!panel.hidden) {
          if (panel.id) activeIds[panel.id] = true;
          var key = panel.getAttribute('data-panel');
          if (key) activeIds[key] = true;
        }
      }
    }
    /* Only install.html has id'd top-level OS panels, so other pages never highlight #macos/#linux/#windows */
    var osPanels = document.querySelectorAll('[data-os-panel][id]');
    for (var q = 0; q < osPanels.length; q++) {
      if (!osPanels[q].hidden && isTopLevelOsPanel(osPanels[q])) activeIds[osPanels[q].id] = true;
    }

    for (var i = 0; i < sublinks.length; i++) {
      var link = sublinks[i];
      var href = link.getAttribute('href') || '';
      var hashIdx = href.indexOf('#');
      var hashPart = hashIdx === -1 ? '' : decodeHash(href.slice(hashIdx));
      var match = Boolean(hashPart && activeIds[hashPart] && isSamePageHref(href));
      link.classList.toggle('is-active', match);
      if (match) {
        link.setAttribute('aria-current', 'location');
      } else if (link.getAttribute('aria-current') === 'location') {
        link.removeAttribute('aria-current');
      }
    }
  }

  /* Re-derives sublink highlight from scroll position so arbitrary hash targets (#main-content, #dns) never clear it */
  function refreshSidebarHighlight(fallbackId) {
    if (typeof refreshScrollSpy === 'function') {
      refreshScrollSpy();
    } else {
      updateSidebarSublinkHighlight(fallbackId);
    }
  }

  /* behavior 'auto' defers to html { scroll-behavior }, which prefers-reduced-motion turns off */
  function scrollToTarget(el) {
    if (!el) return;
    try {
      el.scrollIntoView({ behavior: 'auto', block: 'start' });
    } catch (e) {
      el.scrollIntoView(true);
    }
  }

  function focusWithoutScroll(el) {
    if (!el || typeof el.focus !== 'function') return;
    if (!el.hasAttribute('tabindex') && !/^(A|BUTTON|INPUT|SELECT|TEXTAREA)$/.test(el.tagName)) {
      el.setAttribute('tabindex', '-1');
    }
    try {
      el.focus({ preventScroll: true });
    } catch (e) {
      el.focus();
    }
  }

  /* True when a hash points at a tab panel or into a hidden panel, so native anchor navigation cannot reach it */
  function hashNeedsTabActivation(hashId) {
    if (!hashId) return false;
    if (isValidOs(hashId) && document.querySelector('[data-os-panel]')) return true;
    for (var i = 0; i < tabGroups.length; i++) {
      var group = tabGroups[i];
      for (var p = 0; p < group.panels.length; p++) {
        if (group.panels[p].getAttribute('data-panel') === hashId || group.panels[p].id === hashId) {
          return true;
        }
      }
    }
    var el = document.getElementById(hashId);
    return Boolean(el && el.closest('[data-panel][hidden], [data-os-panel][hidden]'));
  }

  function activateHashTarget(hashId, shouldScroll) {
    if (!hashId) return false;

    /* 0a. Explicit #macos / #linux / #windows selects (and persists) that OS page-wide */
    var osTarget = document.getElementById(hashId);
    if (isValidOs(hashId) && (osTarget || document.querySelector('[data-os-panel]'))) {
      applyOsState(hashId, { persist: true });
      if (!osTarget || osTarget.closest('[data-os-panel]')) {
        if (shouldScroll && osTarget) {
          scrollToTarget(isTopLevelOsPanel(osTarget) ? osScrollTarget(osTarget) : osTarget);
        }
        refreshSidebarHighlight(hashId);
        return true;
      }
    }

    /* 0b. Target nested inside another OS's panel switches the page to that OS (without persisting) */
    var osPanel = osTarget ? osTarget.closest('[data-os-panel]') : null;
    if (osPanel && osPanel.getAttribute('data-os-panel') !== currentOs) {
      applyOsState(osPanel.getAttribute('data-os-panel'), { persist: false });
    }

    /* 1. Direct match on a [data-panel] or tab key */
    for (var i = 0; i < tabGroups.length; i++) {
      var group = tabGroups[i];
      for (var p = 0; p < group.panels.length; p++) {
        var panel = group.panels[p];
        var pKey = panel.getAttribute('data-panel');
        if (pKey === hashId || panel.id === hashId) {
          activateTabInGroup(group, pKey, { updateHash: false, focusTab: false });
          if (shouldScroll) {
            scrollToTarget(group.el);
          }
          refreshSidebarHighlight(hashId);
          return true;
        }
      }
    }

    /* 2. Target element nested inside a hidden [data-panel] */
    var targetEl = document.getElementById(hashId);
    if (targetEl) {
      var parentPanel = targetEl.closest('[data-panel]');
      if (parentPanel) {
        var parentTabs = parentPanel.closest('[data-tabs]');
        for (var g = 0; g < tabGroups.length; g++) {
          if (tabGroups[g].el === parentTabs) {
            activateTabInGroup(tabGroups[g], parentPanel.getAttribute('data-panel'), {
              updateHash: false,
              focusTab: false
            });
            break;
          }
        }
      }
      if (shouldScroll) {
        scrollToTarget(targetEl);
      }
      refreshSidebarHighlight(hashId);
      return true;
    }

    return false;
  }

  /* ------------------------------------------------------------------------
     5b. Page-Wide OS Switcher ([data-os-switcher], [data-os-choice], [data-os-panel]),
         Browser OS Detection & 18-Hour Expiring Preference ('whalias-os')
     ------------------------------------------------------------------------ */
  var OS_STORAGE_KEY = 'whalias-os';
  var OS_PREF_TTL_MS = 18 * 60 * 60 * 1000;
  var OS_WINDOW_NAME_PREFIX = 'whalias:';
  var currentOs = '';

  function isValidOs(os) {
    return os === 'macos' || os === 'linux' || os === 'windows';
  }

  function osFromPlatformString(value) {
    var str = String(value || '');
    if (!str) return '';
    if (/win/i.test(str)) return 'windows';
    if (/mac|iphone|ipad|ipod/i.test(str)) return 'macos';
    if (/linux|x11|cros|chrome ?os|android/i.test(str)) return 'linux';
    return '';
  }

  function detectBrowserOs() {
    var nav = window.navigator || {};
    var sources = [];
    try {
      if (nav.userAgentData && nav.userAgentData.platform) {
        sources.push(nav.userAgentData.platform);
      }
    } catch (e) {}
    sources.push(nav.platform, nav.userAgent);

    for (var i = 0; i < sources.length; i++) {
      var os = osFromPlatformString(sources[i]);
      if (os) return os;
    }
    return 'macos';
  }

  function parseOsPayload(raw) {
    if (!raw) return null;
    try {
      var data = JSON.parse(raw);
      if (data && isValidOs(data.os) && typeof data.exp === 'number' && isFinite(data.exp)) {
        return data;
      }
    } catch (e) {}
    return null;
  }

  /* window.name survives same-tab navigations between file:// pages, where Safari/Firefox give each
     file an opaque origin with no shared Web Storage. Never overwrite a non-Whalias window.name. */
  function isWhaliasWindowName(name) {
    return name.indexOf(OS_WINDOW_NAME_PREFIX) === 0;
  }

  function clearSavedOs() {
    try {
      window.localStorage.removeItem(OS_STORAGE_KEY);
    } catch (e) {}
    try {
      window.sessionStorage.removeItem(OS_STORAGE_KEY);
    } catch (e) {}
    try {
      if (isWhaliasWindowName(String(window.name || ''))) window.name = '';
    } catch (e) {}
  }

  /* Returns the unexpired user-chosen OS, or '' (clearing any expired copies) so detectBrowserOs() takes over */
  function readSavedOs() {
    var raws = [];
    try {
      raws.push(window.localStorage.getItem(OS_STORAGE_KEY));
    } catch (e) {}
    try {
      raws.push(window.sessionStorage.getItem(OS_STORAGE_KEY));
    } catch (e) {}
    try {
      var name = String(window.name || '');
      if (isWhaliasWindowName(name)) raws.push(name.slice(OS_WINDOW_NAME_PREFIX.length));
    } catch (e) {}

    var best = null;
    var foundAny = false;
    for (var i = 0; i < raws.length; i++) {
      if (!raws[i]) continue;
      foundAny = true;
      var payload = parseOsPayload(raws[i]);
      if (payload && (!best || payload.exp > best.exp)) best = payload;
    }

    if (best && Date.now() < best.exp) return best.os;
    if (foundAny) clearSavedOs();
    return '';
  }

  function writeSavedOs(os) {
    if (!isValidOs(os)) return;
    var payload = JSON.stringify({ os: os, exp: Date.now() + OS_PREF_TTL_MS });
    try {
      window.localStorage.setItem(OS_STORAGE_KEY, payload);
    } catch (e) {}
    try {
      window.sessionStorage.setItem(OS_STORAGE_KEY, payload);
    } catch (e) {}
    try {
      var name = String(window.name || '');
      if (!name || isWhaliasWindowName(name)) window.name = OS_WINDOW_NAME_PREFIX + payload;
    } catch (e) {}
  }

  /* install.html keeps id="macos|linux|windows" on its three top-level OS panels */
  function isTopLevelOsPanel(el) {
    return Boolean(el && el.id && el.getAttribute('data-os-panel') === el.id);
  }

  function scrollByInstant(delta) {
    var prevBehavior = docEl.style.scrollBehavior;
    docEl.style.scrollBehavior = 'auto';
    window.scrollBy(0, delta);
    docEl.style.scrollBehavior = prevBehavior;
  }

  function applyOsState(os, options) {
    if (!isValidOs(os)) return false;
    var opts = options || {};
    var anchorEl = opts.anchorEl && typeof opts.anchorEl.getBoundingClientRect === 'function' ? opts.anchorEl : null;
    var beforeTop = anchorEl ? anchorEl.getBoundingClientRect().top : 0;

    currentOs = os;
    docEl.setAttribute('data-os', os);
    if (opts.persist) writeSavedOs(os);

    /* Only segmented .os-btn toggles carry aria-pressed; inline .btn CTAs just switch the OS */
    var buttons = document.querySelectorAll('[data-os-switcher] .os-btn[data-os-choice]');
    for (var i = 0; i < buttons.length; i++) {
      var isMatch = buttons[i].getAttribute('data-os-choice') === os;
      buttons[i].classList.toggle('is-active', isMatch);
      buttons[i].setAttribute('aria-pressed', isMatch ? 'true' : 'false');
    }

    var panels = document.querySelectorAll('[data-os-panel]');
    for (var p = 0; p < panels.length; p++) {
      var match = panels[p].getAttribute('data-os-panel') === os;
      panels[p].hidden = !match;
      panels[p].classList.toggle('is-active', match);
    }

    if (opts.updateHash && isTopLevelOsPanel(document.getElementById(os))) {
      safeReplaceHash('#' + os);
    }

    if (typeof rebuildAutoToc === 'function') {
      rebuildAutoToc();
    } else {
      updateSidebarSublinkHighlight('');
    }

    /* Keep the clicked switcher stationary under the pointer when panels above it change height */
    if (anchorEl) {
      var afterRect = anchorEl.getBoundingClientRect();
      var delta = afterRect.top - beforeTop;
      if ((afterRect.width || afterRect.height) && Math.abs(delta) > 1) {
        scrollByInstant(delta);
      }
    }

    return true;
  }

  /* Inline CTAs live inside a panel that is about to hide, so anchor to whatever precedes that panel group
     (its switcher or heading); anchoring to the panel's parent would ignore panels above changing height */
  function getOsAnchorEl(control) {
    var switcher = control.closest('[data-os-switcher]');
    if (switcher) return switcher;
    var panel = control.closest('[data-os-panel]');
    if (!panel) return control;
    var sib = panel.previousElementSibling;
    while (sib && sib.hasAttribute('data-os-panel')) {
      sib = sib.previousElementSibling;
    }
    return sib || control;
  }

  function currentHashIsOs() {
    return isValidOs(decodeHash(window.location.hash));
  }

  function chooseOsFromControl(control) {
    var os = control.getAttribute('data-os-choice');
    if (!isValidOs(os)) return false;
    return applyOsState(os, {
      persist: true,
      updateHash: currentHashIsOs(),
      anchorEl: getOsAnchorEl(control)
    });
  }

  /* The switcher that directly precedes a group of OS panels, so #linux lands with its switcher in view */
  function osScrollTarget(panel) {
    var sib = panel.previousElementSibling;
    while (sib && sib.hasAttribute('data-os-panel')) {
      sib = sib.previousElementSibling;
    }
    return sib && sib.hasAttribute('data-os-switcher') ? sib : panel;
  }

  function onOsSwitcherKeydown(ev) {
    var key = ev.key;
    if (key !== 'ArrowLeft' && key !== 'ArrowRight' && key !== 'Home' && key !== 'End') return;
    var target = ev.target;
    if (!target || typeof target.closest !== 'function') return;
    var btn = target.closest('.os-btn[data-os-choice]');
    var switcher = btn ? btn.closest('[data-os-switcher]') : null;
    if (!switcher) return;

    var buttons = Array.prototype.slice.call(switcher.querySelectorAll('.os-btn[data-os-choice]'));
    var idx = buttons.indexOf(btn);
    if (idx === -1) return;

    var nextIdx = idx;
    if (key === 'ArrowRight') nextIdx = (idx + 1) % buttons.length;
    else if (key === 'ArrowLeft') nextIdx = (idx - 1 + buttons.length) % buttons.length;
    else if (key === 'Home') nextIdx = 0;
    else if (key === 'End') nextIdx = buttons.length - 1;

    ev.preventDefault();
    var nextBtn = buttons[nextIdx];
    chooseOsFromControl(nextBtn);
    try {
      nextBtn.focus({ preventScroll: true });
    } catch (e) {
      nextBtn.focus();
    }
  }

  function initOsState() {
    var hashOs = decodeHash(window.location.hash);
    if (!isValidOs(hashOs)) hashOs = '';
    /* Auto-detection never writes storage; only an explicit choice or #macos/#linux/#windows does */
    var os = hashOs || readSavedOs() || detectBrowserOs();
    applyOsState(os, { persist: Boolean(hashOs) });
    document.addEventListener('keydown', onOsSwitcherKeydown);
  }

  /* ------------------------------------------------------------------------
     6. Auto-TOC, Heading Permalink Anchors & Scroll-Spy ([data-toc])
     ------------------------------------------------------------------------ */
  function getCleanHeadingText(heading) {
    var clone = heading.cloneNode(true);
    var anchors = clone.querySelectorAll('.heading-anchor');
    for (var i = 0; i < anchors.length; i++) {
      if (anchors[i].parentNode) anchors[i].parentNode.removeChild(anchors[i]);
    }
    return (clone.textContent || '').trim();
  }

  function addHeadingAnchors() {
    var prose = document.querySelector('.docs-prose');
    if (!prose) return;

    var headings = prose.querySelectorAll('h2[id], h3[id], h4[id]');
    for (var i = 0; i < headings.length; i++) {
      var h = headings[i];
      if (h.querySelector('.heading-anchor')) continue;
      var label = getCleanHeadingText(h);
      var a = document.createElement('a');
      a.className = 'heading-anchor';
      a.href = '#' + h.id;
      a.setAttribute('aria-label', 'Link to section ' + label);
      a.textContent = '#';
      h.appendChild(a);
    }
  }

  function initTocAndScrollSpy() {
    var tocNav = document.querySelector('[data-toc]');
    var prose = document.querySelector('.docs-prose');
    if (!tocNav || !prose) return;

    var tocAside = tocNav.closest('.docs-toc');
    var isAuto = tocNav.children.length === 0;
    if (isAuto) {
      tocNav.setAttribute('data-toc-auto', 'true');
    }

    var trackedEntries = [];
    var activeId = '';

    function collectAndRender() {
      trackedEntries = [];
      activeId = '';

      var staleActive = tocNav.querySelectorAll('.is-active');
      for (var s = 0; s < staleActive.length; s++) {
        staleActive[s].classList.remove('is-active');
      }

      if (isAuto) {
        tocNav.innerHTML = '';
        var headings = prose.querySelectorAll('h2[id], h3[id]');
        for (var i = 0; i < headings.length; i++) {
          var h = headings[i];
          if (h.closest('[hidden]')) continue;
          var text = getCleanHeadingText(h);
          if (!text) continue;

          var link = document.createElement('a');
          link.href = '#' + h.id;
          link.className = h.tagName === 'H3' ? 'toc-link toc-link-h3' : 'toc-link';
          link.setAttribute('data-level', h.tagName === 'H3' ? '3' : '2');
          link.textContent = text;
          tocNav.appendChild(link);
          trackedEntries.push({ id: h.id, heading: h, link: link });
        }

        if (tocAside) {
          tocAside.style.display = trackedEntries.length === 0 ? 'none' : '';
        }
      } else {
        var existingLinks = tocNav.querySelectorAll('a[href^="#"]');
        for (var j = 0; j < existingLinks.length; j++) {
          var exLink = existingLinks[j];
          exLink.classList.add('toc-link');
          var targetId = decodeHash(exLink.getAttribute('href'));
          var targetHeading = targetId ? document.getElementById(targetId) : null;
          if (targetHeading && !targetHeading.closest('[hidden]')) {
            trackedEntries.push({ id: targetId, heading: targetHeading, link: exLink });
          }
        }
      }

      updateActiveOnScroll();
    }

    function setActiveTocId(id) {
      if (!id || id === activeId) return;
      activeId = id;
      var sectionId = '';
      for (var i = 0; i < trackedEntries.length; i++) {
        var isMatch = trackedEntries[i].id === id;
        trackedEntries[i].link.classList.toggle('is-active', isMatch);
      }
      /* Sidebar sublinks target h2 sections, so an active h3 (e.g. #hybrid-sni) highlights its parent h2 */
      for (var j = 0; j < trackedEntries.length; j++) {
        if (trackedEntries[j].heading.tagName === 'H2') sectionId = trackedEntries[j].id;
        if (trackedEntries[j].id === id) {
          updateSidebarSublinkHighlight([id, sectionId]);
          return;
        }
      }
      updateSidebarSublinkHighlight(id);
    }

    function updateActiveOnScroll() {
      if (!trackedEntries.length) {
        updateSidebarSublinkHighlight('');
        return;
      }

      var threshold = 108;
      var chosen = trackedEntries[0].id;

      /* At very bottom of page, highlight the last visible section */
      var nearBottom =
        window.innerHeight + window.pageYOffset >=
        Math.max(docEl.scrollHeight, document.body.scrollHeight) - 16;

      if (nearBottom) {
        chosen = trackedEntries[trackedEntries.length - 1].id;
      } else {
        for (var i = 0; i < trackedEntries.length; i++) {
          var rect = trackedEntries[i].heading.getBoundingClientRect();
          if (rect.top <= threshold) {
            chosen = trackedEntries[i].id;
          } else {
            break;
          }
        }
      }

      setActiveTocId(chosen);
    }

    var rafPending = false;
    function scheduleScrollUpdate() {
      if (rafPending) return;
      rafPending = true;
      window.requestAnimationFrame(function () {
        rafPending = false;
        updateActiveOnScroll();
      });
    }

    rebuildAutoToc = collectAndRender;
    refreshScrollSpy = function () {
      activeId = '';
      updateActiveOnScroll();
    };
    collectAndRender();

    window.addEventListener('scroll', scheduleScrollUpdate, { passive: true });
    window.addEventListener('resize', scheduleScrollUpdate, { passive: true });

    if (typeof IntersectionObserver === 'function') {
      try {
        var io = new IntersectionObserver(
          function () {
            scheduleScrollUpdate();
          },
          { rootMargin: '-72px 0px -65% 0px', threshold: [0, 1] }
        );
        var allHeadings = prose.querySelectorAll('h2[id], h3[id]');
        for (var k = 0; k < allHeadings.length; k++) {
          io.observe(allHeadings[k]);
        }
      } catch (e) {}
    }
  }

  /* ------------------------------------------------------------------------
     7. Built-in Offline Quick Search Modal ([data-search-open], /, Cmd+K)
     ------------------------------------------------------------------------ */
  var SEARCH_INDEX = [
    {
      title: 'Whalias',
      page: 'Home',
      href: './index.html',
      keywords: 'home landing container domains https wha.internal orbstack docker desktop macos',
      desc: 'A .wha.internal name, its own address, and trusted HTTPS for each Docker container on your Mac.'
    },
    {
      title: 'Overview',
      page: 'Docs',
      href: './docs.html',
      keywords: 'overview introduction what is whalias getting started container domains https tcp ports no port conflicts',
      desc: 'What Whalias does and how to get started.'
    },
    {
      title: 'Quick start',
      page: 'Docs',
      href: './docs.html#quickstart',
      keywords: 'quickstart quick start getting started compose up whalias ls whalias open psql example',
      desc: 'Start a Compose project with no published ports, then list and open its names.'
    },
    {
      title: 'How Whalias compares',
      page: 'Docs',
      href: './docs.html#comparisons',
      keywords: 'comparison alternatives vs orbstack caddy caddy-docker-proxy traefik nginx-proxy reverse proxy mkcert localias dnsmasq docker-mac-net-connect limitations',
      desc: 'Whalias next to OrbStack, reverse proxies, mkcert and localias, and docker-mac-net-connect.'
    },
    {
      title: 'Why .wha.internal?',
      page: 'Docs',
      href: './docs.html#choosing-a-domain',
      keywords: 'domain suffix tld .internal .localhost .local .dev .app bonjour hsts icann private network',
      desc: 'How .wha.internal compares with .localhost, .local, and .dev.'
    },
    {
      title: 'Security',
      page: 'Docs',
      href: './docs.html#security-and-ca',
      keywords: 'security safe certificate authority local ca keychain trust private key whalias-data administrator password admin prompt',
      desc: 'Why Whalias adds a certificate authority, why it only works for .wha.internal, and why setup asks for your password.'
    },
    {
      title: 'Platform support',
      page: 'Docs',
      href: './docs.html#platform-status',
      keywords: 'platform status macos linux windows available planned roadmap support',
      desc: 'Available on macOS with Apple Silicon. Linux and Windows are planned.'
    },
    {
      title: 'What Whalias handles',
      page: 'Docs',
      href: './docs.html#scope-and-limits',
      keywords: 'supported traffic tcp udp http/3 ports published -p networks docker context docker desktop orbstack limits',
      desc: 'TCP on every port, Compose and docker run containers, and Docker Desktop or OrbStack.'
    },
    {
      title: 'Install on macOS',
      page: 'Install',
      href: './install.html#macos',
      keywords: 'install macos arm64 apple silicon app whalias.dmg dmg download requirements orbstack docker desktop gatekeeper open anyway quarantine xattr',
      desc: 'Download Whalias.dmg, drag it to Applications, and click Install. Open Anyway, or sudo xattr -dr com.apple.quarantine on the app, clears a blocked first launch.'
    },
    {
      title: 'Linux (planned)',
      page: 'Install',
      href: './install.html#linux',
      keywords: 'linux planned future release roadmap ubuntu debian fedora',
      desc: 'Linux support is planned for a future release.'
    },
    {
      title: 'Windows (planned)',
      page: 'Install',
      href: './install.html#windows',
      keywords: 'windows 11 planned future release roadmap',
      desc: 'Windows support is planned for a future release.'
    },
    {
      title: 'Homebrew',
      page: 'Install',
      href: './install.html#install-homebrew',
      keywords: 'homebrew brew cask tap install',
      desc: 'Install Whalias with brew install --cask whalias/tap/whalias.'
    },
    {
      title: 'What setup adds',
      page: 'Install',
      href: './install.html#first-launch-setup',
      keywords: 'setup first launch install administrator password keychain certificate name lookups resolver background helper cli docker container network volume login item',
      desc: 'Everything setup adds to your Mac and to Docker. Uninstall removes all of it.'
    },
    {
      title: 'Trusting the Whalias certificate',
      page: 'Install',
      href: './install.html#ca-trust',
      keywords: 'ca trust certificate keychain firefox enterprise_roots node node_extra_ca_certs requests_ca_bundle ssl_cert_file python curl browser https',
      desc: 'Safari and Chrome trust it right away. Firefox, Node.js, Python, and curl need one setting.'
    },
    {
      title: 'Uninstalling',
      page: 'Install',
      href: './install.html#uninstall',
      keywords: 'uninstall remove cleanup trash background helper whalias-data keychain certificate leftovers image',
      desc: 'Uninstall from Settings or with whalias uninstall, and what gets removed.'
    },
    {
      title: 'Window and menu bar',
      page: 'Running',
      href: './running.html#macos-app',
      keywords: 'app window dock close quit shutdown names list copy status pill all set controller start stop restart',
      desc: 'What the window shows, and what happens when you close it, quit, or shut Whalias down.'
    },
    {
      title: 'Menu bar',
      page: 'Running',
      href: './running.html#menu-bar',
      keywords: 'menu bar icon whale status links open settings shutdown',
      desc: 'Status, quick links, Settings, and Shutdown from the menu bar.'
    },
    {
      title: 'Settings',
      page: 'Running',
      href: './running.html#settings',
      keywords: 'settings hosts file /etc/hosts fallback vpn doh login item start at login repair restart tunnel trust ca remove ca uninstall image',
      desc: 'Hosts-file fallback, starting at login, Repair, Restart tunnel, and certificate trust.'
    },
    {
      title: 'Command line: whalias ls, open, ca, uninstall',
      page: 'Running',
      href: './running.html#cli',
      keywords: 'cli command line terminal whalias ls --json whalias open whalias ca whalias uninstall certificate ca.pem',
      desc: 'List your names, open a link, print the certificate, or uninstall from the terminal.'
    },
    {
      title: 'JSON output',
      page: 'Running',
      href: './running.html#json-schema',
      keywords: 'json jq scripting schemaversion names address dnat source running url certificate',
      desc: 'The fields in whalias ls --json, for scripts.'
    },
    {
      title: 'Troubleshooting',
      page: 'Running',
      href: './running.html#troubleshooting',
      keywords: 'troubleshooting docker not running controller missing name taken tunnel down name lookups vpn doh hosts file link missing 0.0.0.0 127.0.0.1 docker run default network repair restart tunnel logs',
      desc: 'Fixes for status messages, missing links, VPNs, and where to find the logs.'
    },
    {
      title: 'Name preview',
      page: 'Containers',
      href: './containers.html#simulator',
      keywords: 'preview simulator interactive builder names https compose docker run labels snippet',
      desc: 'Type a project and service, or a container name, to see its names and HTTPS setup.'
    },
    {
      title: 'Container names',
      page: 'Containers',
      href: './containers.html#naming',
      keywords: 'naming names compose service project container underscores hyphens address stable recreate scale replicas',
      desc: 'The names each container gets, how they are cleaned up, and why addresses stay the same.'
    },
    {
      title: 'Docker networks',
      page: 'Containers',
      href: './containers.html#networks',
      keywords: 'docker network create default bridge docker run internal disconnect 0.0.0.0',
      desc: 'Which networks Whalias joins, and why docker run containers need a network you create.'
    },
    {
      title: 'HTTPS and ports',
      page: 'Containers',
      href: './containers.html#ports-and-tls',
      keywords: 'https ports 80 8080 3000 5000 8000 443 link certificate dev.whalias.http-port label vite',
      desc: 'How Whalias finds your website, and the label for other ports.'
    },
    {
      title: 'Calling HTTPS from a container',
      page: 'Containers',
      href: './containers.html#container-trust',
      keywords: 'container trust ca.pem whalias ca partialchain dotnet python java node update-ca-certificates NODE_EXTRA_CA_CERTS certifi keytool cacerts',
      desc: 'Install the Whalias certificate inside a container that calls an https .wha.internal name.'
    },
    {
      title: 'Your own certificate alongside Whalias',
      page: 'Containers',
      href: './containers.html#hybrid-sni',
      keywords: 'own certificate custom domain 443 dev.whalias.http-port /etc/hosts nginx',
      desc: 'Serve your own domain on port 443 while .wha.internal names use the Whalias certificate.'
    },
    {
      title: 'gRPC',
      page: 'Containers',
      href: './containers.html#grpc-h2c',
      keywords: 'grpc grpcurl http2 h2c dev.whalias.upstream label',
      desc: 'Reach a gRPC server over trusted HTTPS with two labels.'
    },
    {
      title: 'Recipes',
      page: 'Containers',
      href: './containers.html#recipes',
      keywords: 'recipes examples docker run compose.yaml postgres redis vite astro grpc nginx own certificate',
      desc: 'Copy-ready examples for docker run, Compose, Vite and Astro, gRPC, and nginx.'
    }
  ];

  var searchState = {
    backdrop: null,
    input: null,
    resultsEl: null,
    items: [],
    selectedIndex: 0,
    lastFocused: null
  };

  function scoreEntry(entry, tokens) {
    if (!tokens.length) return 1;
    var titleLc = entry.title.toLowerCase();
    var pageLc = entry.page.toLowerCase();
    var kwLc = entry.keywords.toLowerCase();
    var descLc = entry.desc.toLowerCase();

    var total = 0;
    for (var i = 0; i < tokens.length; i++) {
      var tok = tokens[i];
      var tokScore = 0;
      if (titleLc.indexOf(tok) !== -1) {
        tokScore += titleLc.indexOf(tok) === 0 ? 14 : 10;
      }
      if (kwLc.indexOf(tok) !== -1) {
        tokScore += 6;
      }
      if (pageLc.indexOf(tok) !== -1) {
        tokScore += 4;
      }
      if (descLc.indexOf(tok) !== -1) {
        tokScore += 2;
      }
      if (tokScore === 0) return 0;
      total += tokScore;
    }
    return total;
  }

  function filterSearch(query) {
    var trimmed = (query || '').trim().toLowerCase();
    if (!trimmed) {
      return SEARCH_INDEX.slice(0, 10);
    }

    var tokens = trimmed.split(/\s+/).filter(Boolean);
    var scored = [];
    for (var i = 0; i < SEARCH_INDEX.length; i++) {
      var s = scoreEntry(SEARCH_INDEX[i], tokens);
      if (s > 0) {
        scored.push({ entry: SEARCH_INDEX[i], score: s });
      }
    }
    scored.sort(function (a, b) {
      return b.score - a.score;
    });

    var out = [];
    for (var j = 0; j < scored.length; j++) {
      out.push(scored[j].entry);
    }
    return out;
  }

  function navigateToSearchEntry(entry) {
    if (!entry) return;
    var href = entry.href;
    var hashIdx = href.indexOf('#');
    var hashPart = hashIdx === -1 ? '' : decodeHash(href.slice(hashIdx));

    if (isSamePageHref(href)) {
      closeSearchModal(false);
      if (hashPart) {
        safeReplaceHash('#' + hashPart);
        if (activateHashTarget(hashPart, true)) {
          focusWithoutScroll(document.getElementById(hashPart));
        } else {
          window.location.hash = '#' + hashPart;
        }
      } else {
        try {
          window.scrollTo({ top: 0, behavior: 'auto' });
        } catch (e) {
          window.scrollTo(0, 0);
        }
        focusWithoutScroll(document.getElementById('main-content'));
      }
      return;
    }

    closeSearchModal(false);
    window.location.href = href;
  }

  function renderSearchResults(query) {
    var matches = filterSearch(query);
    searchState.items = matches;
    searchState.selectedIndex = 0;
    searchState.resultsEl.innerHTML = '';

    if (!matches.length) {
      var empty = document.createElement('div');
      empty.className = 'search-empty';
      empty.textContent = 'No matching topics found for "' + query.trim() + '".';
      searchState.resultsEl.appendChild(empty);
      searchState.input.removeAttribute('aria-activedescendant');
      return;
    }

    for (var i = 0; i < matches.length; i++) {
      (function (item, index) {
        var a = document.createElement('a');
        a.id = 'whalias-search-opt-' + index;
        a.href = item.href;
        a.className = index === 0 ? 'search-item is-active' : 'search-item';
        a.setAttribute('role', 'option');
        a.setAttribute('aria-selected', index === 0 ? 'true' : 'false');

        var top = document.createElement('div');
        top.className = 'search-item-top';

        var title = document.createElement('span');
        title.className = 'search-item-title';
        title.textContent = item.title;

        var page = document.createElement('span');
        page.className = 'search-item-page';
        page.textContent = item.page;

        var desc = document.createElement('span');
        desc.className = 'search-item-desc';
        desc.textContent = item.desc;

        top.appendChild(title);
        top.appendChild(page);
        a.appendChild(top);
        a.appendChild(desc);

        a.addEventListener('mouseenter', function () {
          setSearchSelection(index, false);
        });

        a.addEventListener('click', function (ev) {
          if (ev.metaKey || ev.ctrlKey || ev.shiftKey || ev.altKey || ev.button !== 0) {
            closeSearchModal(false);
            return;
          }
          ev.preventDefault();
          navigateToSearchEntry(item);
        });

        searchState.resultsEl.appendChild(a);
      })(matches[i], i);
    }

    searchState.input.setAttribute('aria-activedescendant', 'whalias-search-opt-0');
  }

  function setSearchSelection(nextIdx, scrollIntoView) {
    var nodes = searchState.resultsEl.querySelectorAll('.search-item');
    if (!nodes.length) return;

    var bounded = ((nextIdx % nodes.length) + nodes.length) % nodes.length;
    searchState.selectedIndex = bounded;

    for (var i = 0; i < nodes.length; i++) {
      var active = i === bounded;
      nodes[i].classList.toggle('is-active', active);
      nodes[i].setAttribute('aria-selected', active ? 'true' : 'false');
      if (active) {
        searchState.input.setAttribute('aria-activedescendant', nodes[i].id);
        if (scrollIntoView) {
          nodes[i].scrollIntoView({ block: 'nearest' });
        }
      }
    }
  }

  function ensureSearchModal() {
    if (searchState.backdrop) return;

    var backdrop = document.createElement('div');
    backdrop.className = 'search-modal-backdrop';
    backdrop.hidden = true;

    var modal = document.createElement('div');
    modal.className = 'search-modal';
    modal.setAttribute('role', 'dialog');
    modal.setAttribute('aria-modal', 'true');
    modal.setAttribute('aria-label', 'Search Whalias documentation');

    var inputRow = document.createElement('div');
    inputRow.className = 'search-input-row';
    inputRow.innerHTML = '<svg width="17" height="17" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><circle cx="11" cy="11" r="8"/><path d="m21 21-4.3-4.3"/></svg>';

    var input = document.createElement('input');
    input.type = 'search';
    input.className = 'search-input';
    input.placeholder = 'Search docs, CLI commands, labels, ports, TLS...';
    input.setAttribute('autocomplete', 'off');
    input.setAttribute('autocorrect', 'off');
    input.setAttribute('autocapitalize', 'off');
    input.setAttribute('spellcheck', 'false');
    input.setAttribute('role', 'combobox');
    input.setAttribute('aria-expanded', 'true');
    input.setAttribute('aria-controls', 'whalias-search-results');
    input.setAttribute('aria-autocomplete', 'list');

    var closeBtn = document.createElement('button');
    closeBtn.type = 'button';
    closeBtn.className = 'search-close-btn';
    closeBtn.setAttribute('aria-label', 'Close search');
    closeBtn.textContent = 'Esc';

    inputRow.appendChild(input);
    inputRow.appendChild(closeBtn);

    var resultsEl = document.createElement('div');
    resultsEl.id = 'whalias-search-results';
    resultsEl.className = 'search-results';
    resultsEl.setAttribute('role', 'listbox');

    var footer = document.createElement('div');
    footer.className = 'search-footer';
    footer.innerHTML =
      '<div class="search-footer-keys">' +
      '<span><kbd>&uarr;</kbd> <kbd>&darr;</kbd> navigate</span>' +
      '<span><kbd>&crarr;</kbd> open</span>' +
      '<span><kbd>esc</kbd> close</span>' +
      '</div>' +
      '<span>whalias.dev offline index</span>';

    modal.appendChild(inputRow);
    modal.appendChild(resultsEl);
    modal.appendChild(footer);
    backdrop.appendChild(modal);
    document.body.appendChild(backdrop);

    searchState.backdrop = backdrop;
    searchState.input = input;
    searchState.resultsEl = resultsEl;

    backdrop.addEventListener('mousedown', function (ev) {
      if (ev.target === backdrop) {
        closeSearchModal(true);
      }
    });

    closeBtn.addEventListener('click', function () {
      closeSearchModal(true);
    });

    input.addEventListener('input', function () {
      renderSearchResults(input.value);
    });

    input.addEventListener('keydown', function (ev) {
      if (ev.key === 'ArrowDown') {
        ev.preventDefault();
        setSearchSelection(searchState.selectedIndex + 1, true);
      } else if (ev.key === 'ArrowUp') {
        ev.preventDefault();
        setSearchSelection(searchState.selectedIndex - 1, true);
      } else if (ev.key === 'Enter') {
        if (searchState.items[searchState.selectedIndex]) {
          ev.preventDefault();
          navigateToSearchEntry(searchState.items[searchState.selectedIndex]);
        }
      }
    });

    /* Trap Tab / Shift+Tab inside the dialog wherever focus is (input, close button, or a clicked result) */
    modal.addEventListener('keydown', function (ev) {
      if (ev.key !== 'Tab') return;
      ev.preventDefault();
      if (document.activeElement === input) {
        closeBtn.focus();
      } else {
        input.focus();
      }
    });
  }

  function openSearchModal() {
    ensureSearchModal();
    if (!searchState.backdrop.hidden) return;

    setNavOpen(false);
    searchState.lastFocused = document.activeElement;
    searchState.backdrop.hidden = false;
    searchState.input.value = '';
    renderSearchResults('');
    window.requestAnimationFrame(function () {
      searchState.input.focus();
    });
  }

  function closeSearchModal(restoreFocus) {
    if (!searchState.backdrop || searchState.backdrop.hidden) return;
    searchState.backdrop.hidden = true;
    if (restoreFocus && searchState.lastFocused && typeof searchState.lastFocused.focus === 'function') {
      searchState.lastFocused.focus();
    }
  }

  function isEditableTarget(el) {
    if (!el || !el.tagName) return false;
    var tag = el.tagName.toUpperCase();
    if (tag === 'INPUT' || tag === 'TEXTAREA' || tag === 'SELECT') return true;
    return Boolean(el.isContentEditable);
  }

  /* ------------------------------------------------------------------------
     8. Global Delegated Events & Initialization
     ------------------------------------------------------------------------ */
  function initGlobalEvents() {
    document.addEventListener('click', function (ev) {
      var target = ev.target;
      if (!target || typeof target.closest !== 'function') return;

      /* Theme toggle */
      var themeBtn = target.closest('[data-theme-toggle]');
      if (themeBtn) {
        ev.preventDefault();
        toggleTheme();
        return;
      }

      /* Mobile nav toggle */
      var navBtn = target.closest('[data-nav-toggle]');
      if (navBtn) {
        ev.preventDefault();
        setNavOpen(!isNavOpen());
        return;
      }

      /* Search modal trigger */
      var searchBtn = target.closest('[data-search-open]');
      if (searchBtn) {
        ev.preventDefault();
        openSearchModal();
        return;
      }

      /* Copy button */
      var copyBtn = target.closest('[data-copy]');
      if (copyBtn) {
        ev.preventDefault();
        var raw = resolveCopyText(copyBtn).replace(/\n$/, '');
        if (!raw) return;
        writeClipboard(raw, function (copied) {
          if (copied) showCopiedFeedback(copyBtn);
        });
        return;
      }

      /* Skip link: native fragment navigation does not move focus into a non-focusable <main> */
      var skipLink = target.closest('.skip-link');
      if (skipLink && !ev.metaKey && !ev.ctrlKey && !ev.shiftKey && !ev.altKey) {
        var skipTarget = document.getElementById(decodeHash(skipLink.getAttribute('href') || ''));
        if (skipTarget) {
          ev.preventDefault();
          setNavOpen(false);
          scrollToTarget(skipTarget);
          focusWithoutScroll(skipTarget);
        }
        return;
      }

      /* Close mobile drawer on outside click or nav link click */
      if (isNavOpen()) {
        if (target.closest('#site-nav a') || !target.closest('.site-header')) {
          setNavOpen(false);
        }
      }

      /* OS choice (segmented switcher pill or inline "View macOS instructions" CTA) */
      var osChoice = target.closest('[data-os-choice]');
      if (osChoice && chooseOsFromControl(osChoice) && osChoice.tagName !== 'A') {
        return;
      }

      /* Intercept same-page links to tab panels (e.g. ./install.html#linux while on install.html,
         file:// or the https://whalias.dev/install pretty URL) so the tab activates without a reload.
         Bare "#hash" links (skip link, TOC, heading anchors) keep native navigation and focus behavior. */
      var anchor = target.closest('a[href*="#"]');
      if (
        anchor &&
        !ev.defaultPrevented &&
        !ev.metaKey &&
        !ev.ctrlKey &&
        !ev.shiftKey &&
        !ev.altKey &&
        ev.button === 0 &&
        !anchor.hasAttribute('target') &&
        !anchor.hasAttribute('download')
      ) {
        var href = anchor.getAttribute('href') || '';
        var hashIndex = href.indexOf('#');
        var hashId = hashIndex === -1 ? '' : decodeHash(href.slice(hashIndex));
        if (
          hashId &&
          isSamePageHref(href) &&
          (hashNeedsTabActivation(hashId) || pageFileFromHref(href) !== '') &&
          document.getElementById(hashId)
        ) {
          if (activateHashTarget(hashId, true)) {
            ev.preventDefault();
            safeReplaceHash('#' + hashId);
            var hashTarget = document.getElementById(hashId);
            var parentGroup = hashTarget ? hashTarget.closest('[data-tabs]') : null;
            var selectedTab = parentGroup ? parentGroup.querySelector('.tab-list [aria-selected="true"]') : null;
            if (isTopLevelOsPanel(hashTarget)) {
              var osSwitcher = osScrollTarget(hashTarget);
              selectedTab = osSwitcher !== hashTarget ? osSwitcher.querySelector('.os-btn[aria-pressed="true"]') : null;
              focusWithoutScroll(selectedTab || hashTarget);
              return;
            }
            focusWithoutScroll(hashTarget && hashTarget.hasAttribute('data-panel') && selectedTab ? selectedTab : hashTarget);
          }
        }
      }
    });

    document.addEventListener('keydown', function (ev) {
      if (ev.key === 'Escape') {
        if (searchState.backdrop && !searchState.backdrop.hidden) {
          ev.preventDefault();
          closeSearchModal(true);
          return;
        }
        if (isNavOpen()) {
          ev.preventDefault();
          var navEl = document.getElementById('site-nav');
          var focusWasInNav = navEl && navEl.contains(document.activeElement);
          setNavOpen(false);
          var navToggle = document.querySelector('[data-nav-toggle]');
          if (focusWasInNav && navToggle) navToggle.focus();
          return;
        }
      }

      /* Cmd+K or Ctrl+K opens/closes search */
      if ((ev.metaKey || ev.ctrlKey) && !ev.altKey && typeof ev.key === 'string' && ev.key.toLowerCase() === 'k') {
        ev.preventDefault();
        if (searchState.backdrop && !searchState.backdrop.hidden) {
          closeSearchModal(true);
        } else {
          openSearchModal();
        }
        return;
      }

      /* "/" opens search when not typing in a form field */
      if (
        ev.key === '/' &&
        !ev.metaKey &&
        !ev.ctrlKey &&
        !ev.altKey &&
        !isEditableTarget(ev.target) &&
        (!searchState.backdrop || searchState.backdrop.hidden)
      ) {
        ev.preventDefault();
        openSearchModal();
      }
    });

    window.addEventListener('resize', function () {
      if (window.innerWidth > 860 && isNavOpen()) {
        setNavOpen(false);
      }
    });

    window.addEventListener('hashchange', function () {
      var hashId = decodeHash(window.location.hash);
      if (hashId) {
        activateHashTarget(hashId, true);
      }
    });

    try {
      var mq = window.matchMedia && window.matchMedia('(prefers-color-scheme: dark)');
      if (mq && typeof mq.addEventListener === 'function') {
        mq.addEventListener('change', updateThemeToggleLabels);
      }
    } catch (e) {}
  }

  function init() {
    /* Sync saved theme if inline head snippet did not already apply it */
    if (!docEl.hasAttribute('data-theme')) {
      var saved = safeGetStorage('whalias-theme');
      if (saved === 'light' || saved === 'dark') {
        docEl.setAttribute('data-theme', saved);
      }
    }

    updateThemeToggleLabels();
    initMobileDocsSidebar();
    initTabs();
    initOsState();
    addHeadingAnchors();
    initTocAndScrollSpy();
    initGlobalEvents();

    var initialHash = decodeHash(window.location.hash);
    if (initialHash) {
      activateHashTarget(initialHash, true);
    }
  }

  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', init);
  } else {
    init();
  }
})();
