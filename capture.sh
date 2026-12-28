#!/usr/bin/env bash
set -euo pipefail

: "${CAPTURE_URL:?Set CAPTURE_URL to the exact preview URL.}"
: "${CAPTURE_DIR:?Set CAPTURE_DIR to the evidence output directory.}"
/usr/bin/time -p mkdir -p "$CAPTURE_DIR"
/usr/bin/time -p node --input-type=module <<'NODE'
import { createRequire } from 'node:module'
import { join, resolve } from 'node:path'
import { pathToFileURL } from 'node:url'

const url = process.env.CAPTURE_URL
const output = resolve(process.env.CAPTURE_DIR)
let parsed
try {
  parsed = new URL(url)
  if (!['http:', 'https:'].includes(parsed.protocol)) throw new Error('URL must use HTTP or HTTPS.')
} catch (error) {
  console.error(`Invalid CAPTURE_URL: ${error.message}`)
  process.exit(1)
}
const runtime = process.env.RUNTIME_DIR
if (!runtime) {
  console.error('RUNTIME_DIR is required for the configured browser runtime.')
  process.exit(1)
}
const playwrightDir = join(process.env.HOME, '.local/share/omgithub-playwright')
const require = createRequire(join(playwrightDir, 'package.json'))
let chromium, browserConfig
try {
  chromium = require('playwright').chromium
  const { readFile } = await import('node:fs/promises')
  browserConfig = JSON.parse(await readFile(join(playwrightDir, process.platform === 'darwin' ? 'metal.json' : 'linux.json'), 'utf8'))
  if (process.platform === 'linux') process.env.DISPLAY ||= ':' + (await readFile(join(playwrightDir, 'display'), 'utf8')).trim()
} catch (error) {
  console.error(error)
  process.exit(75)
}
const { startForCapture } = await import(pathToFileURL(join(runtime, 'scripts/capture-start.mjs')))
const transient = error => Object.assign(error instanceof Error ? error : new Error(String(error)), { exitCode: 75 })
let browser
let exitCode = 0
try {
  browser = await chromium.launch({ ...browserConfig.browser.launchOptions, timeout: 30000 }).catch(transient)
  for (const [name, width, height] of [['desktop', 1280, 800], ['mobile', 390, 844]]) {
    const page = await browser.newPage({ viewport: { width, height }, deviceScaleFactor: 1 }).catch(transient)
    page.setDefaultTimeout(30000)
    const renderErrors = []
    page.on('pageerror', error => renderErrors.push(error.message))
    page.on('response', response => {
      try {
        if (response.status() >= 400 && new URL(response.url()).origin === parsed.origin) {
          renderErrors.push(`HTTP ${response.status()} for ${response.url()}`)
        }
      } catch {}
    })
    let response
    try { response = await page.goto(url, { waitUntil: 'load', timeout: 45000 }) }
    catch (error) { throw transient(error) }
    if (!response?.ok()) {
      const status = response?.status()
      throw Object.assign(new Error(`Preview navigation returned HTTP ${status ?? 'no response'}.`), {
        exitCode: !status || [408, 429, 500, 502, 503, 504].includes(status) ? 75 : 1
      })
    }
    await page.locator('body').waitFor({ state: 'visible' })
    await page.waitForFunction(() => document.readyState === 'complete' && document.fonts.status === 'loaded')
    await page.waitForFunction(() => {
      const body = document.body
      if (!body) return false
      const text = (body.innerText || '').trim()
      const visibleCanvas = [...body.querySelectorAll('canvas')].some(canvas => {
        const rect = canvas.getBoundingClientRect()
        return rect.width > 0 && rect.height > 0
      })
      const visibleElement = [...body.querySelectorAll('main, [role="main"], #app, #root, section')].some(el => {
        const rect = el.getBoundingClientRect()
        return rect.width > 0 && rect.height > 0
      })
      return text.length > 0 || visibleCanvas || visibleElement
    }, { timeout: 15000 }).catch(error => { throw Object.assign(new Error(`No rendered app content at ${name} viewport: ${error.message}`), { exitCode: 1 }) })
    const started = await startForCapture(page, {
      enabled: process.env.CAPTURE_AUTO_START !== 'false',
      selector: process.env.CAPTURE_START_SELECTOR || ''
    })
    console.log(`Capture ${name}: auto-start ${started.clicked ? 'clicked' : started.reason}`)
    await page.waitForTimeout(1000)
    try { await page.screenshot({ path: join(output, `final-${name}.png`), timeout: 30000 }) }
    catch (error) { throw transient(error) }
    if (renderErrors.length) throw Object.assign(new Error(`Rendering defects at ${name} viewport: ${renderErrors.join('; ')}`), { exitCode: 1 })
    await page.close()
  }
} catch (error) {
  console.error(error)
  exitCode = error.exitCode || 1
} finally {
  if (browser) {
    try { await browser.close() }
    catch (error) { console.error(error); if (!exitCode) exitCode = 75 }
  }
}
process.exitCode = exitCode
NODE
