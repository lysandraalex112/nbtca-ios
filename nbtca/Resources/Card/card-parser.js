/* Inspect the Card website's HTML in an inert document. Return only the data used by native views. */
(() => {
  'use strict';
  const doc = new DOMParser().parseFromString(html, 'text/html');
  const signedOut = Boolean(doc.querySelector('nav a.me.signin'));
  const privatePage = path === '/me' || path === '/members' || path.startsWith('/members/');
  if (!doc.querySelector('nav .brand') || (privatePage && signedOut)) throw new Error('CARD_LOGIN_REQUIRED');

  const structureChanged = () => { throw new Error('Card 页面结构已变化，请更新 App 后重试'); };
  const text = (root, selector) => root?.querySelector(selector)?.textContent.trim() || '';
  const eventPath = href => href !== '/e/new' && /^\/e\/[A-Za-z0-9_-]+$/.test(href) ? href : '';
  const memberPath = href => /^\/members\/[A-Za-z0-9_-]+$/.test(href) ? href : '';
  const media = (root, selector) => {
    const src = root.querySelector(selector)?.getAttribute('src');
    if (!src) return '';
    try {
      const url = new URL(src, 'https://card.nbtca.space');
      return url.origin === 'https://card.nbtca.space' && !url.username && !url.password &&
        !url.search && !url.hash && url.pathname.startsWith('/media/members/') ? url.pathname : '';
    } catch { return ''; }
  };
  const unique = values => [...new Set(values)];
  const member = card => {
    const details = Object.create(null);
    card.querySelectorAll('.back dl > div').forEach(row => { details[text(row, 'dt')] = text(row, 'dd'); });
    const sub = text(card, '.sub').split(' · ');
    const word = text(card, '.word');
    const hue = Number(/--hue:\s*(-?\d+(?:\.\d+)?)/.exec(card.getAttribute('style') || '')?.[1] ?? 210);
    return {
      name: text(card, '.name'), alias: details['代号'] ?? word, word,
      section: details['部门'] ?? sub[0], role: details['身份'] ?? sub.slice(1).join(' · '),
      joined: details['入会'] ?? text(card, '.topline').replace(/^.*Since\s+/i, ''),
      github: (details['GitHub'] || '').replace(/^@/, ''), motto: text(card, '.motto'),
      hue: Math.max(0, Math.min(360, hue)),
      background: media(card, '.sky img'), portrait: media(card, '.subject img'),
      path: memberPath(card.getAttribute('href')) || path
    };
  };
  const qrSVG = svg => {
    if (!svg) return '';
    const out = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
    out.setAttribute('xmlns', out.namespaceURI);
    out.setAttribute('viewBox', svg.getAttribute('viewBox') || '0 0 256 256');
    out.setAttribute('width', '256');
    out.setAttribute('height', '256');
    const copy = (src, dst) => Array.from(src.children).forEach(child => {
      if (!['path', 'rect', 'g', 'circle'].includes(child.localName)) return;
      const el = document.createElementNS(out.namespaceURI, child.localName);
      for (const key of ['d','x','y','width','height','rx','ry','cx','cy','r','transform','fill','stroke','stroke-width']) {
        const value = child.getAttribute(key);
        if (value && !/url\s*\(|[<>]/i.test(value)) el.setAttribute(key, value);
      }
      dst.appendChild(el);
      copy(child, el);
    });
    copy(svg, out);
    return out.childElementCount ? out.outerHTML : '';
  };
  const pass = (root, detail = false) => {
    if (!root) return null;
    const state = root.getAttribute('data-state') || '';
    const qr = detail && state === 'valid' && root.classList.contains('full')
      ? qrSVG(root.querySelector('.ticket[data-ticket][data-check-in="open"] > .under > svg.qr')) : '';
    return {
      state, date: text(root, '[data-bind=date]'), word: text(root, '[data-bind=word]'),
      name: text(root, '.who .name'), title: text(root, '[data-bind=title]'),
      venue: text(root, '[data-bind=venue]'), day: text(root, '[data-bind=day]'), time: text(root, '[data-bind=time]'),
      serial: text(root, '.serial > span') || text(root, '.serial'), checkInOpen: Boolean(qr), qr,
      hostNote: state === 'host' ? text(root, '.stub .serial small') : null
    };
  };
  const wallet = () => {
    const header = doc.querySelector('header.wrap.guest');
    const container = header?.nextElementSibling;
    if (text(header, 'h1') !== '我的票夹' || !container?.matches('section.wrap.passes')) structureChanged();
    const shelves = Array.from(container.querySelectorAll(':scope > section.shelf'), shelf => {
      const title = text(shelf, ':scope > header h2');
      const list = shelf.querySelector(':scope > ul');
      if (!title || !list) structureChanged();
      const tickets = Array.from(list.querySelectorAll(':scope > li'), row => {
        const preview = row.querySelector('.pass-card.thumb');
        if (!preview) structureChanged();
        return {
          title: text(row, 'p b'), note: text(row, 'p span'), serial: text(row, 'p small'),
          path: eventPath(preview.getAttribute('href')), pass: pass(preview)
        };
      });
      return {title, emptyText: text(shelf, ':scope > p.muted'), tickets};
    });
    if (!shelves.length) structureChanged();
    return {title: text(header, 'h1'), description: text(header, '.lede'), shelves};
  };
  const lines = node => {
    if (!node) return '';
    const copy = node.cloneNode(true);
    for (const br of copy.querySelectorAll('br')) br.replaceWith('\n');
    return copy.textContent.trim().split(/\n/).map(line => line.trim()).filter(Boolean).join('\n');
  };
  const events = list => Array.from(list?.querySelectorAll(':scope > li') || []).flatMap(row => {
    const caption = row.querySelector('.caption');
    const path = eventPath(caption?.querySelector('a[href]')?.getAttribute('href'));
    const title = text(caption, 'h3');
    if (!title) return [];
    return [{path, title, chip: text(caption, '.chip'), summary: lines(caption.querySelector('p')), pass: pass(row.querySelector('.pass-card.thumb'))}];
  });
  const formFields = form => {
    const labels = new Map([['name','姓名'], ['student_id','学号'], ['class_name','班级'], ['phone','手机号']]);
    const fields = [];
    const unsupported = [];
    const names = new Set();
    for (const input of form?.elements || []) {
      if (!input.name || input.matches(':disabled') || ['submit', 'button', 'reset'].includes(input.type)) continue;
      const hidden = input.type === 'hidden';
      if (!input.matches('input') || (!hidden && (!labels.has(input.name) || !['text','tel','number'].includes(input.type))) || names.has(input.name)) {
        unsupported.push(input.name);
        continue;
      }
      names.add(input.name);
      fields.push({
        name: input.name, label: labels.get(input.name) || input.name, value: input.value,
        required: input.required, hidden, maxLength: input.maxLength > 0 ? Math.min(input.maxLength, 200) : 200
      });
    }
    return {fields, unsupported: unique(unsupported)};
  };

  const page = {
    cards: [], fields: {}, events: [], pastEvents: [], pastTitle: '', guestWallet: null,
    pass: null, title: '', chip: '', when: '', summary: '', holder: '', notice: '', timeline: [],
    claim: false, asksName: false, needsLogin: false, claimFields: [], unsupportedClaimFields: [], claimError: '',
    claimConfirmed: false, profileSaved: false, swatchHues: [], hasParticipantTicket: false, signedOut,
    accountEmail: path === '/me' ? doc.querySelector('nav a.me[href="/me"]:not(.signin)')?.getAttribute('title') ?? null : null,
    cacheable: !signedOut && !eventPath(path) && !doc.querySelector('[data-ticket], form.claim')
  };
  if (path === '/me' || memberPath(path)) {
    const card = doc.querySelector('.card.full');
    if (card) {
      page.cards = [member(card)];
      if (path === '/me') {
        const form = doc.querySelector('form.form[method="post" i]');
        for (const name of ['word','motto','section','role','joined','github','hue']) {
          page.fields[name] = form?.querySelector(`input[name="${name}"]`)?.value || '';
        }
        page.profileSaved = Array.from(doc.querySelectorAll('.notice:not(.error):not([hidden])')).some(
          el => /^已保存[。！!]?$/u.test(el.textContent.trim())
        );
        page.swatchHues = unique(Array.from(form?.querySelectorAll('.swatches button.swatch[data-hue]') || [])
          .map(el => el.getAttribute('data-hue')).filter(hue => /^\d{1,3}$/.test(hue)).map(Number).filter(hue => hue <= 360));
      }
    } else if (path === '/me') {
      page.guestWallet = wallet();
    } else structureChanged();
  } else if (path === '/members') {
    const main = doc.querySelector('main');
    const list = main?.querySelector(':scope > ul[data-pluck]') ||
      (text(main, 'h1') === '社员墙' ? main.querySelector(':scope > ul') : null);
    if (!list) structureChanged();
    const seen = new Set();
    for (const card of list.querySelectorAll('a.card')) {
      const route = memberPath(card.getAttribute('href'));
      if (!route || seen.has(route)) continue;
      seen.add(route);
      page.cards.push(member(card));
    }
  } else if (path === '/e') {
    const main = doc.querySelector('main');
    if (text(main, 'h1') !== '活动') structureChanged();
    const past = Array.from(main.children).find(el => el.matches('section') && text(el, 'header > h2') === '往期活动');
    page.events = events(main.querySelector(':scope > ul'));
    page.pastTitle = text(past, 'header > h2');
    page.pastEvents = events(past?.querySelector(':scope > ul'));
  } else if (eventPath(path)) {
    page.title = text(doc, '.info h1');
    const card = doc.querySelector('.pass-card.full');
    page.pass = pass(card, !signedOut);
    if (!page.title || !page.pass) structureChanged();
    page.hasParticipantTicket = !signedOut && page.pass.state === 'valid' && Boolean(card.querySelector('.ticket[data-ticket]'));
    page.chip = text(doc, '.info > .chip');
    const when = doc.querySelector('.when');
    const whenParts = when?.querySelectorAll('.day, .meta > b, .meta > span, .meta > a.venue, .meta > small');
    page.when = whenParts?.length ? Array.from(whenParts, lines).filter(Boolean).join(' ') : lines(when);
    page.summary = text(doc, '.summary');
    page.timeline = Array.from(doc.querySelectorAll('.timeline li'), item => {
      const label = text(item, 'b'), time = text(item, '[data-at]');
      return label && time ? label + ' · ' + time : lines(item);
    });
    page.holder = page.pass.name;
    const notice = doc.querySelector('.act .notice:not(.error), .act .issued .keepsake');
    const keepsake = notice?.matches('.keepsake') ? notice.querySelectorAll(':scope > p, :scope > small') : [];
    page.notice = keepsake.length ? Array.from(keepsake, lines).join(' ') : lines(notice);
    const form = doc.querySelector('form.claim');
    const result = formFields(form);
    page.claim = Boolean(form);
    page.claimFields = result.fields;
    page.unsupportedClaimFields = result.unsupported;
    page.asksName = result.fields.some(field => field.name === 'name' && !field.hidden);
    page.claimError = text(form, '.error');
    // The website also renders an expired preview to people who never obtained a ticket.
    const issued = ['valid', 'redeemed'].includes(page.pass.state) ||
      (page.pass.state === 'expired' && Boolean(doc.querySelector('.act .issued')));
    page.claimConfirmed = !signedOut && !form && issued;
    page.needsLogin = Boolean(doc.querySelector('.act a[href^="/login"]'));
  } else structureChanged();
  return JSON.stringify(page);
})()
