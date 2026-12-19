import assert from 'node:assert/strict';
import { generateKeyPairSync, sign } from 'node:crypto';
import test from 'node:test';
import { verifyDoctorLicense } from './license.mjs';

const { privateKey, publicKey } = generateKeyPairSync('ed25519');
const trusted = publicKey.export({ type: 'spki', format: 'der' }).toString('base64url');
const now = Date.parse('2026-12-11T12:00:00Z');
const claims = {
  nom: 'MÉDECIN FICTIF',
  prenom: 'TEST',
  ordre: '12345',
  cabinet_id: 'CAB-FICTIF-01',
  exp: now / 1000 + 3600,
};

function issue(payload, key = privateKey) {
  const body = 'DPM2.' + Buffer.from(JSON.stringify(payload)).toString('base64url');
  return body + '.' + sign(null, Buffer.from(body), key).toString('base64url');
}

const request = {
  nom: '  Médecin   fictif ',
  prenom: 'Test',
  order_number: '12345',
  license: issue(claims),
};

test('Le titulaire retrouve le cabinet signé pour son identité', async () => {
  const verified = await verifyDoctorLicense(trusted, request, now);
  assert.equal(verified.cabinet_id, claims.cabinet_id);
});

test('Les changements de cabinet, d’identité et les signatures étrangères sont refusés', async () => {
  const tampered = 'DPM2.' + Buffer.from(JSON.stringify({ ...claims, cabinet_id: 'CAB-AUTRE' })).toString('base64url') +
    '.' + request.license.split('.')[2];
  const otherKey = generateKeyPairSync('ed25519').privateKey;
  for (const input of [
    { ...request, order_number: '54321' },
    { ...request, nom: 'Autre médecin' },
    { ...request, license: tampered },
    { ...request, license: issue(claims, otherKey) },
    { ...request, license: 'DOC-0000-0000-0000-0000' },
  ]) {
    await assert.rejects(verifyDoctorLicense(trusted, input, now));
  }
});

test('Une licence expirée est refusée', async () => {
  await assert.rejects(verifyDoctorLicense(trusted, request, now + 3600_000));
});

test('Les licences wifi uniquement sont refusées côté Cloud tandis que mixed et cloud passent', async () => {
  await assert.rejects(
    verifyDoctorLicense(trusted, { ...request, license: issue({ ...claims, sync_mode: 'wifi' }) }, now),
  );
  const mixed = await verifyDoctorLicense(
    trusted,
    { ...request, license: issue({ ...claims, sync_mode: 'mixed' }) },
    now,
  );
  assert.equal(mixed.sync_mode, 'mixed');
  const cloud = await verifyDoctorLicense(
    trusted,
    { ...request, license: issue({ ...claims, sync_mode: 'cloud' }) },
    now,
  );
  assert.equal(cloud.sync_mode, 'cloud');
});
