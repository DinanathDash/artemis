// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

// chromium.mjs calls fill() in this worker; it returns what it made, for expect.json
self.fill = async (origin, label, work, tree) => {
  const at = (p) => `${origin}/${label}/${p}`
  const [bar, other] = (await chrome.bookmarks.getTree())[0].children
  const mark = (parentId, title, url) => chrome.bookmarks.create({ parentId, title, url })
  const made = { bookmarks: {}, tabs: [], pinned: [], groups: [], history: [] }
  if (work) {
    await mark(bar.id, 'Work Link', at('work-bar'))
    made.bookmarks = { [bar.title]: [{ title: 'Work Link', url: at('work-bar') }] }
  } else {
    await mark(bar.id, 'Bar Link', at('bar'))
    const reading = await mark(bar.id, 'Reading')
    await mark(reading.id, 'Essay', at('essay'))
    const deep = await mark(reading.id, 'Deep')
    await mark(deep.id, 'Paper', at('paper'))
    await mark(other.id, 'Other Link', at('other'))
    await mark(other.id, 'Empty')
    made.bookmarks = {
      [bar.title]: [
        { title: 'Bar Link', url: at('bar') },
        { folder: 'Reading', children: [{ title: 'Essay', url: at('essay') }, { folder: 'Deep', children: [{ title: 'Paper', url: at('paper') }] }] },
      ],
      [other.title]: [{ title: 'Other Link', url: at('other') }, { folder: 'Empty', children: [] }],
    }
  }
  const open = async (p, extra = {}) => {
    const tab = await chrome.tabs.create({ url: at(p), ...extra })
    for (let i = 0; i < 50 && (await chrome.tabs.get(tab.id)).status !== 'complete'; i++) await new Promise((r) => setTimeout(r, 100))
    return tab
  }
  if (work) {
    await open('tab/work')
    made.tabs.push(at('tab/work'))
  } else {
    const pin = await open('tab/pinned', { pinned: true })
    if (!(await chrome.tabs.get(pin.id)).pinned) await chrome.tabs.update(pin.id, { pinned: true })
    made.pinned.push(at('tab/pinned'))
    const plain = await open('tab/plain')
    made.tabs.push(at('tab/plain'))
    const g1 = await open('tab/g1'), g2 = await open('tab/g2'), g3 = await open('tab/g3')
    // Opera's tab islands regroup tabs as they open: a group it took away is left to the check below
    const group = async (tabs, props) => chrome.tabGroups.update(await chrome.tabs.group({ tabIds: tabs.map((t) => t.id) }), props).catch(() => {})
    await group([g1, g2], { title: 'Research', color: 'blue' })
    // Chrome keeps the active tab's group open
    await chrome.tabs.update(plain.id, { active: true })
    await group([g3], { title: 'Later', color: 'red', collapsed: true })
    made.groups.push({ title: 'Research', color: 'blue', tabs: [at('tab/g1'), at('tab/g2')] }, { title: 'Later', color: 'red', collapsed: true, tabs: [at('tab/g3')] })
    made.tabs.push(at('tab/g1'), at('tab/g2'), at('tab/g3'))
    if (tree) {
      // the rest of the tree is opened over CDP: Brave nests a tab under the one active when it opens
      await open('tab/tree-parent')
      made.tree = [at('tab/tree-parent'), at('tab/tree-child'), at('tab/tree-grandchild')]
      made.tabs.push(...made.tree)
    }
    await chrome.history.addUrl({ url: at('history/old') })
    await chrome.history.addUrl({ url: at('history/twice') })
    await chrome.history.addUrl({ url: at('history/twice') })
    made.history.push(at('history/old'), at('history/twice'))
  }
  for (const tab of await chrome.tabs.query({ url: ['about:blank', 'chrome://newtab/', 'chrome://new-tab-page/'] })) await chrome.tabs.remove(tab.id)
  // only what the browser kept is expected
  const live = await chrome.tabGroups.query({})
  made.dissolved = made.groups.filter((g) => !live.some((l) => l.title === g.title)).map((g) => g.title)
  made.groups = made.groups.filter((g) => !made.dissolved.includes(g.title))
  for (const group of live) {
    const entry = made.groups.find((g) => g.title === group.title)
    if (entry) entry.collapsed = group.collapsed
  }
  const pinnedNow = (await chrome.tabs.query({ pinned: true })).map((t) => t.url)
  made.unpinned = made.pinned.filter((u) => !pinnedNow.includes(u))
  made.pinned = made.pinned.filter((u) => pinnedNow.includes(u))
  made.tabs.push(...made.unpinned)
  return made
}
