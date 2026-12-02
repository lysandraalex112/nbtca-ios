const {test} = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const {JSDOM} = require('jsdom');

const script = fs.readFileSync(path.join(__dirname, '../nbtca/Resources/Card/card-parser.js'), 'utf8');
const nav = '<nav><a class="brand">Card</a></nav>';
function parse(content, route = '/me') {
  const dom = new JSDOM('', {runScripts: 'outside-only'});
  try {
    const parsePage = dom.window.eval(`(function(html,path){return (\n${script}\n);})`);
    return JSON.parse(parsePage(content, route));
  } finally {
    dom.window.close();
  }
}

const member = `<a class="card full" href="/members/synthetic" style="--hue: 248">
  <div class="topline">NBTCA · Since 2024</div><div class="name">测试社员</div><div class="word">TEST</div>
  <div class="sub">开发部 · 社员</div><div class="sky"><img src="/media/members/test-bg.png"></div>
  <div class="subject"><img src="https://example.invalid/image.png"></div><div class="motto">原始签名</div>
  <div class="back"><dl><div><dt>代号</dt><dd>代号A</dd></div><div><dt>部门</dt><dd>开发部</dd></div>
    <div><dt>身份</dt><dd>社员</dd></div><div><dt>GitHub</dt><dd>@synthetic</dd></div></dl></div></a>`;
const profileForm = `<form class="panel form" method="post"><input name="word" value="EDIT">
  <input name="hue" value="248"><div class="swatches">${[212,18,212,361,''].map(hue =>
    `<button class="swatch" data-hue="${hue}"></button>`).join('')}</div></form>`;

test('member profile reads upstream fields and swatches; saved requires its receipt', () => {
  const profileNav = nav.replace('</nav>', '<a class="me" href="/me" title="member@example.invalid">个人中心</a></nav>');
  const html = profileNav + member + profileForm + '<input name="role" value="unrelated"><button class="swatch" data-hue="17"></button>';
  const page = parse(html);
  assert.equal(page.accountEmail, 'member@example.invalid');
  assert.deepEqual(page.cards[0], {
    name: '测试社员', alias: '代号A', word: 'TEST', section: '开发部', role: '社员', joined: '2024',
    github: 'synthetic', motto: '原始签名', hue: 248, background: '/media/members/test-bg.png', portrait: '', path: '/members/synthetic'
  });
  assert.equal(page.fields.word, 'EDIT');
  assert.equal(page.fields.hue, '248');
  assert.equal(page.fields.role, '');
  assert.deepEqual(page.swatchHues, [212,18]);
  assert.equal(page.profileSaved, false);
  assert.equal(page.cacheable, true);
  assert.equal(parse(html + '<p class="notice">已保存。</p>').profileSaved, true);
  assert.equal(parse(html + '<p class="error notice">未保存</p>').profileSaved, false);
  assert.equal(parse(html + '<p class="notice">已保存。</p>', '/members/synthetic').profileSaved, false);
  assert.equal(parse(html, '/members/synthetic').accountEmail, null);
});

test('wall deduplicates native member destinations and accepts an empty wall', () => {
  const invalid = ['https://example.invalid/members/foo','/members/foo/edit','/members/b/../foo','/members/%2Fa'];
  const cards = member.repeat(2) + invalid.map(href => member.replace('/members/synthetic', href)).join('');
  assert.deepEqual(parse(nav + '<main><ul data-pluck>' + cards + '</ul></main>', '/members').cards.map(item => item.path), ['/members/synthetic']);
  assert.deepEqual(parse(nav + '<main><h1>社员墙</h1><ul></ul></main>', '/members').cards, []);
});

const guestHeader = '<header class="wrap guest"><h1>我的票夹</h1><p class="lede">活动券和入场记录</p></header>';
const shelf = (title, rows = '') => `<section class="shelf"><header><h2>${title}</h2></header>
  ${rows ? '' : '<p class="muted">还没有入场过的活动。</p>'}<ul>${rows}</ul></section>`;
const wallet = shelves => nav + guestHeader + '<section class="wrap passes">' + shelves + '</section>';
const ticketRow = (state, href) => `<li><a class="pass-card thumb" data-state="${state}" href="${href}"></a>
  <p><b>测试活动</b><span>入场记录</span><small>№ 3</small></p></li>`;

test('guest wallet preserves shelves, ticket notes and empty states; has no editing receipt', () => {
  const empty = parse(wallet(shelf('票夹')) + '<p class="notice">已保存。</p>');
  assert.equal(empty.guestWallet.title, '我的票夹');
  assert.equal(empty.guestWallet.description, '活动券和入场记录');
  assert.equal(empty.guestWallet.shelves[0].emptyText, '还没有入场过的活动。');
  assert.deepEqual(empty.cards, []);
  assert.equal(empty.profileSaved, false);
  const page = parse(wallet(shelf('待入场', ticketRow('valid', '/e/next')) +
    shelf('票夹', ticketRow('redeemed', '/e/past') + ticketRow('host', '/e/new'))));
  const [next, past] = page.guestWallet.shelves;
  assert.deepEqual([next.title, past.title], ['待入场','票夹']);
  assert.deepEqual([next.tickets[0].title, next.tickets[0].note, next.tickets[0].serial], ['测试活动','入场记录','№ 3']);
  assert.equal(next.tickets[0].path, '/e/next');
  assert.equal(past.tickets[0].pass.state, 'redeemed');
  assert.equal(past.tickets[1].path, '');
});

function eventList(recent, past) {
  return nav + '<main><header><h1>活动</h1></header>' + shelf('我的券', ticketRow('valid', '/e/own')) +
    (recent ? '<ul>' + recent + '</ul>' : '<p>近期没有活动。</p>') +
    (past ? '<section><header><h2>往期活动</h2></header><ul>' + past + '</ul></section>' : '') + '</main>';
}
const eventRow = href => `<li><a class="pass-card thumb" data-state="preview"><b data-bind="word">PASS</b></a>
  <div class="caption"><span class="chip">正在领取</span><a href="${href}"><h3>测试活动</h3></a>
  <p>11.30<br>09:00–11:00<br>图书馆</p></div></li>`;

test('activity list separates past events and preserves a three-line date, time and venue', () => {
  const html = eventList(eventRow('/e/next') + eventRow('/e/new') + eventRow('/e/next?x'), eventRow('/e/past'));
  const page = parse(html, '/e');
  assert.deepEqual(page.events.map(event => event.path), ['/e/next','','']);
  assert.equal(page.events[1].title, '测试活动');
  assert.deepEqual(page.pastEvents.map(event => event.path), ['/e/past']);
  assert.equal(page.pastTitle, '往期活动');
  assert.equal(page.events[0].summary, '11.30\n09:00–11:00\n图书馆');
  assert.equal(page.events[0].pass.word, 'PASS');
  assert.deepEqual(parse(eventList('', eventRow('/e/past')), '/e').events, []);
  assert.deepEqual(parse(eventList('', ''), '/e').pastEvents, []);
});

const qr = `<svg class="qr" viewBox="0 0 41 41" onload="ignored()">
  <rect width="41" height="41" fill="white"/><path d="M1 1h1v1h-1z"/>
  <script>ignored()</script><image href="https://example.invalid"/><foreignObject>HTML</foreignObject>
  <path fill="url(https://example.invalid)" d="M0 0"/></svg>`;
const detail = (state, action = '', inside = '') => nav + `<div class="pass-card full" data-state="${state}">
  <div class="who"><b class="name">测试姓名</b></div><div class="serial"><span>№ 3</span><small>编号</small></div>${inside}</div>
  <section class="info"><h1>活动</h1><span class="chip">进行中</span><div class="act">${action}</div></section>`;
const detailPage = (...args) => parse(detail(...args), '/e/example');

test('only the active full participant code is exposed; decorative and unknown states are ignored', () => {
  const code = '<div class="ticket" data-ticket="test" data-check-in="open"><div class="under">' + qr + '</div></div>';
  const decorations = '<div class="stub"><svg class="qr"><path d="stub"/></svg></div>';
  const page = detailPage('valid', '', decorations + code);
  assert.equal(page.hasParticipantTicket, true);
  assert.equal(page.pass.checkInOpen, true);
  assert.equal(page.pass.name, '测试姓名');
  assert.equal(page.pass.serial, '№ 3');
  assert.match(page.pass.qr, /viewBox="0 0 41 41"/);
  assert.match(page.pass.qr, /M1 1h1v1h-1z/);
  assert.doesNotMatch(page.pass.qr, /onload|script|image|foreignObject|example\.invalid|stub/);
  for (const state of ['host','expired','redeemed','preview','unknown','issued']) {
    assert.equal(detailPage(state, '', code).pass.qr, '');
    assert.equal(detailPage(state, '', code).hasParticipantTicket, false);
  }
  const locked = detailPage('valid', '', code.replace('open', 'locked'));
  assert.equal(locked.pass.checkInOpen, false);
  assert.equal(locked.hasParticipantTicket, true);
  assert.equal(detailPage('valid', '', decorations).pass.qr, '');
  const host = detailPage('host', '', '<div class="stub"><div class="serial"><small>来宾入场后计入</small></div></div>');
  assert.equal(host.pass.hostNote, '来宾入场后计入');
  assert.equal(page.cacheable, false);
  assert.equal(parse(nav + member + '<i data-ticket></i>').cacheable, false);
});

test('native claim reads declared fields, hidden values, limits and server validation', () => {
  const form = `<form class="form claim" method="post"><input name="name" required maxlength="20" value="张同学">
    <input type="hidden" name="token" value="fixture"><input name="student_id" maxlength="10" required>
    <input name="class_name" maxlength="20"><input type="tel" name="phone" maxlength="11">
    <p class="error notice">学号不正确</p></form>`;
  const page = detailPage('preview', form);
  assert.equal(page.claim, true);
  assert.equal(page.asksName, true);
  assert.equal(page.claimError, '学号不正确');
  assert.equal(page.claimConfirmed, false);
  assert.equal(page.cacheable, false);
  assert.deepEqual(page.claimFields.map(field => field.name), ['name','token','student_id','class_name','phone']);
  assert.deepEqual(page.claimFields[0], {name:'name',label:'姓名',value:'张同学',required:true,hidden:false,maxLength:20});
  assert.ok(page.claimFields[1].hidden);
  assert.equal(page.claimFields[1].value, 'fixture');
  assert.deepEqual(page.claimFields.slice(2).map(field => field.maxLength), [10,20,11]);
  assert.deepEqual(page.unsupportedClaimFields, []);
  const changed = detailPage('preview', form.replace('</form>', '<select name="school"></select><input name="email"></form>'));
  assert.deepEqual(changed.unsupportedClaimFields, ['school','email']);
  for (const state of ['valid','redeemed','expired']) assert.equal(detailPage(state, '<div class="issued"></div>').claimConfirmed, true);
  for (const state of ['expired','preview','host','unknown']) assert.equal(detailPage(state).claimConfirmed, false);
  const ended = detailPage('redeemed', '<div class="issued"><div class="keepsake"><p>第 <b>3</b> 位入场</p><small>09:30 入场</small></div><a>下一场</a></div>');
  assert.equal(ended.notice, '第 3 位入场 09:30 入场');
});

test('members can claim an ordinary ticket without supplying a name', () => {
  const page = detailPage('preview', '<form class="form claim" method="post"><button>领取入场券</button></form>');
  assert.equal(page.claim, true);
  assert.equal(page.asksName, false);
  assert.deepEqual(page.claimFields, []);
  assert.deepEqual(page.unsupportedClaimFields, []);
  assert.equal(page.claimConfirmed, false);
});

test('signed-out visitors can read public events while member pages require login', () => {
  const signedOut = '<nav><a class="brand">Card</a><a class="me signin" href="/login">登录</a></nav>';
  const publicPage = eventList(eventRow('/e/open'), '').replace(nav, signedOut);
  const event = parse(publicPage, '/e');
  assert.equal(event.signedOut, true);
  assert.equal(parse(eventList('', ''), '/e').signedOut, false);
  assert.equal(event.events[0].path, '/e/open');
  assert.equal(event.cacheable, false);
  const open = detail('preview', '<div class="signin"><a href="/login?next=%2Fe%2Fopen">领取入场券</a></div>').replace(nav, signedOut);
  assert.equal(parse(open, '/e/open').needsLogin, true);
  for (const path of ['/me', '/members', '/members/test']) {
    assert.throws(() => parse(publicPage, path), /CARD_LOGIN_REQUIRED/);
  }
  assert.equal(parse(nav + member + '<form class="claim"><input type="hidden" name="token" value="fixture"></form>').cacheable, false);
  const wall = parse(nav.replace('</nav>', '<a class="me" title="fixture-email" href="/me"></a></nav>') + '<main><ul data-pluck></ul></main>', '/members');
  assert.doesNotMatch(JSON.stringify(wall), /fixture-email/);
});

test('rejects invalid and incomplete pages instead of reporting an empty business result', () => {
  assert.throws(() => parse('<html><form>登录</form></html>'), /CARD_LOGIN_REQUIRED/);
  for (const [html, route] of [
    [nav + '<main>权限不足</main>', '/me'], [nav + guestHeader, '/me'],
    [wallet(''), '/me'], [wallet(shelf('票夹', '<li>结构变化</li>')), '/me'],
    [wallet(shelf('票夹')), '/members/id'], [nav + '<h1>登录</h1>', '/members'],
    [nav + '<main><h1>其他页面</h1><ul><li>无关列表</li></ul></main>', '/members'],
    [nav + '<main><h1>登录</h1></main>', '/e'], [nav + '<div class="info"><h1>活动</h1></div>', '/e/date'],
    [detail('valid'), '/e/new'], [detail('valid'), '/e/a/../b']
  ]) assert.throws(() => parse(html, route), /页面结构/, route);
});
