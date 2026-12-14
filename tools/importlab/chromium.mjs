// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

// node chromium.mjs <Browser.app> <folder under Application Support>: fills profiles Default "Lab" and Profile 1
// "Lab Work" under real/home, writes real/expect.json. Headless with a mock keychain, inside lab.mjs's bounds.
import { spawn, execFileSync } from 'node:child_process'
import fs from 'node:fs'
import path from 'node:path'
import { open, sleep, step } from './lab.mjs'

const [app, storage] = process.argv.slice(2)
const { root, dataDir, browserHome, exe, info, sb, origin, run } = await open(app, storage)

const brave = info('CFBundleIdentifier').startsWith('com.brave.')
const vivaldi = info('CFBundleIdentifier') === 'com.vivaldi.Vivaldi'
const opera = info('CFBundleIdentifier').startsWith('com.operasoftware.')

async function session(profile) {
  if (brave) {
    fs.mkdirSync(path.join(dataDir, profile), { recursive: true })
    fs.writeFileSync(path.join(dataDir, profile, 'Preferences'), JSON.stringify({ brave: { tabs: { vertical_tabs_enabled: true, tree_tabs_enabled: true } } }))
  }
  const args = [`--user-data-dir=${dataDir}`, `--profile-directory=${profile}`, '--use-mock-keychain', '--headless=new', '--no-sandbox', '--disable-gpu',
    '--no-first-run', '--no-default-browser-check', '--disable-sync', '--disable-background-networking', '--disable-component-update',
    // off: a non-default data dir otherwise gets "v11" secrets; the default one, which users have, gets "v10"
    '--disable-features=NativeNotifications,MediaRouter,KeychainKeyProviderUserDataDirProtection', ...(brave ? ['--enable-features=BraveTreeTab'] : []), '--remote-debugging-pipe', '--enable-unsafe-extension-debugging', 'about:blank']
  const child = spawn('/usr/bin/sandbox-exec', ['-f', sb, exe, ...args], {
    env: { ...process.env, HOME: browserHome, CFFIXED_USER_HOME: browserHome }, stdio: ['ignore', 'ignore', 'pipe', 'pipe', 'pipe'],
  })
  let log = ''
  child.stdio[2].on('data', (d) => { log += d })
  let n = 0, buf = ''
  const waiting = new Map()
  child.once('exit', (code, signal) => {
    step(`${profile}: browser exited (${code ?? signal})`)
    fs.writeFileSync(path.join(root, `stderr-${path.basename(profile).replace(' ', '')}.log`), log)
    for (const settle of waiting.values()) settle({ error: `browser exited (${code ?? signal})` })
    waiting.clear()
  })
  child.stdio[4].on('data', (d) => {
    buf += d
    for (let i; (i = buf.indexOf('\0')) >= 0; buf = buf.slice(i + 1)) {
      const msg = JSON.parse(buf.slice(0, i))
      waiting.get(msg.id)?.(msg)
      waiting.delete(msg.id)
    }
  })
  const send = (method, params = {}, sessionId) => new Promise((ok, fail) => {
    if (child.exitCode !== null || child.signalCode) return fail(new Error(`${method}: browser exited`))
    const id = ++n
    const timer = setTimeout(() => waiting.get(id)?.({ error: 'no answer in 120 s' }), 120_000)
    waiting.set(id, (m) => {
      clearTimeout(timer)
      waiting.delete(id)
      m.error ? fail(new Error(`${method}: ${JSON.stringify(m.error)}`)) : ok(m.result)
    })
    child.stdio[3].write(JSON.stringify({ id, method, params, sessionId }) + '\0')
  })
  const evaluate = async (sessionId, expression) => {
    const r = await send('Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true }, sessionId)
    if (r.exceptionDetails) throw new Error(r.exceptionDetails.exception?.description ?? r.exceptionDetails.text)
    return r.result.value
  }
  // a WebUI page, or with no url Vivaldi's own UI page, once `ready` (an expression) holds there
  const inPage = async (url, ready, expression) => {
    const ui = url ? undefined : (await send('Target.getTargets')).targetInfos.find((t) => t.url.endsWith('/window.html'))
    const { targetId } = ui ?? await send('Target.createTarget', { url })
    const { sessionId } = await send('Target.attachToTarget', { targetId, flatten: true })
    const holds = () => Promise.race([evaluate(sessionId, `!!(${ready})`).catch(() => false), sleep(2000).then(() => false)])
    try {
      const end = Date.now() + 15_000
      while (!(await holds())) {
        if (Date.now() > end) throw new Error(`${url}: not ready in 15 s`)
        await sleep(100)
      }
      return await evaluate(sessionId, expression)
    } finally {
      await (ui ? send('Target.detachFromTarget', { sessionId }) : send('Target.closeTarget', { targetId }))
    }
  }
  const close = async () => {
    await send('Browser.close').catch(() => {})
    const gone = new Promise((r) => (child.exitCode !== null || child.signalCode ? r() : child.once('exit', r)))
    await Promise.race([gone, sleep(15_000).then(() => child.kill('SIGKILL'))])
    return child.exitCode ?? child.signalCode
  }
  return { send, evaluate, inPage, close, log: () => log }
}

async function fill(profile, label, name, work) {
  step(`${profile}: launch`)
  const b = await session(profile)
  const address = { NAME_FULL: 'Lab Person', COMPANY_NAME: 'Lab Co', ADDRESS_HOME_STREET_ADDRESS: '1 Test Street\nFlat 2',
    ADDRESS_HOME_CITY: 'Testville', ADDRESS_HOME_STATE: 'Testshire', ADDRESS_HOME_ZIP: 'TE1 2ST', ADDRESS_HOME_COUNTRY: 'GB',
    PHONE_HOME_WHOLE_NUMBER: '+44 20 7946 0000', EMAIL_ADDRESS: 'lab@example.com' }
  const out = { dir: profile, name, label, unpacked: ['Import Lab Filler'], logins: [], searchEngines: [], addresses: [], cards: [], failed: {} }
  try {
    step(`${profile}: load filler`)
    const { id } = await b.send('Extensions.loadUnpacked', { path: path.join(import.meta.dirname, 'filler') })
    let worker
    for (let i = 0; i < 100 && !worker; i++) {
      worker = (await b.send('Target.getTargets')).targetInfos.find((t) => t.type === 'service_worker' && t.url.startsWith(`chrome-extension://${id}/`))
      if (!worker) await sleep(100)
    }
    if (!worker) throw new Error('the filler never started')
    step(`${profile}: fill`)
    const { sessionId } = await b.send('Target.attachToTarget', { targetId: worker.targetId, flatten: true })
    for (let i = 0; i < 100 && !(await b.evaluate(sessionId, `typeof fill === 'function'`).catch(() => false)); i++) await sleep(100)
    Object.assign(out, await b.evaluate(sessionId, `fill(${JSON.stringify(origin)}, ${JSON.stringify(label)}, ${work}, ${brave})`))
    for (const url of out.tree?.slice(1) ?? []) {
      await b.send('Target.createTarget', { url })
      await sleep(1000)
    }
    const login = { url: `${origin}/${label}/login`, username: `${label}-user`, password: `${label}-pass-1`, note: `${label} note` }
    step(`${profile}: passwords, search engines, addresses`)
    // Edge serves the passwords API from its settings and wallet pages
    for (const page of vivaldi ? [null] : ['chrome://password-manager/passwords', 'chrome://settings/passwords', 'chrome://wallet/passwords']) {
      try {
        await b.inPage(page, 'chrome.passwordsPrivate?.addPassword', `(self.vivaldi?.savedpasswords.createDelegate(),
          chrome.passwordsPrivate.addPassword(${JSON.stringify({ ...login, useAccountStore: false })}))`)
        out.logins.push(login)
        delete out.failed.passwords
        break
      } catch (e) { out.failed.passwords = `${page}: ${e}` }
    }
    if (!work) {
      try {
        await b.inPage(vivaldi ? null : 'chrome://settings/addresses', 'chrome.autofillPrivate',
          `chrome.autofillPrivate.saveAddress({fields: Object.entries(${JSON.stringify(address)}).map(([type, value]) => ({type, value}))})`)
        out.addresses.push(address)
      } catch (e) { out.failed.addresses = String(e) }
      const card = { name: 'Lab Person', cardNumber: '4111111111111111', expirationMonth: '04', expirationYear: '2031', nickname: 'Lab Visa' }
      try {
        await b.inPage(vivaldi ? null : 'chrome://settings/payments', 'chrome.autofillPrivate',
          `(() => { const a = chrome.autofillPrivate, scenario = Object.values(a.SaveCreditCardScenario ?? {})[0]
            return scenario === undefined ? a.saveCreditCard(${JSON.stringify(card)}) : a.saveCreditCard(${JSON.stringify(card)}, '', {}, false, scenario) })()`)
        out.cards.push(card)
      } catch (e) { out.failed.cards = String(e) }
      // through the settings page's own handlers, as a user's choices
      const kinds = { 'media-stream-camera': 'camera', 'media-stream-mic': 'microphone', location: 'location', notifications: 'notifications',
        'multiple-automatic-downloads': 'downloads' }
      const allow = 'https://allow.permlab.example', block = 'https://block.permlab.example'
      const vivaldiKinds = { location: 'geolocation', 'multiple-automatic-downloads': 'automatic-downloads' }
      try {
        await (vivaldi
          ? b.inPage(null, 'self.vivaldi?.sitePermissions', `${JSON.stringify(Object.keys(kinds).map((k) => vivaldiKinds[k] ?? k))}.forEach((type) => {
            vivaldi.sitePermissions.setSitePermission(${JSON.stringify(allow)}, '*', type, 'allow')
            vivaldi.sitePermissions.setSitePermission(${JSON.stringify(block)}, '*', type, 'block') }); true`)
          : b.inPage('chrome://settings/content', 'chrome.send', `${JSON.stringify(Object.keys(kinds))}.forEach((type) => {
            chrome.send('setOriginPermissions', [${JSON.stringify(allow)}, type, 'allow'])
            chrome.send('setOriginPermissions', [${JSON.stringify(block)}, type, 'block']) }); true`))
        out.permissions = { allow, block, kinds: Object.values(kinds) }
      } catch (e) { out.failed.permissions = String(e) }
      if (brave) {
        try {
          await b.inPage('chrome://settings/content', 'chrome.send', `
            chrome.send('setCategoryPermissionForPattern', ['shieldsdown.example', '*', 'braveShields', 'block', false])
            chrome.send('setCategoryPermissionForPattern', ['[*.]shieldswide.example', '*', 'braveShields', 'block', false]); true`)
          Object.assign(out, { unblocked: ['shieldsdown.example'], wideUnblocked: ['shieldswide.example'] })
        } catch (e) { out.failed.shields = String(e) }
      }
    }
    // the bookmarks file is written a few seconds after a change
    for (let i = 0; i < 150 && !['Bookmarks', 'EncryptedBookmarks2'].some((f) => fs.existsSync(path.join(dataDir, profile, f))); i++) await sleep(100)
    await sleep(2000)
  } catch (e) {
    out.failed.fill = String(e)
  } finally {
    step(`${profile}: close`)
    const code = await b.close()
    if (code !== 0) out.failed.quit = `exited ${code}`
  }
  // a user-made site search, as a Web Data row
  if (!work) {
    try {
      const url = `${origin}/search?q={searchTerms}`
      execFileSync('sqlite3', [path.join(dataDir, profile, 'Web Data'), `INSERT INTO keywords (short_name, keyword, favicon_url, url,
        safe_for_autoreplace, date_created, last_modified, sync_guid, is_active) VALUES ('Lab Search', 'lab', '', '${url}', 0,
        13441370000000000, 13441370000000000, '${crypto.randomUUID()}', 1)`])
      out.searchEngines.push({ name: 'Lab Search', keyword: 'lab', url, via: 'Web Data row' })
    } catch (e) { out.failed.searchEngines = String(e) }
  }
  // a fill the browser's own page ignored stored nothing to import
  if (out.permissions) {
    const exceptions = JSON.parse(fs.readFileSync(path.join(dataDir, profile, 'Preferences'), 'utf8')).profile?.content_settings?.exceptions ?? {}
    if (!Object.keys(exceptions.media_stream_camera ?? {}).some((k) => k.includes('permlab'))) {
      delete out.permissions
      out.failed.permissions = 'the settings page stored nothing'
    }
  }
  if (Object.keys(out.failed).length) out.stderr = b.log().split('\n').filter((l) => /ERROR|FATAL/.test(l)).slice(-15)
  return out
}

const browser = path.basename(app, '.app')
const profiles = await run(async () => [await fill('Default', 'lab', 'Lab', false), await fill('Profile 1', 'work', 'Lab Work', true)])
// Opera keeps its default profile at the data dir's root, but uses Default/ when given an explicit data dir
if (opera) {
  for (const f of fs.readdirSync(path.join(dataDir, 'Default'))) {
    if (fs.existsSync(path.join(dataDir, f))) throw new Error(`Opera: ${f} is in both the root and Default`)
    fs.renameSync(path.join(dataDir, 'Default', f), path.join(dataDir, f))
  }
  fs.rmdirSync(path.join(dataDir, 'Default'))
  // side profiles are made only in Opera's UI (a nested --profile-directory crashes it): a plain profile stands in,
  // without the name file Opera writes, so it imports under the fallback name
  fs.mkdirSync(path.join(dataDir, '_side_profiles'))
  fs.renameSync(path.join(dataDir, 'Profile 1'), path.join(dataDir, '_side_profiles/labwork'))
  Object.assign(profiles[1], { dir: '_side_profiles/labwork', name: `${browser} 2` })
}
const statePath = path.join(dataDir, 'Local State')
const state = JSON.parse(fs.readFileSync(statePath, 'utf8'))
state.profile ??= {}
state.profile.info_cache ??= {}
for (const p of profiles) Object.assign((state.profile.info_cache[p.dir] ??= {}), { name: p.name, is_using_default_name: false })
fs.writeFileSync(statePath, JSON.stringify(state))
fs.writeFileSync(path.join(root, 'expect.json'), JSON.stringify({ browser, origin, profiles }, null, 2))
console.log(JSON.stringify({ browser, origin, failed: profiles.map((p) => p.failed), stderr: profiles.map((p) => p.stderr) }, null, 2))
process.exit(profiles.some((p) => Object.keys(p.failed).length) ? 1 : 0)
