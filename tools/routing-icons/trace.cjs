'use strict'

// Offline conversion of individual icon crops. Never log bundle names or store source images.
const fs = require('node:fs/promises')
const path = require('node:path')
const sharp = require('sharp')
const { vectorizeRawSync, optimizeSync, ColorMode, Hierarchical, PathSimplifyMode } = require('@neplex/vectorizer')

const side = 162
const raw = { width: side, height: side, channels: 4 }
const target = 12 * 1024
const options = {
  colorMode: ColorMode.Color, hierarchical: Hierarchical.Stacked, colorPrecision: 8,
  layerDifference: 9, filterSpeckle: 2, cornerThreshold: 65, lengthThreshold: 4,
  maxIterations: 10, spliceThreshold: 45, pathPrecision: 1
}

async function readIcon(input) {
  const image = sharp(input, { limitInputPixels: 512 ** 2 })
  const { width, height, format, pages } = await image.metadata()
  if (format !== 'png' || width !== height || width < 24 || pages > 1) throw Error('Expected a square icon')
  const pixels = await image.resize(side).toColourspace('srgb').ensureAlpha().raw().toBuffer()
  // Cut away the surrounding Settings panel, which otherwise appears on dark themes.
  const radius = side * 0.245
  let contrasting = 0
  const center = 4 * (side * (side / 2) + side / 2)
  for (let y = 0; y < side; y++) {
    for (let x = 0; x < side; x++) {
      const dx = Math.max(0, radius - Math.min(x, side - 1 - x) - 0.5)
      const dy = Math.max(0, radius - Math.min(y, side - 1 - y) - 0.5)
      const alpha = (side * y + x) * 4 + 3
      pixels[alpha] = dx * dx + dy * dy > radius * radius || pixels[alpha] < 128 ? 0 : 255
      if (x > 12 && x < side - 12 && y > 12 && y < side - 12 && pixels[alpha]) {
        const distance = Math.abs(pixels[alpha - 3] - pixels[center]) +
          Math.abs(pixels[alpha - 2] - pixels[center + 1]) + Math.abs(pixels[alpha - 1] - pixels[center + 2])
        if (distance > 25) contrasting++
      }
    }
  }
  if (contrasting < 24) throw Error('Blank icon')
  return pixels
}

async function preview(image) {
  return image.resize(40).flatten({ background: '#888888' }).raw().toBuffer()
}

async function trace(input) {
  const pixels = await readIcon(input)
  const original = await preview(sharp(pixels, { raw }))
  async function quantize(colours) {
    const palette = await sharp(pixels, { raw }).png({ palette: true, colours, dither: 0 }).toBuffer()
    return sharp(palette).toColourspace('srgb').ensureAlpha().raw().toBuffer()
  }

  let best
  async function evaluate(source, trial) {
    const vector = vectorizeRawSync(source, raw, { ...options, ...trial })
    const svg = optimizeSync(vector).replace('<svg ', `<svg viewBox="0 0 ${side} ${side}" `) + '\n'
    if (!svg.includes('<path ') || /<(?!svg |path |\/svg>)|(?:href|url\()/i.test(svg)) return
    const rendered = await preview(sharp(Buffer.from(svg)))
    let error = 0
    for (let i = 0; i < original.length; i++) error += Math.abs(original[i] - rendered[i])
    const mae = error / original.length
    const score = mae + svg.length / 12000 + Math.max(0, svg.length - target) / 2200
    if (!best || score < best.score) best = { svg, mae, score }
  }

  await evaluate(pixels, { mode: PathSimplifyMode.Spline, colorPrecision: 7, layerDifference: 15 })
  await evaluate(pixels, { mode: PathSimplifyMode.Polygon })
  // Quantizing first preserves colour bands that would otherwise merge into a flat background.
  const limited = await quantize(16)
  await evaluate(limited, { mode: PathSimplifyMode.Polygon, layerDifference: 16 })
  const needsDetail = !best || best.mae > 10
  if (!best || best.svg.length > target) {
    await evaluate(limited, { mode: PathSimplifyMode.Polygon, layerDifference: 24, filterSpeckle: 4 })
  }
  if (needsDetail) {
    const rich = await quantize(32)
    await evaluate(rich, { mode: PathSimplifyMode.Spline, layerDifference: 9, filterSpeckle: 1 })
    await evaluate(rich, { mode: PathSimplifyMode.Polygon, layerDifference: 9 })
  }
  if (!best || best.mae > 40) throw Error('Low fidelity')
  return best
}

async function convert(source, dest) {
  const entries = await fs.readdir(source, { withFileTypes: true })
  await fs.mkdir(dest, { recursive: true })
  const stats = { converted: 0, rejected: 0, over12KiB: 0, maeOver15: 0, totalBytes: 0, meanError: 0, maxError: 0 }
  for (const entry of entries) {
    if (!entry.isFile() || !/^[a-z][a-z0-9_]*(\.[a-z0-9_]+)+\.png$/i.test(entry.name)) continue
    try {
      const { svg, mae } = await trace(path.join(source, entry.name))
      const file = path.join(dest, entry.name.replace(/\.png$/i, '.svg'))
      await fs.writeFile(file, svg)
      stats.converted++
      stats.totalBytes += svg.length
      stats.meanError += mae
      stats.maxError = Math.max(stats.maxError, mae)
      if (svg.length > target) stats.over12KiB++
      if (mae > 15) stats.maeOver15++
    } catch {
      stats.rejected++
    }
  }
  stats.meanError = Number((stats.meanError / Math.max(1, stats.converted)).toFixed(2))
  stats.maxError = Number(stats.maxError.toFixed(2))
  return stats
}

if (require.main === module) {
  if (process.argv.length !== 4) {
    console.error('Usage: node tools/routing-icons/trace.cjs <input-dir> <svg-dir>')
    process.exitCode = 2
  } else {
    convert(process.argv[2], process.argv[3]).then(stats => {
      console.log(JSON.stringify(stats))
      if (stats.rejected || !stats.converted) process.exitCode = 1
    }).catch(() => {
      console.error('Unable to access icon directories')
      process.exitCode = 1
    })
  }
}

module.exports = { trace, convert }
