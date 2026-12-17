import { createHash, createPrivateKey, createPublicKey, sign, verify } from 'node:crypto'
import { createReadStream } from 'node:fs'
import { readFile, stat, writeFile } from 'node:fs/promises'
import { join } from 'node:path'

const [directory, version] = process.argv.slice(2)
if (!directory || !/^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$/.test(version)) {
  throw new Error('Usage: node windows/scripts/sign-update.mjs <release-directory> <X.Y.Z>')
}
const config = JSON.parse(await readFile(new URL('../packaging/velopack.json', import.meta.url)))
const expectedKey = process.env.WINDOWS_UPDATE_PUBLIC_KEY || config.ed25519PublicKeyBase64
const encoded = process.env.WINDOWS_UPDATE_PRIVATE_KEY
delete process.env.WINDOWS_UPDATE_PRIVATE_KEY
if (!expectedKey || !encoded) throw new Error('Missing Windows signing configuration.')
const key = createPrivateKey({ key: Buffer.from(encoded, 'base64'), format: 'der', type: 'pkcs8' })
const publicKey = createPublicKey(key)
if (key.asymmetricKeyType !== 'ed25519' ||
    Buffer.from(publicKey.export({ format: 'jwk' }).x, 'base64url').toString('base64') !== expectedKey) {
  throw new Error('Signing key does not match the Windows update public key.')
}

const feedPath = join(directory, 'releases.win.json')
const feed = await readFile(feedPath)
const { Assets } = JSON.parse(feed)
const asset = Assets?.[0]
if (!Array.isArray(Assets) || Assets.length !== 1 || asset.Type !== 'Full' || asset.PackageId !== 'GlossaApp' ||
    asset.Version !== version || asset.FileName !== 'GlossaApp-' + version + '-full.nupkg' ||
    !(asset.Size > 0 && asset.Size <= 512 * 1024 * 1024) || feed.length > 65536) {
  throw new Error('Unexpected Windows release metadata.')
}
const archive = join(directory, asset.FileName)
const hash = createHash('sha256')
for await (const chunk of createReadStream(archive)) hash.update(chunk)
if ((await stat(archive)).size !== asset.Size || hash.digest('hex') !== asset.SHA256.toLowerCase()) {
  throw new Error('Package does not match the release manifest.')
}

const signature = sign(null, feed, key)
if (!verify(null, feed, publicKey, signature)) throw new Error('Could not verify the signed release.')
const signatureFile = signature.toString('base64') + '\n'
const sumsPath = join(directory, 'SHA256SUMS-windows.txt')
const sums = await readFile(sumsPath, 'utf8')
if (!sums.split(/\r?\n/).includes(createHash('sha256').update(feed).digest('hex') + '  releases.win.json')) {
  throw new Error('Release manifest changed after packaging.')
}
await writeFile(feedPath + '.sig', signatureFile, { flag: 'wx' })
await writeFile(sumsPath, sums.trimEnd() + '\n' + createHash('sha256').update(signatureFile).digest('hex') + '  releases.win.json.sig\n')
console.log('Signed and verified Windows ' + version)
