// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

// node gecko.mjs <Browser.app> <folder under Application Support>: fills profiles "default-release" and "Lab Work" under
// real/home over Marionette, writes profiles.ini and real/expect.json. Headless, inside lab.mjs's bounds.
import { spawn } from "node:child_process";
import fs from "node:fs";
import net from "node:net";
import path from "node:path";
import { open, sleep, step } from "./lab.mjs";

const [app, storage] = process.argv.slice(2);
const { root, dataDir, browserHome, exe, sb, origin, run } = await open(
  app,
  storage,
);
const browser = path.basename(app, ".app");
const zen = browser === "Zen";

// connects to Marionette's `len:json` stream; commands are [0, id, name, params], answers [1, id, error, result]
async function session(dir) {
  const port = await new Promise((ok) => {
    const s = net.createServer().listen(0, "127.0.0.1", () => {
      const p = s.address().port;
      s.close(() => ok(p));
    });
  });
  fs.mkdirSync(dir, { recursive: true });
  const prefs = {
    "marionette.port": port,
    "browser.shell.checkDefaultBrowser": false,
    "browser.startup.page": 3,
    "privacy.userContext.enabled": true,
    "browser.tabs.groups.enabled": true,
    "app.update.auto": false,
    "app.update.disabledForTesting": true,
    "datareporting.policy.dataSubmissionEnabled": false,
    "toolkit.telemetry.enabled": false,
    "app.normandy.enabled": false,
    "browser.safebrowsing.update.enabled": false,
    "extensions.update.enabled": false,
    "browser.aboutwelcome.enabled": false,
    "browser.newtabpage.enabled": false,
    "network.connectivity-service.enabled": false,
    "zen.welcome-screen.seen": true,
  };
  fs.writeFileSync(
    path.join(dir, "user.js"),
    Object.entries(prefs)
      .map(([k, v]) => `user_pref(${JSON.stringify(k)}, ${JSON.stringify(v)});`)
      .join("\n") + "\n",
  );
  const child = spawn(
    "/usr/bin/sandbox-exec",
    [
      "-f",
      sb,
      exe,
      "-headless",
      "-no-remote",
      "-profile",
      dir,
      "-marionette",
    ],
    {
      env: {
        ...process.env,
        HOME: browserHome,
        CFFIXED_USER_HOME: browserHome,
        MOZ_CRASHREPORTER_DISABLE: "1",
        // lab.sb already allows only loopback; Firefox's own sandbox can't start inside it
        MOZ_DISABLE_CONTENT_SANDBOX: "1",
        MOZ_DISABLE_GMP_SANDBOX: "1",
        MOZ_DISABLE_RDD_SANDBOX: "1",
        MOZ_DISABLE_SOCKET_PROCESS_SANDBOX: "1",
        MOZ_DISABLE_GPU_SANDBOX: "1",
        MOZ_DISABLE_UTILITY_SANDBOX: "1",
        MOZ_REMOTE_ALLOW_SYSTEM_ACCESS: "1",
      },
      stdio: ["ignore", "pipe", "pipe"],
    },
  );
  let log = "";
  child.stdout.on("data", (d) => {
    log += d;
  });
  child.stderr.on("data", (d) => {
    log += d;
  });
  const exited = new Promise((ok) =>
    child.once("exit", (code, signal) => {
      step(`${path.basename(dir)}: browser exited (${code ?? signal})`);
      fs.writeFileSync(
        path.join(root, `stderr-${path.basename(dir)}.log`),
        log,
      );
      ok(code ?? signal);
    }),
  );
  let socket;
  for (let i = 0; i < 150 && !socket; i++) {
    if (child.exitCode !== null || child.signalCode)
      throw new Error("browser exited before Marionette listened");
    socket = await new Promise((ok) => {
      const s = net
        .connect(port, "127.0.0.1", () => ok(s))
        .once("error", () => ok(undefined));
    });
    if (!socket) await sleep(200);
  }
  if (!socket) throw new Error("Marionette never listened");
  let buf = Buffer.alloc(0),
    n = 0;
  const waiting = new Map();
  socket.on("data", (d) => {
    buf = Buffer.concat([buf, d]);
    for (;;) {
      const colon = buf.indexOf(":");
      if (colon < 0) break;
      const len = Number(buf.subarray(0, colon).toString());
      if (buf.length < colon + 1 + len) break;
      const msg = JSON.parse(
        buf.subarray(colon + 1, colon + 1 + len).toString(),
      );
      buf = buf.subarray(colon + 1 + len);
      if (Array.isArray(msg)) waiting.get(msg[1])?.(msg);
    }
  });
  socket.on("close", () => {
    for (const settle of waiting.values())
      settle([1, 0, { message: "connection closed" }, null]);
  });
  const send = (name, params = {}) =>
    new Promise((ok, fail) => {
      const id = ++n;
      const timer = setTimeout(
        () =>
          waiting.get(id)?.([1, id, { message: "no answer in 120 s" }, null]),
        120_000,
      );
      waiting.set(id, ([, , error, result]) => {
        clearTimeout(timer);
        waiting.delete(id);
        error
          ? fail(
              new Error(`${name}: ${error.message ?? JSON.stringify(error)}`),
            )
          : ok(result);
      });
      const body = Buffer.from(JSON.stringify([0, id, name, params]));
      socket.write(`${body.length}:`);
      socket.write(body);
    });
  await send("WebDriver:NewSession", { capabilities: { alwaysMatch: {} } });
  await send("Marionette:SetContext", { value: "chrome" });
  await send("WebDriver:SetTimeouts", { script: 120_000 });
  const evaluate = async (body, args) => {
    const answer = await send("WebDriver:ExecuteAsyncScript", {
      script: `const done = arguments[arguments.length - 1]; (async (...args) => { ${body} })(...arguments).then((v) => done({ v }), (e) => done({ e: String(e) }))`,
      args,
    });
    const value = answer?.value;
    if (!value) throw new Error(`no value: ${JSON.stringify(answer)}`);
    if (value.e) throw new Error(value.e);
    return value.v;
  };
  const close = async () => {
    await send("Marionette:Quit", { flags: ["eAttemptQuit"] }).catch(() => {});
    socket.destroy();
    await Promise.race([exited, sleep(60_000)]);
  };
  return { evaluate, close, log: () => log };
}

const address = {
  "given-name": "Lab",
  "family-name": "Person",
  organization: "Lab Co",
  "street-address": "1 Test Street\nFlat 2",
  "address-level2": "Testville",
  "address-level1": "Testshire",
  "postal-code": "TE1 2ST",
  country: "GB",
  tel: "+442079460000",
  email: "lab@example.com",
};

async function fill(dir, name, label, work) {
  const out = {
    dir,
    name,
    label,
    logins: [],
    searchEngines: [],
    addresses: [],
    cards: [],
    failed: {},
  };
  step(`${dir}: launch`);
  const b = await session(path.join(dataDir, dir));
  try {
    step(`${dir}: fill`);
    Object.assign(
      out,
      await b.evaluate(fillScript, [origin, label, work, address, path.join(root, `passwords-${browser}.csv`), zen]),
    );
  } catch (e) {
    out.failed.fill = String(e);
  } finally {
    step(`${dir}: close`);
    await b.close();
  }
  if (Object.keys(out.failed).length)
    out.stderr = b
      .log()
      .split("\n")
      .filter((l) => /error|fatal/i.test(l))
      .slice(-15);
  return out;
}

// runs in the browser window, in Firefox's own chrome scope
const fillScript = `
  const [origin, label, work, address, csv, zen] = args
  const { PlacesUtils } = ChromeUtils.importESModule('resource://gre/modules/PlacesUtils.sys.mjs')
  const at = (p) => origin + '/' + label + '/' + p
  const made = { bookmarks: {}, tabs: [], pinned: [], groups: [], history: [], logins: [], searchEngines: [], addresses: [], failed: {} }
  if (!window.gBrowserInit?.delayedStartupFinished) await new Promise((r) => Services.obs.addObserver(function seen() { Services.obs.removeObserver(seen, 'browser-delayed-startup-finished'); r() }, 'browser-delayed-startup-finished'))
  await SessionStore.promiseInitialized

  const tree = (items) => items.map((e) => e.children ? { title: e.folder, type: PlacesUtils.bookmarks.TYPE_FOLDER, children: tree(e.children) } : { title: e.title, url: e.url })
  await PlacesUtils.bookmarks.eraseEverything()
  made.bookmarks = work
    ? { 'Bookmarks Toolbar': [{ title: 'Work Link', url: at('work-bar') }] }
    : {
        'Bookmarks Toolbar': [{ title: 'Bar Link', url: at('bar') },
          { folder: 'Reading', children: [{ title: 'Essay', url: at('essay') }, { folder: 'Deep', children: [{ title: 'Paper', url: at('paper') }] }] }],
        'Other Bookmarks': [{ title: 'Other Link', url: at('other') }, { folder: 'Empty', children: [] }],
        'Bookmarks Menu': [{ title: 'Menu Link', url: at('menu') }],
      }
  const guids = { 'Bookmarks Toolbar': 'toolbarGuid', 'Other Bookmarks': 'unfiledGuid', 'Bookmarks Menu': 'menuGuid' }
  for (const [root, items] of Object.entries(made.bookmarks)) await PlacesUtils.bookmarks.insertTree({ guid: PlacesUtils.bookmarks[guids[root]], children: tree(items) })

  const principal = Services.scriptSecurityManager.getSystemPrincipal()
  const open = async (p, extra = {}) => {
    const tab = gBrowser.addTab(at(p), { triggeringPrincipal: principal, ...extra })
    for (let i = 0; i < 50 && (tab.linkedBrowser.currentURI.spec !== at(p) || tab.hasAttribute('busy')); i++) await new Promise((r) => setTimeout(r, 100))
    return tab
  }
  if (work) {
    await open('tab/work')
    made.tabs.push(at('tab/work'))
  } else if (zen) {
    // Zen's spaces, essentials and folders; a folder pins its tabs, and a new tab opens in the active space
    await gZenWorkspaces.promiseInitialized
    const home = await gZenWorkspaces.createAndSaveWorkspace('Lab Home')
    gBrowser.pinTab(await open('tab/pinned'))
    await open('tab/plain')
    const g1 = await open('tab/g1'), g2 = await open('tab/g2'), g3 = await open('tab/g3')
    gZenFolders.createFolder([g1, g2], { label: 'Research', workspaceId: home.uuid })
    gZenFolders.createFolder([g3], { label: 'Later', workspaceId: home.uuid, collapsed: true })
    gZenPinnedTabManager.addToEssentials(await open('tab/essential'))
    await gZenWorkspaces.createAndSaveWorkspace('Lab Second')
    await open('tab/second')
    await gZenWorkspaces.changeWorkspace(home)
    made.pinned.push(at('tab/pinned'))
    made.tabs.push(at('tab/plain'), at('tab/second'))
    made.groups.push({ title: 'Research', color: 'none', collapsed: false, tabs: [at('tab/g1'), at('tab/g2')] }, { title: 'Later', color: 'none', collapsed: true, tabs: [at('tab/g3')] })
    made.essentials = [at('tab/essential')]
    made.spaces = [{ name: 'Lab Home', tabs: ['pinned', 'plain', 'g1', 'g2', 'g3'].map((t) => at('tab/' + t)) }, { name: 'Lab Second', tabs: [at('tab/second')] }]
  } else {
    gBrowser.pinTab(await open('tab/pinned'))
    made.pinned.push(at('tab/pinned'))
    const plain = await open('tab/plain')
    made.tabs.push(at('tab/plain'))
    const g1 = await open('tab/g1'), g2 = await open('tab/g2'), g3 = await open('tab/g3')
    gBrowser.addTabGroup([g1, g2], { label: 'Research', color: 'blue' })
    gBrowser.selectedTab = plain
    gBrowser.addTabGroup([g3], { label: 'Later', color: 'red' }).collapsed = true
    made.groups.push({ title: 'Research', color: 'blue', collapsed: false, tabs: [at('tab/g1'), at('tab/g2')] }, { title: 'Later', color: 'red', collapsed: true, tabs: [at('tab/g3')] })
    made.tabs.push(at('tab/g1'), at('tab/g2'), at('tab/g3'))
    const { ContextualIdentityService } = ChromeUtils.importESModule('moz-src:///toolkit/components/contextualidentity/ContextualIdentityService.sys.mjs')
    const box = ContextualIdentityService.create('Lab Box', 'briefcase', 'green')
    await open('tab/boxed', { userContextId: box.userContextId })
    made.containers = [{ name: 'Lab Box', tabs: [at('tab/boxed')] }]
  }
  if (!work) {
    const day = 86_400_000
    await PlacesUtils.history.insert({ url: at('history/old'), visits: [{ date: new Date(Date.now() - 3 * day) }] })
    await PlacesUtils.history.insert({ url: at('history/twice'), visits: [{ date: new Date(Date.now() - 2 * day) }, { date: new Date(Date.now() - day) }] })
    made.history.push(at('history/old'), at('history/twice'))

    try {
      const engine = { name: 'Lab Search', url: origin + '/search?q=%s', alias: 'lab' }
      const { SearchService } = ChromeUtils.importESModule('moz-src:///toolkit/components/search/SearchService.sys.mjs')
      await SearchService.addUserEngine(engine)
      made.searchEngines.push({ name: engine.name, keyword: 'lab', url: origin + '/search?q={searchTerms}', via: 'Add search engine' })
    } catch (e) { made.failed.searchEngines = String(e) }
    try {
      await PlacesUtils.keywords.insert({ keyword: 'labk', url: at('find?q=%s') })
      await PlacesUtils.bookmarks.insert({ parentGuid: PlacesUtils.bookmarks.unfiledGuid, title: 'Lab Find', url: at('find?q=%s') })
      made.bookmarks['Other Bookmarks'].push({ title: 'Lab Find', url: at('find?q=%s') })
      made.searchEngines.push({ name: 'Lab Find', keyword: 'labk', url: at('find?q={searchTerms}'), via: 'bookmark keyword' })
    } catch (e) { made.failed.keywords = String(e) }
    try {
      const { formAutofillStorage } = ChromeUtils.importESModule('resource://autofill/FormAutofillStorage.sys.mjs')
      await formAutofillStorage.initialize()
      await formAutofillStorage.addresses.add(address)
      made.addresses.push({ NAME_FULL: 'Lab Person', COMPANY_NAME: address.organization, ADDRESS_HOME_STREET_ADDRESS: address['street-address'],
        ADDRESS_HOME_CITY: address['address-level2'], ADDRESS_HOME_STATE: address['address-level1'], ADDRESS_HOME_ZIP: address['postal-code'],
        ADDRESS_HOME_COUNTRY: address.country, PHONE_HOME_WHOLE_NUMBER: address.tel, EMAIL_ADDRESS: address.email })
    } catch (e) { made.failed.addresses = String(e) }

    const kinds = { camera: 'camera', microphone: 'microphone', geo: 'location', 'desktop-notification': 'notifications' }
    const allow = 'https://allow.permlab.example', block = 'https://block.permlab.example'
    const principalOf = (o) => Services.scriptSecurityManager.createContentPrincipalFromOrigin(o)
    for (const type of Object.keys(kinds)) {
      Services.perms.addFromPrincipal(principalOf(allow), type, Services.perms.ALLOW_ACTION)
      Services.perms.addFromPrincipal(principalOf(block), type, Services.perms.DENY_ACTION)
    }
    made.permissions = { allow, block, kinds: Object.values(kinds) }
  }
  const login = { url: at('login'), username: label + '-user', password: label + '-pass-1' }
  try {
    const info = Cc['@mozilla.org/login-manager/loginInfo;1'].createInstance(Ci.nsILoginInfo)
    info.init(origin, origin, null, login.username, login.password, 'u', 'p')
    await Services.logins.addLoginAsync(info)
    made.logins.push(login)
    // as about:logins' Export Passwords writes it, without its system sign-in step
    if (!work) await ChromeUtils.importESModule('resource://gre/modules/LoginExport.sys.mjs').LoginExport.exportAsCSV(csv)
  } catch (e) { made.failed.passwords = String(e) }
  for (const tab of [...gBrowser.tabs]) if (!tab.hasAttribute('zen-empty-tab') && ['about:blank', 'about:newtab', 'about:home'].includes(tab.linkedBrowser.currentURI.spec)) gBrowser.removeTab(tab)
  return made
`;

const profiles = await run(async () => [
  {
    ...(await fill(
      "Profiles/lab.default-release",
      "default-release",
      "lab",
      false,
    )),
    default: true,
    notes: [["card", "needs Fin", `${browser} encrypts card numbers with a key it keeps in the login Keychain`]],
  },
  await fill("Profiles/labwork", "Lab Work", "work", true),
]);
// one export per import, into the default profile
profiles[1].notes = profiles[1].logins.map(() => ["password", "lands through a second import", "the export file goes into one profile"]);
profiles[1].logins = [];
fs.writeFileSync(
  path.join(dataDir, "profiles.ini"),
  `[Install2656FF1E876E9973]
Default=Profiles/lab.default-release
Locked=1

[Profile1]
Name=Lab Work
IsRelative=1
Path=Profiles/labwork

[Profile0]
Name=default-release
IsRelative=1
Path=Profiles/lab.default-release
Default=1

[General]
StartWithLastProfile=1
Version=2
`,
);
fs.writeFileSync(
  path.join(root, "expect.json"),
  JSON.stringify({ browser, origin, profiles }, null, 2),
);
console.log(
  JSON.stringify(
    {
      browser,
      origin,
      failed: profiles.map((p) => p.failed),
      stderr: profiles.map((p) => p.stderr),
    },
    null,
    2,
  ),
);
process.exit(profiles.some((p) => Object.keys(p.failed).length) ? 1 : 0);
