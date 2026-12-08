// End-to-end test of Leagues and Tournaments: the feature switch, creating
// an event with its News announcement, members signing up and withdrawing
// within the sign-up period, developers adding and removing members, and the
// invitation emails. LOCAL Supabase only. Run all tests with: tests/run.sh
import { assert, call, rpcOk, rpcFails, check, acceptInvite, inviteAsDeveloper,
         bootstrapDeveloper, clearInbox, summary, PW, MAIL, minute, at } from './lib.mjs';

await clearInbox();
const dev = await bootstrapDeveloper();
const setClock = iso => rpcOk(dev, 'dev_set_test_clock', { p_clock: iso });
const now = new Date().toISOString();
await setClock(now);
const tokens = {};
for (const name of ['alice.johnson', 'bob.smith']) {
  assert.equal((await inviteAsDeveloper(dev, `${name}@example.com`)).status, 200);
  tokens[name] = await acceptInvite(`${name}@example.com`, PW);
}
const { 'alice.johnson': alice, 'bob.smith': bob } = tokens;
// Start without the test data's league.
for (const e of (await rpcOk(dev, 'dev_events')).events) await rpcOk(dev, 'dev_delete_event', { p_id: e.id });
const members = await rpcOk(dev, 'dev_members');
const pid = email => members.find(m => m.email === email).player_id;
const invite = (body, token = dev) => call('/functions/v1/event-invite', { token, body });

const day = 24 * 60 * minute;
// Eastern wall-clock 'YYYY-MM-DDTHH:MM', deltaMs from the test clock.
const eastern = deltaMs => {
  const d = new Date(new Date(now).getTime() + deltaMs);
  const p = Object.fromEntries(new Intl.DateTimeFormat('en-US', { timeZone: 'America/New_York', hourCycle: 'h23',
    year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit' })
    .formatToParts(d).map(x => [x.type, x.value]));
  return `${p.year}-${p.month}-${p.day}T${p.hour}:${p.minute}`;
};
const event = {
  p_id: null, p_kind: 'league', p_name: 'Winter Doubles League', p_description: 'Eight weeks of doubles.',
  p_rules: 'Best of three sets.', p_opens: eastern(60 * minute), p_closes: eastern(7 * day),
  p_play_starts: eastern(10 * day).slice(0, 10), p_play_ends: eastern(60 * day).slice(0, 10),
  p_play_time: 'Wednesdays 7:00-9:00 PM', p_location: 'Courts 1-4',
  p_news_title: 'Sign up for Winter Doubles League', p_news_body: 'Sign up in the app.'
};
let id;

console.log('Switching it on');
await check('Leagues and Tournaments starts Off, and only developers switch it on', async () => {
  assert.equal((await rpcOk(alice, 'my_access')).events_on, false);
  await rpcFails(alice, 'dev_save_features', { p_casual: true, p_rating: true, p_events: true }, /eveloper/);
  const s = await rpcOk(dev, 'dev_save_features', { p_casual: true, p_rating: true, p_events: true });
  assert.equal(s.events_on, true);
  assert.equal((await rpcOk(alice, 'my_access')).events_on, true);
  // Leaving it out keeps it as it is.
  assert.equal((await rpcOk(dev, 'dev_save_features', { p_casual: true, p_rating: true })).events_on, true);
});

console.log('Creating one');
await check('only developers create one, with a sign-up period that makes sense', async () => {
  await rpcFails(alice, 'dev_save_event', event, /eveloper/);
  await rpcFails(dev, 'dev_save_event', { ...event, p_closes: event.p_opens }, /close after/);
  await rpcFails(dev, 'dev_save_event', { ...event, p_kind: 'ladder' }, /League or Tournament/);
  await rpcFails(dev, 'dev_save_event', { ...event, p_name: ' ' }, /name/);
  await rpcFails(dev, 'dev_save_event', { ...event, p_description: ' ' }, /Describe it/);
  await rpcFails(dev, 'dev_save_event', { ...event, p_location: '' }, /where/);
  await rpcFails(dev, 'dev_save_event', { ...event, p_play_time: '' }, /what time/);
  await rpcFails(dev, 'dev_save_event', { ...event, p_play_starts: null }, /day of play/);
  await rpcFails(dev, 'dev_save_event', { ...event, p_play_ends: eastern(9 * day).slice(0, 10) }, /before the first/);
  await rpcFails(dev, 'dev_save_event', { ...event, p_play_ends: eastern(5 * day).slice(0, 10),
                                           p_play_starts: eastern(2 * day).slice(0, 10) }, /close by the last day/);
  id = await rpcOk(dev, 'dev_save_event', event);
  const e = (await rpcOk(dev, 'dev_events')).events.find(x => x.id === id);
  assert.equal(e.status, 'upcoming');
  assert.equal(e.opens_local, event.p_opens, 'times are US Eastern');
  assert.equal(e.news.title, event.p_news_title);
  assert.deepEqual([e.play_starts_on, e.play_ends_on, e.play_time, e.location],
                   [event.p_play_starts, event.p_play_ends, event.p_play_time, event.p_location]);
});

await check('its announcement is on the News page, and editing updates the same post', async () => {
  let posts = (await rpcOk(alice, 'news_posts')).posts;
  assert.equal(posts.filter(p => p.title === event.p_news_title).length, 1);
  await rpcOk(dev, 'dev_save_event', { ...event, p_id: id, p_news_title: 'Winter League: sign up', p_news_body: 'Updated.' });
  posts = (await rpcOk(alice, 'news_posts')).posts;
  assert.equal(posts.length, 1);
  assert.equal(posts[0].title, 'Winter League: sign up');
  // Without a News title, the News page is left alone.
  await rpcOk(dev, 'dev_save_event', { ...event, p_id: id, p_name: 'Winter Doubles League 2027', p_news_title: null, p_news_body: null });
  assert.equal((await rpcOk(alice, 'news_posts')).posts[0].title, 'Winter League: sign up');
});

console.log('Signing up');
await check('before sign-ups open, members have no Leagues tab, only see it as coming up, and can\'t sign up', async () => {
  assert.deepEqual((await rpcOk(alice, 'my_access')).events,
                   { league: { show: false, new: [] }, tournament: { show: false, new: [] } });
  // A link to the Leagues page (e.g. from its News post) shows it as coming up.
  const early = (await rpcOk(alice, 'events_list', { p_kind: 'league' })).events;
  assert.deepEqual(early.map(e => [e.name, e.status, e.visible, e.is_new]), [['Winter Doubles League 2027', 'upcoming', false, false]]);
  // Developers see every one, marked as not visible to members.
  const d = (await rpcOk(dev, 'events_list', { p_kind: 'league' })).events;
  assert.deepEqual(d.map(e => [e.status, e.visible]), [['upcoming', false]]);
  await rpcFails(alice, 'event_signup', { p_event: id, p_note: '' }, /haven't opened/);
});

await check('once sign-ups open, the Leagues tab shows, with the league announced as new until seen', async () => {
  await setClock(at(now, 2 * 60 * minute));
  const a = (await rpcOk(alice, 'my_access')).events;
  assert.equal(a.league.show, true);
  assert.deepEqual(a.league.new.map(x => x.name), ['Winter Doubles League 2027']);
  assert.deepEqual(a.tournament, { show: false, new: [] });
  const list = (await rpcOk(alice, 'events_list', { p_kind: 'league' })).events;
  assert.deepEqual(list.map(e => [e.name, e.status, e.is_new, e.location]),
                   [['Winter Doubles League 2027', 'open', true, 'Courts 1-4']]);
  assert.equal((await rpcOk(alice, 'events_list', { p_kind: 'tournament' })).events.length, 0);
  // Opening the page marks it seen.
  assert.deepEqual((await rpcOk(alice, 'my_access')).events.league.new, []);
  assert.equal((await rpcOk(alice, 'events_list', { p_kind: 'league' })).events[0].is_new, false);
  assert.equal((await rpcOk(bob, 'my_access')).events.league.new.length, 1, 'still new for Bob');
});

await check('members sign up while sign-ups are open', async () => {
  const v = await rpcOk(alice, 'event_signup', { p_event: id, p_note: 'With Bob' });
  assert.equal(v.signed_up, true);
  assert.equal(v.my_note, 'With Bob');
  await rpcOk(alice, 'event_signup', { p_event: id, p_note: 'With Bob Smith' });
  await rpcOk(bob, 'event_signup', { p_event: id });
  const b = (await rpcOk(bob, 'events_list', { p_kind: 'league' })).events[0];
  assert.deepEqual(b.players, ['Alice Johnson', 'Bob Smith']);
  assert.equal(b.my_note, '', 'members only see their own note');
  assert.deepEqual((await rpcOk(bob, 'my_access')).events.league.new, [], 'signing up isn\'t new any more');
});

await check('members withdraw while open; afterwards only developers change the list', async () => {
  await rpcOk(bob, 'event_withdraw', { p_event: id });
  assert.deepEqual((await rpcOk(bob, 'events_list', { p_kind: 'league' })).events[0].players, ['Alice Johnson']);
  await setClock(at(now, 8 * day));
  // After sign-ups close, only those in it still have the tab, to follow it.
  assert.equal((await rpcOk(alice, 'events_list', { p_kind: 'league' })).events[0].status, 'closed');
  assert.equal((await rpcOk(alice, 'my_access')).events.league.show, true);
  assert.equal((await rpcOk(bob, 'my_access')).events.league.show, false);
  assert.equal((await rpcOk(bob, 'events_list', { p_kind: 'league' })).events.length, 0);
  await rpcFails(bob, 'event_signup', { p_event: id }, /closed/);
  await rpcFails(alice, 'event_withdraw', { p_event: id }, /closed/);
  await rpcFails(alice, 'dev_event_signup', { p_event: id, p_player: pid('bob.smith@example.com'), p_add: true }, /eveloper/);
  await rpcOk(dev, 'dev_event_signup', { p_event: id, p_player: pid('bob.smith@example.com'), p_add: true, p_note: 'Late entry' });
  await rpcOk(dev, 'dev_event_signup', { p_event: id, p_player: pid('alice.johnson@example.com'), p_add: false });
  const e = (await rpcOk(dev, 'dev_events')).events.find(x => x.id === id);
  assert.deepEqual(e.signups.map(s => [s.email, s.note, s.added_by]), [['bob.smith@example.com', 'Late entry', 'dev@example.com']]);
});

await check('a new tournament is announced to a member who already has the Tournaments tab', async () => {
  const t1 = await rpcOk(dev, 'dev_save_event', { ...event, p_kind: 'tournament', p_name: 'Autumn Open',
    p_opens: eastern(7 * day), p_closes: eastern(9 * day), p_play_starts: eastern(9 * day).slice(0, 10),
    p_play_ends: eastern(12 * day).slice(0, 10), p_news_title: null, p_news_body: null });
  await rpcOk(dev, 'dev_event_signup', { p_event: t1, p_player: pid('alice.johnson@example.com'), p_add: true });
  await setClock(at(now, 10 * day));   // Autumn Open is under way: Alice follows it
  let a = (await rpcOk(alice, 'my_access')).events.tournament;
  assert.deepEqual(a, { show: true, new: [] });
  const t2 = await rpcOk(dev, 'dev_save_event', { ...event, p_kind: 'tournament', p_name: 'Spring Open',
    p_opens: eastern(9 * day), p_closes: eastern(20 * day), p_play_starts: eastern(25 * day).slice(0, 10),
    p_play_ends: eastern(26 * day).slice(0, 10), p_news_title: null, p_news_body: null });
  a = (await rpcOk(alice, 'my_access')).events.tournament;
  assert.deepEqual(a.new, [{ id: t2, name: 'Spring Open' }]);
  const list = (await rpcOk(alice, 'events_list', { p_kind: 'tournament' })).events;
  assert.deepEqual(list.map(e => [e.name, e.status, e.is_new]), [['Spring Open', 'open', true], ['Autumn Open', 'closed', false]]);
  assert.deepEqual((await rpcOk(alice, 'my_access')).events.tournament.new, []);
  // After its last day of play, Autumn Open is finished and drops off.
  await setClock(at(now, 13 * day));
  assert.deepEqual((await rpcOk(alice, 'events_list', { p_kind: 'tournament' })).events.map(e => e.name), ['Spring Open']);
  await setClock(at(now, 21 * day));
  assert.deepEqual((await rpcOk(alice, 'my_access')).events.tournament, { show: false, new: [] });
  // While the feature is off, there are no tabs.
  await rpcOk(dev, 'dev_save_features', { p_casual: true, p_rating: true, p_events: false });
  assert.deepEqual((await rpcOk(alice, 'my_access')).events, {});
  await rpcOk(dev, 'dev_save_features', { p_casual: true, p_rating: true, p_events: true });
  for (const t of [t1, t2]) await rpcOk(dev, 'dev_delete_event', { p_id: t });
});

console.log('Invitation emails');
await check('developers email all members who use the app and haven\'t signed up', async () => {
  await setClock(at(now, 2 * 60 * minute));
  assert.equal((await invite({ event_id: id, players: null }, alice)).status, 400, 'members can\'t send');
  // Bob is signed up; Alice and the developer use the app; nobody else has joined.
  const p = await invite({ event_id: id, players: null, preview: true });
  assert.equal(p.status, 200, JSON.stringify(p.data));
  assert.equal(p.data.count, 2);
  assert.match(p.data.email.subject, /Winter Doubles League 2027/);
  assert.match(p.data.email.text, /events\.html\?kind=league&event=\d+/);
  assert.match(p.data.email.text, /When: \w+day, \w+ \d+(, \d{4})? to \w+day, \w+ \d+, \d{4}, Wednesdays 7:00-9:00 PM/);
  assert.match(p.data.email.text, /Where: Courts 1-4/);
  assert.match(p.data.email.text, /Best of three sets/);
  await clearInbox();
  const r = await invite({ event_id: id, players: null });
  assert.equal(r.status, 200, JSON.stringify(r.data));
  assert.equal(r.data.sent, 2);
  const inbox = await (await fetch(`${MAIL}/api/v1/search?query=${encodeURIComponent('to:alice.johnson@example.com')}`)).json();
  assert.equal(inbox.messages.length, 1);
  assert.match(inbox.messages[0].Subject, /Winter Doubles League 2027/);
  const e = (await rpcOk(dev, 'dev_events')).events.find(x => x.id === id);
  assert.deepEqual(Object.keys(e.invites).map(Number).sort(),
    [pid('alice.johnson@example.com'), pid('dev@example.com')].sort());
});

await check('or chosen members, only those who use the app', async () => {
  const carol = pid('carol.lee@example.com');   // hasn't joined the app
  const r = await invite({ event_id: id, players: [carol] });
  assert.equal(r.status, 400);
  assert.match(r.data.error, /Nobody to email/);
  const s = await invite({ event_id: id, players: [carol, pid('bob.smith@example.com')] });
  assert.equal(s.data.sent, 1);
});

await check('no invitations once sign-ups close, or while the feature is off', async () => {
  await setClock(at(now, 8 * day));
  assert.match((await invite({ event_id: id, players: null })).data.error, /closed/);
  await setClock(at(now, 2 * 60 * minute));
  await rpcOk(dev, 'dev_save_features', { p_casual: true, p_rating: true, p_events: false });
  assert.match((await invite({ event_id: id, players: null })).data.error, /switched off/);
  await rpcOk(dev, 'dev_save_features', { p_casual: true, p_rating: true, p_events: true });
});

await check('the invitation email has no On/Off switch', async () => {
  await rpcFails(dev, 'dev_set_email_switch', { p_key: 'event_invite', p_enabled: false }, /can't be switched off/);
});

console.log('Deleting');
await check('deleting removes the event, its sign-ups and its News post', async () => {
  await rpcFails(alice, 'dev_delete_event', { p_id: id }, /eveloper/);
  await rpcOk(dev, 'dev_delete_event', { p_id: id });
  assert.equal((await rpcOk(dev, 'events_list')).events.length, 0);
  assert.equal((await rpcOk(alice, 'news_posts')).posts.length, 0);
});

summary();
