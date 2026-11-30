import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/providers.dart';
import '../privacy/privacy_screen.dart';
import '../chat/models.dart';
import '../chat/new_chat_screen.dart';
import '../chat/new_group_screen.dart';
import '../chat/group_chat_screen.dart';
import '../chat/chat_screen.dart';
import '../calls/call_service.dart';
import '../calls/call_screen.dart';
import '../gallery/gallery_screen.dart';
import '../profile/user_avatar.dart';

/// Main app shell once signed in + onboarded. Chats / Calls / Settings.
class HomeShell extends ConsumerStatefulWidget {
  const HomeShell({super.key});
  @override
  ConsumerState<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends ConsumerState<HomeShell> {
  int _index = 0;
  CallService? _calls;

  static const _pages = [
    _ChatsTab(),
    _CallsTab(),
    GalleryScreen(),
    PrivacyScreen(),
  ];

  @override
  void initState() {
    super.initState();
    _calls = ref.read(callServiceProvider);
    _calls!.init();
    _calls!.state.addListener(_onCallState);
    // Process incoming group sender-key distributions as they arrive.
    ref.read(groupRepositoryProvider).startSkdmListener();
    // Self-heal: make sure our public key bundle is published (covers a prior failed publish).
    ref.read(authServiceProvider).ensureKeysIfOnboarded();
  }

  void _onCallState() {
    // Surface an incoming call full-screen.
    if (_calls!.state.value == CallState.ringing && mounted) {
      Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => CallScreen(service: _calls!, title: 'Incoming', incoming: true),
      ));
    }
  }

  @override
  void dispose() {
    _calls?.state.removeListener(_onCallState);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: AnimatedSwitcher(
        duration: const Duration(milliseconds: 280),
        switchInCurve: Curves.easeOutCubic,
        transitionBuilder: (child, anim) => FadeTransition(
          opacity: anim,
          child: SlideTransition(
            position: Tween(begin: const Offset(0, 0.03), end: Offset.zero).animate(anim),
            child: child,
          ),
        ),
        child: KeyedSubtree(key: ValueKey(_index), child: _pages[_index]),
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _index,
        onDestinationSelected: (i) => setState(() => _index = i),
        destinations: const [
          NavigationDestination(icon: Icon(Icons.chat_bubble_outline), label: 'Chats'),
          NavigationDestination(icon: Icon(Icons.call_outlined), label: 'Calls'),
          NavigationDestination(icon: Icon(Icons.photo_library_outlined), label: 'Gallery'),
          NavigationDestination(icon: Icon(Icons.lock_outline), label: 'Privacy'),
        ],
      ),
    );
  }
}

class _ChatsTab extends ConsumerStatefulWidget {
  const _ChatsTab();
  @override
  ConsumerState<_ChatsTab> createState() => _ChatsTabState();
}

class _ChatsTabState extends ConsumerState<_ChatsTab> {
  int _reloadKey = 0;
  void _reload() => setState(() => _reloadKey++);

  Future<void> _openDirect(Conversation c) async {
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    try {
      final peer = await ref.read(chatRepositoryProvider).conversationPeer(c.id);
      if (peer == null || peer.deviceId == null) {
        messenger.showSnackBar(const SnackBar(
          content: Text('Can’t open yet — the other person needs to open the app once.')));
        return;
      }
      navigator.push(MaterialPageRoute(
        builder: (_) => ChatScreen(
          conversationId: c.id,
          otherUserId: peer.userId,
          otherDeviceId: peer.deviceId!,
          title: '@${peer.handle}',
        ),
      ));
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('Could not open chat: $e')));
    }
  }

  Future<void> _delete(Conversation c) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete conversation?'),
        content: const Text('This removes the chat and its messages for everyone in it.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Delete')),
        ],
      ),
    );
    if (ok == true) {
      try {
        await ref.read(chatRepositoryProvider).deleteConversation(c.id);
        _reload();
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Delete failed: $e')));
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final repo = ref.watch(chatRepositoryProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('Chats')),
      body: FutureBuilder<List<Conversation>>(
        key: ValueKey(_reloadKey),
        future: repo.listConversations(),
        builder: (context, snap) {
          if (!snap.hasData) return const Center(child: CircularProgressIndicator());
          final convs = snap.data!;
          if (convs.isEmpty) {
            return const Center(child: Text('No conversations yet. Tap + to start one.'));
          }
          return ListView.builder(
            itemCount: convs.length,
            itemBuilder: (_, i) {
              final c = convs[i];
              if (c.isGroup) {
                return ListTile(
                  leading: const UserAvatar(userId: '', isGroup: true),
                  title: const Text('Group'),
                  subtitle: Text('Encrypted • ${c.createdAt.toLocal().toString().substring(0, 16)}'),
                  onTap: () {
                    Navigator.of(context).push(MaterialPageRoute(
                        builder: (_) => GroupChatScreen(conversationId: c.id, title: 'Group')));
                  },
                  onLongPress: () => _delete(c),
                );
              }
              return FutureBuilder(
                future: repo.conversationPeer(c.id),
                builder: (_, s) {
                  final peer = s.data;
                  final handle = peer == null ? 'Chat' : '@${peer.handle}';
                  return ListTile(
                    leading: peer == null
                        ? const UserAvatar(userId: '')
                        : UserAvatar(userId: peer.userId, fallbackLabel: peer.handle),
                    title: Text(handle),
                    subtitle: Text(
                        'Encrypted • ${c.createdAt.toLocal().toString().substring(0, 16)}'),
                    onTap: () => _openDirect(c),
                    onLongPress: () => _delete(c),
                  );
                },
              );
            },
          );
        },
      ),
      floatingActionButton: Builder(
        builder: (ctx) => FloatingActionButton(
          onPressed: () => showModalBottomSheet<void>(
            context: ctx,
            builder: (_) => SafeArea(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ListTile(
                    leading: const Icon(Icons.person_add),
                    title: const Text('New chat'),
                    onTap: () {
                      Navigator.of(ctx).pop();
                      Navigator.of(context)
                          .push(MaterialPageRoute(builder: (_) => const NewChatScreen()))
                          .then((_) => _reload());
                    },
                  ),
                  ListTile(
                    leading: const Icon(Icons.group_add),
                    title: const Text('New group'),
                    onTap: () {
                      Navigator.of(ctx).pop();
                      Navigator.of(context)
                          .push(MaterialPageRoute(builder: (_) => const NewGroupScreen()))
                          .then((_) => _reload());
                    },
                  ),
                ],
              ),
            ),
          ),
          child: const Icon(Icons.edit),
        ),
      ),
    );
  }
}

class _CallsTab extends StatelessWidget {
  const _CallsTab();
  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Calls')),
        body: const Center(
          child: Padding(
            padding: EdgeInsets.all(24),
            child: Text(
              'Start an encrypted call from inside a chat (phone / video icons). '
              'Incoming calls ring here automatically.',
              textAlign: TextAlign.center,
            ),
          ),
        ),
      );
}
