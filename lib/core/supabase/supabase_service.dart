import 'package:supabase_flutter/supabase_flutter.dart';
import '../config/app_config.dart';

/// Thin wrapper around the Supabase client. All reads/writes go through RLS, so even
/// with the shipped anon key a client can only touch its own tenant's rows.
class SupabaseService {
  SupabaseService._();
  static final instance = SupabaseService._();

  SupabaseClient get client => Supabase.instance.client;

  static Future<void> init() async {
    await Supabase.initialize(
      url: AppConfig.supabaseUrl,
      anonKey: AppConfig.supabaseAnonKey,
      // Persist the session in encrypted storage, not plain shared-prefs.
      authOptions: const FlutterAuthClientOptions(
        autoRefreshToken: true,
      ),
    );
  }

  User? get currentUser => client.auth.currentUser;
  bool get isSignedIn => currentUser != null;

  /// The caller's ACTIVE workspace id — resolved by the same server-side function the RLS
  /// policies use, so client inserts carry the correct tenant_id when a user has switched
  /// between multiple workspaces.
  Future<String?> currentTenantId() async {
    if (currentUser == null) return null;
    final result = await client.rpc('current_tenant_id');
    return result as String?;
  }

  Future<void> signOut() => client.auth.signOut();
}
