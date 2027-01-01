// Experiment only (fork branch exp/ios-nav-stall), not for main.
// Measures the navigation from the WebDriverAgent page to the guinea-pig page, as the beforeEach of
// mobile.web.spec.ts does, and records whether and when the page becomes the active page.
import { browser, $ } from '@wdio/globals'
import { appendFileSync, mkdirSync } from 'node:fs'
import { join } from 'node:path'

const rounds = Number(process.env.NAV_ROUNDS ?? '15')
const job = process.env.DIAG_JOB ?? 'local'
const logDir = join(process.cwd(), 'logs')
const targets: Record<string, string> = {
    http: 'http://guinea-pig.webdriver.io/image-compare.html',
    https: 'https://guinea-pig.webdriver.io/image-compare.html',
}

describe('diag: iOS navigation stall', () => {
    before(() => mkdirSync(logDir, { recursive: true }))

    for (let round = 1; round <= rounds; round++) {
        // Alternate the order, so that an order effect does not look like a difference between the modes
        const modes = round % 2 === 1 ? ['http', 'https'] : ['https', 'http']
        for (const mode of modes) {
            it(`round ${round} ${mode}`, async () => {
                await browser.url('http://127.0.0.1:8100/health')
                const start = Date.now()
                await browser.url(targets[mode])
                const navMs = Date.now() - start
                const inTime = await $('.hero__title-logo').waitForExist({ timeout: 15000 }).then(() => true, () => false)
                const record: Record<string, unknown> = { job, round, mode, navMs, inTime, foundAfterMs: inTime ? Date.now() - start : null }
                if (!inTime) {
                    const name = `stall-${job}-r${round}-${mode}`
                    // The screenshot comes from WebDriverAgent: it shows the real screen, not the Web Inspector target
                    await browser.saveScreenshot(join(logDir, `${name}.png`)).catch((error: unknown) => { record.screenshotError = String(error) })
                    record.urlSeen = await browser.getUrl().catch((error: unknown) => String(error))
                    record.contexts = await browser.getContexts().catch((error: unknown) => String(error))
                    const late = await $('.hero__title-logo').waitForExist({ timeout: 45000 }).then(() => true, () => false)
                    record.lateFound = late
                    record.lateAfterMs = late ? Date.now() - start : null
                }
                appendFileSync(join(logDir, 'diag-nav.jsonl'), `${JSON.stringify(record)}\n`)
            })
        }
    }
})
