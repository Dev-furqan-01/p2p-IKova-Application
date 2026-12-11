import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../core/services/chat_controller.dart';
import '../core/services/session_service.dart';
import '../core/services/settings_store.dart';
import '../core/storage/chat_repository.dart';
import '../core/webrtc/directory_service.dart';
import '../models/peer.dart';
import '../theme/app_colors.dart';
import '../theme/app_text.dart';
import '../widgets/app_logo.dart';
import '../widgets/avatar.dart';
import '../widgets/hairline.dart';
import 'chat_screen.dart';
import 'contacts_screen.dart';
import 'profile_screen.dart';
import 'settings_screen.dart';

/// Home / Chat List — real conversations from the local database.
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, this.initialTab = 0});

  final int initialTab;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  late int _tab = widget.initialTab;
  final _searchController = TextEditingController();
  final _searchFocus = FocusNode();
  final _cc = ChatController.instance;
  String _query = '';
  String _keyId = '';
  List<Map<String, dynamic>> _rows = const [];
  StreamSubscription<void>? _repoSub;

  static final _me = Peer(
    id: 'me',
    name: 'You',
    handle: '',
    status: PeerStatus.online,
    avatarColor: const Color(0xFF254EDB),
    isVerified: true,
  );

  @override
  void initState() {
    super.initState();
    _load();
    _repoSub = ChatRepository.instance.changes.listen((_) => _load());
    _cc.addListener(_onCcUpdate);
  }

  void _onCcUpdate() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _repoSub?.cancel();
    _cc.removeListener(_onCcUpdate);
    _searchController.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final uid = SessionService.instance.uid;
    if (uid != null && _keyId.isEmpty) {
      _keyId = DirectoryService.keyIdOf(uid);
    }
    final rows = await ChatRepository.instance.conversations();
    // Start presence watches for every conversation peer so online
    // dots and the chat header reflect the live Firestore presence doc.
    for (final r in rows) {
      _cc.watchPresence(r['peer_uid'] as String);
    }
    if (mounted) setState(() => _rows = rows);
  }

  ChatPreview _toPreview(Map<String, dynamic> r) {
    final uid = r['peer_uid'] as String;
    final at = r['last_msg_at'] as int? ?? 0;
    return ChatPreview(
      peer: Peer(
        id: uid,
        name: r['peer_name'] as String? ?? 'Peer',
        handle: r['peer_handle'] as String? ?? '@$uid',
        status: _cc.isPeerOnline(uid) ? PeerStatus.online : PeerStatus.offline,
        avatarColor: DirectoryService.avatarColorFor(uid),
        isVerified: true,
      ),
      lastMessage: r['last_preview'] as String? ?? '',
      timestamp: _fmtTime(at),
      unread: r['unread'] as int? ?? 0,
      isTyping: _cc.isTyping(uid),
      isMuted: r['muted'] == 1,
      isPinned: r['pinned'] == 1,
      isArchived: r['archived'] == 1,
    );
  }

  static String _fmtTime(int ms) {
    if (ms == 0) return '';
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    final now = DateTime.now();
    final hh = d.hour.toString().padLeft(2, '0');
    final mm = d.minute.toString().padLeft(2, '0');
    if (d.year == now.year && d.month == now.month && d.day == now.day) {
      return '$hh:$mm';
    }
    return '${d.day}/${d.month}';
  }

  /// Visible chats: archived and blocked peers are hidden; pinned
  /// conversations sort first, then by recency.
  List<ChatPreview> get _visibleChats {
    final q = _query.trim().toLowerCase();
    final blocked = SettingsStore.instance.blockedPeers;
    var list = _rows
        .where(
          (r) =>
              r['archived'] != 1 &&
              !blocked.containsKey(r['peer_uid'] as String),
        )
        .map(_toPreview)
        .toList();
    // Partition instead of sort — List.sort isn't stable, so a
    // comparator returning 0 for equal pins could scramble recency.
    // Repository order (last_msg_at DESC) is preserved within each group.
    final pinned = list.where((c) => c.isPinned).toList();
    final rest = list.where((c) => !c.isPinned).toList();
    list = [...pinned, ...rest];
    if (q.isEmpty) return list;
    return list
        .where(
          (c) =>
              c.peer.name.toLowerCase().contains(q) ||
              c.peer.handle.toLowerCase().contains(q) ||
              c.lastMessage.toLowerCase().contains(q),
        )
        .toList();
  }

  /// Archived conversations (still searchable nowhere — separate sheet).
  List<ChatPreview> get _archivedChats =>
      _rows.where((r) => r['archived'] == 1).map(_toPreview).toList();

  List<Peer> get _activePeers => _rows
      .where((r) => r['archived'] != 1)
      .take(6)
      .map(
        (r) => Peer(
          id: r['peer_uid'] as String,
          name: r['peer_name'] as String? ?? 'Peer',
          handle: r['peer_handle'] as String? ?? '',
          status: _cc.isPeerOnline(r['peer_uid'] as String)
              ? PeerStatus.online
              : PeerStatus.offline,
          avatarColor: DirectoryService.avatarColorFor(r['peer_uid'] as String),
          isVerified: true,
        ),
      )
      .toList();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: IndexedStack(
        index: _tab,
        children: [
          _ChatsTab(
            searchController: _searchController,
            keyId: _keyId,
            searchFocus: _searchFocus,
            query: _query,
            onQueryChanged: (v) => setState(() => _query = v),
            onNewChat: () => setState(() => _tab = 1),
            chats: _visibleChats,
            archivedChats: _archivedChats,
            activePeers: _activePeers,
            me: _me,
          ),
          const ContactsScreen(),
          const SettingsScreen(),
        ],
      ),
      bottomNavigationBar: _BottomNav(
        current: _tab,
        onSelect: (i) => setState(() => _tab = i),
        onNewChat: () => setState(() => _tab = 1),
      ),
    );
  }
}

class _ChatsTab extends StatelessWidget {
  const _ChatsTab({
    required this.searchController,
    required this.keyId,
    required this.searchFocus,
    required this.query,
    required this.onQueryChanged,
    required this.onNewChat,
    required this.chats,
    required this.archivedChats,
    required this.activePeers,
    required this.me,
  });

  final TextEditingController searchController;
  final String keyId;
  final FocusNode searchFocus;
  final String query;
  final ValueChanged<String> onQueryChanged;
  final VoidCallback onNewChat;
  final List<ChatPreview> chats;
  final List<ChatPreview> archivedChats;
  final List<Peer> activePeers;
  final Peer me;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);

    return SafeArea(
      bottom: false,
      child: Column(
        children: [
          // Header: logo + search + avatar
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 12, 4),
            child: Row(
              children: [
                const AppLogo(size: 34),
                const SizedBox(width: 10),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('iKova', style: AppText.title(context)),
                    if (keyId.isNotEmpty)
                      Text(
                        'Verified · $keyId',
                        style: AppText.caption(context).copyWith(
                          fontSize: 10,
                          color: p.accent,
                        ),
                      ),
                  ],
                ),
                const Spacer(),
                IconButton(
                  tooltip: 'Search',
                  onPressed: () => searchFocus.requestFocus(),
                  icon: Icon(Icons.search, color: p.ink),
                ),
                GestureDetector(
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute(builder: (_) => const ProfileScreen()),
                  ),
                  child: PeerAvatar(peer: me, size: 36),
                ),
              ],
            ),
          ),
          // Search bar
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
            child: TextField(
              controller: searchController,
              focusNode: searchFocus,
              onChanged: onQueryChanged,
              decoration: InputDecoration(
                hintText: 'Search chats, peers, messages…',
                prefixIcon: const Icon(Icons.search, size: 20),
                suffixIcon: query.isNotEmpty
                    ? IconButton(
                        icon: const Icon(Icons.close, size: 18),
                        onPressed: () {
                          searchController.clear();
                          onQueryChanged('');
                        },
                      )
                    : null,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 18,
                  vertical: 12,
                ),
              ),
            ),
          ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.only(bottom: 96),
              children: [
                // Active peers strip
                SizedBox(
                  height: 96,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    children: [
                      for (final peer in activePeers) _ActivePeer(peer: peer),
                      _AddPeerButton(onTap: onNewChat),
                    ],
                  ),
                ),
                const SectionLabel('Messages'),
                if (chats.isEmpty)
                  Padding(
                    padding: const EdgeInsets.all(40),
                    child: Center(
                      child: Text(
                        'No chats match your search.',
                        style: AppText.bodySecondary(context),
                      ),
                    ),
                  )
                else
                  for (final chat in chats) _ChatRow(chat: chat),
                if (archivedChats.isNotEmpty)
                  _ArchivedRow(
                    count: archivedChats.length,
                    chats: archivedChats,
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ActivePeer extends StatelessWidget {
  const _ActivePeer({required this.peer});

  final Peer peer;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
      child: GestureDetector(
        onTap: () {
          ChatController.instance.registerPeer(peer);
          Navigator.of(context)
              .push(MaterialPageRoute(builder: (_) => ChatScreen(peer: peer)));
        },
        child: Column(
          children: [
            PeerAvatar(peer: peer, size: 52, showVerified: false),
            const SizedBox(height: 6),
            SizedBox(
              width: 60,
              child: Text(
                peer.name.split(' ').first,
                style: AppText.caption(context),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _AddPeerButton extends StatelessWidget {
  const _AddPeerButton({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
      child: GestureDetector(
        onTap: onTap,
        child: Column(
          children: [
            Container(
              width: 52,
              height: 52,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(color: p.hairlineStrong),
              ),
              child: Icon(Icons.add, color: p.inkSecondary, size: 22),
            ),
            const SizedBox(height: 6),
            SizedBox(
              width: 60,
              child: Text(
                'New',
                style: AppText.caption(context),
                textAlign: TextAlign.center,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// "Archived chats (n)" row → sheet listing archived conversations with
/// open / unarchive actions.
class _ArchivedRow extends StatelessWidget {
  const _ArchivedRow({required this.count, required this.chats});

  final int count;
  final List<ChatPreview> chats;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return InkWell(
      onTap: () => _showArchived(context),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
        child: Row(
          children: [
            Icon(Icons.archive_outlined, size: 20, color: p.inkSecondary),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                'Archived chats ($count)',
                style: AppText.body(context).copyWith(color: p.inkSecondary),
              ),
            ),
            Icon(Icons.chevron_right, size: 18, color: p.inkSecondary),
          ],
        ),
      ),
    );
  }

  void _showArchived(BuildContext context) {
    showModalBottomSheet(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text('Archived chats', style: AppText.headline(ctx)),
            ),
            for (final chat in chats)
              ListTile(
                leading: PeerAvatar(peer: chat.peer, size: 40),
                title: Text(
                  chat.peer.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(
                  chat.lastMessage,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: TextButton(
                  onPressed: () {
                    Navigator.pop(ctx);
                    unawaited(ChatController.instance.unarchive(chat.peer.id));
                  },
                  child: const Text('Unarchive'),
                ),
                onTap: () {
                  Navigator.pop(ctx);
                  ChatController.instance.registerPeer(chat.peer);
                  Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => ChatScreen(peer: chat.peer),
                    ),
                  );
                },
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }
}

class _ChatRow extends StatelessWidget {
  const _ChatRow({required this.chat});

  final ChatPreview chat;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);

    return Dismissible(
      key: ValueKey(chat.peer.id),
      background: _SwipeAction(
        icon: Icons.notifications_off_outlined,
        label: 'Mute',
        color: p.inkSecondary,
        alignment: Alignment.centerLeft,
      ),
      secondaryBackground: _SwipeAction(
        icon: Icons.archive_outlined,
        label: 'Archive',
        color: p.accent,
        alignment: Alignment.centerRight,
      ),
      confirmDismiss: (direction) async {
        final cc = ChatController.instance;
        if (direction == DismissDirection.startToEnd) {
          // Mute — toggle and keep the row.
          await cc.toggleMute(chat.peer.id);
          if (context.mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  '${cc.isMuted(chat.peer.id) ? 'Muted' : 'Unmuted'} ${chat.peer.name}',
                ),
              ),
            );
          }
          return false;
        }
        // Archive — hide the row for real.
        await cc.toggleArchive(chat.peer.id);
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Archived ${chat.peer.name}'),
              action: SnackBarAction(
                label: 'Undo',
                onPressed: () => unawaited(cc.unarchive(chat.peer.id)),
              ),
            ),
          );
        }
        return true;
      },
      child: InkWell(
        onTap: () => Navigator.of(
          context,
        ).push(MaterialPageRoute(builder: (_) => ChatScreen(peer: chat.peer))),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
          child: Row(
            children: [
              PeerAvatar(peer: chat.peer, size: 50),
              const SizedBox(width: 13),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            chat.peer.name,
                            style: AppText.headline(context).copyWith(
                              fontWeight: chat.unread > 0
                                  ? FontWeight.w700
                                  : FontWeight.w600,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (chat.isPinned)
                          Padding(
                            padding: const EdgeInsets.only(right: 6),
                            child: Icon(
                              Icons.push_pin,
                              size: 14,
                              color: p.inkSecondary,
                            ),
                          ),
                        Text(
                          chat.timestamp,
                          style: AppText.mono(
                            context,
                            size: 11,
                            color: chat.unread > 0 ? p.accent : p.inkSecondary,
                            weight: chat.unread > 0
                                ? FontWeight.w600
                                : FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    Row(
                      children: [
                        Expanded(
                          child: chat.isTyping
                              ? Text(
                                  'typing…',
                                  style: AppText.bodySecondary(context)
                                      .copyWith(
                                        color: p.accent,
                                        fontStyle: FontStyle.italic,
                                      ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                )
                              : Text(
                                  chat.lastMessage,
                                  style: AppText.bodySecondary(context)
                                      .copyWith(
                                        color: chat.unread > 0
                                            ? p.ink
                                            : p.inkSecondary,
                                        fontWeight: chat.unread > 0
                                            ? FontWeight.w500
                                            : FontWeight.w400,
                                      ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                        ),
                        if (chat.unread > 0) ...[
                          const SizedBox(width: 8),
                          Container(
                            constraints: const BoxConstraints(minWidth: 20),
                            height: 20,
                            padding: const EdgeInsets.symmetric(horizontal: 6),
                            decoration: BoxDecoration(
                              color: p.accent,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            alignment: Alignment.center,
                            child: Text(
                              chat.unread > 99 ? '99+' : '${chat.unread}',
                              style: AppText.mono(
                                context,
                                size: 11,
                                color: Colors.white,
                                weight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ] else if (chat.isMuted)
                          Icon(
                            Icons.notifications_off_outlined,
                            size: 15,
                            color: p.inkSecondary,
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SwipeAction extends StatelessWidget {
  const _SwipeAction({
    required this.icon,
    required this.label,
    required this.color,
    required this.alignment,
  });

  final IconData icon;
  final String label;
  final Color color;
  final Alignment alignment;

  @override
  Widget build(BuildContext context) {
    return Container(
      color: color,
      alignment: alignment,
      padding: const EdgeInsets.symmetric(horizontal: 24),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, color: Colors.white, size: 20),
          const SizedBox(width: 8),
          Text(
            label,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 13,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

class _BottomNav extends StatelessWidget {
  const _BottomNav({
    required this.current,
    required this.onSelect,
    required this.onNewChat,
  });

  final int current;
  final ValueChanged<int> onSelect;
  final VoidCallback onNewChat;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Container(
      decoration: BoxDecoration(
        color: p.card,
        border: Border(top: BorderSide(color: p.hairline)),
      ),
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: 62,
          child: Row(
            children: [
              _NavItem(
                icon: Icons.chat_bubble_outline,
                activeIcon: Icons.chat_bubble,
                label: 'Chats',
                selected: current == 0,
                onTap: () => onSelect(0),
              ),
              _NavItem(
                icon: Icons.people_outline,
                activeIcon: Icons.people,
                label: 'Contacts',
                selected: current == 1,
                onTap: () => onSelect(1),
              ),
              _NavItem(
                icon: Icons.settings_outlined,
                activeIcon: Icons.settings,
                label: 'Settings',
                selected: current == 2,
                onTap: () => onSelect(2),
              ),
              // New Chat action
              SizedBox(
                width: 76,
                child: Center(
                  child: GestureDetector(
                    onTap: onNewChat,
                    child: Container(
                      width: 46,
                      height: 46,
                      decoration: BoxDecoration(
                        color: p.accent,
                        shape: BoxShape.circle,
                        boxShadow: [
                          BoxShadow(
                            color: p.accent.withValues(alpha: 0.25),
                            blurRadius: 12,
                            offset: const Offset(0, 4),
                          ),
                        ],
                      ),
                      child: const Icon(
                        Icons.edit_outlined,
                        color: Colors.white,
                        size: 21,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _NavItem extends StatelessWidget {
  const _NavItem({
    required this.icon,
    required this.activeIcon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final IconData icon;
  final IconData activeIcon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Expanded(
      child: InkWell(
        onTap: onTap,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              selected ? activeIcon : icon,
              size: 22,
              color: selected ? p.accent : p.inkSecondary,
            ),
            const SizedBox(height: 3),
            Text(
              label,
              style: AppText.caption(context).copyWith(
                color: selected ? p.accent : p.inkSecondary,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
