import { createClient } from 'npm:@supabase/supabase-js@2.108.0';
import { verifyDoctorLicense } from './license.mjs';

const headers = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
  'Content-Type': 'application/json',
  'Cache-Control': 'no-store',
};
const result = (status: number, body: object) =>
  new Response(JSON.stringify(body), { status, headers });

Deno.serve(async request => {
  if (request.method === 'OPTIONS') return new Response(null, { headers });
  if (request.method !== 'POST') return result(405, { error: 'method' });

  const url = Deno.env.get('SUPABASE_URL');
  const adminKey = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY');
  const publicAuthKey = Deno.env.get('SUPABASE_ANON_KEY');
  const publicLicenseKey = Deno.env.get('DOCPOCKET_LICENSE_PUBLIC_KEY');
  if (!url || !adminKey || !publicAuthKey || !publicLicenseKey) {
    return result(503, { error: 'configuration' });
  }

  let claims;
  try {
    const input = await request.text();
    if (input.length > 4096) return result(400, { error: 'license' });
    claims = await verifyDoctorLicense(publicLicenseKey, JSON.parse(input));
  } catch {
    return result(403, { error: 'license' });
  }

  try {
    const encoder = new TextEncoder();
    const cabinet = claims.cabinet_id;
    const admin = createClient(url, adminKey, { auth: { autoRefreshToken: false, persistSession: false } });
    const { data: credentialSecret, error: seedError } = await admin.rpc('doctor_activation_seed');
    if (seedError || typeof credentialSecret !== 'string' || credentialSecret.length < 43) {
      return result(503, { error: 'configuration' });
    }
    const hmac = await crypto.subtle.importKey(
      'raw', encoder.encode(credentialSecret), { name: 'HMAC', hash: 'SHA-256' }, false, ['sign'],
    );
    const derive = async (purpose: string) => {
      const hash = await crypto.subtle.sign('HMAC', hmac, encoder.encode(purpose + ':' + cabinet));
      return Array.from(new Uint8Array(hash), b => b.toString(16).padStart(2, '0')).join('');
    };

    // Technical GoTrue identity. The physician never enters or receives this address.
    const email = 'cabinet-' + (await derive('identity')).slice(0, 48) + '@accounts.docpocket.invalid';
    const password = await derive('password');
    const auth = createClient(url, publicAuthKey, { auth: { autoRefreshToken: false, persistSession: false } });
    let signedIn = await auth.auth.signInWithPassword({ email, password });
    if (signedIn.error) {
      await admin.auth.admin.createUser({
        email, password, email_confirm: true, app_metadata: { docpocket_cabinet: cabinet },
      });
      signedIn = await auth.auth.signInWithPassword({ email, password });
    }
    const { user, session } = signedIn.data;
    if (signedIn.error || !user || !session || user.app_metadata.docpocket_cabinet !== cabinet) {
      return result(503, { error: 'account' });
    }

    const { error } = await admin.rpc('bind_doctor_license', {
      p_user_id: user.id,
      p_cabinet_id: cabinet,
      p_name: 'Dr. ' + claims.nom + ' ' + claims.prenom,
      p_expires_at: new Date(claims.exp * 1000).toISOString(),
    });
    if (error) return result(409, { error: 'membership' });
    return result(200, { cabinet_id: cabinet, refresh_token: session.refresh_token });
  } catch {
    return result(503, { error: 'service' });
  }
});
