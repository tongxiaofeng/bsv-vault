import { readFileSync } from 'node:fs'
import { Mnemonic, HD, Transaction, P2PKH, Hash, Utils } from '@bsv/sdk'
const f = JSON.parse(readFileSync('fixture.json', 'utf8'))
const seed = new Mnemonic(f.mnemonic).toSeed(f.passphrase)
const master = HD.fromSeed(seed)
const fp = Utils.toHex(Hash.hash160(master.pubKey.encode(true))).slice(0, 8)
const acct = master.derive("m/44'/236'/0'")
const tx = Transaction.fromHex(f.unsignedTx)
const sources = new Map(f.sources.map(h => { const t = Transaction.fromHex(h); return [t.id('hex'), t] }))
tx.inputs.forEach((inp, i) => {
  inp.sourceTransaction = sources.get(inp.sourceTXID)
  const key = master.derive(f.paths[i]).privKey
  inp.unlockingScriptTemplate = new P2PKH().unlock(key, 'all')
})
await tx.sign()
const out = {
  fingerprint: fp, xpub: acct.toPublic().toString(),
  firstAddress: acct.derive('m/0/0').pubKey.toAddress(),
  signedTx: tx.toHex(),
}
console.log(JSON.stringify({
  fingerprintMatch: out.fingerprint === f.fingerprint,
  xpubMatch: out.xpub === f.xpub,
  addressMatch: out.firstAddress === f.firstAddress,
  signedTxMatch: out.signedTx === f.goSignedTx,
  txid: tx.id('hex'),
}, null, 1))
if (out.signedTx !== f.goSignedTx) { console.log('ts:', out.signedTx); console.log('go:', f.goSignedTx) }
