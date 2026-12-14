// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

// node compare.mjs: real/expect.json against real/report-<browser>.json, one row per kind and profile
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'

const root = path.join(os.homedir(), '.cache/artemis/importflow/real')
const expect = JSON.parse(fs.readFileSync(path.join(root, 'expect.json'), 'utf8'))
const name = process.argv[2] ?? expect.browser.replace(/^Google /, '')
const report = JSON.parse(fs.readFileSync(path.join(root, `report-${name}.json`), 'utf8'))
const rows = []
const row = (kind, ok, detail) => rows.push(`| ${kind} | ${ok ? 'lands 1:1' : 'GAP'} | ${detail} |`)
const walk = (tree, f) => tree.forEach((e) => (e.folder !== undefined ? (f(e), walk(e.children, f)) : f(e)))
// a stray % (a keyword bookmark's %s) is stored escaped, as every URL parser writes it
const escaped = (url) => url.replace(/%(?![0-9A-Fa-f]{2})/g, '%25')
const plain = (tree) => tree.map((e) => (e.folder !== undefined ? { folder: e.folder, children: plain(e.children) } : { title: e.title, url: escaped(e.url) }))

for (const p of expect.profiles) {
  const main = p.default || p.dir === 'Default'
  const dest = report.profiles.find((r) => r.name === p.name) ?? (main ? report.profiles.find((r) => r.default) : undefined)
  const tag = `${p.name} (${p.dir})`
  if (!dest) { row(`profile ${tag}`, false, 'no profile here'); continue }
  row(`profile ${tag}`, dest.name === p.name || (main && dest.default), `→ "${dest.name}"${dest.default ? ' (default)' : ''}`)
  const pinned = dest.spaces.flatMap((s) => s.pinned), today = dest.spaces.flatMap((s) => s.today)
  const urls = (tree) => { const u = []; walk(tree, (e) => e.url && u.push(e.url)); return u }

  const marks = pinned.find((e) => e.folder?.startsWith(`Imported bookmarks from`))
  const got = Object.fromEntries((marks?.children ?? []).filter((e) => e.folder !== undefined).map((e) => [e.folder, plain(e.children)]))
  for (const [rootName, raw] of Object.entries(p.bookmarks)) {
    const want = plain(raw)
    const have = got[rootName] ?? got[Object.keys(got).find((k) => k.toLowerCase() === rootName.toLowerCase())]
    // a browser's own starter bookmarks (Vivaldi's Speed Dials) follow ours and land too
    const own = (have?.length ?? 0) - want.length
    row(`bookmarks ${rootName}`, JSON.stringify(have?.slice(0, want.length)) === JSON.stringify(want),
      have ? JSON.stringify(have.slice(0, want.length)).slice(0, 160) + (own > 0 ? `, then ${own} of the browser's own` : '') : `missing; roots ${Object.keys(got)}`)
  }

  const open = urls(today).concat(urls(pinned)), fav = dest.essentials.map((e) => e.url)
  row('open tabs', p.tabs.every((u) => open.includes(u)), `${p.tabs.filter((u) => !open.includes(u)).length} of ${p.tabs.length} missing`)
  if (p.pinned.length) row('pinned tabs', p.pinned.every((u) => urls(pinned).includes(u) || fav.includes(u)),
    p.pinned.map((u) => (fav.includes(u) ? 'favourite' : urls(pinned).includes(u) ? 'pinned' : urls(today).includes(u) ? 'today (unpinned)' : 'missing')).join(', '))
  if (p.essentials) row('essentials', p.essentials.every((u) => fav.includes(u)), `${fav.length} favourites`)
  for (const s of p.spaces ?? []) {
    const space = dest.spaces.find((d) => d.name === s.name)
    const has = space ? urls(space.today.concat(space.pinned)) : []
    row(`space ${s.name}`, !!space && s.tabs.every((u) => has.includes(u)), space ? `${has.length} tabs` : `missing; spaces ${dest.spaces.map((d) => d.name)}`)
  }
  for (const g of p.dissolved ?? []) rows.push(`| tab group ${g} | cannot: ${expect.browser} dissolved it before saving | |`)
  for (const u of p.unpinned ?? []) rows.push(`| pinned tab | cannot: ${expect.browser} kept it unpinned | ${u} |`)
  for (const g of p.groups ?? []) {
    let folder
    walk(today.concat(pinned), (e) => { if (e.folder === g.title) folder = e })
    row(`tab group ${g.title}`, !!folder && JSON.stringify(urls(folder.children)) === JSON.stringify(g.tabs) && folder.expanded === !g.collapsed,
      folder ? `folder, expanded ${folder.expanded}, ${urls(folder.children).length} tabs; colour ${g.color} dropped` : 'no folder')
  }
  if (p.tree) {
    let top
    walk(today.concat(pinned), (e) => { if (e.folder !== undefined && e.children[0]?.url === p.tree[0]) top ??= e })
    const inner = top?.children[1]
    row('tree tabs', !!top && JSON.stringify(urls(top.children)) === JSON.stringify(p.tree) && inner?.folder !== undefined && inner.children[0]?.url === p.tree[1],
      top ? `folder "${top.folder}" > ${inner?.folder !== undefined ? `folder "${inner.folder}"` : 'flat'}` : 'no tree folder')
  }

  for (const c of p.containers ?? []) {
    const box = report.profiles.find((r) => r.name === c.name)
    const tabs = box ? urls(box.spaces.flatMap((s) => s.today.concat(s.pinned))) : []
    const sid = box?.cookies.find((k) => k.name === 'sid')
    row(`container ${c.name}`, !!box && c.tabs.every((u) => tabs.includes(u)) && sid?.value === `${p.label}-sid`,
      box ? `profile "${box.name}", ${tabs.length} tabs, sid ${sid?.value}` : 'no profile')
  }
  const seen = new Map(dest.history.map((h) => [h.url, h]))
  const visited = [...p.tabs, ...p.pinned, ...p.history]
  row('history', visited.every((u) => seen.has(u)) && (!p.history.length || seen.get(p.history.at(-1))?.visits === 2),
    `${visited.filter((u) => !seen.has(u)).length} of ${visited.length} missing; twice → ${seen.get(p.history.at(-1))?.visits}`)

  const jar = dest.cookies.filter((c) => c.domain.replace(/^\./, '') === '127.0.0.1')
  const sid = jar.find((c) => c.name === 'sid'), session = jar.find((c) => c.name === 'session')
  row('cookies (sign-in)', sid?.value === `${p.label}-sid` && !sid.session && sid.httpOnly, sid ? `sid ${sid.value} expires ${sid.expires} httpOnly ${sid.httpOnly}` : 'sid missing')
  row('cookies (session)', session?.value === `${p.label}-session` && session.session, session ? `session-only ${session.session}` : 'missing')

  for (const l of p.logins) {
    const have = dest.logins.find((x) => x.username === l.username)
    row('password', have?.password === l.password && l.url.startsWith(have.origin), have ? `${have.origin} note "${have.notes}"` : 'missing')
    if (have && l.note !== undefined) row('password note', have.notes === l.note, `"${have.notes}"`)
  }
  for (const [kind, result, detail] of p.notes ?? []) rows.push(`| ${kind} | ${result} | ${detail} |`)
  if (p.failed && Object.keys(p.failed).length) rows.push(`| (fill failed) | — | ${Object.keys(p.failed).join(', ')} |`)
  for (const s of p.searchEngines ?? []) {
    const have = (report.searches ?? []).find((x) => x.keyword === s.keyword)
    row(`site search ${s.keyword}`, have?.template === s.url.replace('{searchTerms}', '{q}'), have ? `custom engine "${have.name}", type ${have.keyword} then ⇥` : 'missing')
  }
  for (const a of p.addresses ?? []) {
    const have = (dest.addresses ?? []).find((x) => x.email === a.EMAIL_ADDRESS)
    const want = { name: a.NAME_FULL, organization: a.COMPANY_NAME, street: a.ADDRESS_HOME_STREET_ADDRESS, city: a.ADDRESS_HOME_CITY,
      region: a.ADDRESS_HOME_STATE, postalCode: a.ADDRESS_HOME_ZIP, country: a.ADDRESS_HOME_COUNTRY, phone: a.PHONE_HOME_WHOLE_NUMBER }
    const off = have ? Object.keys(want).filter((k) => want[k] !== undefined && have[k] !== want[k]) : []
    row('address', have && !off.length, have ? (off.length ? `differs: ${off.map((k) => `${k} ${JSON.stringify(have[k])}`).join(', ')}` : 'AutoFill address') : 'missing')
  }
  for (const c of p.cards ?? []) {
    const have = (dest.cards ?? []).find((x) => x.number === c.cardNumber)
    const same = have && have.holder === c.name && have.nickname === c.nickname && have.expiry === `${Number(c.expirationMonth)}/${c.expirationYear}`
    row('card', !!same, have ? `AutoFill card ${have.nickname}, ${have.holder}, ${have.expiry}` : 'missing')
  }
  if (p.permissions) {
    const have = dest.permissions ?? {}
    for (const kind of p.permissions.kinds) {
      const allowed = have[p.permissions.allow]?.[kind], refused = have[p.permissions.block]?.[kind]
      rows.push(`| permission ${kind}, allowed | ${allowed === undefined ? 'lands as "ask again" (by design)' : `GAP: stored ${allowed}`} | |`)
      row(`permission ${kind}, refused`, refused === 'deny', `${refused ?? 'nothing stored'}`)
    }
  }
  for (const site of p.unblocked ?? []) {
    const choice = report.blocking?.[site]
    row(`Shields down on ${site}`, choice?.ads === false && choice?.trackers === false, `blocking choice ${JSON.stringify(choice ?? null)}`)
  }
  for (const site of p.wideUnblocked ?? []) {
    rows.push(`| Shields down on [*.]${site} | ${report.blocking?.[site] ? 'GAP: applied' : 'cannot: wider than one site, left behind'} | |`)
  }
  const links = pinned.find((e) => e.folder?.startsWith('Extensions from'))?.children?.map((x) => x.title) ?? []
  if (p.extensions?.length) row('extensions', p.extensions.every((name) => links.includes(name)), `store links: ${links.join(', ')}`)
  // an unpacked extension has no store page to link to
  for (const name of p.unpacked ?? []) rows.push(`| extension ${name} (unpacked) | ${links.includes(name) ? 'GAP: linked' : 'cannot, no store page'} | |`)
}
console.log(`report lines: ${report.lines.join(' · ')}\n\n| kind | result | detail |\n|---|---|---|\n${rows.join('\n')}`)
