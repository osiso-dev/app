#!/usr/bin/env node
// 无头预览 —— 渲染 + 交互 + 截图 + 断言,全程不需要屏幕权限。
//
//   node scripts/preview.mjs              走一遍完整流程并截图
//   node scripts/preview.mjs --out /tmp/x.png
//
// 为什么能行:前端就是静态 HTML/CSS/JS。没有 Tauri 运行时时,dist/mock.js
// 会装一份假的 window.__TAURI__ —— 同一份界面代码照常跑。
// 于是可以在无头 Chromium 里点按钮、看状态、截图、**断言**。
//
// 这就是选 Tauri 的一个实际好处:**界面是网页,AI 用浏览器就能看到、
// 能交互、能断言**,不用开窗口、不用截屏、不用 GUI 自动化框架。

import { createServer } from 'node:http'
import { readFile } from 'node:fs/promises'
import { join, dirname, extname } from 'node:path'
import { fileURLToPath } from 'node:url'
import { execSync } from 'node:child_process'
import { createRequire } from 'node:module'

const ROOT = join(dirname(fileURLToPath(import.meta.url)), '..')
const DIST = join(ROOT, 'dist')

const args = process.argv.slice(2)
const outIndex = args.indexOf('--out')
const OUT = outIndex >= 0 ? args[outIndex + 1] : null

// Playwright 装在全局
const require = createRequire(import.meta.url)
const globalRoot = execSync('npm root -g').toString().trim()
const { chromium } = require(join(globalRoot, 'playwright'))

const MIME = {
  '.html': 'text/html; charset=utf-8',
  '.css': 'text/css; charset=utf-8',
  '.js': 'text/javascript; charset=utf-8',
  '.svg': 'image/svg+xml',
  '.png': 'image/png',
}

const server = createServer(async (req, res) => {
  const path = req.url.split('?')[0]
  const file = join(DIST, path === '/' ? 'index.html' : path)
  try {
    const body = await readFile(file)
    res.writeHead(200, { 'content-type': MIME[extname(file)] ?? 'application/octet-stream' })
    res.end(body)
  } catch {
    res.writeHead(404).end('not found')
  }
})

await new Promise((r) => server.listen(0, '127.0.0.1', r))
const port = server.address().port
const base = `http://127.0.0.1:${port}/`

const browser = await chromium.launch()
const page = await browser.newPage({ viewport: { width: 1120, height: 720 }, deviceScaleFactor: 2 })

const shots = []
const shot = async (name) => {
  const file = OUT || join(ROOT, 'pack', `preview-${name}.png`)
  await page.screenshot({ path: file })
  shots.push(file)
  console.log(`  ${file}`)
}

// 断言 —— 失败就记下来,别让截图脚本假装成功。
const failures = []
function check(name, cond, extra = '') {
  if (cond) {
    console.log(`  ✓ ${name}`)
  } else {
    failures.push(`${name}${extra ? ' — ' + extra : ''}`)
    console.log(`  ✗ ${name}${extra ? ' — ' + extra : ''}`)
  }
}

console.log(`==> 预览 ${base}`)
await page.goto(base, { waitUntil: 'networkidle' })

// ---- 首页 ----
await page.waitForSelector('.entry', { timeout: 8000 })
const entries = await page.$$eval('.entry .t', (els) => els.map((e) => e.textContent))
check('首页三个入口', entries.length === 3, entries.join(' / '))
await shot('1-home')

// ---- 镜像库 ----
await page.click('.entry')                     // 第一张卡 = 从镜像库选择
await page.waitForSelector('#lib-search', { timeout: 8000 })
await page.waitForSelector('.lib-group', { timeout: 8000 })
const groups = await page.$$eval('.group-title', (els) => els.map((e) => e.textContent))
check('镜像库列出发行版', groups.length >= 2, groups.join(' / '))
const rowsBefore = await page.$$eval('.lib-group .row', (els) => els.length)
check('列表里有镜像', rowsBefore >= 3, `${rowsBefore} 行`)
await shot('2-library')

// ---- 搜索 ----
await page.fill('#lib-search', 'debian')
await page.waitForTimeout(400)
const rowsAfter = await page.$$eval('.lib-group .row', (els) => els.length)
check('搜索能收窄结果', rowsAfter < rowsBefore, `${rowsBefore} → ${rowsAfter}`)
const searchHits = await page.$$eval('.lib-group .row .t', (els) => els.map((e) => e.textContent))
check('搜到的都是 debian', searchHits.length > 0 && searchHits.every((s) => /debian/i.test(s)), searchHits.join(' / '))
await shot('3-search')

// ---- 详情 ----
await page.click('.lib-group .row')
await page.waitForSelector('.lib-detail .kv', { timeout: 8000 })
const kvs = await page.$$eval('.lib-detail .kv .k', (els) => els.map((e) => e.textContent))
check('详情有版本/架构/体积/SHA-256', kvs.length >= 6, kvs.join(' / '))
const sources = await page.$$eval('.source-item', (els) => els.length)
check('详情列出各个源', sources >= 2, `${sources} 个`)
const sha = await page.$$eval('.lib-detail .kv .v', (els) => els[els.length - 1].textContent.trim())
check('SHA-256 是 64 位十六进制', /^[0-9a-f]{64}$/.test(sha), sha)
await shot('4-detail')

// ---- 选镜像 → 选设备 ----
await page.click('.lib-detail .btn.primary')
await page.waitForSelector('.rows .row', { timeout: 8000 })
const deviceNames = await page.$$eval('.rows .row .t', (els) => els.map((e) => e.textContent))
check('选完镜像进到选设备', deviceNames.length >= 2, deviceNames.join(' / '))
await page.click('.rows .row')
await shot('5-device')

// ---- 下一步 → 检查 ----
await page.click('.foot .btn.primary')
await page.waitForSelector('.banner', { timeout: 8000 })
const fitText = await page.$eval('.banner .t', (el) => el.textContent.trim())
check('检查页给出容量判断', fitText.length > 0, fitText)
const fitOk = await page.$('.banner.ok') !== null
check('小镜像装得下 64 GB 的盘', fitOk, fitText)
await shot('6-check')

// ---- 下载 ----
const dlBtn = await page.$('.panel .btn.primary')
if (dlBtn) {
  await dlBtn.click()
  await page.waitForTimeout(900)
  const bar = await page.$eval('.bar > i', (el) => el.style.width).catch(() => '')
  check('下载有进度', /%/.test(bar), bar)
  await shot('7-downloading')
  for (let i = 0; i < 40; i++) {
    await page.waitForTimeout(400)
    const cached = await page.$$eval('.badge.ok', (els) => els.length)
    if (cached) break
  }
}

// ---- 刻录 ----
const next = await page.$('.foot .btn.primary')
const disabled = await next.evaluate((el) => el.disabled).catch(() => true)
check('下完可以进刻录', !disabled)
if (!disabled) {
  await next.click()
  await page.waitForSelector('.big-pct', { timeout: 8000 })
  await page.waitForTimeout(600)
  const pct = await page.$eval('.big-pct', (el) => el.textContent.trim())
  check('刻录有进度', /%/.test(pct), pct)
  await shot('8-flashing')
}

console.log(`\n  截图 ${shots.length} 张`)
await browser.close()
server.close()

if (failures.length) {
  console.error(`\n失败 ${failures.length} 项:`)
  failures.forEach((f) => console.error('  ✗ ' + f))
  process.exit(1)
}
console.log('==> 全部通过')
