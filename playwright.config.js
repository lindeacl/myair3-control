import os from 'node:os';
import path from 'node:path';
import { defineConfig } from '@playwright/test';

// Keep this project's test browser in its own folder. Playwright's shared default
// cache (~/Library/Caches/ms-playwright on a Mac) is pruned whenever ANOTHER project
// with a different Playwright version installs its browser, which silently deletes the
// one these tests need. A value set in the environment (the harness image sets one) wins.
// Install the browser with: npm run setup:browser
process.env.PLAYWRIGHT_BROWSERS_PATH ??= path.join(os.homedir(), '.cache', 'myair3-playwright');

export default defineConfig({
  testDir: './e2e',
  webServer: {
    command: 'npx http-server -p 8934 -c-1 .',
    port: 8934,
    reuseExistingServer: !process.env.CI,
  },
  use: {
    baseURL: 'http://localhost:8934',
  },
});
