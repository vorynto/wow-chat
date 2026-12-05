import { createClient } from '@supabase/supabase-js';

// Same backend as the mobile app. The anon key is publishable and RLS-protected.
export const SUPABASE_URL = 'https://jupaugtyoayyakoqfpqj.supabase.co';
export const SUPABASE_ANON =
  'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6Imp1cGF1Z3R5b2F5eWFrb3FmcHFqIiwicm9sZSI6ImFub24iLCJpYXQiOjE3OTU4NDgxMDIsImV4cCI6MjExMTQyNDEwMn0.o9QfdqdduTZkcR7RWwXPwABfBcE61o0r7Eej74czJYA';

export const supa = createClient(SUPABASE_URL, SUPABASE_ANON, {
  auth: { persistSession: true, autoRefreshToken: true, storageKey: 'mytodo.auth' },
});

export const uid = () => supa.auth.getUser().then((r) => r.data.user?.id ?? null);
export function currentUserId() {
  return supa.auth.getSession().then((r) => r.data.session?.user?.id ?? null);
}

export async function currentTenantId() {
  const { data, error } = await supa.rpc('current_tenant_id');
  if (error) return null;
  return data;
}
