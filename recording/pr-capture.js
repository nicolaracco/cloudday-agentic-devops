// pr-capture.js REPO NUM OUTDIR : full-page dark-theme screenshots of a Forgejo PR's
// Conversation and Files changed tabs, logged in as improver, navbar and footer hidden.
// Run with a playwright from ~/.npm/_npx: NODE_PATH=<that>/node_modules node pr-capture.js lab/queue-service 1 out/
const { chromium } = require('playwright');
const fs = require('fs');
const [repo, num, out] = process.argv.slice(2);
const base = 'http://127.0.0.1:13000';
const pass = fs.readFileSync(`${process.env.HOME}/oncall/.secrets/forgejo-improver-password`, 'utf8').trim();
(async () => {
  const browser = await chromium.launch();
  const page = await browser.newPage({ viewport: { width: 1280, height: 720 }, deviceScaleFactor: 1.5, colorScheme: 'dark' });
  await page.goto(`${base}/user/login`);
  await page.fill('#user_name', 'improver');
  await page.fill('#password', pass);
  await Promise.all([page.waitForNavigation(), page.click('form.ui.form button.primary')]);
  const hide = `#navbar, footer, .page-footer, .flash-message, #repo-header, .repo-header, .header-wrapper, .secondary-nav, .overflow-menu, .issue-content-right { display: none !important; }`;
  for (const [tab, name] of [['', 'conversation'], ['/files', 'files']]) {
    await page.goto(`${base}/${repo}/pulls/${num}${tab}`, { waitUntil: 'load' });
    await page.addStyleTag({ content: hide });
    await page.waitForTimeout(1500);
    await page.screenshot({ path: `${out}/${name}.png`, fullPage: true });
  }
  await browser.close();
})();
