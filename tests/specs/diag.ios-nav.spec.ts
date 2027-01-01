// Experiment only (branch exp/ios-nav-stall), not for main.
// Repeats the start sequence of the visual service (blob page, native tap, navigation back) with and without the
// native tap, then the navigation of mobile.web.spec.ts, and records when a navigation does not commit.
import { browser, $ } from '@wdio/globals'
import { appendFileSync, mkdirSync } from 'node:fs'
import { join } from 'node:path'

const rounds = Number(process.env.NAV_ROUNDS ?? '30')
const job = process.env.DIAG_JOB ?? 'local'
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

// Waits until the committed page matches, first 15 s (the waitforTimeout of the spec), then up to 90 s in total
async function waitForCommit(step: string, base: Record<string, unknown>, isCommitted: () => Promise<boolean>) {
    const start = Date.now()
    const poll = async (limitMs: number) => {
        while (Date.now() - start < limitMs) {
            if (await isCommitted()) {
                return true
            }
            await browser.pause(500)
        }
        return false
    }
    if (await poll(15000)) {
        return { committedAfterMs: Date.now() - start }
    }
    const name = `stall-${job}-r${base.round}-${base.variant}-${step}`
    const stall: Record<string, unknown> = { ...base, step, event: 'stall', at: now(), urlSeen: await currentUrl() }
    await browser.saveScreenshot(join(logDir, `${name}-a.png`)).catch((error: unknown) => { stall.screenshotError = String(error) })
    stall.contexts = await browser.executeScript('mobile: getContexts', []).catch((error: unknown) => String(error))
    const recovered = await poll(90000)
    stall.recovered = recovered
    stall.recoveredAfterMs = recovered ? Date.now() - start : null
    stall.endAt = now()
    stall.urlSeenAtEnd = await currentUrl()
    await browser.saveScreenshot(join(logDir, `${name}-b.png`)).catch(() => undefined)
    write(stall)
    return { committedAfterMs: null, stall: true, recovered }
}

describe('diag: iOS navigation stall after the service start sequence', () => {
    before(() => mkdirSync(logDir, { recursive: true }))

    for (let round = 1; round <= rounds; round++) {
        // Alternate the order, so that an order effect does not look like an effect of the tap
        const variants = round % 2 === 1 ? ['tap', 'notap'] : ['notap', 'tap']
        for (const variant of variants) {
            it(`round ${round} ${variant}`, async () => {
                const base = { job, round, variant }
                const record: Record<string, unknown> = { ...base, startAt: now() }
                await browser.url(health)
                await loadBlobPage()
                await browser.pause(300)
                if (variant === 'tap') {
                    record.tapAt = now()
                    await browser.executeScript('mobile: tap', [tapPoint])
                    await browser.pause(100)
                }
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
    }
})
