import { test, expect } from './fixtures.js';
import { mockController } from './support/mock-controller.js';

// Zone A (1) and zone B (2) get distinctive readings, none equal to the
// Zone Detail screen's static placeholders (22.0°, 80%, state "—").
async function seedZones(page) {
  const state = await mockController(page);
  state.zones[1].desiredTemp = '23.5';
  state.zones[1].userPercentSetting = '60';
  state.zones[1].setting = '1';
  state.zones[2].desiredTemp = '19';
  state.zones[2].userPercentSetting = '70';
  state.zones[2].setting = '0';
  return state;
}

// Everything on the Zone Detail screen that shows a per-zone value.
const readScreen = () => {
  const text = (id) => document.getElementById(id).textContent.trim();
  const ring = document.getElementById('zone-dial-ring');
  return {
    name: text('zone-view-name'),
    tempDisplay: text('zone-temp-display'),
    tempInput: document.querySelector('[data-zone-temp-input]').value,
    percentDisplay: text('zone-percent-display-val'),
    percentInput: document.querySelector('[data-zone-percent-input]').value,
    state: text('zone-state-display'),
    ring: ring.getAttribute('stroke') + '|' + ring.getAttribute('stroke-dashoffset'),
  };
};

test("opening a zone never shows the previously opened zone's values before its own read lands", async ({
  page,
}) => {
  await seedZones(page);
  await page.goto('/index.html');

  // Open A and wait for its live read.
  await page.locator('[data-zone-open="1"]').click();
  await expect(page.locator('#zone-percent-display-val')).toHaveText('60%');
  await expect(page.locator('#zone-temp-display')).toHaveText('23.5°');
  await expect(page.locator('#zone-state-display')).toHaveText('On');
  const a = await page.evaluate(readScreen);
  expect(a.percentInput).toBe('60');
  expect(a.tempInput).toBe('23.5');
  await page.locator('#zone-back').click();

  // Hold every controller read until released, so B's screen is observed
  // strictly before its first live read.
  let release;
  const gate = new Promise((r) => (release = r));
  let held = 0;
  await page.route('**/proxy/get*', async (route) => {
    held++;
    await gate;
    await route.fallback();
  });

  // Record every state the screen goes through from the click on.
  await page.evaluate((readSrc) => {
    const read = new Function(`return (${readSrc})()`);
    window.__seen = [];
    let recording = false;
    // Nothing before the click counts: the hidden screen still holds A then.
    document.addEventListener('click', () => (recording = true), true);
    const sample = () => {
      if (recording) window.__seen.push(read());
    };
    new MutationObserver(sample).observe(document.getElementById('zone-view'), {
      subtree: true,
      childList: true,
      characterData: true,
      attributes: true,
    });
    const loop = () => {
      sample();
      window.__raf = requestAnimationFrame(loop);
    };
    window.__raf = requestAnimationFrame(loop);
  }, readScreen.toString());

  await page.locator('[data-zone-open="2"]').click();
  await expect.poll(() => held).toBeGreaterThan(0);
  // Sample while B's read is still held back (also a frame-independent sample).
  const whileHeld = await page.evaluate(readScreen);
  expect(whileHeld.name).toBe('TK BEDROOM');
  release();

  await expect(page.locator('#zone-percent-display-val')).toHaveText('70%');
  await expect(page.locator('#zone-temp-display')).toHaveText('19.0°');
  await expect(page.locator('#zone-state-display')).toHaveText('Off');

  const seen = await page.evaluate(() => {
    cancelAnimationFrame(window.__raf);
    return window.__seen;
  });
  seen.push(whileHeld);
  expect(seen.length).toBeGreaterThan(0);

  for (const s of seen) {
    expect.soft(s.percentDisplay, 'damper readout').not.toBe('60%');
    expect.soft(s.percentInput, 'damper slider').not.toBe('60');
    expect.soft(s.tempDisplay, 'desired temp display').not.toBe(a.tempDisplay);
    expect.soft(s.tempInput, 'desired temp input').not.toBe('23.5');
    expect.soft(s.state, 'zone on/off state').not.toBe('On');
    expect.soft(s.ring, 'dial ring').not.toBe(a.ring);
    expect.soft(s.name, 'zone name header').not.toBe('MAIN BEDROOM');
  }
  // The readout never disagrees with the slider it mirrors.
  for (const s of seen) expect.soft(s.percentDisplay).toBe(s.percentInput + '%');
});
