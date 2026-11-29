import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/providers.dart';
import '../decoy/vault_shell.dart';
import 'workspace_repository.dart';

/// Workspace (tenant) details: name + code, connected members, and invite codes with a
/// create button. Everything shown is tenant-scoped by RLS.
class WorkspaceScreen extends ConsumerStatefulWidget {
  const WorkspaceScreen({super.key});
  @override
  ConsumerState<WorkspaceScreen> createState() => _WorkspaceScreenState();
}

class _WorkspaceScreenState extends ConsumerState<WorkspaceScreen> {
  Workspace? _ws;
  List<Member> _members = [];
  List<Invite> _invites = [];
  List<WorkspaceEntry> _workspaces = [];
  bool _loading = true;

  WorkspaceRepository get _repo => ref.read(workspaceRepositoryProvider);

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final ws = await _repo.current();
    final members = await _repo.members();
    final invites = await _repo.invites();
    final workspaces = await _repo.myWorkspaces();
    if (mounted) {
      setState(() {
        _ws = ws; _members = members; _invites = invites; _workspaces = workspaces; _loading = false;
      });
    }
  }

  /// After changing the active workspace, rebuild the whole vault so RLS re-scopes everything.
  void _restartVault() {
    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute(builder: (_) => const VaultShell()),
      (r) => r.isFirst,
    );
  }

  Future<void> _switch(WorkspaceEntry w) async {
    if (w.active) return;
    await _repo.switchWorkspace(w.id);
    if (mounted) _restartVault();
  }

  Future<void> _createOrJoin({required bool join}) async {
    final slug = TextEditingController();
    final name = TextEditingController();
    final invite = TextEditingController();
    final handle = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(join ? 'Join workspace' : 'Create workspace'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: slug, decoration: const InputDecoration(labelText: 'Workspace code (slug)')),
          if (join)
            TextField(controller: invite, decoration: const InputDecoration(labelText: 'Invite code'))
          else
            TextField(controller: name, decoration: const InputDecoration(labelText: 'Workspace name')),
          TextField(controller: handle, decoration: const InputDecoration(labelText: 'Your handle')),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(join ? 'Join' : 'Create')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      if (join) {
        await _repo.joinWorkspace(slug: slug.text.trim(), invite: invite.text.trim(), handle: handle.text.trim());
      } else {
        await _repo.createWorkspace(slug: slug.text.trim(), name: name.text.trim(), handle: handle.text.trim());
      }
      if (mounted) _restartVault(); // the new workspace is now active
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Failed: $e')));
      }
    }
  }

  void _copy(String text, String label) {
    Clipboard.setData(ClipboardData(text: text));
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$label copied')));
  }

  Future<void> _createInvite() async {
    try {
      final code = await _repo.createInvite();
      await _load();
      if (!mounted) return;
      showDialog(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Invite created'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Share these with the person you want to add:'),
              const SizedBox(height: 12),
              Text('Workspace code: ${_ws?.slug ?? ''}'),
              Text('Invite code: $code', style: const TextStyle(fontWeight: FontWeight.bold)),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => _copy('Workspace: ${_ws?.slug}\nInvite: $code', 'Invite'),
              child: const Text('Copy'),
            ),
            FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('Done')),
          ],
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Failed: $e')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Workspace')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              children: [
                // Workspace identity.
                Card(
                  margin: const EdgeInsets.all(12),
                  child: ListTile(
                    leading: const CircleAvatar(child: Icon(Icons.workspaces_outline)),
                    title: Text(_ws?.name ?? 'Workspace'),
                    subtitle: Text('Code: ${_ws?.slug ?? '-'}'),
                    trailing: IconButton(
                      icon: const Icon(Icons.copy),
                      onPressed: _ws == null ? null : () => _copy(_ws!.slug, 'Workspace code'),
                    ),
                  ),
                ),

                _sectionHeader('My workspaces (${_workspaces.length})'),
                for (final w in _workspaces)
                  ListTile(
                    leading: Icon(w.active ? Icons.check_circle : Icons.workspaces_outline,
                        color: w.active ? Colors.tealAccent : null),
                    title: Text(w.name),
                    subtitle: Text('Code: ${w.slug}'),
                    trailing: w.active ? const Text('Active') : const Text('Switch'),
                    onTap: () => _switch(w),
                  ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  child: Row(children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () => _createOrJoin(join: false),
                        icon: const Icon(Icons.add),
                        label: const Text('Create'),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () => _createOrJoin(join: true),
                        icon: const Icon(Icons.login),
                        label: const Text('Join'),
                      ),
                    ),
                  ]),
                ),

                _sectionHeader('Members (${_members.length})'),
                for (final m in _members)
                  ListTile(
                    leading: CircleAvatar(child: Text(m.handle.isNotEmpty ? m.handle[0].toUpperCase() : '?')),
                    title: Text('@${m.handle}${m.isMe ? ' (you)' : ''}'),
                    subtitle: m.displayName == null ? null : Text(m.displayName!),
                  ),

                _sectionHeader('Invite codes'),
                if (_invites.isEmpty)
                  const Padding(
                    padding: EdgeInsets.all(16),
                    child: Text('No invites yet. Create one to add people to this workspace.'),
                  ),
                for (final inv in _invites)
                  ListTile(
                    leading: const Icon(Icons.vpn_key_outlined),
                    title: Text(inv.code),
                    subtitle: Text(inv.maxUses == null
                        ? 'Uses: ${inv.uses} • unlimited'
                        : 'Uses: ${inv.uses}/${inv.maxUses}'),
                    trailing: IconButton(
                      icon: const Icon(Icons.copy),
                      onPressed: () => _copy('Workspace: ${_ws?.slug}\nInvite: ${inv.code}', 'Invite'),
                    ),
                  ),
                const SizedBox(height: 80),
              ],
            ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _createInvite,
        icon: const Icon(Icons.add_link),
        label: const Text('Create invite'),
      ),
    );
  }

  Widget _sectionHeader(String s) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 18, 16, 6),
        child: Text(s, style: Theme.of(context).textTheme.labelLarge?.copyWith(color: Colors.tealAccent)),
      );
}
