// Experiment only (branch exp/ios-nav-stall), not for main.
// Repeats the start sequence of the visual service (blob page, native tap, navigation back), then the navigation of
// mobile.web.spec.ts, and records when a navigation does not commit. Each check is timed against the wall clock:
// during a freeze a WebDriver command itself can block.
import { browser, $ } from '@wdio/globals'
import { spawn } from 'node:child_process'
import { appendFileSync, mkdirSync } from 'node:fs'
import { join } from 'node:path'

const rounds = Number(process.env.NAV_ROUNDS ?? '30')
const job = process.env.DIAG_JOB ?? 'local'
const skipLogCapture = process.env.SKIP_LOG_CAPTURE ?? 'false'
const session = process.env.DIAG_SESSION ?? '1'
const warmupMs = Number(process.env.WARMUP_MS ?? '0')
let specStart = 0
const logDir = join(process.cwd(), 'logs')
const health = 'http://127.0.0.1:8100/health'
const target = 'http://guinea-pig.webdriver.io/image-compare.html'
// The tap of getMobileViewPortPosition in CI: the center of the iPhone 17 Pro screen (402 x 874)
const tapPoint = { x: 201, y: 437 }
const now = () => new Date().toISOString()
const write = (record: Record<string, unknown>) => appendFileSync(join(logDir, 'diag-nav.jsonl'), `${JSON.stringify(record)}\n`)

async function loadBlobPage() {
    await browser.execute(() => {
        const html = '<html><head><title>Base64 Page</title><meta name="viewport" content="width=device-width, initial-scale=1"></head><body><h1>Hello from Base64!</h1></body></html>'
        window.location.href = URL.createObjectURL(new Blob([html], { type: 'text/html' }))
    })
}

async function currentUrl() {
    return browser.execute(() => document.URL).catch((error: unknown) => `error: ${String(error)}`)
}

const sleep = (ms: number) => new Promise<'timeout'>((resolve) => setTimeout(() => resolve('timeout'), ms))

// Waits until the committed page matches: first 15 s wall clock (the waitforTimeout of the spec), then up to 90 s.
// A check that is still running at the limit counts as not committed.
async function waitForCommit(step: string, base: Record<string, unknown>, isCommitted: () => Promise<boolean>) {
    const start = Date.now()
    let slowestCheckMs = 0
    const poll = async (limitMs: number) => {
        while (Date.now() - start < limitMs) {
            const checkStart = Date.now()
            const result = await Promise.race([isCommitted(), sleep(limitMs - (Date.now() - start))])
            slowestCheckMs = Math.max(slowestCheckMs, Date.now() - checkStart)
            if (result === true) {
                return true
            }
            await browser.pause(500)
        }
        return false
    }
    if (await poll(5000)) {
        return { committedAfterMs: Date.now() - start, slowestCheckMs }
    }
    // Not committed after 5 s: record the processes and their stacks now, while the page is still held
    const probe = `probe-${job}-s${base.session}-r${base.round}-${step}`
    write({ ...base, step, event: 'probe', probe, at: new Date().toISOString() })
    spawn('bash', [join(process.cwd(), '.github/scripts/exp-ios-capture.sh'), probe], { detached: true, stdio: 'ignore' }).unref()
    if (await poll(15000)) {
        return { committedAfterMs: Date.now() - start, slowestCheckMs, probe }
    }
    const name = `stall-${job}-s${base.session}-r${base.round}-${step}`
    const stall: Record<string, unknown> = { ...base, step, event: 'stall', at: new Date().toISOString() }
    await Promise.race([browser.saveScreenshot(join(logDir, `${name}-a.png`)), sleep(20000)]).catch((error: unknown) => { stall.screenshotError = String(error) })
    const recovered = await poll(90000)
    stall.recovered = recovered
    stall.recoveredAfterMs = recovered ? Date.now() - start : null
    stall.endAt = new Date().toISOString()
    stall.urlSeenAtEnd = await Promise.race([currentUrl(), sleep(20000)])
    await Promise.race([browser.saveScreenshot(join(logDir, `${name}-b.png`)), sleep(20000)]).catch(() => undefined)
    write(stall)
    return { committedAfterMs: recovered ? Date.now() - start : null, stall: true, recovered, slowestCheckMs }
}

describe('diag: iOS navigation stall at the start of a Safari session', () => {
    before(async () => {
        mkdirSync(logDir, { recursive: true })
        // The service has already done its start sequence (blob page, tap, back) in its own before hook
        specStart = Date.now()
        if (warmupMs > 0) {
            await browser.pause(warmupMs)
        }
        write({ job, session, warmupMs, event: 'session', specStartAt: new Date(specStart).toISOString() })
    })

    for (let round = 1; round <= rounds; round++) {
        it(`round ${round}`, async () => {
            const base = { job, session, warmupMs, skipLogCapture, round }
            const record: Record<string, unknown> = { ...base, startAt: now(), msSinceSpecStart: Date.now() - specStart }
            await browser.url(health)
            await loadBlobPage()
            await browser.pause(300)
            await browser.executeScript('mobile: tap', [tapPoint])
            await browser.pause(100)
            // The service navigates back to the url before the blob page
            let start = Date.now()
            record.backAt = now()
            await browser.url(health)
            record.backUrlMs = Date.now() - start
            record.back = await waitForCommit('back', base, async () => (await currentUrl()) === health)
            // The navigation of mobile.web.spec.ts
            start = Date.now()
            record.targetAt = now()
            await browser.url(target)
            record.targetUrlMs = Date.now() - start
            record.target = await waitForCommit('target', base, () => $('.hero__title-logo').isExisting())
            record.endAt = now()
            write(record)
        })
    }
})
