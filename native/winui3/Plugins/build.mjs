// SPDX-License-Identifier: GPL-3.0-only
import { build } from 'esbuild'
import { fileURLToPath } from 'node:url'
const path = name => fileURLToPath(new URL(name, import.meta.url))
await build({
  entryPoints: [path('guest.mjs')],
  outfile: path('../obj/Plugins/guest.mjs'),
  format: 'esm', bundle: true, platform: 'node', target: 'node24',
  minifySyntax: true, minifyWhitespace: true,
  legalComments: 'inline',
})
