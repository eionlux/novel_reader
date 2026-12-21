/* ═══════════════════════════════════════════════
   WeBook · 丹青阅读 — main.js
   无依赖 · 原生 JS · 渐进增强
   ═══════════════════════════════════════════════ */
(() => {
  'use strict';

  // 标记脚本已就绪（若 3 秒内未就绪，页面会通过 reveal-fallback 强制显示内容）
  document.documentElement.classList.add('js-ready');

  const $ = (sel, ctx = document) => ctx.querySelector(sel);
  const $$ = (sel, ctx = document) => Array.from(ctx.querySelectorAll(sel));
  const prefersReduced = window.matchMedia('(prefers-reduced-motion: reduce)').matches;
  const finePointer = window.matchMedia('(hover: hover) and (pointer: fine)').matches;
  const pad2 = (n) => String(n).padStart(2, '0');
  const esc = (s) =>
    String(s).replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));

  /* ───────────── 1. 顶栏 / 滚动进度 / 章节导航 ───────────── */
  const header = $('#siteHeader');
  const scrollBar = $('#scrollBar');
  const rail = $('.chapter-rail');
  const navLinks = $$('.main-nav a');
  const railLinks = $$('.chapter-rail a');
  const spySections = ['library', 'formats', 'reading', 'sync', 'download']
    .map((id) => document.getElementById(id))
    .filter(Boolean);

  let ticking = false;
  function updateScrollUI() {
    ticking = false;
    const y = window.scrollY || window.pageYOffset;
    const doc = document.documentElement;
    const max = doc.scrollHeight - window.innerHeight;
    if (scrollBar) scrollBar.style.transform = `scaleX(${max > 0 ? Math.min(1, y / max).toFixed(4) : 0})`;
    if (header) header.classList.toggle('is-scrolled', y > 24);

    let current = 'top';
    const probe = y + window.innerHeight * 0.38;
    spySections.forEach((s) => {
      const top = s.getBoundingClientRect().top + y;
      if (top <= probe) current = s.id;
    });
    navLinks.forEach((a) => a.classList.toggle('is-active', a.dataset.nav === current));
    railLinks.forEach((a) => a.classList.toggle('is-active', a.dataset.rail === current));
    if (rail) rail.classList.toggle('is-light', current === 'reading' || current === 'download');
  }
  function requestScrollUI() {
    if (ticking) return;
    ticking = true;
    requestAnimationFrame(updateScrollUI);
  }
  window.addEventListener('scroll', requestScrollUI, { passive: true });
  window.addEventListener('resize', requestScrollUI, { passive: true });
  updateScrollUI();

  /* ───────────── 2. 移动端菜单 ───────────── */
  const menuToggle = $('#menuToggle');
  const mobileMenu = $('#mobileMenu');
  function setMenu(open) {
    if (!menuToggle || !mobileMenu) return;
    menuToggle.setAttribute('aria-expanded', String(open));
    menuToggle.setAttribute('aria-label', open ? '关闭导航菜单' : '打开导航菜单');
    mobileMenu.classList.toggle('is-open', open);
    mobileMenu.setAttribute('aria-hidden', String(!open));
    document.body.style.overflow = open ? 'hidden' : '';
  }
  menuToggle?.addEventListener('click', () => setMenu(!mobileMenu.classList.contains('is-open')));
  $$('#mobileMenu a').forEach((a) => a.addEventListener('click', () => setMenu(false)));
  document.addEventListener('keydown', (e) => {
    if (e.key === 'Escape') setMenu(false);
  });
  window.addEventListener('resize', () => {
    if (window.innerWidth > 900) setMenu(false);
  });

  /* ───────────── 3. 滚动显现 & 数字动画 ───────────── */
  const revealEls = $$('[data-reveal]');
  if ('IntersectionObserver' in window) {
    const revealIO = new IntersectionObserver(
      (entries) => {
        entries.forEach((entry) => {
          if (entry.isIntersecting) {
            entry.target.classList.add('in-view');
            revealIO.unobserve(entry.target);
          }
        });
      },
      { threshold: 0.12, rootMargin: '0px 0px -6% 0px' }
    );
    revealEls.forEach((el) => revealIO.observe(el));
  } else {
    revealEls.forEach((el) => el.classList.add('in-view'));
  }

  const counterEls = $$('[data-count]');
  const runCounter = (el) => {
    const target = Number(el.dataset.count) || 0;
    if (prefersReduced || target === 0) {
      el.textContent = String(target);
      return;
    }
    const dur = 1000;
    const t0 = performance.now();
    const step = (now) => {
      const p = Math.min(1, (now - t0) / dur);
      const ease = 1 - Math.pow(1 - p, 3);
      el.textContent = String(Math.round(target * ease));
      if (p < 1) requestAnimationFrame(step);
    };
    requestAnimationFrame(step);
  };
  if (counterEls.length && 'IntersectionObserver' in window) {
    const counterIO = new IntersectionObserver(
      (entries) => {
        entries.forEach((entry) => {
          if (entry.isIntersecting) {
            runCounter(entry.target);
            counterIO.unobserve(entry.target);
          }
        });
      },
      { threshold: 0.5 }
    );
    counterEls.forEach((el) => counterIO.observe(el));
  }

  /* ───────────── 4. 首屏横幅 · 指针倾斜（3D 景深） ───────────── */
  function initTilt() {
    const stage = $('#heroStage');
    const scene = $('#heroScene');
    if (!stage || !scene || prefersReduced || !finePointer) return;
    const layers = $$('[data-depth]', scene);
    let raf = null;
    scene.style.transition = 'transform .25s ease-out';
    stage.addEventListener('pointermove', (e) => {
      if (raf) return;
      raf = requestAnimationFrame(() => {
        raf = null;
        const r = stage.getBoundingClientRect();
        const x = Math.max(-0.5, Math.min(0.5, (e.clientX - r.left) / r.width - 0.5));
        const y = Math.max(-0.5, Math.min(0.5, (e.clientY - r.top) / r.height - 0.5));
        scene.style.transform = `rotateX(${(-y * 7).toFixed(2)}deg) rotateY(${(x * 8).toFixed(2)}deg)`;
        layers.forEach((el) => {
          const d = Number(el.dataset.depth) || 0;
          el.style.translate = `${(x * d).toFixed(2)}px ${(y * d).toFixed(2)}px`;
        });
      });
    });
    stage.addEventListener('pointerleave', () => {
      if (raf) {
        cancelAnimationFrame(raf);
        raf = null;
      }
      scene.style.transform = '';
      layers.forEach((el) => (el.style.translate = ''));
    });
  }
  initTilt();

  /* ───────────── 5. 首屏 · 水墨晕染画布 ───────────── */
  function initInkCanvas() {
    const canvas = $('#inkCanvas');
    if (!canvas || prefersReduced) return;
    const ctx = canvas.getContext('2d');
    if (!ctx) return;
    let w = 0;
    let h = 0;
    let visible = true;
    let raf = 0;

    const blobs = [
      { x: 0.2, y: 0.68, r: 0.46, c: '96, 124, 100', a: 0.1, sx: 0.06, sy: 0.05, ph: 0.3 },
      { x: 0.8, y: 0.3, r: 0.52, c: '96, 124, 100', a: 0.09, sx: 0.05, sy: 0.06, ph: 1.7 },
      { x: 0.64, y: 0.78, r: 0.34, c: '177, 69, 44', a: 0.05, sx: 0.07, sy: 0.04, ph: 2.9 },
      { x: 0.3, y: 0.2, r: 0.32, c: '62, 92, 80', a: 0.07, sx: 0.055, sy: 0.07, ph: 4.1 },
      { x: 0.9, y: 0.7, r: 0.36, c: '177, 69, 44', a: 0.04, sx: 0.045, sy: 0.05, ph: 5.2 },
    ];

    function resize() {
      const rect = canvas.getBoundingClientRect();
      const dpr = Math.min(window.devicePixelRatio || 1, 1.5);
      w = rect.width;
      h = rect.height;
      canvas.width = Math.max(1, Math.round(w * dpr));
      canvas.height = Math.max(1, Math.round(h * dpr));
      ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
    }

    function draw(t) {
      const time = t / 1000;
      ctx.clearRect(0, 0, w, h);
      const minSide = Math.min(w, h);
      for (const b of blobs) {
        const cx = (b.x + Math.sin(time * b.sx + b.ph) * 0.085) * w;
        const cy = (b.y + Math.cos(time * b.sy + b.ph * 1.3) * 0.075) * h;
        const rad = b.r * minSide * (1 + Math.sin(time * 0.12 + b.ph) * 0.07);
        const g = ctx.createRadialGradient(cx, cy, 0, cx, cy, rad);
        g.addColorStop(0, `rgba(${b.c}, ${b.a})`);
        g.addColorStop(0.55, `rgba(${b.c}, ${(b.a * 0.42).toFixed(4)})`);
        g.addColorStop(1, `rgba(${b.c}, 0)`);
        ctx.fillStyle = g;
        ctx.beginPath();
        ctx.arc(cx, cy, rad, 0, Math.PI * 2);
        ctx.fill();
      }
      if (visible && !document.hidden) raf = requestAnimationFrame(draw);
    }

    function start() {
      cancelAnimationFrame(raf);
      resize();
      raf = requestAnimationFrame(draw);
    }

    resize();
    start();
    window.addEventListener('resize', resize, { passive: true });

    if ('IntersectionObserver' in window) {
      new IntersectionObserver(
        (entries) => {
          visible = entries[0].isIntersecting;
          if (visible) start();
          else cancelAnimationFrame(raf);
        },
        { threshold: 0 }
      ).observe(canvas);
    }
    document.addEventListener('visibilitychange', () => {
      if (!document.hidden && visible) start();
    });
  }
  initInkCanvas();

  /* ───────────── 6. 书架演示：筛选 / 收藏 ───────────── */
  function initLibrary() {
    const tabs = $$('.lib-tab');
    const books = $$('.lib-book');
    tabs.forEach((tab) => {
      tab.addEventListener('click', () => {
        if (tab.classList.contains('is-active')) return;
        const filter = tab.dataset.filter;
        tabs.forEach((t) => {
          const on = t === tab;
          t.classList.toggle('is-active', on);
          t.setAttribute('aria-pressed', String(on));
        });
        books.forEach((book, i) => {
          const show = filter === 'all' || book.dataset.cat === filter;
          book.classList.toggle('is-hidden', !show);
          if (show) {
            book.classList.remove('is-enter');
            void book.offsetWidth;
            book.style.animationDelay = `${i * 45}ms`;
            book.classList.add('is-enter');
          }
        });
      });
    });

    $$('.heart').forEach((btn) => {
      btn.addEventListener('click', (e) => {
        e.preventDefault();
        const on = btn.getAttribute('aria-pressed') === 'true';
        const name = btn.closest('.lib-book')?.querySelector('strong')?.textContent?.trim() || '这本书';
        btn.setAttribute('aria-pressed', String(!on));
        btn.setAttribute('aria-label', on ? `收藏《${name}》` : `取消收藏《${name}》`);
      });
    });
  }
  initLibrary();

  /* ───────────── 7. 阅读实验室（可交互阅读器） ───────────── */
  const BOOK = {
    title: '青崖记',
    author: '山客',
    chapters: [
      {
        title: '第一章 落地',
        paragraphs: [
          '雨下了整整三日，青崖镇的泥路被泡得发软，一脚踩下去能陷到脚踝。',
          '陈砚背着半旧的竹篓从山道上下来，蓑衣上挂满了水珠，走一步，抖落一串。山脚下的茶棚里没有客人，只有个烧水的老人，正用火钳拨着灶膛里的柴。',
          '“后生，这么大的雨，上山做什么？”老人头也不抬。',
          '“找一味药材。”陈砚把竹篓搁在长凳上，摘下斗笠，露出被雨水泡得发白的脸，“听说青崖后山的崖壁上，长着一种七叶的红茎草，霜后采最好。”',
          '老人这才抬眼，打量了他一番，笑了一声：“二十年来，我见过七拨人上山找那草。三个没回来，两个回来之后疯了，剩下两个，两手空空。”',
          '陈砚也笑：“那我争取做第三个空手的。”',
          '雨声里，他喝了一碗热茶，把茶钱压在碗底，重新背起竹篓，往镇子最深处走去。',
          '镇子不大，一条主街从东头走到西头不过一刻钟。街上的铺面大多关着，门板被雨水打得发黑，只有街尾一间药铺还亮着灯。',
          '药铺的门槛很高，陈砚迈进去的时候，惊起了一阵药香——苦的，涩的，还有一点潮湿的甜。',
          '柜台后面坐着个姑娘，正低头碾药，石碾子转得平平的，一圈一圈，不急不缓。',
          '“抓药？”她问，没有抬头。',
          '“不是。”陈砚把竹篓放在地上，从里面取出一张叠得方正的纸，摊在柜台上，“我来问一味药。”',
          '姑娘的手停了。',
          '纸上画着一株草，七片叶子，茎是红的，叶脉细得像头发丝。',
          '她抬起眼，看了他很久，才轻轻地说：“这草，我认得。但你要是上了后山，就别打算回来了。”',
        ],
      },
      {
        title: '第二章 药铺',
        paragraphs: [
          '姑娘名叫苏晚，是这间药铺主人的孙女。',
          '她爷爷三年前上山采药，至今没有回来。镇上的人说，他是摔进了后山那道裂谷里，连尸骨都寻不着。',
          '“我爷爷最后留下的东西，”苏晚从柜台底下拖出一个木匣，匣子里是一叠旧纸，纸角发脆，一碰就掉渣，“是他最后三个月画的图。”',
          '陈砚一张张翻过去。那些图起初还规规矩矩，画着山路、溪流、石阶，后来线条越来越乱，变成了说不清的圈，圈里写满字，字又小又密，像蚂蚁挤在一起。',
          '翻到最后一张，纸面上只有一句话，墨迹很重，几乎要把纸戳破：',
          '“它们不在山里，它们在山里。”',
          '陈砚盯着这行字看了许久，忽然觉得后颈发凉。',
          '“你爷爷不是去找药的。”他说。',
          '苏晚点头：“我也这么想。他是在找一个答案。三年前，镇上有七个孩子，一夜之间没了。家里人找遍全镇，井里、河里、林子里，一根头发都没找到。第四天，孩子们自己回来了，坐在祠堂前的石阶上，谁也不说话，只是笑。”',
          '“后来呢？”',
          '“后来，那七个孩子长大了。其中三个离了镇，四个留在镇上，做了郎中、屠户、货郎，还有一个，”她顿了顿，“是我。”',
          '陈砚没有接话。他想起自己为何而来。',
          '他其实也不是为了药。三年前，他的妹妹从书院的宿舍里消失了一夜，第二天回来，坐在床沿，笑着看窗外的雨，问他：“哥，雨是什么味道？”',
          '一个月后，她病死了。死的时候，眼睛一直睁着。',
        ],
      },
    ],
  };

  function initReader() {
    const reader = $('#reader');
    if (!reader) return;

    const pageEl = $('#readerPage');
    const pageNoEl = $('#readerPageNo');
    const percentEl = $('#readerPercent');
    const progressEl = $('#readerProgress');
    const prevBtn = $('#readerPrev');
    const nextBtn = $('#readerNext');
    const bookmarkBtn = $('#readerBookmark');
    const settingsBtn = $('#readerSettingsBtn');
    const settingsEl = $('#readerSettings');
    const searchBtn = $('#readerSearchBtn');
    const searchEl = $('#readerSearch');
    const searchInput = $('#readerSearchInput');
    const searchCount = $('#readerSearchCount');
    const searchResults = $('#readerSearchResults');
    const toastEl = $('#readerToast');
    const clockEl = $('#readerClock');
    const backBtn = $('#readerBack');
    const themeRow = $('#themeRow');
    const fontRow = $('#fontRow');
    const animRow = $('#animRow');
    const sizeInput = $('#fontSize');
    const sizeOut = $('#fontSizeOut');
    const lhInput = $('#lineHeight');
    const lhOut = $('#lineHeightOut');

    const state = {
      theme: 'xuan',
      font: 'serif',
      size: 18,
      lh: 1.9,
      anim: 'slide',
      page: 0,
      pages: [],
      totalChars: 0,
      bookmarks: new Set(),
      searchOpen: false,
      settingsOpen: false,
    };

    let toastTimer = 0;
    function toast(msg) {
      if (!toastEl) return;
      toastEl.textContent = msg;
      toastEl.classList.add('is-show');
      clearTimeout(toastTimer);
      toastTimer = setTimeout(() => toastEl.classList.remove('is-show'), 1900);
    }

    /* 每页容量：随字号、行距与容器宽度变化 */
    function capacity() {
      const width = pageEl.clientWidth || 560;
      const widthFactor = Math.min(1.15, Math.max(0.56, width / 560));
      const base = 300 * widthFactor;
      const cap = base * Math.pow(18 / state.size, 1.55) * (1.9 / state.lh);
      return Math.max(64, Math.round(cap));
    }

    function buildPages() {
      const cap = capacity();
      const pages = [];
      let consumed = 0;

      BOOK.chapters.forEach((chapter, ci) => {
        let page = null;
        const newPage = () => {
          page = { ci, chapter: chapter.title, paras: [], start: consumed, end: consumed };
          pages.push(page);
          return page;
        };

        chapter.paragraphs.forEach((para) => {
          let rest = para;
          while (rest.length > 0) {
            if (!page) newPage();
            const used = page.paras.reduce((n, s) => n + s.length, 0);
            let room = cap - used;
            if (room < Math.min(30, cap * 0.22)) {
              page = newPage();
              room = cap;
            }
            let take;
            if (rest.length <= room) {
              take = rest;
            } else {
              const slice = rest.slice(0, room);
              let cut = room;
              for (let k = slice.length - 1; k >= Math.max(0, Math.floor(room * 0.55)); k--) {
                if ('。！？；，：”'.includes(slice[k])) {
                  cut = k + 1;
                  break;
                }
              }
              take = rest.slice(0, cut);
            }
            page.paras.push(take);
            consumed += take.length;
            page.end = consumed;
            rest = rest.slice(take.length);
            if (rest.length > 0) page = null;
          }
        });
      });

      state.pages = pages;
      state.totalChars = consumed;
    }

    function render(dir = 0) {
      if (!state.pages.length) return;
      state.page = Math.max(0, Math.min(state.pages.length - 1, state.page));
      const pg = state.pages[state.page];

      pageEl.innerHTML =
        `<p class="r-kicker">${esc(pg.chapter)}</p>` +
        `<div class="r-text">${pg.paras.map((t) => `<p>${esc(t)}</p>`).join('')}</div>`;

      pageEl.classList.remove('is-next', 'is-prev', 'is-fade', 'is-none');
      if (dir !== 0) {
        void pageEl.offsetWidth;
        let cls = 'is-none';
        if (state.anim === 'fade') cls = 'is-fade';
        else if (state.anim === 'slide') cls = dir > 0 ? 'is-next' : 'is-prev';
        pageEl.classList.add(cls);
      }

      const last = state.pages.length - 1;
      if (pageNoEl) pageNoEl.textContent = `${state.page + 1} / ${state.pages.length}`;
      if (progressEl) {
        progressEl.max = String(last);
        progressEl.value = String(state.page);
      }
      const pct = state.page === last ? 100 : Math.round((pg.start / Math.max(1, state.totalChars)) * 100);
      if (percentEl) percentEl.textContent = `${pct}%`;
      if (prevBtn) prevBtn.disabled = state.page === 0;
      if (nextBtn) nextBtn.disabled = state.page === last;
      updateBookmarkUI();
    }

    function updateBookmarkUI() {
      if (!bookmarkBtn) return;
      const on = state.bookmarks.has(state.page);
      bookmarkBtn.setAttribute('aria-pressed', String(on));
      bookmarkBtn.setAttribute('aria-label', on ? '移除书签' : '添加书签');
    }

    function go(delta) {
      const target = state.page + delta;
      if (target < 0 || target >= state.pages.length) return;
      state.page = target;
      render(delta > 0 ? 1 : -1);
    }

    function repaginate() {
      const offset = state.pages[state.page]?.start ?? 0;
      buildPages();
      let idx = state.pages.findIndex((p) => offset >= p.start && offset < p.end);
      if (idx < 0) idx = state.pages.length - 1;
      state.page = Math.max(0, idx);
      render(0);
    }

    /* 翻页交互 */
    prevBtn?.addEventListener('click', () => go(-1));
    nextBtn?.addEventListener('click', () => go(1));
    progressEl?.addEventListener('input', () => {
      const target = Number(progressEl.value);
      if (target === state.page) return;
      const dir = target > state.page ? 1 : -1;
      state.page = target;
      render(dir);
    });
    pageEl?.addEventListener('click', (e) => {
      const sel = window.getSelection ? String(window.getSelection()).trim() : '';
      if (sel) return;
      const r = pageEl.getBoundingClientRect();
      const x = (e.clientX - r.left) / r.width;
      if (x < 0.28) go(-1);
      else if (x > 0.72) go(1);
    });
    reader.addEventListener('keydown', (e) => {
      if (state.searchOpen) return;
      const tag = (e.target.tagName || '').toUpperCase();
      if (tag === 'INPUT' || tag === 'TEXTAREA') return;
      if (e.key === 'ArrowLeft') {
        e.preventDefault();
        go(-1);
      } else if (e.key === 'ArrowRight') {
        e.preventDefault();
        go(1);
      }
    });

    /* 书签 */
    bookmarkBtn?.addEventListener('click', () => {
      const on = state.bookmarks.has(state.page);
      if (on) state.bookmarks.delete(state.page);
      else state.bookmarks.add(state.page);
      updateBookmarkUI();
      toast(on ? '已移除书签' : `已添加书签 · 第 ${state.page + 1} 页`);
    });

    /* 设置：主题 / 字体 / 字号 / 行距 / 翻页 */
    themeRow?.addEventListener('click', (e) => {
      const btn = e.target.closest('[data-theme-btn]');
      if (!btn) return;
      state.theme = btn.dataset.themeBtn;
      reader.dataset.theme = state.theme;
      $$('[data-theme-btn]', themeRow).forEach((b) => {
        const on = b === btn;
        b.classList.toggle('is-active', on);
        b.setAttribute('aria-pressed', String(on));
      });
    });
    fontRow?.addEventListener('click', (e) => {
      const btn = e.target.closest('[data-font-btn]');
      if (!btn) return;
      state.font = btn.dataset.fontBtn;
      reader.dataset.font = state.font;
      $$('[data-font-btn]', fontRow).forEach((b) => {
        const on = b === btn;
        b.classList.toggle('is-active', on);
        b.setAttribute('aria-pressed', String(on));
      });
      repaginate();
    });
    animRow?.addEventListener('click', (e) => {
      const btn = e.target.closest('[data-anim-btn]');
      if (!btn) return;
      state.anim = btn.dataset.animBtn;
      $$('[data-anim-btn]', animRow).forEach((b) => {
        const on = b === btn;
        b.classList.toggle('is-active', on);
        b.setAttribute('aria-pressed', String(on));
      });
    });
    sizeInput?.addEventListener('input', () => {
      state.size = Number(sizeInput.value) || 18;
      reader.style.setProperty('--r-size', `${state.size}px`);
      if (sizeOut) sizeOut.textContent = String(state.size);
      repaginate();
    });
    lhInput?.addEventListener('input', () => {
      state.lh = Number(lhInput.value) || 1.9;
      reader.style.setProperty('--r-lh', String(state.lh));
      if (lhOut) lhOut.textContent = state.lh.toFixed(1);
      repaginate();
    });

    settingsBtn?.addEventListener('click', () => {
      state.settingsOpen = !state.settingsOpen;
      settingsEl.classList.toggle('is-open', state.settingsOpen);
      settingsBtn.setAttribute('aria-expanded', String(state.settingsOpen));
      if (state.settingsOpen && state.searchOpen) closeSearch();
    });

    /* 搜索全书 */
    function openSearch() {
      state.searchOpen = true;
      searchEl.hidden = false;
      pageEl.hidden = true;
      searchBtn.setAttribute('aria-expanded', 'true');
      searchBtn.setAttribute('aria-label', '关闭搜索');
      runSearch(searchInput.value);
      requestAnimationFrame(() => {
        searchInput.focus();
        searchInput.select();
      });
    }
    function closeSearch() {
      state.searchOpen = false;
      searchEl.hidden = true;
      pageEl.hidden = false;
      if (searchBtn) {
        searchBtn.setAttribute('aria-expanded', 'false');
        searchBtn.setAttribute('aria-label', '搜索全书');
      }
    }
    searchBtn?.addEventListener('click', () => (state.searchOpen ? closeSearch() : openSearch()));

    function runSearch(raw) {
      const q = (raw || '').trim();
      searchResults.innerHTML = '';
      if (!q) {
        searchCount.textContent = '';
        searchResults.innerHTML = '<p class="rs-empty">输入关键词，搜索全书内容。比如：雨</p>';
        return;
      }
      const hits = [];
      let offset = 0;
      BOOK.chapters.forEach((chapter, ci) => {
        chapter.paragraphs.forEach((para) => {
          let from = 0;
          let idx;
          while ((idx = para.indexOf(q, from)) !== -1) {
            hits.push({ ci, chapter: chapter.title, offset: offset + idx, para, idx });
            from = idx + Math.max(1, q.length);
            if (hits.length >= 40) break;
          }
          offset += para.length;
        });
      });

      if (!hits.length) {
        searchCount.textContent = '0 处';
        searchResults.innerHTML = `<p class="rs-empty">没有找到「${esc(q)}」，换个词试试。</p>`;
        return;
      }

      searchCount.textContent = `${hits.length} 处`;
      const frag = document.createDocumentFragment();
      hits.forEach((h) => {
        const pageIdx = state.pages.findIndex((p) => h.offset >= p.start && h.offset < p.end);
        const pre = h.para.slice(Math.max(0, h.idx - 14), h.idx);
        const match = h.para.slice(h.idx, h.idx + q.length);
        const post = h.para.slice(h.idx + q.length, h.idx + q.length + 20);
        const btn = document.createElement('button');
        btn.type = 'button';
        btn.className = 'rs-item';
        btn.setAttribute('role', 'option');
        btn.dataset.page = String(pageIdx < 0 ? 0 : pageIdx);
        btn.innerHTML =
          `<small>${esc(h.chapter)}${pageIdx >= 0 ? ` · 第 ${pageIdx + 1} 页` : ''}</small>` +
          `<span>${pre ? '…' : ''}${esc(pre)}<mark>${esc(match)}</mark>${esc(post)}${post ? '…' : ''}</span>`;
        frag.appendChild(btn);
      });
      searchResults.appendChild(frag);
    }

    searchInput?.addEventListener('input', () => runSearch(searchInput.value));
    searchResults?.addEventListener('click', (e) => {
      const item = e.target.closest('.rs-item');
      if (!item) return;
      state.page = Number(item.dataset.page) || 0;
      closeSearch();
      render(0);
      reader.focus({ preventScroll: true });
    });

    backBtn?.addEventListener('click', () => {
      document.getElementById('library')?.scrollIntoView({ behavior: prefersReduced ? 'auto' : 'smooth' });
    });

    /* 状态栏时钟 */
    function updateClock() {
      const d = new Date();
      if (clockEl) clockEl.textContent = `${pad2(d.getHours())}:${pad2(d.getMinutes())}`;
    }
    updateClock();
    setInterval(updateClock, 20000);

    /* 窗口尺寸变化后重新分页（防抖） */
    let resizeTimer = 0;
    window.addEventListener(
      'resize',
      () => {
        clearTimeout(resizeTimer);
        resizeTimer = setTimeout(repaginate, 180);
      },
      { passive: true }
    );

    /* 初始化 */
    reader.style.setProperty('--r-size', `${state.size}px`);
    reader.style.setProperty('--r-lh', String(state.lh));
    buildPages();
    render(0);
  }
  initReader();

  /* ───────────── 8. 云笺 · 同步演示 ───────────── */
  function initSync() {
    const autoSync = $('#autoSync');
    const btn = $('#syncNowBtn');
    const stateEl = $('#syncState');
    if (!autoSync || !btn || !stateEl) return;

    const autoText = () =>
      autoSync.checked ? '自动同步已开启 · 改动稍后会备份' : '自动同步已关闭 · 仅手动同步';
    let busy = false;

    autoSync.addEventListener('change', () => {
      if (!busy) stateEl.textContent = autoText();
    });

    btn.addEventListener('click', () => {
      if (busy) return;
      busy = true;
      btn.classList.add('is-busy');
      btn.textContent = '同步中…';
      stateEl.textContent = autoSync.checked
        ? '正在备份书籍、封面与阅读进度…'
        : '正在手动同步书籍与进度…';
      setTimeout(() => {
        busy = false;
        btn.classList.remove('is-busy');
        btn.textContent = '立即同步';
        stateEl.textContent = autoSync.checked
          ? '同步完成 · 刚刚（自动同步保持开启）'
          : '同步完成 · 刚刚（自动同步已关闭）';
      }, 1000);
    });
  }
  initSync();

  /* ───────────── 9. 下载区 · 读取 GitHub 最新版本 ───────────── */
  function initRelease() {
    const el = $('#releaseInfo');
    if (!el) return;
    if (typeof fetch !== 'function') {
      el.classList.add('is-error');
      el.textContent = '前往 GitHub 查看最新版本与更新日志';
      return;
    }
    const ctrl = new AbortController();
    const timer = setTimeout(() => ctrl.abort(), 8000);
    fetch('https://api.github.com/repos/eionlux/novel_reader/releases/latest', {
      headers: { Accept: 'application/vnd.github+json' },
      signal: ctrl.signal,
    })
      .then((res) => {
        if (res.status === 404) {
          const err = new Error('no-release');
          err.noRelease = true;
          throw err;
        }
        if (!res.ok) throw new Error(`HTTP ${res.status}`);
        return res.json();
      })
      .then((data) => {
        clearTimeout(timer);
        if (!data || !data.tag_name) throw new Error('empty');
        const d = data.published_at ? new Date(data.published_at) : null;
        const dateStr = d
          ? `${d.getFullYear()} 年 ${d.getMonth() + 1} 月 ${d.getDate()} 日`
          : '';
        el.textContent = `最新版本 ${data.tag_name}${dateStr ? ` · 发布于 ${dateStr}` : ''}`;
      })
      .catch((err) => {
        clearTimeout(timer);
        el.classList.add('is-error');
        el.textContent = err && err.noRelease
          ? '正式版尚未发布 · 前往 GitHub 关注更新动态'
          : '前往 GitHub 查看最新版本与更新日志';
      });
  }
  initRelease();

  /* ───────────── 10. 页脚年份 ───────────── */
  const yearEl = $('#year');
  if (yearEl) yearEl.textContent = String(new Date().getFullYear());
})();