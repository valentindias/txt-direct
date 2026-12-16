/* Comportement « téléviseur » pour les pages HTML de vhs-teletext.
 * - set_style_from_cookie() : appelé par <body onload> — restaure le style choisi (CRT / net)
 * - sous-pages en carrousel (comme un téléviseur), navigation clavier :
 *     ← →  sous-page précédente / suivante      Espace  pause du carrousel
 *     ↑ ↓  page précédente / suivante            0-9 / a-f  saisir un numéro de page (3 caractères)
 *     S    lignes de balayage on/off              ?  révéler le texte masqué
 * - double hauteur : masque la rangée suivante, comme le décodeur d'un téléviseur
 * La liste des pages vient de pages.js (window.TT_PAGES), généré par teletext.sh.
 */
(function () {
  "use strict";

  var STYLE_KEY = "tt-style";
  var CAROUSEL_MS = 8000;

  function store(key, value) {
    try {
      if (value === undefined) return window.localStorage.getItem(key);
      window.localStorage.setItem(key, value);
    } catch (e) { /* stockage indisponible : on ignore */ }
    return null;
  }

  function sheets() {
    return Array.prototype.filter.call(
      document.querySelectorAll('link[rel~="stylesheet"][title]'),
      function (l) { return true; }
    );
  }

  function setActiveStyle(title) {
    sheets().forEach(function (l) {
      l.disabled = true;               // il faut d'abord tout désactiver (bug Safari/Chrome sur les alternatifs)
      l.disabled = (l.getAttribute("title") !== title);
    });
    store(STYLE_KEY, title);
  }

  function currentStyle() {
    var s = sheets().filter(function (l) { return !l.disabled && !/alternat/.test(l.rel); })[0];
    var active = sheets().filter(function (l) { return !l.disabled; })[0];
    return (active || s || {}).title || "Default Style";
  }

  // API attendue par les pages générées
  window.set_style_from_cookie = function () {
    var saved = store(STYLE_KEY);
    if (saved) setActiveStyle(saved);
    init();
  };
  window.set_style = setActiveStyle;

  var subpages = [], idx = 0, timer = null, paused = false, statusEl, typed = "";

  function pageName() {
    var m = location.pathname.match(/([^\/]+)\.html?$/);
    return m ? m[1] : "";
  }

  function show(i) {
    if (!subpages.length) return;
    idx = (i + subpages.length) % subpages.length;
    subpages.forEach(function (s, k) { s.classList.toggle("current", k === idx); });
    renderStatus();
  }

  function schedule() {
    clearInterval(timer);
    if (!paused && subpages.length > 1) timer = setInterval(function () { show(idx + 1); }, CAROUSEL_MS);
  }

  function hideDoubleHeightShadows() {
    subpages.forEach(function (sp) {
      var rows = sp.querySelectorAll(".row");
      for (var r = 0; r < rows.length - 1; r++) {
        if (rows[r].querySelector(".dh, .ds")) {
          rows[r + 1].classList.add("dh-shadow");
          r++;
        }
      }
    });
  }

  function pages() { return window.TT_PAGES || []; }

  function goPage(delta) {
    var list = pages(), here = list.indexOf(pageName());
    if (!list.length) return;
    var next = list[(here + delta + list.length) % list.length];
    location.href = next + ".html";
  }

  function renderStatus() {
    if (!statusEl) return;
    var crt = currentStyle() === "Default Style";
    statusEl.innerHTML =
      "Page <b>" + (pageName() || "?") + "</b>" +
      (subpages.length > 1 ? " · sous-page <b>" + (idx + 1) + "/" + subpages.length + "</b>" + (paused ? " (pause)" : "") : "") +
      (typed ? " · saisie <b>" + typed + "_</b>" : "") +
      " &nbsp; <kbd>←</kbd><kbd>→</kbd> sous-pages <kbd>↑</kbd><kbd>↓</kbd> pages <kbd>0-9</kbd> n° " +
      "<kbd>S</kbd> " + (crt ? "rendu net" : "rendu CRT") + " <kbd>?</kbd> révéler" +
      (pages().length ? " · <a href=\"index.html\">sommaire</a>" : "");
  }

  function onKey(e) {
    if (e.metaKey || e.ctrlKey || e.altKey) return;
    var k = e.key;
    if (k === "ArrowRight") { show(idx + 1); schedule(); }
    else if (k === "ArrowLeft") { show(idx - 1); schedule(); }
    else if (k === "ArrowUp") { goPage(-1); }
    else if (k === "ArrowDown") { goPage(1); }
    else if (k === " ") { paused = !paused; schedule(); renderStatus(); }
    else if (k === "s" || k === "S") {
      setActiveStyle(currentStyle() === "Default Style" ? "No Scanlines" : "Default Style");
      renderStatus();
    }
    else if (k === "?") { document.body.classList.toggle("reveal"); }
    else if (/^[0-9a-fA-F]$/.test(k)) {
      typed += k.toLowerCase();
      if (typed.length === 3) {
        var target = typed; typed = "";
        if (!pages().length || pages().indexOf(target) >= 0) location.href = target + ".html";
      }
      renderStatus();
    }
    else return;
    e.preventDefault();
  }

  var started = false;
  function init() {
    if (started) return;
    started = true;
    document.body.classList.remove("no-js");
    subpages = Array.prototype.slice.call(document.querySelectorAll(".subpage"));
    hideDoubleHeightShadows();

    statusEl = document.createElement("div");
    statusEl.className = "tt-status";
    document.body.appendChild(statusEl);

    // clic sur l'écran = sous-page suivante
    subpages.forEach(function (s) {
      s.style.cursor = subpages.length > 1 ? "pointer" : "default";
      s.addEventListener("click", function () { show(idx + 1); schedule(); });
    });
    document.addEventListener("keydown", onKey);

    // liste des pages (facultative) pour la navigation ↑ ↓
    var sc = document.createElement("script");
    sc.src = "pages.js";
    sc.onload = renderStatus;
    document.head.appendChild(sc);

    show(0);
    schedule();
  }

  // filet de sécurité si la page n'appelle pas set_style_from_cookie()
  document.addEventListener("DOMContentLoaded", function () {
    setTimeout(function () { var saved = store(STYLE_KEY); if (saved) setActiveStyle(saved); init(); }, 0);
  });
})();
