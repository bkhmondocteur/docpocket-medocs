const encoder = new TextEncoder();

function bytes(value) {
  if (typeof value !== 'string' || !/^[A-Za-z0-9_-]+$/u.test(value)) {
    throw new Error('Invalid base64url');
  }
  return Uint8Array.from(atob(value.replaceAll('-', '+').replaceAll('_', '/')), c => c.charCodeAt(0));
}

const normalize = value => typeof value === 'string'
  ? value.trim().toUpperCase().replace(/\s+/gu, ' ')
  : '';

export async function verifyDoctorLicense(publicKey, input, now = Date.now()) {
  const token = typeof input?.license === 'string' ? input.license.trim() : '';
  if (token.length > 2048) throw new Error('Invalid license');
  const [prefix, data, signature, extra] = token.split('.');
  if (prefix !== 'DPM2' || !data || !signature || extra !== undefined) {
    throw new Error('Invalid license');
  }
  const key = await crypto.subtle.importKey('spki', bytes(publicKey), 'Ed25519', false, ['verify']);
  if (!await crypto.subtle.verify('Ed25519', key, bytes(signature), encoder.encode(prefix + '.' + data))) {
    throw new Error('Invalid license');
  }
  const claims = JSON.parse(new TextDecoder().decode(bytes(data)));
  const syncMode = claims?.sync_mode;
  if (syncMode !== undefined && syncMode !== 'cloud' && syncMode !== 'mixed') {
    throw new Error('Offline Wi-Fi license cannot access Supabase Cloud');
  }
  if (!claims || !Number.isSafeInteger(claims.exp) || claims.exp <= now / 1000 ||
      typeof claims.cabinet_id !== 'string' || !/^CAB-[A-Za-z0-9_-]+$/u.test(claims.cabinet_id) ||
      !normalize(claims.nom) || !normalize(claims.prenom) || !normalize(claims.ordre) ||
      normalize(input.nom) !== claims.nom || normalize(input.prenom) !== claims.prenom ||
      normalize(input.order_number) !== claims.ordre) {
    throw new Error('Invalid license');
  }
  return claims;
}
