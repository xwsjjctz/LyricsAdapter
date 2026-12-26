// SPDX-License-Identifier: GPL-3.0-only
// One Node process per approved package. Reuse Electron's two provider ABIs
// and catalog verification. The UI, decoder, artwork and all animations are native.
import { createInterface } from 'node:readline'
import { createHash, randomUUID } from 'node:crypto'
import { readFileSync } from 'node:fs'
import { validateMusicPluginManifest } from '../../../electron/services/plugins/musicPluginRegistry'
import { MusicPluginCatalog } from '../../../electron/services/plugins/musicPluginCatalog'
import { createInlineHandle, PROVIDER_METHODS } from '../../../electron/services/plugins/pluginHandle'
import { pluginConfigurationWrite, readPluginConfiguration } from '../../../electron/services/plugins/pluginRuntime'
import { negotiateExtensions } from '../../../electron/services/plugins/pluginManifest'

const quiet = () => {}
const logger = { info: quiet, warn: quiet, error: quiet, debug: quiet }
Object.assign(console, logger, { log: quiet })
const lines = createInterface({ input: process.stdin, terminal: false, crlfDelay: Infinity })
const send = process.stdout.write.bind(process.stdout)
const values = new Map(), secrets = new Map()
const host = {
  logger,
  readSecret: key => secrets.get(key) || '',
  writeSecrets(entries) {
    for (const [key, value] of Object.entries(entries)) {
      if (typeof value !== 'string' || value.length > 65536 || key.length > 256) throw Error()
      if (value) secrets.set(key, value)
      else secrets.delete(key)
    }
  },
  readSetting: key => values.get(key),
  writeSetting(key, value) {
    if (value === undefined) values.delete(key)
    else if (typeof value === 'string' && value.length <= 1048576) values.set(key, value)
    else throw Error()
  },
}
let handle
function validate(input) {
  const m = validateMusicPluginManifest(input)
  if (m.platform) negotiateExtensions(m.platform)
  return m
}
async function run(request) {
  const { op, args = [] } = request
  if (op === 'catalog') return new MusicPluginCatalog().list()
  if (op === 'package') {
    return new MusicPluginCatalog().install(args[0], {
      installPackage(bytes, id, version) {
        const { manifest } = JSON.parse(bytes.toString('utf8'))
        if (manifest?.id !== id || (version && manifest.version !== version)) throw Error()
        return bytes.toString('base64')
      },
    })
  }
  if (request.manifest?.platform) throw Error()
  const m = validate(request.manifest)
  if (op === 'inspect') return m
  values.clear()
  secrets.clear()
  for (const entry of Object.entries(request.settings ?? {})) values.set(...entry)
  host.writeSecrets(request.secrets ?? {})
  if (op === 'configuration') {
    if (!m.platform) return {}
    for (const [key, value] of Object.entries(args[0] ?? {})) {
      const write = pluginConfigurationWrite(m.platform, key, value)
      if (write.kind === 'secret') host.writeSecrets({ [write.key]: write.value })
      else host.writeSetting(write.settingKey, write.json)
    }
    return readPluginConfiguration(m.platform, host.readSetting)
  }
  if (!handle) {
    const bytes = readFileSync(request.entry)
    if (createHash('sha256').update(bytes).digest('hex') !== request.digest) throw Error()
    handle = createInlineHandle({
      id: m.id, kind: m.platform ? 'platform' : 'legacy', manifest: m.platform ?? m,
      entry: request.entry, dataDirectory: request.cache,
    }, host)
    await handle.load()
  }
  switch (op) {
    case 'load': return true
    case 'stream': {
      const result = await handle.call('getMusicUrl', args)
      const headers = await handle.streamHeaders(host.readSecret('cookie'))
      return { ...result, headers }
    }
    case 'action':
      if (!['qq-login-qr-start','qq-login-qr-poll','netease-qr-key','netease-qr-create','netease-qr-check'].includes(args[0])) throw Error()
      return handle.invoke(args[0], args.slice(1))
    case 'translate': case 'clearTranslation':
      return handle[op](args[0], args[1], new AbortController().signal, randomUUID())
    default:
      if (op === 'validateCookie' || PROVIDER_METHODS.has(op)) return handle.call(op,args)
      throw Error()
  }
}
for await (const line of lines) {
  try {
    const request = JSON.parse(line)
    const data = await run(request)
    const reply = { ok: true, data: data ?? null, secrets: Object.fromEntries(secrets), settings: Object.fromEntries(values) }
    const json = JSON.stringify(reply)
    if (Buffer.byteLength(json) > (request.op === 'package' ? 34 : 8) * 1048576) throw Error()
    send(json + '\n')
  } catch {
    // Never forward a raw plugin error: it can include cookies or signed URLs.
    send('{"ok":false}\n')
  }
}
handle?.dispose()
