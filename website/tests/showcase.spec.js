import { test, expect } from '@playwright/test'
import { mkdir } from 'node:fs/promises'

test('showcase works at desktop and phone sizes', async ({ page }, testInfo) => {
  const errors = []
  page.on('pageerror', (error) => errors.push(error.message))
  page.on('response', (response) => {
    if (response.url().startsWith('http://127.0.0.1:4173') && response.status() >= 400) {
      errors.push(`${response.status()} ${response.url()}`)
    }
  })
  await page.route('https://api.github.com/repos/Alchemist-Aloha/PhotoSim/releases/latest', (route) => route.fulfill({ json: { tag_name: 'v9.8.7' } }))
  await page.route('https://www.youtube-nocookie.com/embed/Pr5gyFOHdGA**', (route) => route.fulfill({ status: 200, contentType: 'text/html', body: '<!doctype html><title>YouTube Embed</title>' }))
  await page.goto('/')
  await expect(page.getByRole('heading', { level: 1 })).toContainText('Before you go')
  for (const [name, image] of [
    ['Preview the view', '3D Yosemite'],
    ['Check the calendar', 'June 2026'],
    ['Pick your spot', 'Yosemite map'],
  ]) {
    const button = page.getByRole('button', { name: new RegExp(name) })
    await button.click()
    await expect(button).toHaveAttribute('aria-pressed', 'true')
    await expect(page.getByRole('img', { name: new RegExp(image) })).toBeVisible()
  }
  const playVideo = page.getByRole('button', { name: /Play PhotoSim 30-second launch video/ })
  await expect(playVideo).toBeVisible()
  await page.getByRole('link', { name: 'Get PhotoSim', exact: false }).click()
  await expect(page).toHaveURL(/#download$/)
  await expect(page.getByRole('link', { name: 'Download AppImage' })).toHaveAttribute('href', /\/v9\.8\.7\/PhotoSim-9\.8\.7-x86_64\.AppImage$/)
  await expect(page.getByRole('link', { name: 'Download APK' })).toHaveAttribute('href', /arm64-v8a\.apk$/)
  await expect(page.getByRole('link', { name: /View full-size Android/ })).toHaveCount(3)
  await page.evaluate(async () => {
    for (const image of document.images) image.loading = 'eager'
    await Promise.all([...document.images].map((image) => image.decode()))
    await document.fonts.ready
  })
  expect(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth)).toBe(true)
  await playVideo.click()
  await expect(page.locator('iframe[title="PhotoSim launch video"]')).toHaveAttribute('src', 'https://www.youtube-nocookie.com/embed/Pr5gyFOHdGA?autoplay=1&rel=0')
  await page.goto('/')
  await page.keyboard.press('Tab')
  await expect(page.getByRole('link', { name: 'Skip to content' })).toBeFocused()
  await page.keyboard.press('Enter')
  await expect(page).toHaveURL(/#main$/)
  if (process.env.SHOWCASE_CAPTURE) {
    await page.evaluate(async () => {
      for (const image of document.images) image.loading = 'eager'
      await Promise.all([...document.images].map((image) => image.decode()))
      await document.fonts.ready
      window.scrollTo(0, 0)
    })
    await mkdir('../.impeccable/review', { recursive: true })
    await page.screenshot({ path: `../.impeccable/review/${testInfo.project.name}.png`, fullPage: true })
  }
  expect(errors).toEqual([])
})
