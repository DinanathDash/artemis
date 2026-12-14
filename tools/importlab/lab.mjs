// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

// The fill scripts' shared ground: the app's data dir under real/home, lab.sb (writes only under real/, no launchctl,
// updaters, cfprefsd, keychain or notifications, loopback only), a loopback page server that sets a sign-in and a
// session cookie, and guard.mjs, which puts back what escapes to ~/Library.
import { execFileSync } from 'node:child_process'
import fs from 'node:fs'
import http from 'node:http'
import os from 'node:os'
import path from 'node:path'
import { settle, snapshot } from './guard.mjs'

export const sleep = (ms) => new Promise((r) => setTimeout(r, ms))
export const step = (what) => process.stderr.write(`${new Date().toTimeString().slice(0, 8)} ${what}\n`)

export async function open(app, storage) {
  const root = path.join(os.homedir(), '.cache/artemis/importflow/real')
  const home = path.join(root, 'home')
  const dataDir = path.join(home, 'Library/Application Support', storage)
  const exe = path.join(app, 'Contents/MacOS', execFileSync('plutil', ['-extract', 'CFBundleExecutable', 'raw', path.join(app, 'Contents/Info.plist')]).toString().trim())
  // DevTools needs a data dir other than the default one under HOME
  const browserHome = path.join(root, 'browser-home')
  // each fill starts from an empty data dir
  fs.rmSync(dataDir, { recursive: true, force: true })
  fs.mkdirSync(dataDir, { recursive: true })

  const info = (key) => execFileSync('plutil', ['-extract', key, 'raw', path.join(app, 'Contents/Info.plist')]).toString().trim()
  const generic = new Set(['browser', 'beta', 'nightly', 'canary', 'stable', 'developer'])
  const tokens = [...new Set([info('CFBundleIdentifier').split('.')[1], ...path.basename(app, '.app').split(/\s+/)]
    .map((t) => t.toLowerCase()).filter((t) => t.length >= 4 && !generic.has(t)))]
  const before = snapshot(path.join(root, 'prefs-backup'), tokens)

  const real = os.homedir()
  const sb = path.join(root, 'lab.sb')
  fs.writeFileSync(sb, `(version 1)
  (allow default)
  (deny file-write* (subpath "${real}"))
  (allow file-write* (subpath "${root}"))
  (deny file-read* (subpath "${real}/Library/Application Support") (subpath "${real}/Library/Safari")
    (subpath "${real}/Library/Cookies") (subpath "${real}/Library/Containers") (subpath "${real}/Library/Keychains"))
  (allow file-read* (subpath "${root}"))
  (deny process-exec (literal "/bin/launchctl") (regex #"[Uu]pdater|Keystone|[Aa]utoupdate"))
  (deny mach-lookup (global-name-prefix "com.apple.usernotifications") (global-name "com.apple.SecurityServer")
    (global-name "com.apple.securityd.xpc") (global-name "com.apple.cfprefsd.agent") (global-name "com.apple.cfprefsd.daemon")
    (global-name "com.apple.lsd.modifydb") (global-name-prefix "com.apple.backgroundtaskmanagement"))
  (deny network-outbound (remote ip))
  (allow network-outbound (remote ip "localhost:*"))
  `)

  const server = http.createServer((req, res) => {
    const label = req.url.split('/')[1] || 'lab'
    if (!['lab', 'work'].includes(label)) return res.writeHead(404).end()
    res.setHeader('Set-Cookie', [`sid=${label}-sid; Max-Age=2592000; Path=/; HttpOnly; SameSite=Lax`, `session=${label}-session; Path=/`])
    res.setHeader('Content-Type', 'text/html')
    res.end(`<title>Lab ${req.url}</title><h1>${req.url}</h1><form method=post action="/${label}/login"><input name=u><input type=password name=p></form>`)
  })
  await new Promise((r) => server.listen(0, '127.0.0.1', r))
  const origin = `http://127.0.0.1:${server.address().port}`

  // anything still running from the app or the browser's HOME, by exact pid
  function reap() {
    const pids = new Set()
    for (const where of [path.join(path.resolve(app), 'Contents') + '/', browserHome + '/']) {
      try { for (const p of execFileSync('pgrep', ['-f', where]).toString().trim().split('\n')) pids.add(Number(p)) } catch {}
    }
    for (const pid of [...pids].filter((p) => p && p !== process.pid)) {
      try { process.kill(pid, 'SIGKILL'); step(`reaped ${pid}`) } catch {}
    }
  }
  function bail(why) {
    step(why)
    reap()
    for (const line of settle(before)) step(`guard: ${line}`)
    process.exit(2)
  }
  for (const signal of ['SIGTERM', 'SIGINT']) process.on(signal, () => bail(signal))
  setTimeout(() => bail('took over 10 minutes'), 600_000).unref()
  // then nothing from the app may still run, and the guard has put back what escaped
  const run = async (fills) => {
    try {
      return await fills()
    } finally {
      server.close()
      reap()
      const report = settle(before)
      fs.writeFileSync(path.join(root, `left-${path.basename(app, '.app')}.txt`), report.join('\n') + '\n')
      for (const line of report) step(`guard: ${line}`)
    }
  }
  return { root, home, dataDir, browserHome, exe, info, sb, origin, run }
}
