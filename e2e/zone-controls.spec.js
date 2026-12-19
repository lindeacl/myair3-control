import { test, expect } from './fixtures.js';
import { mockController } from './support/mock-controller.js';

const isZoneSet = (zone, param) => (req) => {
  const url = new URL(req.url());
  return (
    url.pathname.endsWith('/setZoneData') &&
    url.searchParams.get('zone') === String(zone) &&
    url.searchParams.has(param)
  );
};

// The Zone Detail screen starts with static placeholders (22.0° and 80%, and a
// state of "—") that openZoneDetail() replaces once its first live read lands.
// Every zone here gets a reading that differs from those placeholders, so
// waiting for it proves the read landed, and a later "still shows the old
// value" check cannot be satisfied by a placeholder.
async function seedZones(page) {
  const state = await mockController(page);
  state.zones[1].desiredTemp = '23.5';
  state.zones[1].userPercentSetting = '60';
  state.zones[2].desiredTemp = '19';
  state.zones[2].userPercentSetting = '70';
  state.zones[3].desiredTemp = '26';
  state.zones[3].userPercentSetting = '55';
  return state;
}

async function openZoneAndWaitForRead(page, zone, { temp, percent }) {
  await page.locator(`[data-zone-open="${zone}"]`).click();
  await expect(page.locator('#zone-temp-display')).toHaveText(`${temp}°`);
  await expect(page.locator('#zone-percent-display-val')).toHaveText(`${percent}%`);
}

// A round trip through the same mocked controller. Once it resolves, every
// request the page fired before it has already reached a 'request' listener.
const barrier = (page) =>
  page.evaluate(() => fetch('/proxy/getZoneData?zone=1').then((r) => r.text()));

// Makes the controller answer every read of `zone` with the reading it has right
// now, however the zone is changed afterwards: the unit not having applied a
// just-sent command yet. Returns a function that restores live answers. (The
// mock's own staleGetSystemData snapshot is taken before the seeding above, so
// it would hand back defaults, not these seeded readings.)
async function holdZoneReadsStale(page, state, zone) {
  const old = { ...state.zones[zone] };
  const handler = (route) => {
    if (new URL(route.request().url()).searchParams.get('zone') !== String(zone)) {
      return route.fallback();
    }
    return route.fulfill({
      contentType: 'application/xml',
      body: `<zoneData><setting>${old.setting}</setting><userPercentSetting>${old.userPercentSetting}</userPercentSetting><desiredTemp>${old.desiredTemp}</desiredTemp><actualTemp>${old.actualTemp}</actualTemp></zoneData>`,
    });
  };
  await page.route('**/proxy/getZoneData**', handler);
  return () => page.unroute('**/proxy/getZoneData**', handler);
}

// Clicks `link`, then waits until the page has sent the command, re-read the
// zone afterwards (the getZoneData that follows the setZoneData) and finished
// applying that read (refreshState() ends by rewriting the live-poll status
// line, which is reset to a marker first). Returns the setZoneData URL.
async function sendAndWaitForReread(page, link, zone, param) {
  let setSent = false;
  const onRequest = (req) => {
    if (isZoneSet(zone, param)(req)) setSent = true;
  };
  page.on('request', onRequest);
  const set = page.waitForResponse((res) => isZoneSet(zone, param)(res.request()));
  const reread = page.waitForResponse((res) => {
    const url = new URL(res.url());
    return (
      setSent &&
      url.pathname.endsWith('/getZoneData') &&
      url.searchParams.get('zone') === String(zone)
    );
  });
  const status = page.locator('#live-poll-status');
  await link.click();
  const setUrl = (await set).url();
  await status.evaluate((el) => {
    el.textContent = 'awaiting post-command refresh';
  });
  await reread;
  await expect(status).not.toHaveText('awaiting post-command refresh');
  page.off('request', onRequest);
  return setUrl;
}

test("setting a zone's desired temp sends that zone's command and shows the value for that zone only", async ({
  page,
}) => {
  const state = await seedZones(page);
  await page.goto('/index.html');
  await openZoneAndWaitForRead(page, 2, { temp: '19.0', percent: '70' });

  const tempInput = page.locator('[data-zone-temp-input]');
  await tempInput.fill('25.5');

  const releaseStale = await holdZoneReadsStale(page, state, 2);
  const url = new URL(
    await sendAndWaitForReread(page, page.locator('[data-zone-temp-link]'), 2, 'desiredTemp'),
  );
  expect(url.searchParams.get('desiredTemp')).toBe('25.5');
  expect(url.searchParams.get('zoneSetting')).toBe('0');
  expect(url.searchParams.has('userPercentSetting')).toBe(false);

  // What the controller ended up with: zone 2 changed, the others did not.
  expect(state.zones[2].desiredTemp).toBe('25.5');
  expect(state.zones[1].desiredTemp).toBe('23.5');
  expect(state.zones[3].desiredTemp).toBe('26');

  // The post-command re-read has landed (see sendAndWaitForReread) and the
  // controller answered it with the OLD 19: the page must keep the 25.5 typed.
  await expect(page.locator('#zone-temp-display')).toHaveText('25.5°');
  await expect(tempInput).toHaveValue('25.5');
  await releaseStale();

  // Another zone's detail screen shows its own reading, not zone 2's.
  await page.locator('#zone-back').click();
  await openZoneAndWaitForRead(page, 1, { temp: '23.5', percent: '60' });
  await expect(page.locator('[data-zone-temp-input]')).toHaveValue('23.5');

  // And zone 2 still reads back the value that was set.
  await page.locator('#zone-back').click();
  await openZoneAndWaitForRead(page, 2, { temp: '25.5', percent: '70' });
  await expect(page.locator('[data-zone-temp-input]')).toHaveValue('25.5');
});

test("setting a zone's damper percentage sends that zone's command and the display matches", async ({
  page,
}) => {
  const state = await seedZones(page);
  await page.goto('/index.html');
  await openZoneAndWaitForRead(page, 3, { temp: '26.0', percent: '55' });

  const percentInput = page.locator('[data-zone-percent-input]');
  await percentInput.fill('45');

  // Moving the slider updates the readout before anything is sent.
  await expect(page.locator('#zone-percent-display-val')).toHaveText('45%');
  expect(state.zones[3].userPercentSetting).toBe('55');

  const releaseStale = await holdZoneReadsStale(page, state, 3);
  const url = new URL(
    await sendAndWaitForReread(
      page,
      page.locator('[data-zone-percent-link]'),
      3,
      'userPercentSetting',
    ),
  );
  expect(url.searchParams.get('userPercentSetting')).toBe('45');
  expect(url.searchParams.get('zoneSetting')).toBe('0');
  expect(url.searchParams.has('desiredTemp')).toBe(false);

  expect(state.zones[3].userPercentSetting).toBe('45');
  expect(state.zones[1].userPercentSetting).toBe('60');
  expect(state.zones[2].userPercentSetting).toBe('70');

  // The post-command re-read has landed and the controller answered it with
  // the OLD 55: the page must keep the 45 the user set.
  await expect(page.locator('#zone-percent-display-val')).toHaveText('45%');
  await expect(percentInput).toHaveValue('45');
  await releaseStale();

  await page.locator('#zone-back').click();
  await openZoneAndWaitForRead(page, 1, { temp: '23.5', percent: '60' });
  await expect(page.locator('[data-zone-percent-input]')).toHaveValue('60');
});

// Zone names are a purely local, localStorage-backed label in this app: there
// is no controller endpoint for them, so "editing a name sends nothing" is the
// real contract. (Showing and persisting a new name is covered by the "zone
// name edit" test in aircon-control.spec.js.)
test('editing a zone name sends no command to the controller, and an empty name falls back to "Zone N"', async ({
  page,
}) => {
  await seedZones(page);
  await page.goto('/index.html');
  await openZoneAndWaitForRead(page, 2, { temp: '19.0', percent: '70' });

  const sent = [];
  page.on('request', (req) => {
    if (/\/set(Zone|System)Data/.test(req.url())) sent.push(req.url());
  });

  const nameInput = page.locator('[data-zone-name-input]');
  await nameInput.fill('Study');
  await expect(page.locator('[data-zone-title-name="2"]')).toHaveText('Study');
  await expect(page.locator('#zone-view-name')).toHaveText('Study');
  // Other zones keep their own names.
  await expect(page.locator('[data-zone-title-name="1"]')).toHaveText('MAIN BEDROOM');
  await expect(page.locator('[data-zone-title-name="3"]')).toHaveText('SPARE BEDROO');

  // Emptying it falls back to the generic label rather than a blank tile.
  await nameInput.fill('');
  await expect(page.locator('[data-zone-title-name="2"]')).toHaveText('Zone 2');
  await expect(page.locator('#zone-view-name')).toHaveText('Zone 2');

  // Any command a buggy name handler fired has reached the listener by now.
  await barrier(page);
  expect(sent).toEqual([]);
});

test('the live poll re-reads the controller after its interval and not before', async ({
  page,
}) => {
  await page.addInitScript(() => {
    localStorage.setItem('livePollEnabled', '1');
  });
  // A paused fake clock only moves when told to, so the timing below is exact
  // and does not depend on how long the page takes to load.
  await page.clock.install({ time: new Date('2026-01-01T10:00:00Z') });
  await page.clock.pauseAt(new Date('2026-01-01T10:00:01Z'));
  const state = await mockController(page);
  await page.goto('/index.html');

  const tileTemp = page.locator('[data-zone-title-temp="1"]');
  await expect(tileTemp).toHaveText('21°C'); // initial read on load
  await expect(page.locator('#live-poll-toggle')).toBeChecked();

  let reads = 0;
  page.on('request', (req) => {
    if (req.url().includes('/getSystemData')) reads++;
  });

  // The unit's reading changes behind the page's back.
  state.zones[1].actualTemp = '18.2';

  await page.clock.runFor(14000); // just short of POLL_INTERVAL_MS (15s)
  await barrier(page);
  expect(reads).toBe(0);
  await expect(tileTemp).toHaveText('21°C');

  await page.clock.runFor(1500);
  await expect(tileTemp).toHaveText('18.2°C');
  expect(reads).toBe(1);
});
