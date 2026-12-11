import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../core/services/chat_controller.dart';
import '../core/storage/chat_repository.dart';
import '../core/webrtc/directory_service.dart';
import '../models/peer.dart';
import '../theme/app_colors.dart';
import '../theme/app_text.dart';
import '../widgets/avatar.dart';
import '../widgets/hairline.dart';
import 'chat_screen.dart';
import 'qr_scan_screen.dart';

/// Contacts — real peer directory search, known conversations,
/// add-by-handle.
class ContactsScreen extends StatefulWidget {
  const ContactsScreen({super.key});

  @override
  State<ContactsScreen> createState() => _ContactsScreenState();
}

class _ContactsScreenState extends State<ContactsScreen> {
  final _searchController = TextEditingController();
  final _cc = ChatController.instance;
  Timer? _debounce;
  String _query = '';
  List<Peer> _results = const [];
  List<Peer> _known = const [];
  bool _searching = false;

  StreamSubscription<void>? _repoSub;

  @override
  void initState() {
    super.initState();
    _loadKnown();
    _cc.addListener(_onCc);
    _repoSub = ChatRepository.instance.changes.listen((_) => _loadKnown());
  }

  void _onCc() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _repoSub?.cancel();
    _cc.removeListener(_onCc);
    _searchController.dispose();
    super.dispose();
  }

  /// Peers we already have conversations with.
  Future<void> _loadKnown() async {
    final rows = await ChatRepository.instance.conversations();
    final peers = <Peer>[];
    for (final r in rows) {
      final uid = r['peer_uid'] as String;
      _cc.watchPresence(uid);
      peers.add(
        Peer(
          id: uid,
          name: r['peer_name'] as String? ?? 'Peer',
          handle: r['peer_handle'] as String? ?? '@$uid',
          status: _cc.isPeerOnline(uid)
              ? PeerStatus.online
              : PeerStatus.offline,
          avatarColor: DirectoryService.avatarColorFor(uid),
          isVerified: true,
        ),
      );
    }
    if (mounted) setState(() => _known = peers);
  }

  void _onQuery(String v) {
    _query = v;
    _debounce?.cancel();
    if (v.trim().isEmpty) {
      setState(() {
        _results = const [];
        _searching = false;
      });
      return;
    }
    setState(() => _searching = true);
    _debounce = Timer(const Duration(milliseconds: 350), () async {
      try {
        final found = await DirectoryService.instance.search(v);
        if (mounted && _query == v) {
          setState(() {
            _results = found;
            _searching = false;
          });
        }
      } catch (_) {
        if (mounted) setState(() => _searching = false);
      }
    });
  }

  List<Peer> get _visible => _query.trim().isEmpty ? _known : _results;

  /// Peers with a local conversation — only these can be deleted;
  /// directory search hits aren't contacts yet.
  Set<String> get _knownIds => _known.map((p) => p.id).toSet();

  void _confirmDelete(Peer peer) {
    final p = Palette.of(context);
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Delete ${peer.name}?', style: AppText.headline(ctx)),
        content: Text(
          'Removes this contact and all chat history, media and queued '
          'messages from your device. The peer is not blocked — they can '
          'still message you, and you can re-add them by handle.',
          style: AppText.bodySecondary(ctx),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: p.danger),
            onPressed: () {
              Navigator.pop(ctx);
              unawaited(_cc.deleteContact(peer.id));
            },
            child: const Text('Delete'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final verified = _visible.where((e) => e.isVerified).toList();
    final others = _visible.where((e) => !e.isVerified).toList();

    return SafeArea(
      bottom: false,
      child: Column(
        children: [
          // Header
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 12, 4),
            child: Row(
              children: [
                Text('Contacts', style: AppText.title(context)),
                const Spacer(),
                IconButton(
                  tooltip: 'Add contact',
                  onPressed: () => _showAddSheet(context),
                  icon: Icon(Icons.person_add_alt_1, color: p.ink),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
            child: TextField(
              controller: _searchController,
              onChanged: _onQuery,
              decoration: InputDecoration(
                hintText: 'Search peers…',
                prefixIcon: _searching
                    ? const Padding(
                        padding: EdgeInsets.all(12),
                        child: SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                      )
                    : const Icon(Icons.search, size: 20),
                suffixIcon: _query.isNotEmpty
                    ? IconButton(
                        icon: const Icon(Icons.close, size: 18),
                        onPressed: () {
                          _searchController.clear();
                          _onQuery('');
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
                // Fingerprint verification card
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
                  child: HairlineCard(
                    color: p.accentSoft,
                    child: Row(
                      children: [
                        Icon(Icons.fingerprint, color: p.accent, size: 26),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Peer Connections',
                                style: AppText.headline(context)
                                    .copyWith(color: p.accent, fontSize: 14),
                              ),
                              Text(
                                'Verify safety numbers before '
                                'sharing sensitive files.',
                                style: AppText.caption(context)
                                    .copyWith(color: p.accent),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ],
                          ),
                        ),
                        Icon(Icons.chevron_right, color: p.accent, size: 20),
                      ],
                    ),
                  ),
                ),
                if (verified.isNotEmpty) ...[
                  SectionLabel(
                    _query.trim().isEmpty ? 'Your Peers' : 'Search Results',
                  ),
                  for (final peer in verified)
                    _ContactRow(
                      peer: peer,
                      verified: true,
                      onDelete: _knownIds.contains(peer.id)
                          ? () => _confirmDelete(peer)
                          : null,
                    ),
                ],
                if (others.isNotEmpty) ...[
                  const SectionLabel('All Peers'),
                  for (final peer in others)
                    _ContactRow(peer: peer, verified: false),
                ],
                if (_visible.isEmpty && !_searching)
                  Padding(
                    padding: const EdgeInsets.all(40),
                    child: Center(
                      child: Text(
                        _query.trim().isEmpty
                            ? 'No conversations yet — find a peer by handle.'
                            : 'No peers match "$_query".',
                        style: AppText.bodySecondary(context),
                        textAlign: TextAlign.center,
                      ),
                    ),
                  ),
                const SizedBox(height: 24),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: SecondaryButton(
                    label: 'Add Contact',
                    icon: Icons.qr_code_scanner,
                    onPressed: () => _showAddSheet(context),
                  ),
                ),
                const SizedBox(height: 24),
              ],
            ),
          ),
        ],
      ),
    );
  }

  void _openChat(Peer peer) {
    _cc.registerPeer(peer);
    Navigator.of(context)
        .push(MaterialPageRoute(builder: (_) => ChatScreen(peer: peer)));
  }

  /// Push the camera scanner; a scanned invite/link resolves through
  /// the same handle lookup as manual entry.
  Future<void> _scanQr() async {
    final raw = await Navigator.of(context)
        .push<String>(MaterialPageRoute(builder: (_) => const QrScanScreen()));
    if (raw == null || !mounted) return;
    var input = DirectoryService.handleFromInput(raw);
    if (input == null) return;
    try {
      final peer = await DirectoryService.instance.lookupByHandle(input);
      if (!mounted) return;
      if (peer == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('No peer found with that handle')),
        );
        return;
      }
      _openChat(peer);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Lookup failed: $e')));
      }
    }
  }

  void _showAddSheet(BuildContext context) {
    final p = Palette.of(context);
    showModalBottomSheet(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text('Add a peer', style: AppText.headline(ctx)),
            ),
            ListTile(
              leading: Icon(Icons.qr_code_scanner, color: p.accent),
              title: const Text('Scan identity QR'),
              subtitle: const Text('Scan a peer\'s QR invite'),
              onTap: () {
                Navigator.pop(ctx);
                _scanQr();
              },
            ),
            ListTile(
              leading: Icon(Icons.alternate_email, color: p.accent),
              title: const Text('Find by handle or Peer ID'),
              subtitle: const Text('@handle from the peer directory'),
              onTap: () {
                Navigator.pop(ctx);
                _showHandleDialog(context);
              },
            ),
            const SizedBox(height: 12),
          ],
        ),
      ),
    );
  }

  void _showHandleDialog(BuildContext context) {
    final ctrl = TextEditingController();
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Find by handle'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          autocorrect: false,
          textCapitalization: TextCapitalization.none,
          decoration: const InputDecoration(hintText: '@handle'),
          onSubmitted: (_) => _lookup(ctrl.text, ctx),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => _lookup(ctrl.text, ctx),
            child: const Text('Find'),
          ),
        ],
      ),
    );
  }

  /// Accepts a raw @handle OR a shared invite link
  /// (`ikova://add?handle=@xxx&uid=...`).
  Future<void> _lookup(String raw, BuildContext ctx) async {
    Navigator.pop(ctx);
    var input = DirectoryService.handleFromInput(raw);
    try {
      if (input == null) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Enter a @handle or invite link')),
          );
        }
        return;
      }
      final peer = await DirectoryService.instance.lookupByHandle(input);
      if (!mounted) return;
      if (peer == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('No peer found with that handle')),
        );
        return;
      }
      _openChat(peer);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Lookup failed: $e')));
      }
    }
  }
}

class _ContactRow extends StatelessWidget {
  const _ContactRow({
    required this.peer,
    required this.verified,
    this.onDelete,
  });

  final Peer peer;
  final bool verified;

  /// Non-null only for contacts with a local conversation — shows a
  /// delete affordance. Search-result rows pass null.
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return InkWell(
      onTap: () {
        ChatController.instance.registerPeer(peer);
        Navigator.of(context)
            .push(MaterialPageRoute(builder: (_) => ChatScreen(peer: peer)));
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 9),
        child: Row(
          children: [
            PeerAvatar(peer: peer, size: 46, showVerified: false),
            const SizedBox(width: 13),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          peer.name,
                          style: AppText.body(context)
                              .copyWith(fontWeight: FontWeight.w600),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (peer.isVerified) ...[
                        const SizedBox(width: 4),
                        Icon(Icons.verified, size: 15, color: p.accent),
                      ],
                    ],
                  ),
                  const SizedBox(height: 2),
                  Row(
                    children: [
                      StatusDot(
                        ChatController.instance.isPeerOnline(peer.id)
                            ? PeerStatus.online
                            : PeerStatus.offline,
                        size: 7,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          ChatController.instance.isPeerOnline(peer.id)
                              ? 'Online now'
                              : (peer.lastSeen ?? peer.handle),
                          style: AppText.caption(context),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            if (onDelete != null)
              IconButton(
                icon: Icon(Icons.delete_outline, size: 20, color: p.danger),
                tooltip: 'Delete contact',
                visualDensity: VisualDensity.compact,
                onPressed: onDelete,
              ),
            if (ChatController.instance.isPeerOnline(peer.id))
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                decoration: BoxDecoration(
                  color: p.accentSoft,
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  'Message',
                  style: AppText.caption(context).copyWith(color: p.accent),
                ),
              )
            else
              Icon(Icons.chevron_right, size: 18, color: p.inkSecondary),
          ],
        ),
      ),
    );
  }
}
