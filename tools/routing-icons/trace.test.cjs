'use strict'

const assert = require('node:assert/strict')
const { execFileSync } = require('node:child_process')
const fs = require('node:fs/promises')
const path = require('node:path')
const test = require('node:test')
const sharp = require('sharp')
const { trace } = require('./trace.cjs')

function fixture() {
  const icon = Buffer.from(`<svg xmlns="http://www.w3.org/2000/svg" width="162" height="162" viewBox="0 0 120 120">
    <defs><linearGradient id="a" x2="1" y2="1"><stop stop-color="#f13025"/><stop offset="1" stop-color="#ffba10"/></linearGradient></defs>
    <rect width="120" height="120" fill="#eee"/>
    <rect width="120" height="120" rx="26" fill="url(#a)"/>
    <circle fill="none" stroke="#fff" stroke-width="8" cx="60" cy="60" r="44"/>
    <path d="M60 18 70 50 102 60 70 70 60 102 50 70 18 60 50 50Z" fill="#fff"/>
    <path d="M60 50 70 60 60 70 50 60Z" fill="#f35"/>
  </svg>`)
  return sharp(icon).png().toBuffer()
}

test('pure paths, transparent corners, low rendering error, deterministic output', async () => {
  const source = await fixture()
  const { svg, mae } = await trace(source)
  assert.equal(svg, (await trace(source)).svg)
  assert.match(svg, /^<svg viewBox="0 0 162 162".*?><path /)
  assert.doesNotMatch(svg, /<(?!svg |path |\/svg>)|(?:href|url\()|data:/i)
  assert.ok(svg.length < 12 * 1024)
  assert.ok(mae < 12)
  const raster = await sharp(Buffer.from(svg)).ensureAlpha().raw().toBuffer()
  assert.equal(raster[3], 0)
  assert.equal(raster[(81 * 162 + 81) * 4 + 3], 255)
})

test('rejects blank captures, invalid images, non-square and oversized inputs', async () => {
  const create = { width: 162, height: 162, channels: 3, background: '#eee' }
  await assert.rejects(trace(await sharp({ create }).png().toBuffer()), /Blank/)
  await assert.rejects(trace(Buffer.from('invalid')))
  await assert.rejects(trace(await sharp(await fixture()).resize(162, 130).png().toBuffer()))
  await assert.rejects(trace(await sharp(await fixture()).resize(513).png().toBuffer()))
})

test('CLI reports counts only, keeps package casing, and skips unrelated files', async t => {
  const dir = await fs.mkdtemp(path.join(__dirname, '.trial-'))
  const out = path.join(dir, 'out')
  const name = 'com.example.PrivateApp'
  t.after(async () => {
    await fs.unlink(path.join(dir, name + '.png'))
    await fs.unlink(path.join(out, name + '.svg'))
    await fs.rmdir(out)
    await fs.rmdir(dir)
  })
  await fs.writeFile(path.join(dir, name + '.png'), await fixture())
  const report = execFileSync(process.execPath, [path.join(__dirname, 'trace.cjs'), dir, out], { encoding: 'utf8' })
  assert.ok(!report.includes(name))
  assert.equal(JSON.parse(report).converted, 1)
  assert.deepEqual(await fs.readdir(out), [name + '.svg'])
})
