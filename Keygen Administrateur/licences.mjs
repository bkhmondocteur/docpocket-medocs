import { createHash, generateKeyPairSync, randomUUID, sign } from 'node:crypto';
import { readFileSync, writeFileSync } from 'node:fs';

const [command, keyFile, ...args] = process.argv.slice(2);
const usage = [
  'node licences.mjs init <clé-privée.pem>',
  'node licences.mjs issue <clé-privée.pem> <nom> <prénom> <numéro-ordre> <date-expiration-AAAA-MM-JJ> [identifiant-cabinet-existant]',
].join('\n');

function normalize(value) {
  return value.trim().toUpperCase().replace(/\s+/gu, ' ');
}

try {
  if (command === 'init' && keyFile && args.length === 0) {
    const { privateKey, publicKey } = generateKeyPairSync('ed25519');
    writeFileSync(keyFile, privateKey.export({ type: 'pkcs8', format: 'pem' }), {
      flag: 'wx',
      mode: 0o600,
    });
    console.log(publicKey.export({ type: 'spki', format: 'der' }).toString('base64url'));
  } else if (command === 'issue' && keyFile && (args.length === 4 || args.length === 5)) {
    const [nom, prenom, ordre, expiryDate, existingCabinetId] = args;
    const suffix = createHash('sha256')
      .update('docpocket:doctor-order:v2:' + normalize(ordre))
      .digest('hex')
      .slice(0, 24);
    const cabinetId = existingCabinetId ?? 'CAB-V2-' + suffix;
    const expires = Date.parse(expiryDate + 'T23:59:59Z');
    if (!normalize(nom) || !normalize(prenom) || !normalize(ordre) ||
        !/^CAB-[A-Za-z0-9_-]+$/.test(cabinetId) ||
        !/^\d{4}-\d{2}-\d{2}$/.test(expiryDate) || !Number.isFinite(expires) ||
        new Date(expires).toISOString().slice(0, 10) !== expiryDate || expires <= Date.now()) {
      throw new Error('Identité, identifiant de cabinet ou date d’expiration invalide.');
    }
    const claims = {
      nom: normalize(nom),
      prenom: normalize(prenom),
      ordre: normalize(ordre),
      cabinet_id: cabinetId,
      exp: Math.floor(expires / 1000),
      jti: randomUUID(),
    };
    const message = 'DPM2.' + Buffer.from(JSON.stringify(claims), 'utf8').toString('base64url');
    const signature = sign(null, Buffer.from(message, 'utf8'), readFileSync(keyFile));
    console.log(message + '.' + signature.toString('base64url'));
  } else {
    throw new Error(usage);
  }
} catch (error) {
  console.error(error.message);
  process.exitCode = 1;
}
