'use strict'

const fs = require('node:fs/promises')
const path = require('node:path')
const sharp = require('sharp')

// 391 × 4400 bytes after base64, leaving 376752 bytes for catalog labels and JSON.
const budget = 3300
const bundle = /^[A-Za-z][A-Za-z0-9_]*(?:\.[A-Za-z0-9_]+)+$/
const tags = new Set('svg g defs linearGradient radialGradient stop path rect circle ellipse line polyline polygon'.split(' '))
const attrs = new Set(('version viewBox width height x y x1 y1 x2 y2 rx ry r cx cy fx fy fr ' +
  'id d points opacity fill fill-rule fill-opacity stroke stroke-width stroke-linecap stroke-linejoin ' +
  'stroke-opacity stroke-miterlimit stroke-dasharray stroke-dashoffset transform gradientUnits gradientTransform ' +
  'offset stop-color stop-opacity spreadMethod').split(' '))

// Validate a deliberately small SVG grammar before invoking a native renderer.
// No entities, CSS, executable elements, embedded images or resource references.
function validateSvg(svg) {
  const invalid = () => { throw Error('Unsupported SVG') }
  if (svg.length > 128 * 1024 || /[^\t\n\r -~]|[&\\]/.test(svg)) invalid()
  const stack = []
  let root = false
  for (const token of svg.trim().split('>')) {
    if (!token.trim()) continue
    const tag = /^\s*<(\/?)([A-Za-z]+)([^<]*?)(\/?)$/.exec(token)
    if (!tag || !tags.has(tag[2])) invalid()
    const [, end, name, props, empty] = tag
    if (end) {
      if (empty || props.trim() || stack.pop() !== name) invalid()
      continue
    }
    if (!stack.length ? root || name !== 'svg' : name === 'svg') invalid()
    root = true
    if (!empty) stack.push(name)
    if (stack.length > 24) invalid()
    const fields = /\s+([A-Za-z-]+[12]?)\s*=\s*(["'])([^"']*)\2/gy
    let field
    let parsed = 0
    while ((field = fields.exec(props))) {
      const [, key, , value] = field
      parsed = fields.lastIndex
      if (name === 'svg' && key === 'xmlns' && value === 'http://www.w3.org/2000/svg') continue
      if (!attrs.has(key)) invalid()
      if (/^(fill|stroke)$/.test(key) && /^url\(#[A-Za-z_][\w.-]*\)$/.test(value)) continue
      if (/url/i.test(value) || !/^[A-Za-z0-9., #%()+\t\r\n-]+$/.test(value)) invalid()
    }
    if (props.slice(parsed).trim()) invalid()
  }
  if (!root || stack.length || !svg.trimEnd().endsWith('</svg>')) invalid()
}

async function render(svg) {
  validateSvg(svg)
  // Render once at high resolution to retain antialiased edges and corner alpha.
  const source = await sharp(Buffer.from(svg), { limitInputPixels: 4096 ** 2 })
    .resize(288, 288, { fit: 'contain', background: '#00000000' }).ensureAlpha()
    .raw().toBuffer({ resolveWithObject: true })
  for (const [size, quality, colours] of [[96, 93, 256], [80, 78, 256], [96, 90, 16], [80, 90, 16], [76, 80, 16]]) {
    const data = await sharp(source.data, { raw: source.info }).resize(size)
      .png({ palette: true, compressionLevel: 9, quality, colours, dither: 0, effort: 4 }).toBuffer()
    if (data.length <= budget) return data
  }
  throw Error('PNG budget exceeded')
}

async function convert(source, dest) {
  const stats = { converted: 0, kinds: 0, rejected: 0, totalBytes: 0, base64Bytes: 0, maxBytes: 0 }
  async function visit(input, output, category) {
    const entries = await fs.readdir(input, { withFileTypes: true })
    await fs.mkdir(output, { recursive: true })
    for (const item of entries) {
      if (!category && item.name === 'kinds' && item.isDirectory()) {
        await visit(path.join(input, item.name), path.join(output, item.name), true)
        continue
      }
      if (!item.name.endsWith('.svg')) continue
      try {
        const key = item.name.slice(0, -4)
        const file = path.join(input, item.name)
        if (!item.isFile() || key.length > 128 || !(category ? /^[a-z]+$/ : bundle).test(key) ||
            (await fs.stat(file)).size > 128 * 1024) throw Error('Invalid input')
        const data = await render(await fs.readFile(file, 'utf8'))
        await fs.writeFile(path.join(output, key + '.png'), data)
        stats.converted++
        if (category) stats.kinds++
        stats.totalBytes += data.length
        stats.base64Bytes += 4 * Math.ceil(data.length / 3)
        stats.maxBytes = Math.max(stats.maxBytes, data.length)
      } catch {
        stats.rejected++
      }
    }
  }
  await visit(source, dest, false)
  return stats
}

if (require.main === module) {
  if (process.argv.length !== 4) {
    console.error('Usage: node tools/routing-icons/render.cjs <svg-dir> <output-dir>')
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

module.exports = { render, convert }
