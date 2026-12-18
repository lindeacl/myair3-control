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

// Opens a zone's detail screen and waits for its first live read to land.
// openZoneDetail() seeds neutral placeholders (including zoneSetting=1) until
// that read resolves, and they get baked into the confirm links' URLs, so
// acting earlier would send the placeholders instead of the unit's real state.
async function openZoneAndWaitForRead(page, zone) {
  await page.locator(`[data-zone-open="${zone}"]`).click();
  await expect(page.locator('#zone-state-display')).toHaveText('Off');
}

test("setting a zone's desired temp sends that zone's command and shows the value for that zone only", async ({
  page,
}) => {
  const state = await mockController(page);
  await page.goto('/index.html');
  await openZoneAndWaitForRead(page, 2);

  const tempInput = page.locator('[data-zone-temp-input]');
  await tempInput.fill('25.5');
  await tempInput.dispatchEvent('input');

  const request = page.waitForResponse((res) => isZoneSet(2, 'desiredTemp')(res.request()));
  await page.locator('[data-zone-temp-link]').click();
  const url = new URL((await request).url());
  expect(url.searchParams.get('desiredTemp')).toBe('25.5');
  expect(url.searchParams.get('zoneSetting')).toBe('0');
  expect(url.searchParams.has('userPercentSetting')).toBe(false);

  // What the controller ended up with: zone 2 changed, the others did not.
  expect(state.zones[2].desiredTemp).toBe('25.5');
  expect(state.zones[1].desiredTemp).toBe('22');
  expect(state.zones[3].desiredTemp).toBe('22');

  // What the page shows once the post-command refresh has run.
  await expect(page.locator('#zone-temp-display')).toHaveText('25.5°');
  await expect(tempInput).toHaveValue('25.5');

  // Another zone's detail screen still shows its own, unchanged value.
  await page.locator('#zone-back').click();
  await page.locator('[data-zone-open="1"]').click();
  await expect(page.locator('#zone-view-name')).toHaveText('MAIN BEDROOM');
  await expect(page.locator('[data-zone-temp-input]')).toHaveValue('22');
  await expect(page.locator('#zone-temp-display')).toHaveText('22.0°');

  // And zone 2 still reads back the value that was set.
  await page.locator('#zone-back').click();
  await page.locator('[data-zone-open="2"]').click();
  await expect(page.locator('[data-zone-temp-input]')).toHaveValue('25.5');
});

test("setting a zone's damper percentage sends that zone's command and the display matches", async ({
  page,
}) => {
  const state = await mockController(page);
  await page.goto('/index.html');
  await openZoneAndWaitForRead(page, 3);

  const percentInput = page.locator('[data-zone-percent-input]');
  await expect(page.locator('#zone-percent-display-val')).toHaveText('80%');
  await percentInput.fill('45');

  // Moving the slider updates the readout before anything is sent.
  await expect(page.locator('#zone-percent-display-val')).toHaveText('45%');
  expect(state.zones[3].userPercentSetting).toBe('80');

  const request = page.waitForResponse((res) => isZoneSet(3, 'userPercentSetting')(res.request()));
  await page.locator('[data-zone-percent-link]').click();
  const url = new URL((await request).url());
  expect(url.searchParams.get('userPercentSetting')).toBe('45');
  expect(url.searchParams.get('zoneSetting')).toBe('0');
  expect(url.searchParams.has('desiredTemp')).toBe(false);

  expect(state.zones[3].userPercentSetting).toBe('45');
  expect(state.zones[1].userPercentSetting).toBe('80');
  expect(state.zones[2].userPercentSetting).toBe('80');

  // Still 45 after the post-command refresh re-read the controller.
  await expect(page.locator('#zone-percent-display-val')).toHaveText('45%');
  await expect(percentInput).toHaveValue('45');

  await page.locator('#zone-back').click();
  await page.locator('[data-zone-open="1"]').click();
  await expect(page.locator('[data-zone-percent-input]')).toHaveValue('80');
  await expect(page.locator('#zone-percent-display-val')).toHaveText('80%');
});

// Zone names are a purely local, localStorage-backed label in this app: there
// is no controller endpoint for them, so "editing a name sends nothing" is the
// real contract, and every request seen during an edit would be a bug.
test('editing a zone name shows it and sends no command to the controller; an empty name falls back to "Zone N"', async ({
  page,
}) => {
  await mockController(page);
  await page.goto('/index.html');
  await openZoneAndWaitForRead(page, 2);

  const sent = [];
  page.on('request', (req) => {
    if (/\/set(Zone|System)Data/.test(req.url())) sent.push(req.url());
  });

  const nameInput = page.locator('[data-zone-name-input]');
  await nameInput.fill('Study');
  await nameInput.dispatchEvent('input');
  await expect(page.locator('[data-zone-title-name="2"]')).toHaveText('Study');
  await expect(page.locator('#zone-view-name')).toHaveText('Study');
  // Other zones keep their own names.
  await expect(page.locator('[data-zone-title-name="1"]')).toHaveText('MAIN BEDROOM');
  await expect(page.locator('[data-zone-title-name="3"]')).toHaveText('SPARE BEDROO');

  // Re-entering the same name changes nothing visible and sends nothing.
  await nameInput.fill('Study');
  await nameInput.dispatchEvent('input');
  await expect(page.locator('[data-zone-title-name="2"]')).toHaveText('Study');

  // Emptying it falls back to the generic label rather than a blank tile.
  await nameInput.fill('');
  await nameInput.dispatchEvent('input');
  await expect(page.locator('[data-zone-title-name="2"]')).toHaveText('Zone 2');
  await expect(page.locator('#zone-view-name')).toHaveText('Zone 2');

  // Let any command a buggy name handler fired reach the request log.
  await page.waitForLoadState('networkidle');
  expect(sent).toEqual([]);
});

test('the live poll re-reads the controller after its interval and not before', async ({
  page,
}) => {
  await page.addInitScript(() => {
    localStorage.setItem('livePollEnabled', '1');
  });
  await page.clock.install();
  const state = await mockController(page);
  await page.goto('/index.html');

  const tileTemp = page.locator('[data-zone-title-temp="1"]');
  await expect(tileTemp).toHaveText('21°C'); // initial read on load
  await expect(page.locator('#live-poll-toggle')).toBeChecked();

  let reads = 0;
  page.on('request', (req) => {
    if (req.url().includes('/getSystemData')) reads++;
  });
  // A round trip through the same mocked controller: once it resolves, any
  // request the page fired before it has been seen by the counter above.
  const barrier = () =>
    page.evaluate(() => fetch('/proxy/getZoneData?zone=1').then((r) => r.text()));

  // The unit's reading changes behind the page's back.
  state.zones[1].actualTemp = '18.2';

  await page.clock.runFor(14000); // just short of POLL_INTERVAL_MS (15s)
  await barrier();
  expect(reads).toBe(0);
  await expect(tileTemp).toHaveText('21°C');

  await page.clock.runFor(1500);
  await expect(tileTemp).toHaveText('18.2°C');
  expect(reads).toBe(1);
});
