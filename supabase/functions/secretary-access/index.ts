import { createClient, type SupabaseClient } from 'npm:@supabase/supabase-js@2.108.0';

const headers = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
  'Content-Type': 'application/json',
  'Cache-Control': 'no-store',
};
const result = (status: number, body: object) =>
  new Response(JSON.stringify(body), { status, headers });
const encoder = new TextEncoder();
const hex = (bytes: Uint8Array) =>
  Array.from(bytes, byte => byte.toString(16).padStart(2, '0')).join('');
const digest = async (key: string) =>
  hex(new Uint8Array(await crypto.subtle.digest('SHA-256', encoder.encode(key))));

async function accountPassword(admin: SupabaseClient, key: string) {
  const { data: seed, error } = await admin.rpc('doctor_activation_seed');
  if (error || typeof seed !== 'string' || seed.length < 43) throw new Error('configuration');
  const hmac = await crypto.subtle.importKey(
    'raw', encoder.encode(seed), { name: 'HMAC', hash: 'SHA-256' }, false, ['sign'],
  );
  const password = await crypto.subtle.sign('HMAC', hmac, encoder.encode('secretary-password:' + key));
  return hex(new Uint8Array(password));
}

async function issue(admin: SupabaseClient, bearer: string | null, name: unknown) {
  if (typeof name !== 'string' || !name.trim() || name.trim().length > 120) {
    return result(400, { error: 'name' });
  }
  const jwt = bearer?.match(/^Bearer (\S+)$/i)?.[1];
  if (!jwt) return result(403, { error: 'doctor' });
  const { data: { user }, error: authError } = await admin.auth.getUser(jwt);
  if (authError || !user) return result(403, { error: 'doctor' });

  const { data: doctor, error: doctorError } = await admin.from('cabinet_memberships')
    .select('user_id').eq('user_id', user.id).eq('role', 'doctor')
    .gt('license_valid_until', new Date().toISOString()).maybeSingle();
  if (doctorError) return result(503, { error: 'service' });
  if (!doctor) return result(403, { error: 'doctor' });

  const key = 'DPS2-' + hex(crypto.getRandomValues(new Uint8Array(32)));
  const email = `secretary-${crypto.randomUUID()}@accounts.docpocket.invalid`;
  const [password, keyHash] = await Promise.all([accountPassword(admin, key), digest(key)]);
  const { data: account, error: accountError } = await admin.auth.admin.createUser({
    email, password, email_confirm: true, app_metadata: { docpocket_secretary_key: true },
  });
  if (accountError || !account.user) return result(503, { error: 'account' });

  const { error } = await admin.rpc('bind_secretary_key', {
    p_doctor_id: user.id, p_user_id: account.user.id, p_name: name.trim(), p_key_hash: keyHash,
  });
  if (error) {
    await admin.auth.admin.deleteUser(account.user.id);
    return result(error.code === '42501' ? 403 : 503, { error: 'membership' });
  }
  return result(200, { key });
}

async function login(admin: SupabaseClient, auth: SupabaseClient, key: unknown) {
  if (typeof key !== 'string' || !/^DPS2-[0-9a-f]{64}$/.test(key)) {
    return result(403, { error: 'key' });
  }
  const { data: membership, error: membershipError } = await admin
    .rpc('resolve_secretary_key', { p_key_hash: await digest(key) }).maybeSingle();
  if (membershipError) return result(503, { error: 'service' });
  if (!membership) return result(403, { error: 'key' });

  const { data, error } = await auth.auth.signInWithPassword({
    email: membership.email, password: await accountPassword(admin, key),
  });
  if (error || data.user?.id !== membership.user_id || !data.session) {
    return result(503, { error: 'account' });
  }
  return result(200, {
    cabinet_id: membership.cabinet_id, refresh_token: data.session.refresh_token,
  });
}

Deno.serve(async request => {
  if (request.method === 'OPTIONS') return new Response(null, { headers });
  if (request.method !== 'POST') return result(405, { error: 'method' });

  const url = Deno.env.get('SUPABASE_URL');
  const adminKey = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY');
  const publicAuthKey = Deno.env.get('SUPABASE_ANON_KEY');
  if (!url || !adminKey || !publicAuthKey) return result(503, { error: 'configuration' });

  let input;
  try {
    const body = await request.text();
    if (body.length > 4096) return result(400, { error: 'input' });
    input = JSON.parse(body);
  } catch {
    return result(400, { error: 'input' });
  }

  const options = { auth: { autoRefreshToken: false, persistSession: false } };
  const admin = createClient(url, adminKey, options);
  try {
    if (input?.action === 'issue') return await issue(admin, request.headers.get('Authorization'), input.name);
    if (input?.action === 'login') return await login(admin, createClient(url, publicAuthKey, options), input.key);
    return result(400, { error: 'action' });
  } catch {
    return result(503, { error: 'service' });
  }
});
