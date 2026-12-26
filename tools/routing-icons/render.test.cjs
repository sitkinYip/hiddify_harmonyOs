'use strict'

const assert = require('node:assert/strict')
const { spawnSync } = require('node:child_process')
const fs = require('node:fs/promises')
const path = require('node:path')
const test = require('node:test')
const sharp = require('sharp')
const { render } = require('./render.cjs')

const fixture = `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 120 120">
  <defs><linearGradient id="tint" x1="0%" y1="0%" x2="100%" y2="100%">
    <stop stop-color="#2855c1" offset="0"/><stop stop-color="#95ff91" offset="1"/>
  </linearGradient></defs>
  <rect width="120" height="120" rx="28" fill="url(#tint)"/>
  <path fill="none" stroke="#fff" stroke-width="8" stroke-linecap="round"
    stroke-linejoin="round" d="M25 25H95L60 60L95 95H25L60 60Z"/>
</svg>`

test('preserves transparency and fits 391 indexed icons into a 2 MiB catalog', async () => {
  const png = await render(fixture)
  const meta = await sharp(png).metadata()
  assert.ok(meta.isPalette && meta.hasAlpha)
  assert.equal(meta.width, meta.height)
  assert.ok(meta.width >= 80 && meta.width <= 96)
  const pixels = await sharp(png).ensureAlpha().raw().toBuffer()
  assert.equal(pixels[3], 0)
  assert.equal(pixels[2 * meta.width * (meta.width + 1) + 3], 255)
  assert.ok(png.length <= 3300)
  // Use the entire byte allowance even when this particular shape renders smaller.
  const iconData = Buffer.alloc(3300).toString('base64')
  const entries = Array.from({ length: 391 }, (_, i) => ({
    bundleName: ('com.example.Client' + i).padEnd(128, 'x'), label: '例'.repeat(128), iconData
  }))
  assert.ok(Buffer.byteLength(JSON.stringify(entries)) < 2 ** 21)
})

test('handles dense artwork, transforms and radial gradients', async () => {
  const artwork = Array.from({ length: 220 }, (_, i) =>
    `<circle cx="${i * 37 % 98 + 11}" cy="${i * 43 % 99 + 10}" r="3" fill="#${(i * 137029 % 0xffffff).toString(16).padStart(6, '0')}"/>`)
  const svg = fixture.replaceAll('linearGradient', 'radialGradient').replace('</svg>',
    `<g transform="rotate(5 60 60)" fill-rule="evenodd">${artwork.join('')}<path d="M0 10L50 12V30Z"/></g></svg>`)
  assert.ok((await render(svg)).length <= 3300)
})

test('rejects external content, executable markup and malformed input', async () => {
  for (const bad of [
    '<svg onload="bad()"></svg>', '<svg><script/></svg>', '<svg><image href="data:image/png;base64,AAAA"/></svg>',
    '<svg><path fill="url(https://example.invalid/x)"/></svg>', '<svg><path fill="url(file:///example)"/></svg>',
    '<svg><path fill="u&#114;l(#a)"/></svg>', '<svg><style/></svg>', '<svg><g></svg>', '<!DOCTYPE svg><svg></svg>',
    '<svg><path style="fill:red"/></svg>', '<svg><use href="#id"/></svg>', 'not svg', fixture.repeat(2)
  ]) await assert.rejects(render(bad), /Unsupported SVG/)
})

test('CLI preserves package names and 16 categories, reporting only aggregate stats', async t => {
  const dir = await fs.mkdtemp(path.join(__dirname, '.trial-'))
  const out = path.join(dir, 'out')
  const example = 'com.example.PrivateApp'
  const inputs = [example, ...Array.from('abcdefghijklmnop', letter => 'kinds/test' + letter)]
  await fs.mkdir(path.join(dir, 'kinds'))
  t.after(async () => {
    for (const key of inputs) {
      await fs.unlink(path.join(dir, key + '.svg'))
      await fs.rm(path.join(out, key + '.png'), { force: true })
    }
    await fs.unlink(path.join(dir, 'invalid.svg'))
    await fs.rmdir(path.join(dir, 'kinds'))
    await fs.rmdir(path.join(out, 'kinds'))
    await fs.rmdir(out)
    await fs.rmdir(dir)
  })
  for (const key of [...inputs, 'invalid']) await fs.writeFile(path.join(dir, key + '.svg'), fixture)
  const cli = spawnSync(process.execPath, [path.join(__dirname, 'render.cjs'), dir, out], { encoding: 'utf8' })
  assert.equal(cli.status, 1)
  assert.ok(!cli.stdout.includes(example))
  assert.equal(cli.stderr, '')
  const stats = JSON.parse(cli.stdout)
  assert.equal(stats.converted, 17)
  assert.equal(stats.kinds, 16)
  assert.equal(stats.rejected, 1)
  const size = (await fs.stat(path.join(out, example + '.png'))).size
  assert.equal(stats.base64Bytes, 17 * 4 * Math.ceil(size / 3))
  assert.equal((await fs.readdir(path.join(out, 'kinds'))).length, 16)
})
