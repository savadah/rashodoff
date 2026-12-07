document.addEventListener("DOMContentLoaded", function () {
  var root = document.documentElement;
  var themeOptions = document.querySelectorAll("[data-theme-choice]");
  var colorSchemeOptions = document.querySelectorAll("[data-color-scheme-choice]");
  var themeColorMeta = document.querySelector('meta[name="theme-color"]');

  function syncThemeColorMeta() {
    if (!themeColorMeta) return;
    var isDark = root.dataset.colorScheme === "dark";
    var isGlass = root.dataset.theme === "glass";
    themeColorMeta.setAttribute(
      "content",
      isDark ? (isGlass ? "#0e140f" : "#111612") : (isGlass ? "#e9f0e2" : "#f4f6f1")
    );
  }

  function applyTheme(theme, persist) {
    if (theme !== "minimal" && theme !== "glass") return;

    root.dataset.theme = theme;
    themeOptions.forEach(function (option) {
      option.setAttribute("aria-pressed", String(option.dataset.themeChoice === theme));
    });
    syncThemeColorMeta();

    if (persist) {
      try {
        window.localStorage.setItem("shared_expenses_theme", theme);
      } catch {
        // The theme still applies to the current page.
      }
    }
  }

  function applyColorScheme(scheme, persist) {
    if (scheme !== "light" && scheme !== "dark") return;

    root.dataset.colorScheme = scheme;
    colorSchemeOptions.forEach(function (option) {
      option.setAttribute("aria-pressed", String(option.dataset.colorSchemeChoice === scheme));
    });
    syncThemeColorMeta();

    if (persist) {
      try {
        window.localStorage.setItem("shared_expenses_color_scheme", scheme);
      } catch {
        // The color scheme still applies to the current page.
      }
    }
  }

  applyTheme(root.dataset.theme === "glass" ? "glass" : "minimal", false);
  applyColorScheme(root.dataset.colorScheme === "dark" ? "dark" : "light", false);

  themeOptions.forEach(function (option) {
    option.addEventListener("click", function () {
      applyTheme(option.dataset.themeChoice, true);
    });
  });

  colorSchemeOptions.forEach(function (option) {
    option.addEventListener("click", function () {
      applyColorScheme(option.dataset.colorSchemeChoice, true);
    });
  });

  document.querySelectorAll("[data-settings-menu]").forEach(function (menu) {
    var toggle = menu.querySelector("[data-settings-toggle]");
    var popover = menu.querySelector("[data-settings-popover]");
    if (!toggle || !popover) return;

    function setOpen(isOpen) {
      popover.hidden = !isOpen;
      toggle.setAttribute("aria-expanded", String(isOpen));
      menu.classList.toggle("is-open", isOpen);
    }

    toggle.addEventListener("click", function (event) {
      event.stopPropagation();
      setOpen(popover.hidden);
    });

    document.addEventListener("click", function (event) {
      if (!popover.hidden && !menu.contains(event.target)) {
        setOpen(false);
      }
    });

    document.addEventListener("keydown", function (event) {
      if (event.key === "Escape" && !popover.hidden) {
        var hadFocusInside = menu.contains(document.activeElement);
        setOpen(false);
        if (hadFocusInside) {
          toggle.focus();
        }
      }
    });

    menu.addEventListener("focusout", function (event) {
      if (!popover.hidden && event.relatedTarget && !menu.contains(event.relatedTarget)) {
        setOpen(false);
      }
    });
  });

  function syncAppearanceFromStorage() {
    try {
      var savedTheme = window.localStorage.getItem("shared_expenses_theme");
      if (savedTheme === "glass" || savedTheme === "minimal") {
        applyTheme(savedTheme, false);
      }
      var savedScheme = window.localStorage.getItem("shared_expenses_color_scheme");
      if (savedScheme === "dark" || savedScheme === "light") {
        applyColorScheme(savedScheme, false);
      }
    } catch {
      // Keep current appearance when storage is unavailable.
    }
  }

  var groupNav = document.querySelector("[data-group-nav]");
  if (groupNav) {
    var navIndicator = groupNav.querySelector("[data-group-nav-indicator]");
    var navList = groupNav.querySelector(".group-nav-list");
    var activeTab = groupNav.querySelector(".group-nav-active");

    function measureNavBox(el) {
      if (groupNav._navIndicatorCtrl) {
        return groupNav._navIndicatorCtrl.measure(el);
      }
      var navRect = groupNav.getBoundingClientRect();
      var elRect = el.getBoundingClientRect();
      var styles = window.getComputedStyle(groupNav);
      var borderLeft = parseFloat(styles.borderLeftWidth) || 0;
      var borderTop = parseFloat(styles.borderTopWidth) || 0;
      return {
        x: elRect.left - navRect.left - borderLeft,
        y: elRect.top - navRect.top - borderTop,
        w: elRect.width,
        h: elRect.height,
        navWidth: navRect.width,
        navHeight: navRect.height
      };
    }

    var lastBox = null;

    function snapNavIndicator() {
      if (!navIndicator || !activeTab) return;
      if (groupNav._navIndicatorCtrl) {
        lastBox = groupNav._navIndicatorCtrl.snap();
        return;
      }
      var box = measureNavBox(activeTab);
      if (!box.w || !box.h) return;
      groupNav.classList.remove("is-indicator-animated");
      delete groupNav.dataset.navAnimating;
      navIndicator.style.transform = "translate3d(" + box.x.toFixed(2) + "px, " + box.y.toFixed(2) + "px, 0)";
      navIndicator.style.width = box.w.toFixed(2) + "px";
      navIndicator.style.height = box.h.toFixed(2) + "px";
      groupNav.classList.add("is-indicator-ready");
      lastBox = box;
    }

    if (!groupNav.dataset.navAnimating) {
      snapNavIndicator();
    } else if (activeTab) {
      lastBox = measureNavBox(activeTab);
    }

    groupNav.querySelectorAll(".group-nav-list a").forEach(function (link) {
      link.addEventListener("click", function (event) {
        if (event.defaultPrevented || event.button !== 0 || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) {
          return;
        }

        if (!activeTab || link.pathname === "/" || link.pathname === activeTab.pathname) {
          try {
            window.sessionStorage.removeItem("shared_expenses_nav_transition");
          } catch {
            // Ignore storage errors.
          }
          return;
        }

        var sourceEl = groupNav.classList.contains("is-indicator-ready") && navIndicator ? navIndicator : activeTab;
        var sourceBox = measureNavBox(sourceEl);
        if (!sourceBox.w || !sourceBox.h) return;

        var payload = {
          groupId: groupNav.dataset.groupId,
          fromPath: activeTab.pathname,
          toPath: link.pathname,
          x: sourceBox.x,
          y: sourceBox.y,
          w: sourceBox.w,
          h: sourceBox.h,
          navWidth: sourceBox.navWidth,
          timestamp: Date.now()
        };

        try {
          window.sessionStorage.setItem("shared_expenses_nav_transition", JSON.stringify(payload));
        } catch {
          // Proceed normally when sessionStorage is unavailable.
        }
      });
    });

    function syncIfGeometryChanged() {
      if (!activeTab) return;
      var currentBox = measureNavBox(activeTab);
      if (!currentBox.w || !currentBox.h) return;
      if (
        !lastBox ||
        Math.abs(currentBox.navWidth - lastBox.navWidth) >= 0.5 ||
        Math.abs(currentBox.navHeight - lastBox.navHeight) >= 0.5 ||
        Math.abs(currentBox.x - lastBox.x) >= 0.5 ||
        Math.abs(currentBox.y - lastBox.y) >= 0.5 ||
        Math.abs(currentBox.w - lastBox.w) >= 0.5 ||
        Math.abs(currentBox.h - lastBox.h) >= 0.5
      ) {
        snapNavIndicator();
      }
    }

    if (typeof window.ResizeObserver === "function") {
      var navResizeObserver = new window.ResizeObserver(syncIfGeometryChanged);
      navResizeObserver.observe(groupNav);
      if (navList) navResizeObserver.observe(navList);
      if (activeTab) navResizeObserver.observe(activeTab);
    } else {
      window.addEventListener("resize", snapNavIndicator);
    }

    if (window.matchMedia) {
      var motionQuery = window.matchMedia("(prefers-reduced-motion: reduce)");
      if (typeof motionQuery.addEventListener === "function") {
        motionQuery.addEventListener("change", function (event) {
          if (event.matches) snapNavIndicator();
        });
      }
    }

    window.addEventListener("pageshow", function (event) {
      if (event.persisted) {
        syncAppearanceFromStorage();
        snapNavIndicator();
      }
    });
  } else {
    window.addEventListener("pageshow", function (event) {
      if (event.persisted) {
        syncAppearanceFromStorage();
      }
    });
  }

  document.querySelectorAll("form[data-confirm]").forEach(function (form) {
    form.addEventListener("submit", function (event) {
      var message = form.getAttribute("data-confirm");
      if (message && !window.confirm(message)) {
        event.preventDefault();
      }
    });
  });

  document.querySelectorAll("form[data-expense-split-form]").forEach(function (form) {
    var radios = form.querySelectorAll("[data-split-method-radio]");
    var rows = form.querySelectorAll("[data-participant-row]");

    function selectedMethod() {
      var checked = form.querySelector("[data-split-method-radio]:checked");
      return checked ? checked.value : "equal";
    }

    function syncSplitMode() {
      var isCustom = selectedMethod() === "custom";
      rows.forEach(function (row) {
        var field = row.querySelector("[data-custom-share-field]");
        var checkbox = row.querySelector("[data-participant-checkbox]");
        var input = row.querySelector("[data-custom-share-input]");
        if (!field || !checkbox || !input) return;

        field.hidden = !isCustom;
        input.disabled = !isCustom;
      });
    }

    radios.forEach(function (radio) {
      radio.addEventListener("change", syncSplitMode);
    });

    rows.forEach(function (row) {
      var checkbox = row.querySelector("[data-participant-checkbox]");
      var input = row.querySelector("[data-custom-share-input]");
      if (!checkbox || !input) return;

      checkbox.addEventListener("change", syncSplitMode);
      input.addEventListener("input", function () {
        if (input.value.trim() !== "" && !checkbox.checked) {
          checkbox.checked = true;
          syncSplitMode();
        }
      });
    });

    syncSplitMode();
  });

  document.querySelectorAll("[data-copy-text]").forEach(function (button) {
    var resetTimer = null;

    function announceCopied() {
      var doneLabel = button.dataset.copyDone || "Скопировано";
      var defaultLabel = button.dataset.copyDefault || "Скопировать";
      var status = button.parentElement && button.parentElement.querySelector("[data-copy-status]");
      button.textContent = doneLabel;
      button.dataset.copied = "true";
      if (status) status.textContent = button.dataset.copyAnnounce || "Скопировано в буфер обмена";
      if (resetTimer) window.clearTimeout(resetTimer);
      resetTimer = window.setTimeout(function () {
        button.textContent = defaultLabel;
        delete button.dataset.copied;
        if (status) status.textContent = "";
      }, 2000);
    }

    function fallbackCopy(text) {
      var area = document.createElement("textarea");
      area.value = text;
      area.setAttribute("readonly", "");
      area.style.position = "fixed";
      area.style.opacity = "0";
      document.body.appendChild(area);
      area.select();
      try {
        if (document.execCommand("copy")) announceCopied();
      } catch {
        // Clipboard unavailable in this browser context.
      }
      document.body.removeChild(area);
    }

    button.addEventListener("click", function () {
      var text = button.dataset.copyText;
      if (!text) return;
      if (navigator.clipboard && typeof navigator.clipboard.writeText === "function") {
        navigator.clipboard.writeText(text).then(announceCopied, function () {
          fallbackCopy(text);
        });
      } else {
        fallbackCopy(text);
      }
    });
  });

  document.querySelectorAll("form[data-confirm], form[data-confirm-message]").forEach(function (form) {
    form.addEventListener("submit", function (event) {
      var message = form.dataset.confirm || form.dataset.confirmMessage;
      if (message && !window.confirm(message)) {
        event.preventDefault();
      }
    });
  });

  document.querySelectorAll("[data-invite-tabs]").forEach(function (container) {
    var tabs = Array.prototype.slice.call(container.querySelectorAll("[data-invite-tab]"));
    var panels = Array.prototype.slice.call(container.querySelectorAll("[data-invite-panel]"));

    function selectTab(name) {
      tabs.forEach(function (tab) {
        var active = tab.dataset.inviteTab === name;
        tab.setAttribute("aria-selected", String(active));
        tab.tabIndex = active ? 0 : -1;
      });
      panels.forEach(function (panel) {
        panel.hidden = panel.dataset.invitePanel !== name;
      });
    }

    var initialTab = tabs.find(function (t) { return t.getAttribute("aria-selected") === "true"; }) || tabs[0];
    if (initialTab) selectTab(initialTab.dataset.inviteTab);

    tabs.forEach(function (tab, index) {
      tab.addEventListener("click", function () {
        selectTab(tab.dataset.inviteTab);
      });
      tab.addEventListener("keydown", function (event) {
        if (event.key === "ArrowRight" || event.key === "ArrowLeft") {
          event.preventDefault();
          var dir = event.key === "ArrowRight" ? 1 : -1;
          var nextTab = tabs[(index + dir + tabs.length) % tabs.length];
          selectTab(nextTab.dataset.inviteTab);
          nextTab.focus();
        }
      });
    });

    var form = container.querySelector("[data-known-members-form]");
    if (!form) return;

    var searchInput = form.querySelector("[data-known-search]");
    var tiles = Array.prototype.slice.call(form.querySelectorAll("[data-known-tile]"));
    var checkboxes = Array.prototype.slice.call(form.querySelectorAll("[data-known-checkbox]"));
    var noMatches = form.querySelector("[data-known-no-matches]");
    var selectionHint = form.querySelector("[data-known-selection-hint]");
    var openConfirmBtn = form.querySelector("[data-known-open-confirm]");
    var dialog = container.querySelector("[data-known-confirm-dialog]");
    var confirmList = dialog && dialog.querySelector("[data-known-confirm-list]");
    var confirmSubmitBtn = dialog && dialog.querySelector("[data-known-confirm-submit]");
    var confirmCancelBtn = dialog && dialog.querySelector("[data-known-confirm-cancel]");
    var confirmedSubmit = false;
    var modalEntries = [];

    function getCheckedCheckboxes() {
      return checkboxes.filter(function (cb) { return cb.checked; });
    }

    function syncModalConfirmButton() {
      if (!confirmSubmitBtn) return;
      var modalCount = modalEntries.filter(function (entry) { return entry.modalCheckbox.checked; }).length;
      confirmSubmitBtn.disabled = modalCount === 0;
      confirmSubmitBtn.textContent = modalCount > 0
        ? "Подтвердить и добавить (" + modalCount + ")"
        : "Никто не выбран";
    }

    function syncSelectionUI() {
      tiles.forEach(function (tile) {
        var cb = tile.querySelector("[data-known-checkbox]");
        tile.classList.toggle("is-selected", Boolean(cb && cb.checked));
      });
      var count = getCheckedCheckboxes().length;
      if (openConfirmBtn) {
        openConfirmBtn.disabled = count === 0;
        openConfirmBtn.textContent = count > 0
          ? "Добавить выбранных (" + count + ")"
          : "Добавить выбранных";
      }
      if (selectionHint) {
        selectionHint.textContent = count > 0
          ? "Выбрано участников: " + count + ". Перед добавлением можно перепроверить список."
          : "Выберите участников, чтобы добавить их сразу в группу.";
      }
    }

    function applyFilter() {
      if (!searchInput) return;
      var query = searchInput.value.trim().toLowerCase();
      var visibleCount = 0;
      tiles.forEach(function (tile) {
        var haystack = tile.dataset.knownSearchText || "";
        var matches = query === "" || haystack.indexOf(query) !== -1;
        tile.hidden = !matches;
        if (matches) visibleCount += 1;
      });
      if (noMatches) {
        noMatches.hidden = visibleCount > 0;
      }
    }

    checkboxes.forEach(function (cb) {
      cb.addEventListener("change", syncSelectionUI);
    });

    if (searchInput) {
      searchInput.addEventListener("input", applyFilter);
    }

    function openConfirmDialog() {
      if (!dialog || !confirmList || typeof dialog.showModal !== "function") {
        confirmedSubmit = true;
        form.submit();
        return;
      }

      confirmList.textContent = "";
      modalEntries = [];
      getCheckedCheckboxes().forEach(function (cb) {
        var tile = cb.closest("[data-known-tile]");
        var name = (tile && tile.dataset.knownName) || "";
        var groupLabel = (tile && tile.dataset.knownGroup) || "";

        var row = document.createElement("label");
        row.className = "confirm-item";

        var itemCheck = document.createElement("input");
        itemCheck.type = "checkbox";
        itemCheck.checked = true;
        itemCheck.addEventListener("change", function () {
          row.classList.toggle("is-unchecked", !itemCheck.checked);
          syncModalConfirmButton();
        });

        modalEntries.push({ sourceCheckbox: cb, modalCheckbox: itemCheck });

        var textWrap = document.createElement("span");
        textWrap.className = "confirm-item-text";

        var nameSpan = document.createElement("span");
        nameSpan.className = "confirm-item-name";
        nameSpan.textContent = name;
        textWrap.appendChild(nameSpan);

        if (groupLabel) {
          var groupSpan = document.createElement("span");
          groupSpan.className = "confirm-item-group";
          groupSpan.textContent = groupLabel;
          textWrap.appendChild(groupSpan);
        }

        row.appendChild(itemCheck);
        row.appendChild(textWrap);
        confirmList.appendChild(row);
      });

      syncModalConfirmButton();
      dialog.showModal();
    }

    form.addEventListener("submit", function (event) {
      if (confirmedSubmit) return;
      if (getCheckedCheckboxes().length === 0) {
        event.preventDefault();
        return;
      }
      if (dialog && typeof dialog.showModal === "function") {
        event.preventDefault();
        openConfirmDialog();
      }
    });

    if (confirmSubmitBtn) {
      confirmSubmitBtn.addEventListener("click", function () {
        var confirmedCount = modalEntries.filter(function (entry) {
          return entry.modalCheckbox.checked;
        }).length;
        if (confirmedCount === 0) return;

        modalEntries.forEach(function (entry) {
          entry.sourceCheckbox.checked = entry.modalCheckbox.checked;
        });
        syncSelectionUI();
        confirmedSubmit = true;
        if (dialog && dialog.open) dialog.close();
        form.submit();
      });
    }

    if (confirmCancelBtn && dialog) {
      confirmCancelBtn.addEventListener("click", function () {
        dialog.close();
      });
    }

    if (dialog) {
      dialog.addEventListener("click", function (event) {
        if (event.target === dialog) {
          dialog.close();
        }
      });
    }

    syncSelectionUI();
  });
});
