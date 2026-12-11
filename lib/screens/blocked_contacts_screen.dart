import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../core/services/settings_store.dart';
import '../core/storage/chat_repository.dart';
import '../core/webrtc/directory_service.dart';
import '../models/peer.dart';
import '../theme/app_colors.dart';
import '../theme/app_text.dart';
import '../widgets/hairline.dart';
import '../widgets/rows.dart';

/// Blocked Contacts — peers you have blocked. Blocking is LOCAL-ONLY:
/// the peer is not notified, but ChatController drops their envelopes
/// and their chats are hidden from the chat list until unblocked.
class BlockedContactsScreen extends StatefulWidget {
  const BlockedContactsScreen({super.key});

  @override
  State<BlockedContactsScreen> createState() => _BlockedContactsScreenState();
}

class _BlockedContactsScreenState extends State<BlockedContactsScreen> {
  List<Map<String, dynamic>> _convs = const [];
  StreamSubscription<void>? _repoSub;

  @override
  void initState() {
    super.initState();
    _load();
    SettingsStore.instance.addListener(_onStore);
    _repoSub = ChatRepository.instance.changes.listen((_) => _load());
  }

  void _onStore() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _repoSub?.cancel();
    SettingsStore.instance.removeListener(_onStore);
    super.dispose();
  }

  Future<void> _load() async {
    final rows = await ChatRepository.instance.conversations();
    if (mounted) setState(() => _convs = rows);
  }

  Peer _peerFor(Map<String, String> info, String uid) => Peer(
    id: uid,
    name: info['name']?.isNotEmpty == true ? info['name']! : 'Peer',
    handle: info['handle']?.isNotEmpty == true ? info['handle']! : '@$uid',
    status: PeerStatus.offline,
    avatarColor: DirectoryService.avatarColorFor(uid),
  );

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final store = SettingsStore.instance;
    final blocked = store.blockedPeers;

    // Peers available to block: everyone we have a conversation with
    // who isn't already blocked.
    final blockable = _convs
        .where((c) => !blocked.containsKey(c['peer_uid'] as String))
        .toList();

    return Scaffold(
      appBar: TopBar(
        title: 'Blocked Contacts',
        leading: IconButton(
          icon: Icon(Icons.arrow_back, color: p.ink),
          onPressed: () => Navigator.of(context).pop(),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 32),
        children: [
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: HairlineCard(
              color: p.accentSoft,
              child: Row(
                children: [
                  Icon(Icons.block_outlined, color: p.accent, size: 20),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      'Blocked peers cannot message or call you. '
                      'They are not notified — blocking is private '
                      'to your device.',
                      style: AppText.caption(context)
                          .copyWith(color: p.accent, height: 1.5),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 20),

          if (blocked.isNotEmpty) ...[
            const SectionLabel('Blocked'),
            GroupedCard(
              children: [
                for (final e in blocked.entries)
                  SettingsRow(
                    icon: Icons.person_off_outlined,
                    title: _peerFor(e.value, e.key).name,
                    subtitle: _peerFor(e.value, e.key).handle,
                    trailing: TextButton(
                      onPressed: () => store.unblockPeer(e.key),
                      child: const Text('Unblock'),
                    ),
                    showChevron: false,
                  ),
              ],
            ),
            const SizedBox(height: 20),
          ],

          const SectionLabel('Block a peer'),
          if (blockable.isEmpty)
            Padding(
              padding: const EdgeInsets.all(32),
              child: Center(
                child: Text(
                  'No conversations to block — message a peer first.',
                  style: AppText.bodySecondary(context),
                  textAlign: TextAlign.center,
                ),
              ),
            )
          else
            GroupedCard(
              children: [
                for (final c in blockable)
                  Builder(
                    builder: (context) {
                      final uid = c['peer_uid'] as String;
                      final peer = Peer(
                        id: uid,
                        name: c['peer_name'] as String? ?? 'Peer',
                        handle:
                            (c['peer_handle'] as String?)?.isNotEmpty == true
                            ? c['peer_handle'] as String
                            : '@$uid',
                        status: PeerStatus.offline,
                        avatarColor: DirectoryService.avatarColorFor(uid),
                      );
                      return SettingsRow(
                        icon: Icons.block,
                        title: peer.name,
                        subtitle: peer.handle,
                        trailing: TextButton(
                          onPressed: () => store.blockPeer(
                            uid,
                            name: peer.name,
                            handle: peer.handle,
                          ),
                          child: const Text('Block'),
                        ),
                        showChevron: false,
                      );
                    },
                  ),
              ],
            ),
        ],
      ),
    );
  }
}
