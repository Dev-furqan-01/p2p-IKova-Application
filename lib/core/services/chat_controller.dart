import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:crypto/crypto.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:libsignal/libsignal.dart';
import 'package:uuid/uuid.dart';

import '../crypto/signal_crypto_service.dart';
import '../../models/peer.dart';
import '../models/wire_envelope.dart';
import 'connectivity_service.dart';
import 'conversation_service.dart';
import '../storage/chat_repository.dart';
import '../storage/media_store.dart';
import '../webrtc/directory_service.dart';
import '../webrtc/key_directory_service.dart';
import '../webrtc/peer_session.dart';
import '../webrtc/presence_service.dart';
import '../webrtc/signaling_service.dart';
import 'settings_store.dart';

/// Orchestrates everything between the UI and the P2P stack:
///
///   UI → ChatController → SignalCryptoService (encrypt)
///      → WireEnvelope → PeerSession DataChannel → peer device
///      → SignalCryptoService (decrypt) → ChatRepository (SQLite)
///      → media_store (files) → UI
///
/// Firebase is touched ONLY for: auth uid, public key bundle fetch,
/// profile directory, signaling docs, presence. Messages and media
/// never touch Firebase.
class ChatController extends ChangeNotifier {
  ChatController._();
  static final ChatController instance = ChatController._();

  static const _uuid = Uuid();

  /// Max single-file size for P2P media — protects memory (chunks are
  /// buffered per transfer on the receiver) and matches typical chat apps.
  static const int maxFileBytes = 256 * 1024 * 1024; // 256 MiB

  /// Videos are capped much lower — must be strictly under 11 MB.
  static const int videoMaxBytes = 11 * 1024 * 1024;

  /// Incoming transfers with no chunk for this long are failed.
  static const _stalledAfter = Duration(seconds: 90);

  /// Pause chunk sending while the SCTP buffer exceeds this.
  static const _backpressureBytes = 512 * 1024;

  /// Whitelisted extensions per media family — anything else is rejected
  /// before a single byte is read.
  static const _allowedExts = {
    'image': {'jpg', 'jpeg', 'png', 'gif', 'webp', 'heic', 'heif', 'bmp'},
    'video': {'mp4', 'mov', 'm4v', 'webm', 'mkv', '3gp'},
    'audio': {'mp3', 'm4a', 'aac', 'ogg', 'wav', 'opus', 'flac'},
  };

  /// Max bytes allowed for [kind] — videos strictly under 11 MB,
  /// everything else up to 256 MiB. [inclusive] is false for videos so
  /// an exactly-11 MB file is rejected too.
  static int maxBytesForKind(String kind) =>
      kind == 'videos' ? videoMaxBytes : maxFileBytes;

  /// Classify + validate a picked file. Returns the media kind
  /// ('images'|'videos'|'audio'|'docs') or throws [ArgumentError].
  static String validateMediaFile(String name, int sizeBytes) {
    if (sizeBytes <= 0) {
      throw ArgumentError('Empty file: $name');
    }
    final ext = name.split('.').last.toLowerCase();
    var kind = 'docs';
    for (final e in _allowedExts['image']!) {
      if (ext == e) {
        kind = 'images';
        break;
      }
    }
    if (kind == 'docs') {
      for (final e in _allowedExts['video']!) {
        if (ext == e) {
          kind = 'videos';
          break;
        }
      }
    }
    if (kind == 'docs') {
      for (final e in _allowedExts['audio']!) {
        if (ext == e) {
          kind = 'audio';
          break;
        }
      }
    }
    final isVideo = kind == 'videos';
    final limit = maxBytesForKind(kind);
    if (isVideo ? sizeBytes >= limit : sizeBytes > limit) {
      throw ArgumentError(
        isVideo
            ? 'Video too large — must be under 11 MB '
                  '(${(sizeBytes / (1024 * 1024)).toStringAsFixed(1)} MB)'
            : 'File too large (${(sizeBytes / (1024 * 1024)).toStringAsFixed(0)} MB '
                  '> ${limit ~/ (1024 * 1024)} MB limit)',
      );
    }
    return kind;
  }

  String _uid = '';
  bool _started = false;

  final _sessions = <String, PeerSession>{};
  final _peers = <String, Peer>{};

  /// When each 'Peer xxxxxxxx' fallback stub was cached — stubs are
  /// retried after 60 s so a peer whose profile doc was briefly
  /// unavailable doesn't stay nameless for the whole session.
  final _peerStubAt = <String, DateTime>{};

  /// When each peer's profile doc was last fetched — real profiles are
  /// re-fetched once stale so renames propagate without a restart.
  final _peerFetchedAt = <String, DateTime>{};
  final _linkStates = <String, PeerLinkState>{};
  final _typing = <String, bool>{};
  final _openChats = <String>{};
  final _messages = <String, List<ChatMessage>>{};
  final _handledCalls = <String>{};

  /// Incoming call docs dropped because we were mid-handshake on another
  /// attempt — retried when the session frees up, so the caller's newest
  /// dial is never lost (each loss used to cost a full 60 s timeout).
  final _pendingCalls = <String, DocumentSnapshot<Map<String, dynamic>>>{};

  /// In-flight incoming media reassembly: transferId → state.
  final _incomingMedia = <String, _IncomingMedia>{};
  final _typingTimers = <String, Timer>{};

  /// Per-peer envelope processing tails. Handlers are async (decrypt +
  /// SQLite), and the DataChannel delivers media-meta immediately followed
  /// by media-chunk — without serialization the chunks arrive while meta
  /// is still being written and get dropped as "unknown transfer".
  final _envTails = <String, Future<void>>{};

  /// Live presence per peer uid — fed by PresenceService.watchOnline.
  /// UI reads [isPeerOnline]; unknown peers default to offline.
  final _presenceSubs = <String, StreamSubscription<bool>>{};
  final peerOnline = <String, bool>{};

  /// Peers we're allowed to dial proactively: existing conversations,
  /// registered contacts, and peers that signaled us. Capped so we
  /// never open a DataChannel to every online user indiscriminately.
  static const _maxProactivePeers = 6;
  final _eligiblePeers = <String>{};

  // ------------------------------------------------------------------
  // Firestore COORDINATION only (chats/{chatId})
  // ------------------------------------------------------------------
  //
  // Message CONTENT never touches Firestore — text and media travel
  // exclusively over the WebRTC DataChannel. The chats doc exists only
  // for coordination: `members` (peer discovery) and `typing` flags.
  // There are deliberately NO per-conversation doc listeners anymore.

  /// Peers with a pending-text retry already in flight.
  final _retryingTexts = <String>{};

  /// Per-peer conversation flags mirrored from SQLite — mute/archive/
  /// pin. Loaded lazily per peer, kept in sync by the toggle methods.
  final _convMuted = <String, bool>{};
  final _convArchived = <String, bool>{};
  final _convPinned = <String, bool>{};
  final _metaLoaded = <String>{};

  /// Chat docs where we've already ensured the server-side chat exists.
  final _fsChatsReady = <String>{};

  /// Last typing flag we wrote per peer — dedupes composer keystrokes.
  final _lastTypingSent = <String, bool>{};

  /// Conversation uids we've already discovered locally — the chats
  /// query listener uses this to create stubs only once.
  final _knownConvUids = <String>{};

  /// Global listener on OUR chat docs — peer discovery + typing flags.
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>? _chatsSub;

  /// Live transfer progress keyed by message id (`media-<transferId>`).
  /// Present on both sender and receiver while a transfer is active.
  final _transfers = <String, MediaTransferProgress>{};
  final _transferPeers = <String, String>{};
  final _cancelled = <String>{};

  /// Sender-side media delivery watchdog: msgId → peerUid + timer.
  /// The receiver only receipts AFTER full reassembly, so a large file
  /// legitimately takes minutes — the timeout scales with size and is
  /// cancelled by any receipt (delivered/seen/failed).
  final _mediaAckPeers = <String, String>{};
  final _mediaAckTimers = <String, Timer>{};

  /// Sender-side auto-download handshake: transferId → completer that
  /// resolves on the receiver's media-ack (accept/decline) before any
  /// chunk bytes are streamed.
  final _mediaAckWaiters = <String, Completer<bool>>{};

  /// Receiver-side manual-download requests already sent — prevents a
  /// second tap from triggering a duplicate resend while the replayed
  /// meta is still in flight.
  final _dlRequests = <String>{};
  /// Outbox flush: per-uid reentrancy guard + self-rescheduling retry
  /// timer. Rows in backoff (next_retry_at in the future) aren't
  /// returned by outboxFor, so without a periodic re-flush a message
  /// queued during a connect race could wait forever.
  final _flushingOutbox = <String>{};
  final _outboxRetryTimers = <String, Timer>{};
  DateTime _lastTransferNotify = DateTime.fromMillisecondsSinceEpoch(0);
  Timer? _transferSweep;

  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>? _incomingCallsSub;
  AppLifecycleListener? _lifecycle;
  bool _wasOnline = true;

  // ------------------------------------------------------------------
  // Lifecycle
  // ------------------------------------------------------------------

  /// Call once after SessionService.registerOrLogin() succeeds.
  Future<void> start(String uid) async {
    if (_started && _uid == uid) return;
    _uid = uid;
    _started = true;
    _incomingCallsSub = SignalingService.instance.watchIncoming(uid).listen((
      snap,
    ) {
      for (final doc in snap.docChanges) {
        if (doc.type == DocumentChangeType.added) {
          unawaited(_handleIncomingCall(doc.doc));
        }
      }
    }, onError: (Object e) {
      // A denied/failed listener means this device can NEVER see calls —
      // surface it instead of silently going deaf.
      debugPrint('incoming-calls listener error: $e');
    });
    // Presence writes goOffline on clean exit; also re-announce online
    // in case a previous run was killed before it could.
    unawaited(PresenceService.instance.goOnline(uid));
    // Sweep stalled incoming transfers — a sender that dies mid-transfer
    // never sends a "cancel", so chunks just stop arriving.
    _transferSweep ??= Timer.periodic(
      const Duration(seconds: 30),
      (_) => _sweepStalledMedia(),
    );

    // Internet restore → kick every known peer session to re-dial.
    ConnectivityService.instance.addListener(_onConnectivity);
    _wasOnline = ConnectivityService.instance.isOnline;

    // App background→foreground: networks often change while suspended
    // (doze, Wi-Fi reassociation) — re-verify and re-dial on resume.
    _lifecycle?.dispose();
    _lifecycle = AppLifecycleListener(
      onResume: () {
        unawaited(ConnectivityService.instance.verifyNow());
        for (final s in _sessions.values) {
          unawaited(s.reconnect());
        }
        // Sessions slept while peers looked offline get another chance.
        for (final uid in _eligiblePeers) {
          if (peerOnline[uid] == true) _warmLink(uid);
        }
      },
    );

    // Clean up signaling docs leaked by crashed/killed sessions.
    unawaited(SignalingService.instance.sweepStale(uid));

    // Global chats listener — discovers NEW conversations (a peer we've
    // never talked to can message us first) and carries typing flags.
    // One subscription total; messages themselves are per-conversation.
    if (Firebase.apps.isNotEmpty) {
      _chatsSub = FirebaseFirestore.instance
          .collection('chats')
          .where('members', arrayContains: uid)
          .snapshots()
          .listen(
            _onChatsSnapshot,
            onError: (Object e) => debugPrint('chats listener error: $e'),
          );
    }

    // Seed eligible peers from existing conversations, then watch their
    // presence — a peer that is already online gets dialed immediately,
    // no message-send or chat-open required.
    unawaited(_seedProactivePeers());
  }

  /// Load conversations: peers with history become eligible for
  /// proactive P2P (first 6), and EVERY conversation gets a Firestore
  /// messages listener so texts arrive regardless of which chat is open.
  Future<void> _seedProactivePeers() async {
    try {
      final rows = await ChatRepository.instance.conversations();
      var i = 0;
      for (final r in rows) {
        final uid = r['peer_uid'] as String;
        _knownConvUids.add(uid);
        if (i < _maxProactivePeers) {
          _eligiblePeers.add(uid);
          watchPresence(uid);
        }
        i++;
      }
    } catch (_) {}
  }

  /// True while any peer session is mid-call-setup — the connectivity
  /// banner uses this to decide between "Reconnecting…" and "back online".
  bool get p2pBusy => _linkStates.values.any(
    (s) =>
        s == PeerLinkState.ringing ||
        s == PeerLinkState.connecting ||
        s == PeerLinkState.reconnecting,
  );

  void _onConnectivity() {
    final online = ConnectivityService.instance.isOnline;
    final restored = online && !_wasOnline;
    _wasOnline = online;
    if (restored) {
      // Internet is back — nudge every session that has a peer to retry,
      // and re-warm eligible peers that are online but were slept.
      // PeerSession.reconnect() no-ops on healthy/in-flight sessions and
      // resets the backoff counter, so this can't stampede.
      for (final s in _sessions.values) {
        unawaited(s.reconnect());
      }
      for (final uid in _eligiblePeers) {
        if (peerOnline[uid] == true) _warmLink(uid);
      }
      // Connectivity is back — retry hard-failed texts, then flush
      // queued envelopes as sessions come up.
      for (final uid in _knownConvUids) {
        unawaited(_retryPendingTexts(uid));
      }
    }
    notifyListeners();
  }

  /// Mark receiving transfers with no chunk for [_stalledAfter] as failed
  /// and free their buffered chunks.
  void _sweepStalledMedia() {
    final now = DateTime.now();
    var changed = false;
    for (final m in _incomingMedia.values) {
      if (now.difference(m.lastChunkAt) > _stalledAfter) {
        _incomingMedia.remove(m.transferId);
        unawaited(_deleteTemp(m));
        _dlRequests.remove(m.transferId);
        _setTransfer('media-${m.transferId}', m.peerUid, 0, m.size, 'failed');
        unawaited(
          ChatRepository.instance.updateTransfer(m.transferId, {
            'status': 'failed',
          }),
        );
        unawaited(
          _sendCtrl(m.peerUid, {
            'k': 'receipt',
            'ref': 'media-${m.msgId}',
            's': 'failed',
          }),
        );
        changed = true;
      }
    }
    if (changed) notifyListeners();
  }

  Future<void> stop() async {
    ConnectivityService.instance.removeListener(_onConnectivity);
    _lifecycle?.dispose();
    _lifecycle = null;
    _transferSweep?.cancel();
    _transferSweep = null;
    for (final t in _mediaAckTimers.values) {
      t.cancel();
    }
    _mediaAckTimers.clear();
    _mediaAckPeers.clear();
    for (final t in _outboxRetryTimers.values) {
      t.cancel();
    }
    _outboxRetryTimers.clear();
    _flushingOutbox.clear();
    await _incomingCallsSub?.cancel();
    _incomingCallsSub = null;
    for (final sub in _presenceSubs.values) {
      unawaited(sub.cancel());
    }
    _presenceSubs.clear();
    peerOnline.clear();
    _eligiblePeers.clear();
    _pendingCalls.clear();
    _retryingTexts.clear();
    _fsChatsReady.clear();
    _lastTypingSent.clear();
    _knownConvUids.clear();
    unawaited(_chatsSub?.cancel());
    _chatsSub = null;
    for (final s in _sessions.values) {
      unawaited(s.dispose());
    }
    _sessions.clear();
    _started = false;
  }

  // ------------------------------------------------------------------
  // Peer metadata
  // ------------------------------------------------------------------

  /// Register peer info supplied by the UI (contact row, chat row…).
  /// Also starts watching the peer's presence doc — one subscription
  /// per peer, reused everywhere.
  void registerPeer(Peer peer) {
    _peers[peer.id] = peer;
    _eligiblePeers.add(peer.id);
    watchPresence(peer.id);
  }

  /// Subscribe to a peer's online flag (idempotent). Presence transitions
  /// drive proactive connect/disconnect — the whole point of the feature:
  /// peer comes online → we dial; peer goes offline → we release the link.
  void watchPresence(String uid) {
    if (_presenceSubs.containsKey(uid)) return;
    Stream<bool> stream;
    try {
      stream = PresenceService.instance.watchOnline(uid);
    } catch (_) {
      return; // Firebase not initialized (tests / pre-login)
    }
    _presenceSubs[uid] = stream.listen((online) {
      final was = peerOnline[uid];
      peerOnline[uid] = online;
      notifyListeners();
      if (online == was) return; // initial snapshot or no real change
      if (online) {
        _maybeWarm(uid);
      } else {
        _sleepPeer(uid);
      }
    });
  }

  /// True while any eligible peer session is mid-call-setup or up —
  /// used to enforce the proactive-connection cap.
  int get _activeLinkCount =>
      _sessions.values
          .where(
            (s) =>
                s.isConnected ||
                s.inProgress ||
                s.current == PeerLinkState.reconnecting,
          )
          .length;

  /// Dial [uid] proactively if it's eligible, not already connecting,
  /// and we're under the concurrent-link cap.
  void _maybeWarm(String uid) {
    if (!_eligiblePeers.contains(uid)) return;
    final s = _sessions[uid];
    if (s != null && (s.isConnected || s.inProgress)) return;
    if (s == null && _activeLinkCount >= _maxProactivePeers) return;
    _warmLink(uid);
  }

  /// Fire-and-forget dial: X3DH bootstrap then startCall. Safe to call
  /// repeatedly — PeerSession guards in-flight attempts internally.
  void _warmLink(String uid) {
    final s = _sessionFor(uid);
    if (s.isConnected || s.inProgress) return;
    unawaited(() async {
      try {
        await _ensureSignalSession(uid);
      } catch (e) {
        debugPrint('warmLink($uid): no key bundle — $e');
        return; // no published keys — can't encrypt anyway
      }
      final cur = s.current;
      if (cur == PeerLinkState.idle ||
          cur == PeerLinkState.closed ||
          cur == PeerLinkState.failed ||
          cur == PeerLinkState.reconnecting) {
        try {
          await s.startCall(uid);
        } catch (e) {
          debugPrint('warmLink($uid): startCall failed — $e');
        }
      }
    }());
  }

  /// Peer went offline: release the P2P session to free radio/battery.
  /// Queued messages stay in the outbox and flush when they return.
  /// A live connected channel is kept — a working link beats a possibly
  /// stale presence read. In-progress handshakes are kept too: the
  /// Firestore presence fallback can flap offline for >75 s under doze,
  /// and killing a mid-ICE attempt on a flap guarantees it never
  /// completes — the connect timeout handles genuinely-offline peers.
  void _sleepPeer(String uid) {
    final s = _sessions[uid];
    if (s == null ||
        s.isConnected ||
        s.inProgress ||
        s.current == PeerLinkState.reconnecting) {
      return;
    }
    debugPrint(
      'sleepPeer($uid): disposing session in state ${s.current.name} '
      '(presence flap)',
    );
    unawaited(s.dispose());
    _sessions.remove(uid);
    _linkStates.remove(uid);
    notifyListeners();
  }

  /// Live online flag for a peer — false until the presence doc arrives.
  bool isPeerOnline(String uid) => peerOnline[uid] == true;

  /// Aggregate WebRTC connection diagnostics across all peer sessions.
  /// Counters live on each PeerSession and survive reconnects — use for
  /// the developer diagnostics view / logcat comparison.
  Map<String, Object?> connectionDiagnostics() {
    var pc = 0, dc = 0, neg = 0, rec = 0, lc = 0, rc = 0, tl = 0;
    final peers = <String, Map<String, Object?>>{};
    for (final e in _sessions.entries) {
      final s = e.value;
      pc += s.pcCreations;
      dc += s.dcCreations;
      neg += s.negotiationCount;
      rec += s.reconnectCount;
      lc += s.localCandidateCount;
      rc += s.remoteCandidateCount;
      tl += s.transportLostCount;
      peers[e.key] = {
        'state': s.current.name,
        'path': s.connectionPath,
        'uptimeMs': s.uptimeMs,
        'pcCreations': s.pcCreations,
        'dcCreations': s.dcCreations,
        'negotiations': s.negotiationCount,
        'reconnects': s.reconnectCount,
        'localCandidates': s.localCandidateCount,
        'remoteCandidates': s.remoteCandidateCount,
        'transportLosses': s.transportLostCount,
        'lastMetrics': s.metrics,
      };
    }
    return {
      'peerConnectionCreationCount': pc,
      'dataChannelCreationCount': dc,
      'negotiationCount': neg,
      'reconnectCount': rec,
      'localCandidateCount': lc,
      'remoteCandidateCount': rc,
      'transportLostCount': tl,
      'sessionCount': _sessions.length,
      'peers': peers,
    };
  }

  /// Resolve peer metadata — from cache, directory, or a stub.
  /// Profiles are re-fetched once older than 60 s so a peer's rename
  /// propagates to the chat list and incoming messages.
  Future<Peer> peerFor(String uid) async {
    _eligiblePeers.add(uid);
    watchPresence(uid);
    final cached = _peers[uid];
    final stubAt = _peerStubAt[uid];
    final staleStub =
        cached != null &&
        stubAt != null &&
        DateTime.now().difference(stubAt) > const Duration(seconds: 60);
    final fetchedAt = _peerFetchedAt[uid];
    final staleProfile =
        fetchedAt == null ||
        DateTime.now().difference(fetchedAt) > const Duration(seconds: 60);
    if (cached != null && !staleStub && !staleProfile) return cached;
    try {
      final data = await DirectoryService.instance.fetchProfile(uid);
      if (data != null) {
        final p = DirectoryService.instance.peerFromDoc(
          uid,
          data,
          online: true,
        );
        final changed =
            cached == null || cached.name != p.name || cached.handle != p.handle;
        _peers[uid] = p;
        _peerFetchedAt[uid] = DateTime.now();
        _peerStubAt.remove(uid);
        if (changed) {
          // Keep the conversation list in sync — updatePeerInfo doesn't
          // touch last_msg_at/preview/unread.
          unawaited(
            ChatRepository.instance
                .updatePeerInfo(uid, p.name, p.handle)
                .catchError((_) {}),
          );
          notifyListeners();
        }
        return p;
      }
    } catch (_) {}
    // Fetch failed — keep whatever we have rather than downgrading a
    // real profile to a nameless stub.
    if (cached != null && !staleStub) return cached;
    final p = Peer(
      id: uid,
      name: 'Peer ${uid.substring(0, uid.length > 8 ? 8 : uid.length)}',
      handle: '@${uid.substring(0, 8)}',
      status: PeerStatus.offline,
      avatarColor: DirectoryService.avatarColorFor(uid),
      isVerified: true,
    );
    _peers[uid] = p;
    _peerStubAt[uid] = DateTime.now();
    return p;
  }

  PeerLinkState? linkStateFor(String uid) => _linkStates[uid];

  /// 'direct' | 'relay' | null — how the P2P media path was established.
  String? connectionPathFor(String uid) => _sessions[uid]?.connectionPath;
  bool isTyping(String uid) => _typing[uid] == true;
  List<ChatMessage> messagesFor(String uid) =>
      List.unmodifiable(_messages[uid] ?? const []);

  // ------------------------------------------------------------------
  // Opening a chat
  // ------------------------------------------------------------------

  /// Prepare a conversation: register peer, ensure the WebRTC session
  /// exists (or is connecting), load history from SQLite.
  Future<void> openChat(Peer peer) async {
    registerPeer(peer);
    _knownConvUids.add(peer.id);
    // Retry any texts that failed hard last session (status 'pending').
    unawaited(_retryPendingTexts(peer.id));
    unawaited(_ensureFsChat(peer.id));
    // Warm the P2P link FIRST — the Firestore signal doc + ICE exchange
    // takes seconds, so don't make it wait behind DB writes. Text no
    // longer needs this; it only preps the media channel.
    unawaited(_ensureConnected(peer.id));
    await ChatRepository.instance.upsertConversation(
      peerUid: peer.id,
      peerName: peer.name,
      peerHandle: peer.handle,
    );
    await _loadMessages(peer.id);
  }

  /// Chat screen opened/closed — drives unread counts and read receipts.
  void setChatOpen(String uid, bool open) {
    if (open) {
      _openChats.add(uid);
      unawaited(ChatRepository.instance.markRead(uid));
      unawaited(_sendSeenReceipts(uid));
    } else {
      _openChats.remove(uid);
    }
  }

  Future<void> _loadMessages(String uid) async {
    final rows = await ChatRepository.instance.messagesFor(uid);
    _messages[uid] = rows.map(_rowToMessage).toList();
    notifyListeners();
  }

  /// Live transfer progress for one peer's messages (messageId → progress).
  Map<String, MediaTransferProgress> transfersFor(String peerUid) => {
    for (final e in _transfers.entries)
      if (_transferPeers[e.key] == peerUid) e.key: e.value,
  };

  /// Record transfer progress; notifies listeners throttled to ~5/s so
  /// per-chunk updates don't rebuild the UI hundreds of times per file.
  void _setTransfer(
    String msgId,
    String peerUid,
    int sent,
    int total,
    String state,
  ) {
    _transfers[msgId] = MediaTransferProgress(
      sent: sent,
      total: total,
      state: state,
    );
    _transferPeers[msgId] = peerUid;
    _patchTransfer(msgId);
    final now = DateTime.now();
    if (now.difference(_lastTransferNotify) >
        const Duration(milliseconds: 200)) {
      _lastTransferNotify = now;
      notifyListeners();
    }
  }

  void _clearTransfer(String msgId) {
    final peerUid = _transferPeers[msgId];
    _transfers.remove(msgId);
    _transferPeers.remove(msgId);
    _patchTransfer(msgId, peerUid: peerUid);
    notifyListeners();
  }

  /// Push the live [_transfers] entry into the in-memory ChatMessage —
  /// rows are only rebuilt by _loadMessages, so without this the bubble's
  /// progress bar would stay frozen at whatever state it had on load.
  void _patchTransfer(String msgId, {String? peerUid}) {
    final uid = peerUid ?? _transferPeers[msgId];
    final list = uid == null ? null : _messages[uid];
    if (list == null) return;
    final i = list.indexWhere((m) => m.id == msgId);
    if (i < 0) return;
    final old = list[i];
    list[i] = ChatMessage(
      id: old.id,
      text: old.text,
      isMine: old.isMine,
      timestamp: old.timestamp,
      status: old.status,
      type: old.type,
      duration: old.duration,
      mediaPath: old.mediaPath,
      mediaName: old.mediaName,
      mediaMime: old.mediaMime,
      mediaSize: old.mediaSize,
      transfer: _transfers[msgId],
    );
  }

  /// Cancel an in-flight OUTGOING transfer. There is no cancel envelope —
  /// the receiver detects the stall via the sweep and marks it failed.
  void cancelTransfer(String transferId) {
    _cancelled.add(transferId);
    _setTransfer('media-$transferId', '', 0, 0, 'cancelled');
  }

  // ------------------------------------------------------------------
  // Sending
  // ------------------------------------------------------------------

  /// Send a text message E2E over the WebRTC DataChannel. If the peer
  /// is unreachable the Signal-encrypted envelope is queued in the
  /// persistent outbox and flushed automatically on reconnect — nothing
  /// message-related ever touches Firebase. Throws only for hard
  /// failures (no peer keys / crypto).
  Future<void> sendText(Peer peer, String text) async {
    registerPeer(peer);
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;

    final msgId = _uuid.v4();
    final now = DateTime.now().millisecondsSinceEpoch;
    await ChatRepository.instance.insertMessage({
      'id': msgId,
      'conv_peer_uid': peer.id,
      'direction': 1,
      'type': 'text',
      'body': trimmed,
      'status': 'sending',
      'peer_msg_id': msgId,
      'created_at': now,
    });
    await ChatRepository.instance.upsertConversation(
      peerUid: peer.id,
      peerName: peer.name,
      peerHandle: peer.handle,
      preview: trimmed,
      lastMsgAt: now,
    );
    _messages
        .putIfAbsent(peer.id, () => [])
        .add(
          ChatMessage(
            id: msgId,
            text: trimmed,
            isMine: true,
            timestamp: _hhmm(now),
            status: MessageStatus.sending,
          ),
        );
    notifyListeners();

    try {
      // Ordering: if older envelopes are still queued, this message must
      // queue behind them — never overtake.
      final queued = await ChatRepository.instance.outboxFor(peer.id);
      if (queued.isNotEmpty ||
          peerOnline[peer.id] == false ||
          !ConnectivityService.instance.isOnline) {
        await _queueText(peer.id, msgId, trimmed, now);
        return;
      }
      await _transmitText(peer.id, msgId, trimmed, now);
    } catch (e) {
      // No published keys / crypto failure — keep it pending locally;
      // the row is never discarded.
      debugPrint('sendText failed for ${peer.id}: $e');
      await ChatRepository.instance.updateMessageStatus(msgId, 'pending');
      _patchStatus(peer.id, msgId, MessageStatus.sending);
      rethrow;
    }
    notifyListeners();
  }

  /// Encrypt + send one text envelope. Returns the WireEnvelope that
  /// was (or would be) transmitted — caller decides queue vs send.
  Future<WireEnvelope> _textEnvelope(
    String uid,
    String msgId,
    String text,
    int sentAt,
  ) async {
    await _ensureSignalSession(uid);
    final ct = await _encryptTo(
      uid,
      _addr(uid),
      Uint8List.fromList(utf8.encode(text)),
    );
    return WireEnvelope(
      v: 1,
      type: 'text',
      msgId: msgId,
      sentAt: sentAt,
      body: base64Encode(ct.ciphertext),
      cipherType: ct.cipherType,
    );
  }

  /// Queue a text envelope in the persistent outbox (survives restart).
  Future<void> _queueText(
    String uid,
    String msgId,
    String text,
    int sentAt,
  ) async {
    final env = await _textEnvelope(uid, msgId, text, sentAt);
    await ChatRepository.instance.enqueueOutbox(
      id: msgId,
      peerUid: uid,
      envelopeJson: env.encode(),
    );
    // Ensure the chat doc exists for typing/coordination — contains no
    // message content, only members + typing flags.
    unawaited(_ensureFsChat(uid));
  }

  /// Transmit a text envelope now; queue it if the channel is down.
  /// Shorter connect timeout than media — the composer shouldn't stall.
  Future<void> _transmitText(
    String uid,
    String msgId,
    String text,
    int sentAt,
  ) async {
    final env = await _textEnvelope(uid, msgId, text, sentAt);
    final ok = await _deliver(uid, env, timeout: const Duration(seconds: 20));
    if (!ok) {
      // The user may have deleted the message while we waited for the
      // link — don't resurrect it into the outbox.
      if (await ChatRepository.instance.messageExists(msgId)) {
        await ChatRepository.instance.enqueueOutbox(
          id: msgId,
          peerUid: uid,
          envelopeJson: env.encode(),
        );
      }
      return; // stays 'sending' — flush on reconnect marks it sent
    }
    await ChatRepository.instance.updateMessageStatus(msgId, 'sent');
    _patchStatus(uid, msgId, MessageStatus.sent);
    unawaited(_ensureFsChat(uid));
  }

  /// Send a typing indicator — Firestore chat-doc flag, so it works
  /// even while the P2P link is down. Deduped per peer.
  void sendTyping(String uid, bool typing) {
    if (_uid.isEmpty || _lastTypingSent[uid] == typing) return;
    _lastTypingSent[uid] = typing;
    unawaited(() async {
      try {
        if (Firebase.apps.isEmpty) return;
        await _ensureFsChat(uid);
        await ConversationService.instance.setTyping(
          ConversationService.chatIdFor(_uid, uid),
          _uid,
          typing,
        );
      } catch (_) {}
    }());
  }

  /// Send a file as chunked, encrypted media. Returns the transferId
  /// (pass to [cancelTransfer]). [onProgress] gets (sentBytes, totalBytes).
  ///
  /// Validates extension/size up front ([validateMediaFile]); each chunk
  /// is Signal-encrypted and SHA-256 verified on reassembly. Honors
  /// SCTP backpressure and [_cancelled] between chunks.
  Future<String> sendMedia(
    Peer peer, {
    required String filePath,
    required String name,
    required String mime,
    String? caption,
    int? durationMs,
    void Function(String transferId)? onTransferId,
    void Function(int sent, int total)? onProgress,
  }) async {
    registerPeer(peer);
    final file = File(filePath);
    final size = await file.length();
    final kind = validateMediaFile(name, size);
    final transferId = _uuid.v4();
    onTransferId?.call(transferId);
    final msgId = 'media-$transferId';
    final now = DateTime.now().millisecondsSinceEpoch;
    final chunkCount = (size / MediaStore.chunkSize).ceil().clamp(1, 1 << 30);

    // SHA-256 over the whole file (streaming, no full-file buffer).
    final sha = await _sha256File(filePath);

    final meta = {
      'transferId': transferId,
      'name': name,
      'mime': mime,
      'size': size,
      'sha256': sha,
      'chunkCount': chunkCount,
      'kind': kind,
      'durationMs': ?durationMs,
      if (caption != null && caption.isNotEmpty) 'caption': caption,
    };

    // Persist the manifest — a 'media-req' later replays meta+chunks
    // from this row when the receiver declined auto-download.
    await ChatRepository.instance.createTransfer({
      'id': transferId,
      'conv_peer_uid': peer.id,
      'direction': 1,
      'name': name,
      'mime': mime,
      'size': size,
      'sha256': sha,
      'path': filePath,
      'status': 'sending',
      'received_chunks': 0,
      'total_chunks': chunkCount,
      'created_at': now,
      'kind': kind,
      'caption': ?caption,
      'msg_id': msgId,
      'meta_json': jsonEncode(meta),
    });

    // Message row up-front so UI shows it immediately.
    final label = _mediaLabel(kind, name);
    final display = (caption != null && caption.isNotEmpty)
        ? '$label — $caption'
        : label;
    await ChatRepository.instance.insertMessage({
      'id': 'media-$transferId',
      'conv_peer_uid': peer.id,
      'direction': 1,
      'type': _messageTypeFor(kind),
      'body': display,
      'status': 'sending',
      'peer_msg_id': transferId,
      'media_path': filePath,
      'media_name': name,
      'media_mime': mime,
      'media_size': size,
      'media_sha256': sha,
      'created_at': now,
    });
    await ChatRepository.instance.upsertConversation(
      peerUid: peer.id,
      peerName: peer.name,
      peerHandle: peer.handle,
      preview: display,
      lastMsgAt: now,
    );
    _messages
        .putIfAbsent(peer.id, () => [])
        .add(
          ChatMessage(
            id: msgId,
            text: display,
            isMine: true,
            timestamp: _hhmm(now),
            status: MessageStatus.sending,
            type: _chatTypeFor(kind),
            mediaPath: filePath,
            mediaName: name,
            mediaMime: mime,
            mediaSize: size,
            transfer: const MediaTransferProgress(
              sent: 0,
              total: 1,
              state: 'preparing',
            ),
          ),
        );
    _setTransfer(msgId, peer.id, 0, size, 'preparing');
    notifyListeners();

    try {
      await _ensureSignalSession(peer.id);
      // 1) metadata envelope — the FIRST send of a session pays the full
      //    P2P setup cost (signal doc + offer/answer + ICE), so give the
      //    connect wait a generous fuse instead of failing fast.
      final metaOk = await _sendJsonEnvelope(
        peer.id,
        'media-meta',
        meta,
        msgId: transferId,
        timeout: const Duration(seconds: 120),
      );
      if (!metaOk) throw StateError('peer unreachable');

      // 2) Auto-download handshake — the receiver acks 'accept' or
      //    'decline' (auto-download off for this kind) BEFORE chunks
      //    stream, so a declined file costs zero bandwidth. Peers on
      //    older builds never ack; the timeout proceeds anyway.
      if (!await _awaitMediaAck(transferId)) {
        _clearTransfer(msgId);
        _cancelled.remove(transferId);
        await ChatRepository.instance.updateMessageStatus(msgId, 'sent');
        _patchStatus(peer.id, msgId, MessageStatus.sent);
        await ChatRepository.instance.updateTransfer(transferId, {
          'status': 'declined',
        });
        debugPrint(
          'sendMedia declined by ${peer.id} — "$name" awaits manual download',
        );
        return transferId;
      }

      // 3) chunk envelopes — each chunk separately Signal-encrypted,
      //    with SCTP backpressure and cancel checks between chunks.
      _setTransfer(msgId, peer.id, 0, size, 'sending');
      await _streamMediaChunks(
        peer.id,
        filePath,
        transferId,
        size,
        onProgress: (sent, total) {
          _setTransfer(msgId, peer.id, sent, total, 'sending');
          onProgress?.call(sent, total);
        },
      );

      _clearTransfer(msgId);
      _cancelled.remove(transferId);
      await ChatRepository.instance.updateMessageStatus(msgId, 'sent');
      _patchStatus(peer.id, msgId, MessageStatus.sent);
      await ChatRepository.instance.updateTransfer(transferId, {
        'status': 'complete',
      });
      _armMediaAck(msgId, peer.id, size);
      // NOTE: 'sent' means every chunk was accepted by the local SCTP
      // stack — the receiver's own log confirms actual reassembly.
      debugPrint(
        'sendMedia OK → ${peer.id}: "$name" '
        '(${(size / 1024).toStringAsFixed(0)} KiB, '
        '$chunkCount chunks, transferId=$transferId)',
      );
      return transferId;
    } catch (e) {
      debugPrint('sendMedia FAILED for ${peer.id}: $e');
      final cancelled = '$e'.contains('cancelled');
      _cancelled.remove(transferId);
      _mediaAckWaiters.remove(transferId);
      _disarmMediaAck(msgId);
      _setTransfer(msgId, peer.id, 0, size, cancelled ? 'cancelled' : 'failed');
      await ChatRepository.instance.updateMessageStatus(
        msgId,
        cancelled ? 'cancelled' : 'failed',
      );
      await ChatRepository.instance.updateTransfer(transferId, {
        'status': cancelled ? 'cancelled' : 'failed',
      }).catchError((_) {});
      _patchStatus(
        peer.id,
        msgId,
        cancelled ? MessageStatus.cancelled : MessageStatus.failed,
      );
      rethrow;
    }
  }

  /// Stream a file as media-chunk envelopes — each chunk separately
  /// Signal-encrypted, with SCTP backpressure and cancel checks.
  /// Shared by [sendMedia] and the manual-download resend path.
  Future<void> _streamMediaChunks(
    String uid,
    String filePath,
    String transferId,
    int size, {
    void Function(int sent, int total)? onProgress,
  }) async {
    var index = 0;
    var sent = 0;
    await for (final chunk in MediaStore.chunkFile(filePath)) {
      if (_cancelled.contains(transferId)) {
        throw StateError('cancelled');
      }
      final payload = {
        'transferId': transferId,
        'index': index,
        'data': base64Encode(chunk),
      };
      final ok = await _sendJsonEnvelope(
        uid,
        'media-chunk',
        payload,
        msgId: '$transferId-c$index',
      );
      if (!ok) throw StateError('peer unreachable mid-transfer');
      sent += chunk.length;
      onProgress?.call(sent, size);
      index++;
      // Backpressure: don't outrun the SCTP send buffer. Bail if the
      // channel dies while we wait — otherwise bufferedAmount can sit
      // high forever and the transfer hangs instead of failing.
      var backpressureWaits = 0;
      while (_sessionFor(uid).bufferedAmount > _backpressureBytes) {
        if (_cancelled.contains(transferId)) {
          throw StateError('cancelled');
        }
        if (++backpressureWaits > 3000 || !_sessionFor(uid).isConnected) {
          throw StateError('peer unreachable mid-transfer');
        }
        await Future.delayed(const Duration(milliseconds: 10));
      }
    }
  }

  /// Wait for the receiver's media-ack before streaming chunks.
  /// Resolves false on 'decline'/'unavailable', true on 'accept' — and
  /// on timeout, so peers running builds without the handshake still
  /// receive the file.
  Future<bool> _awaitMediaAck(String transferId) {
    final c = Completer<bool>();
    _mediaAckWaiters[transferId] = c;
    return c.future.timeout(
      const Duration(seconds: 15),
      onTimeout: () {
        _mediaAckWaiters.remove(transferId);
        return true;
      },
    );
  }

  /// Receiver side of manual download: the user tapped a declined media
  /// placeholder — ask the sender to replay meta + chunks. The sender's
  /// transfer row still holds meta_json + the source path, so the replay
  /// needs no extra protocol state.
  Future<bool> requestMediaDownload(String peerUid, String transferId) async {
    if (!_dlRequests.add(transferId)) return true;
    // Fallback release — covers acks that never arrive (peer offline,
    // envelope dropped). Successful downloads also release earlier via
    // _finishMedia / the stall sweep.
    Timer(const Duration(minutes: 2), () => _dlRequests.remove(transferId));
    // Instant feedback: show the receiving bar while the peer reconnects
    // and replays the manifest. If nothing arrives (old peer build that
    // ignores media-req), the bar clears itself after 45 s.
    var size = 0;
    try {
      final t = await ChatRepository.instance.transferById(transferId);
      size = t?['size'] as int? ?? 0;
    } catch (_) {}
    _setTransfer('media-$transferId', peerUid, 0, size, 'receiving');
    Timer(const Duration(seconds: 45), () {
      final t = _transfers['media-$transferId'];
      if (t != null && t.sent == 0 && t.state == 'receiving') {
        _clearTransfer('media-$transferId');
      }
    });
    final ok = await _sendJsonEnvelope(
      peerUid,
      'ctrl',
      {'k': 'media-req', 'ref': transferId},
      msgId: 'media-req-$transferId',
      timeout: const Duration(seconds: 20),
    );
    if (!ok) {
      _dlRequests.remove(transferId);
      _clearTransfer('media-$transferId');
    }
    return ok;
  }

  /// Sender side of 'media-req': replay the stored manifest then stream
  /// the chunks again. The receiver's transfer row is still
  /// 'awaiting_download', so its _onMediaMeta accepts the replayed meta
  /// even with auto-download off.
  Future<void> _onMediaReq(String uid, String transferId) async {
    Future<void> nack(String s) =>
        _sendCtrl(uid, {'k': 'media-ack', 'ref': transferId, 's': s});
    try {
      final t = await ChatRepository.instance.transferById(transferId);
      final metaJson = t?['meta_json'] as String?;
      final path = t?['path'] as String?;
      if (t == null ||
          (t['direction'] as int? ?? 0) != 1 ||
          metaJson == null ||
          path == null ||
          !await File(path).exists()) {
        await nack('unavailable');
        return;
      }
      final meta = jsonDecode(metaJson) as Map<String, dynamic>;
      final ok = await _sendJsonEnvelope(
        uid,
        'media-meta',
        meta,
        msgId: transferId,
        timeout: const Duration(seconds: 120),
      );
      if (!ok) {
        await nack('unavailable');
        return;
      }
      await nack('accept');
      final size = meta['size'] as int? ?? 0;
      _setTransfer('media-$transferId', uid, 0, size, 'sending');
      await _streamMediaChunks(
        uid,
        path,
        transferId,
        size,
        onProgress: (sent, total) =>
            _setTransfer('media-$transferId', uid, sent, total, 'sending'),
      );
      _clearTransfer('media-$transferId');
      await ChatRepository.instance.updateTransfer(transferId, {
        'status': 'complete',
      });
      debugPrint('media RESEND OK → $uid: $transferId');
    } catch (e) {
      debugPrint('media resend failed ($uid/$transferId): $e');
      _clearTransfer('media-$transferId');
      await ChatRepository.instance.updateTransfer(transferId, {
        'status': 'failed',
      }).catchError((_) {});
    }
  }

  // ------------------------------------------------------------------
  // Link management
  // ------------------------------------------------------------------

  PeerSession _sessionFor(String uid) {
    return _sessions.putIfAbsent(uid, () {
      final s = PeerSession(localUid: _uid);
      s.incomingEnvelopes.listen((raw) {
        // Serialize per peer: media-meta MUST finish before its chunks
        // are handled, and decrypt/DB ordering must match send order.
        final prev = _envTails[uid] ?? Future<void>.value();
        _envTails[uid] = prev
            .then((_) => _onEnvelope(uid, raw))
            .catchError((_) {});
      });
      s.states.listen((st) {
        _linkStates[uid] = st;
        if (st == PeerLinkState.connected) {
          unawaited(_flushOutbox(uid));
        }
        // Session freed up — accept a call doc we had to drop while
        // busy (see _pendingCalls). 'reconnecting' counts: the peer
        // just proved reachable with a fresh offer.
        if (st == PeerLinkState.failed ||
            st == PeerLinkState.closed ||
            st == PeerLinkState.reconnecting) {
          final pending = _pendingCalls.remove(uid);
          if (pending != null) unawaited(_handleIncomingCall(pending));
        }
        notifyListeners();
      });
      // The DataChannel can open AFTER the 'connected' state was already
      // emitted (ICE reports connected first) — _setState won't re-emit,
      // so without this the outbox flush raced the channel and never
      // retried. readyEvents fires on every channel open.
      s.readyEvents.listen((_) => unawaited(_flushOutbox(uid)));
      return s;
    });
  }

  /// X3DH session bootstrap — needs only the peer's PUBLIC bundle,
  /// works while the peer is offline. [deviceId] selects the transport
  /// lane: 1 = P2P DataChannel, 2 = Firestore messages.
  Future<void> _ensureSignalSession(
    String uid, {
    int deviceId = SignalCryptoService.deviceIdP2p,
  }) async {
    final crypto = SignalCryptoService.instance;
    final addr = _addr(uid, deviceId: deviceId);
    if (await crypto.hasSession(addr)) return;
    final bundle = await KeyDirectoryService.instance.fetchBundle(
      uid,
      deviceId: deviceId,
    );
    if (bundle == null) {
      throw StateError('peer $uid has no published keys');
    }
    await crypto.ensureSession(addr, bundle);
  }

  /// Bring the WebRTC DataChannel up. Waits up to ~65 s.
  Future<bool> _ensureConnected(
    String uid, {
    Duration timeout = const Duration(seconds: 65),
  }) async {
    // No Firebase (tests / pre-login) → nothing can be signaled anyway.
    if (Firebase.apps.isEmpty) return false;
    final s = _sessionFor(uid);
    if (s.isConnected) return true;
    // Dial and X3DH key-bundle fetch are independent — run them in
    // parallel instead of paying both latencies serially.
    Future<void>? dial;
    if (s.current == PeerLinkState.idle ||
        s.current == PeerLinkState.closed ||
        s.current == PeerLinkState.failed ||
        s.current == PeerLinkState.reconnecting) {
      dial = s.startCall(uid).catchError((_) {});
    }
    try {
      await _ensureSignalSession(uid);
    } catch (_) {
      await dial;
      return false; // no published keys — caller queues instead
    }
    final deadline = DateTime.now().add(timeout);
    while (!s.isConnected &&
        s.current != PeerLinkState.failed &&
        s.current != PeerLinkState.closed &&
        DateTime.now().isBefore(deadline)) {
      await Future.delayed(const Duration(milliseconds: 250));
    }
    return s.isConnected;
  }

  /// Send an envelope; on failure the caller queues it in the outbox.
  /// Returns true when actually transmitted. [timeout] bounds how long
  /// we wait for the DataChannel — text sends use a shorter fuse so an
  /// offline peer doesn't stall the composer.
  Future<bool> _deliver(
    String uid,
    WireEnvelope env, {
    Duration? timeout,
  }) async {
    final ok = await _ensureConnected(
      uid,
      timeout: timeout ?? const Duration(seconds: 65),
    );
    if (!ok) return false;
    return _sessionFor(uid).sendEnvelope(env.encode());
  }

  Future<bool> _sendJsonEnvelope(
    String uid,
    String type,
    Object payload, {
    required String msgId,
    Duration? timeout,
  }) async {
    final ct = await _encryptTo(
      uid,
      _addr(uid),
      Uint8List.fromList(utf8.encode(jsonEncode(payload))),
    );
    final env = WireEnvelope(
      v: 1,
      type: type,
      msgId: msgId,
      sentAt: DateTime.now().millisecondsSinceEpoch,
      body: base64Encode(ct.ciphertext),
      cipherType: ct.cipherType,
    );
    return _deliver(uid, env, timeout: timeout);
  }

  /// Arm the post-send delivery watchdog for a media message. Fires
  /// 'failed' if the receiver never receipts — covers silent link death
  /// where SCTP accepted every chunk but nothing arrived.
  void _armMediaAck(String msgId, String peerUid, int sizeBytes) {
    _disarmMediaAck(msgId);
    _mediaAckPeers[msgId] = peerUid;
    var secs = 120 + (sizeBytes / (512 * 1024)).ceil();
    if (secs > 900) secs = 900;
    _mediaAckTimers[msgId] = Timer(Duration(seconds: secs), () {
      _mediaAckTimers.remove(msgId);
      final uid = _mediaAckPeers.remove(msgId);
      if (uid == null) return;
      debugPrint('media ACK timeout: $msgId → $uid marked failed');
      unawaited(() async {
        await ChatRepository.instance.updateMessageStatus(msgId, 'failed');
        _patchStatus(uid, msgId, MessageStatus.failed);
      }());
    });
  }

  void _disarmMediaAck(String ref) {
    _mediaAckTimers.remove(ref)?.cancel();
    _mediaAckPeers.remove(ref);
  }

  /// Flush pending outbox rows for [uid] — called on every connect.
  /// Rows are NOT deleted on send: they stay until the receiver's
  /// receipt arrives (_onCtrl → removeOutbox), with a 5-minute resend
  /// window covering lost acks. Receiver dedupes by msgId.
  Future<void> _flushOutbox(String uid) async {
    if (!_flushingOutbox.add(uid)) return;
    try {
      final rows = await ChatRepository.instance.outboxFor(uid);
      final s = _sessions[uid];
      if (s == null) return;
      for (final row in rows) {
        final raw = row['envelope_json'] as String;
        final id = row['id'] as String;
        // Deleted while queued — drop the envelope, never deliver it.
        if (!await ChatRepository.instance.messageExists(id)) {
          await ChatRepository.instance.removeOutbox(id);
          continue;
        }
        final attempts = row['attempts'] as int? ?? 0;
        var sent = false;
        try {
          sent = s.sendEnvelope(raw);
        } catch (_) {}
        if (sent) {
          await ChatRepository.instance.markOutboxSent(id);
          // Optimistic tick — the receipt will confirm delivered/seen.
          await ChatRepository.instance.updateMessageStatus(id, 'sent');
          _patchStatus(uid, id, MessageStatus.sent);
        } else {
          await ChatRepository.instance.markOutboxFailed(id, attempts);
          break; // channel closed again — keep the rest queued
        }
      }
      notifyListeners();
      // Keep a retry sweep alive while ANY row remains (due or in
      // backoff) — connect/ready/incoming events alone can all fire
      // before a backed-off row becomes due again.
      final remaining = await ChatRepository.instance.outboxCount(uid);
      if (remaining > 0 && _sessions.containsKey(uid)) {
        _outboxRetryTimers[uid]?.cancel();
        _outboxRetryTimers[uid] = Timer(
          const Duration(seconds: 15),
          () {
            _outboxRetryTimers.remove(uid);
            unawaited(_flushOutbox(uid));
          },
        );
      } else {
        _outboxRetryTimers.remove(uid)?.cancel();
      }
    } finally {
      _flushingOutbox.remove(uid);
    }
  }

  // ------------------------------------------------------------------
  // Incoming calls (callee role — auto-accept for 1:1 chat)
  // ------------------------------------------------------------------

  Future<void> _handleIncomingCall(
    DocumentSnapshot<Map<String, dynamic>> doc,
  ) async {
    final id = doc.id;
    if (_handledCalls.contains(id)) return;
    _handledCalls.add(id);
    if (_handledCalls.length > 200) {
      _handledCalls.remove(_handledCalls.first);
    }
    final data = doc.data();
    if (data == null) return;
    // Already answered or explicitly ended — nothing to accept.
    if (data['answer'] != null || data['state'] == 'ended') return;
    // Stale doc — a retry/warm-link offer that timed out lingers up to
    // 2min; answering a corpse triggers accept→close churn storms.
    final created = data['createdAt'];
    if (created is Timestamp &&
        DateTime.now().difference(created.toDate()).inSeconds > 30) {
      return;
    }
    final caller = data['caller'] as String?;
    if (caller == null ||
        caller == _uid ||
        SettingsStore.instance.isBlocked(caller)) {
      return;
    }

    // Resolve the profile in the BACKGROUND — acceptCall only needs
    // uids, and awaiting a Firestore fetch here added a full network
    // RTT to every incoming call. Presence watch + eligibility are
    // synchronous; registerPeer runs when the fetch lands.
    _eligiblePeers.add(caller);
    watchPresence(caller);
    unawaited(peerFor(caller).then((p) => registerPeer(p)).catchError((_) {}));
    final session = _sessionFor(caller);

    // Glare: both sides dialed each other at once (openChat warms the
    // link on both ends, and reconnect backoff can leave a caller-role
    // session waiting). Deterministic winner — the smaller uid keeps
    // the caller role; the larger uid yields its outgoing call and
    // accepts this one. Exactly one side yields, so no deadlock.
    //
    // 'reconnecting' counts as caller-in-flight ONLY while we hold the
    // caller role: if we accepted here while the peer does the same,
    // both sides would tear down their caller PCs and answer each
    // other's offers — two orphan half-sessions, neither completes.
    final callerFighting =
        session.isCallerRole &&
        (session.inProgress ||
            session.current == PeerLinkState.reconnecting);
    if (callerFighting) {
      if (_uid.compareTo(caller) < 0) {
        // We win — keep our caller role. Kick a fresh dial when we're
        // only waiting out reconnect backoff (or gave up): the peer
        // just proved it's reachable. No-op while a handshake is live.
        unawaited(session.reconnect());
        return;
      }
      await session.decline(); // we yield — drop our outgoing doc
    } else if (session.inProgress) {
      // Already connecting/ringing as the callee — can't accept a second
      // doc now, but DON'T drop it: this is likely the caller's retry
      // after our current attempt stalled. Park it and accept when the
      // session frees up (states listener above), otherwise the caller
      // waits out its full timeout for an answer that never comes.
      _pendingCalls[caller] = doc;
      _handledCalls.remove(id);
      return;
    }

    try {
      await session.acceptCall(id, caller, data);
    } catch (e) {
      debugPrint('acceptCall failed: $e');
    }
  }

  // ------------------------------------------------------------------
  // Incoming envelopes
  // ------------------------------------------------------------------

  Future<void> _onEnvelope(String uid, String raw) async {
    try {
      // Blocked peers: drop everything silently — no decrypt, no store.
      if (SettingsStore.instance.isBlocked(uid)) return;
      final env = WireEnvelope.decode(raw);
      switch (env.type) {
        case 'text':
          await _onText(uid, env);
          break;
        case 'typing':
          await _onTyping(uid, env);
          break;
        case 'ctrl':
          await _onCtrl(uid, env);
          break;
        case 'media-meta':
          await _onMediaMeta(uid, env);
          break;
        case 'media-chunk':
          await _onMediaChunk(uid, env);
          break;
        default:
          debugPrint('unknown envelope type: ${env.type}');
      }
      // Inbound traffic proves the channel is live in both directions —
      // retry anything still queued even if a ready/connect event was
      // missed (e.g. envelope arrived during a flush race).
      unawaited(_flushOutbox(uid));
    } catch (e) {
      debugPrint('envelope handling failed ($uid): $e');
    }
  }

  /// Encrypt with one automatic recovery: on sessionNotFound the stored
  /// session is dropped, X3DH re-runs against the peer's public bundle,
  /// and encryption is retried once.
  Future<({int cipherType, Uint8List ciphertext})> _encryptTo(
    String uid,
    ProtocolAddress addr,
    Uint8List plain,
  ) async {
    final crypto = SignalCryptoService.instance;
    try {
      return await crypto.encrypt(addr, plain);
    } catch (e) {
      if (!'$e'.contains('sessionNotFound')) rethrow;
      await crypto.resetSession(addr);
      await _ensureSignalSession(uid, deviceId: addr.deviceId());
      return crypto.encrypt(addr, plain);
    }
  }

  Future<Uint8List> _decrypt(String uid, WireEnvelope env) async {
    final ct = base64Decode(env.body);
    try {
      return await SignalCryptoService.instance.decrypt(
        _addr(uid),
        env.cipherType ?? 2,
        ct,
      );
    } catch (e) {
      // A missing/corrupt inbound session means our outbound session to
      // this peer is also suspect — drop it so the next send re-X3DHs.
      if ('$e'.contains('sessionNotFound')) {
        unawaited(SignalCryptoService.instance.resetSession(_addr(uid)));
      }
      rethrow;
    }
  }

  Future<void> _onText(String uid, WireEnvelope env) async {
    final plain = utf8.decode(await _decrypt(uid, env));
    final now = env.sentAt > 0
        ? env.sentAt
        : DateTime.now().millisecondsSinceEpoch;
    final id = 'in-${env.msgId}';
    // Dedupe: outbox resends (lost-ack window) and SCTP-level retries
    // deliver the same msgId again — the row insert is idempotent but
    // the unread counter must not double-count.
    final alreadyKnown = await ChatRepository.instance.messageExists(id);
    final isOpen = _openChats.contains(uid);
    await ChatRepository.instance.insertMessage({
      'id': id,
      'conv_peer_uid': uid,
      'direction': 0,
      'type': 'text',
      'body': plain,
      'status': 'delivered',
      'peer_msg_id': env.msgId,
      'created_at': now,
    });
    final peer = await peerFor(uid);
    await ChatRepository.instance.upsertConversation(
      peerUid: uid,
      peerName: peer.name,
      peerHandle: peer.handle,
      preview: plain,
      lastMsgAt: now,
      unreadDelta: (isOpen || alreadyKnown) ? 0 : 1,
    );
    await _loadMessages(uid);
    // Delivered receipt; seen receipt when the chat is on screen.
    // Re-sending receipts on duplicates is intentional — it's how the
    // sender's outbox row finally gets acknowledged and removed.
    unawaited(
      _sendCtrl(uid, {'k': 'receipt', 'ref': env.msgId, 's': 'delivered'}),
    );
    if (isOpen) {
      if (SettingsStore.instance.readReceipts) {
        unawaited(
          _sendCtrl(uid, {'k': 'receipt', 'ref': env.msgId, 's': 'seen'}),
        );
      }
      await ChatRepository.instance.updateMessageStatus(id, 'seen');
      _patchStatus(uid, id, MessageStatus.seen);
    }
  }

  Future<void> _onTyping(String uid, WireEnvelope env) async {
    final v = utf8.decode(await _decrypt(uid, env)) == '1';
    _typing[uid] = v;
    _typingTimers[uid]?.cancel();
    if (v) {
      _typingTimers[uid] = Timer(const Duration(seconds: 5), () {
        _typing[uid] = false;
        notifyListeners();
      });
    }
    notifyListeners();
  }

  Future<void> _onCtrl(String uid, WireEnvelope env) async {
    final plain = utf8.decode(await _decrypt(uid, env));
    final j = jsonDecode(plain) as Map<String, dynamic>;
    final k = j['k'];
    if (k == 'media-ack') {
      // Auto-download handshake answer to our media-meta.
      final ref = j['ref'] as String?;
      final w = ref == null ? null : _mediaAckWaiters.remove(ref);
      w?.complete(j['s'] != 'decline' && j['s'] != 'unavailable');
      return;
    }
    if (k == 'media-req') {
      // Peer tapped a declined media placeholder — replay the transfer.
      final ref = j['ref'] as String?;
      if (ref != null) unawaited(_onMediaReq(uid, ref));
      return;
    }
    if (k == 'receipt') {
      final ref = j['ref'] as String?;
      final s = j['s'] as String?;
      if (ref == null || s == null) return;
      // Any receipt for this ref proves the receiver is alive and
      // processed it — the delivery watchdog can stand down.
      _disarmMediaAck(ref);
      if (s == 'failed') {
        await ChatRepository.instance.updateMessageStatus(ref, 'failed');
        _patchStatus(uid, ref, MessageStatus.failed);
        return;
      }
      final status = switch (s) {
        'delivered' => MessageStatus.delivered,
        'seen' => MessageStatus.seen,
        _ => null,
      };
      if (status == null) return;
      final msgs = _messages[uid] ?? const <ChatMessage>[];
      ChatMessage? m;
      for (final cand in msgs) {
        if (cand.id == ref) {
          m = cand;
          break;
        }
      }
      debugPrint(
        'receipt ← $uid: $s ref=$ref '
        'found=${m != null} cur=${m?.status.name ?? '-'}',
      );
      if (m != null && _statusRank(status) > _statusRank(m.status)) {
        await ChatRepository.instance.updateMessageStatus(
          ref,
          status == MessageStatus.seen ? 'seen' : 'delivered',
        );
        _patchStatus(uid, ref, status);
      }
      // Receiver acknowledged — safe to drop the queued envelope now.
      // (No-op when the row was already removed or never existed.)
      unawaited(ChatRepository.instance.removeOutbox(ref).catchError((_) {}));
    }
  }

  int _statusRank(MessageStatus s) => switch (s) {
    MessageStatus.sending => 0,
    MessageStatus.sent => 1,
    MessageStatus.delivered => 2,
    MessageStatus.seen => 3,
    MessageStatus.failed || MessageStatus.cancelled => -1,
  };

  Future<void> _onMediaMeta(String uid, WireEnvelope env) async {
    final j = jsonDecode(
      utf8.decode(await _decrypt(uid, env)),
    ) as Map<String, dynamic>;
    final transferId = j['transferId'] as String;
    final size = j['size'] as int? ?? 0;
    final chunkCount = j['chunkCount'] as int? ?? 0;
    final kind = j['kind'] as String? ?? 'docs';
    // Sanity caps — a hostile/buggy meta must not allocate unbounded
    // memory (List.filled(chunkCount)) or buffer forever. Legit sends
    // max out at 256 MiB / 16 KiB ≈ 16k chunks; videos are held to the
    // same <11 MB rule as the sender-side validator.
    final overLimit = kind == 'videos'
        ? size >= videoMaxBytes
        : size > maxFileBytes;
    if (size <= 0 ||
        overLimit ||
        chunkCount <= 0 ||
        chunkCount > (1 << 15) ||
        _incomingMedia.length >= 8) {
      debugPrint('media-meta rejected ($uid): size=$size chunks=$chunkCount');
      // Tell the sender immediately instead of letting its watchdog
      // time out — env.msgId is the transferId, sender's row is
      // 'media-<transferId>'.
      unawaited(
        _sendCtrl(uid, {
          'k': 'receipt',
          'ref': 'media-${env.msgId}',
          's': 'failed',
        }),
      );
      return;
    }
    // Duplicate/replayed meta for a transfer already reassembling or
    // finished — ignore rather than double-buffering or clobbering the
    // completed message row with a fresh placeholder.
    if (_incomingMedia.containsKey(transferId)) return;
    final existing = await ChatRepository.instance.transferById(transferId);
    final status = existing?['status'] as String?;
    // A 'media-req' we sent means the user tapped download on the
    // placeholder — accept the replay even if the transfer already
    // completed (e.g. the local file was cleared afterwards).
    final manualReq = _dlRequests.contains(transferId);
    if (status == 'complete' && !manualReq) return;
    // 'awaiting_download'/'receiving' means the user already requested
    // this file manually (or a resend is in flight) — bypass the
    // auto-download preference for the replay.
    final manual =
        manualReq || status == 'awaiting_download' || status == 'receiving';
    if (!SettingsStore.instance.autoDownloadFor(kind) && !manual) {
      await _declineMedia(uid, env, j, transferId, kind);
      return;
    }
    _incomingMedia[transferId] = _IncomingMedia(
      transferId: transferId,
      peerUid: uid,
      msgId: env.msgId,
      name: j['name'] as String? ?? 'file',
      mime: j['mime'] as String? ?? 'application/octet-stream',
      size: size,
      sha256: j['sha256'] as String? ?? '',
      chunkCount: j['chunkCount'] as int? ?? 0,
      kind: kind,
      caption: j['caption'] as String?,
      sentAt: env.sentAt,
    );
    _setTransfer('media-$transferId', uid, 0, size, 'receiving');
    await ChatRepository.instance.createTransfer({
      'id': transferId,
      'conv_peer_uid': uid,
      'direction': 0,
      'name': j['name'],
      'mime': j['mime'],
      'size': j['size'],
      'sha256': j['sha256'],
      'status': 'receiving',
      'received_chunks': 0,
      'total_chunks': j['chunkCount'],
      'created_at': DateTime.now().millisecondsSinceEpoch,
    });
  }

  /// Auto-download is off for this media kind — don't spool a single
  /// chunk. Persist an 'awaiting_download' transfer + a placeholder
  /// message (metadata only, no file) so the bubble can offer
  /// tap-to-download later, then decline the sender's chunk stream.
  Future<void> _declineMedia(
    String uid,
    WireEnvelope env,
    Map<String, dynamic> j,
    String transferId,
    String kind,
  ) async {
    final name = j['name'] as String? ?? 'file';
    final mime = j['mime'] as String? ?? 'application/octet-stream';
    final size = j['size'] as int? ?? 0;
    final sha = j['sha256'] as String? ?? '';
    final chunkCount = j['chunkCount'] as int? ?? 0;
    final caption = j['caption'] as String?;
    final msgId = env.msgId;
    final now = env.sentAt > 0
        ? env.sentAt
        : DateTime.now().millisecondsSinceEpoch;
    await ChatRepository.instance.createTransfer({
      'id': transferId,
      'conv_peer_uid': uid,
      'direction': 0,
      'name': name,
      'mime': mime,
      'size': size,
      'sha256': sha,
      'status': 'awaiting_download',
      'received_chunks': 0,
      'total_chunks': chunkCount,
      'created_at': now,
      'kind': kind,
      'caption': ?caption,
      'msg_id': msgId,
      'meta_json': jsonEncode(j),
    });
    final label = _mediaLabel(kind, name);
    final display = (caption != null && caption.isNotEmpty)
        ? '$label — $caption'
        : label;
    final isOpen = _openChats.contains(uid);
    final id = 'media-$msgId';
    await ChatRepository.instance.insertMessage({
      'id': id,
      'conv_peer_uid': uid,
      'direction': 0,
      'type': _messageTypeFor(kind),
      'body': display,
      'status': isOpen ? 'seen' : 'delivered',
      'peer_msg_id': msgId,
      // media_path stays NULL — the file was never downloaded.
      'media_name': name,
      'media_mime': mime,
      'media_size': size,
      'media_sha256': sha,
      'created_at': now,
    });
    final peer = await peerFor(uid);
    await ChatRepository.instance.upsertConversation(
      peerUid: uid,
      peerName: peer.name,
      peerHandle: peer.handle,
      preview: display,
      lastMsgAt: now,
      unreadDelta: isOpen ? 0 : 1,
    );
    await _loadMessages(uid);
    // Decline the chunk stream, but still receipt the placeholder so
    // the sender's ticks behave like a normal delivered media message.
    unawaited(
      _sendCtrl(uid, {'k': 'media-ack', 'ref': transferId, 's': 'decline'}),
    );
    unawaited(
      _sendCtrl(uid, {'k': 'receipt', 'ref': id, 's': 'delivered'}),
    );
    if (isOpen) {
      if (SettingsStore.instance.readReceipts) {
        unawaited(_sendCtrl(uid, {'k': 'receipt', 'ref': id, 's': 'seen'}));
      }
      await ChatRepository.instance.updateMessageStatus(id, 'seen');
      _patchStatus(uid, id, MessageStatus.seen);
    }
  }

  Future<void> _onMediaChunk(String uid, WireEnvelope env) async {
    final j = jsonDecode(
      utf8.decode(await _decrypt(uid, env)),
    ) as Map<String, dynamic>;
    final transferId = j['transferId'] as String;
    final state = _incomingMedia[transferId];
    if (state == null) return; // meta not seen yet — drop
    final index = j['index'] as int;
    // Bounds + duplicate guard: SCTP is ordered/reliable, but a crafted
    // or retried envelope must not double-count or write out of range.
    if (index < 0 ||
        index >= state.chunkCount ||
        state.receivedIdx[index]) {
      return;
    }
    final data = base64Decode(j['data'] as String);
    try {
      await _spoolChunk(state, index, data);
    } catch (e) {
      // Don't count a chunk we failed to persist — the transfer stalls
      // and the sweep fails it rather than completing a corrupt file.
      debugPrint('media chunk spool failed ($uid idx=$index): $e');
      return;
    }
    state.receivedIdx[index] = true;
    state.received++;
    state.lastChunkAt = DateTime.now();
    // Progress in bytes — chunks are ~uniform so received/chunkCount
    // scaled by total size is accurate enough for the UI.
    final approxBytes = state.chunkCount == 0
        ? 0
        : (state.size * state.received / state.chunkCount).round();
    _setTransfer(
      'media-${state.transferId}',
      state.peerUid,
      approxBytes,
      state.size,
      'receiving',
    );
    await ChatRepository.instance.updateTransfer(transferId, {
      'received_chunks': state.received,
    });
    if (state.received == state.chunkCount) {
      await _finishMedia(state);
      _incomingMedia.remove(state.transferId);
    }
  }

  /// Append one decrypted chunk to the transfer's spool file. The
  /// DataChannel is ordered + reliable so chunks arrive at [nextIndex];
  /// [pending] covers the theoretical reorder case.
  Future<void> _spoolChunk(_IncomingMedia m, int index, Uint8List data) async {
    if (m.raf == null) {
      m.tmpPath = await MediaStore.instance.tempPathFor(m.transferId);
      m.raf = await File(m.tmpPath!).open(mode: FileMode.writeOnly);
    }
    if (index > m.nextIndex) {
      m.pending[index] = data;
      return;
    }
    if (index < m.nextIndex) return; // already written via pending drain
    await _writeChunk(m, data);
    while (m.pending.containsKey(m.nextIndex)) {
      await _writeChunk(m, m.pending.remove(m.nextIndex)!);
    }
  }

  Future<void> _writeChunk(_IncomingMedia m, Uint8List data) async {
    await m.raf!.setPosition(m.writeOffset);
    await m.raf!.writeFrom(data);
    m.writeOffset += data.length;
    m.nextIndex++;
  }

  Future<void> _deleteTemp(_IncomingMedia m) async {
    final raf = m.raf;
    m.raf = null;
    try {
      await raf?.close();
    } catch (_) {}
    final path = m.tmpPath;
    m.tmpPath = null;
    if (path == null) return;
    try {
      await File(path).delete();
    } catch (_) {}
  }

  Future<void> _finishMedia(_IncomingMedia m) async {
    try {
      await m.raf?.close();
    } catch (_) {}
    m.raf = null;

    Future<void> fail(String why) async {
      debugPrint(
        'media RECV FAILED ← ${m.peerUid}: $why '
        '(transferId=${m.transferId})',
      );
      _dlRequests.remove(m.transferId);
      _setTransfer('media-${m.transferId}', m.peerUid, 0, m.size, 'failed');
      await ChatRepository.instance.updateTransfer(m.transferId, {
        'status': 'failed',
      });
      unawaited(
        _sendCtrl(m.peerUid, {
          'k': 'receipt',
          'ref': 'media-${m.msgId}',
          's': 'failed',
        }),
      );
      await _deleteTemp(m);
    }

    final tmpPath = m.tmpPath;
    if (tmpPath == null || m.pending.isNotEmpty) {
      await fail('incomplete spool');
      return;
    }
    final tmp = File(tmpPath);
    if (!await tmp.exists()) {
      await fail('missing spool file');
      return;
    }

    // Integrity check — SHA-256 over the spooled file must match the
    // sender's manifest (streamed, no full-file buffer).
    if (m.sha256.isNotEmpty) {
      final actual = await _sha256File(tmpPath);
      if (actual != m.sha256) {
        await fail('sha256 mismatch');
        return;
      }
    }

    final fileName = '${m.transferId}-${_safeName(m.name)}';
    final String dest;
    try {
      dest = await MediaStore.instance.moveIntoPlace(
        tmpPath,
        m.kind,
        fileName,
      );
    } catch (e) {
      await fail('move failed: $e');
      return;
    }
    m.tmpPath = null;

    final now = m.sentAt > 0 ? m.sentAt : DateTime.now().millisecondsSinceEpoch;
    final isOpen = _openChats.contains(m.peerUid);
    final label = _mediaLabel(m.kind, m.name);
    final display = (m.caption != null && m.caption!.isNotEmpty)
        ? '$label — ${m.caption}'
        : label;
    await ChatRepository.instance.insertMessage({
      'id': 'media-${m.msgId}',
      'conv_peer_uid': m.peerUid,
      'direction': 0,
      'type': _messageTypeFor(m.kind),
      'body': display,
      'status': 'delivered',
      'peer_msg_id': m.msgId,
      'media_path': dest,
      'media_name': m.name,
      'media_mime': m.mime,
      'media_size': m.size,
      'media_sha256': m.sha256,
      'created_at': now,
    });
    final peer = await peerFor(m.peerUid);
    await ChatRepository.instance.upsertConversation(
      peerUid: m.peerUid,
      peerName: peer.name,
      peerHandle: peer.handle,
      preview: display,
      lastMsgAt: now,
      unreadDelta: isOpen ? 0 : 1,
    );
    await ChatRepository.instance.updateTransfer(m.transferId, {
      'status': 'complete',
      'path': dest,
    });
    _clearTransfer('media-${m.msgId}');
    _dlRequests.remove(m.transferId);
    // Confirms the sender's file actually arrived + verified — the
    // sender's own "sendMedia OK" log only means SCTP accepted it.
    debugPrint(
      'media RECV OK ← ${m.peerUid}: "${m.name}" '
      '(${(m.size / 1024).toStringAsFixed(0)} KiB, '
      '${m.chunkCount} chunks, sha256 verified)',
    );
    await _loadMessages(m.peerUid);
    unawaited(
      _sendCtrl(m.peerUid, {
        'k': 'receipt',
        'ref': 'media-${m.msgId}',
        's': 'delivered',
      }),
    );
    if (isOpen) {
      unawaited(
        _sendCtrl(m.peerUid, {
          'k': 'receipt',
          'ref': 'media-${m.msgId}',
          's': 'seen',
        }),
      );
    }
  }

  // ------------------------------------------------------------------
  // Receipts / seen
  // ------------------------------------------------------------------

  Future<void> _sendCtrl(String uid, Map<String, dynamic> payload) async {
    // Receipts are the sender's ONLY delivery signal — a single dropped
    // envelope leaves its tick stuck forever, so retry a few times.
    // Callers invoke this unawaited; retries don't block the envelope
    // tail. msgId differs per attempt — receivers treat receipts as
    // idempotent status updates, not deduped messages.
    for (var i = 0; i < 3; i++) {
      try {
        if (await _sendJsonEnvelope(
          uid,
          'ctrl',
          payload,
          msgId: _uuid.v4(),
        )) {
          return;
        }
      } catch (_) {}
      await Future.delayed(const Duration(milliseconds: 1500));
    }
  }

  Future<void> _sendSeenReceipts(String uid) async {
    if (!SettingsStore.instance.readReceipts) return;
    final row = await ChatRepository.instance.latestIncomingUnseen(uid);
    if (row == null) return;
    final ref = row['peer_msg_id'] as String?;
    if (ref == null) return;
    await _sendCtrl(uid, {'k': 'receipt', 'ref': ref, 's': 'seen'});
    final id = row['id'] as String;
    await ChatRepository.instance.updateMessageStatus(id, 'seen');
    _patchStatus(uid, id, MessageStatus.seen);
  }

  // ------------------------------------------------------------------
  // Firestore text transport
  // ------------------------------------------------------------------

  /// Create the server-side chat doc once per peer (idempotent).
  /// Coordination only (members + typing) — swallows errors so callers
  /// can fire-and-forget.
  Future<void> _ensureFsChat(String peerUid) async {
    if (_uid.isEmpty || Firebase.apps.isEmpty) return;
    if (_fsChatsReady.contains(peerUid)) return;
    try {
      await ConversationService.instance.ensureChat(peerUid, _uid);
      _fsChatsReady.add(peerUid);
    } catch (e) {
      debugPrint('ensureChat failed ($peerUid): $e');
    }
  }

  /// Re-send outgoing texts that failed hard earlier (status 'pending').
  /// Plaintext lives in the local row; we re-encrypt fresh on the P2P
  /// Signal lane and reuse the same msgId — the receiver's dedupe by
  /// local id makes a replay harmless. Anything that can't transmit is
  /// parked in the persistent outbox instead.
  Future<void> _retryPendingTexts(String peerUid) async {
    if (_uid.isEmpty || !_retryingTexts.add(peerUid)) return;
    try {
      final rows = await ChatRepository.instance.pendingOutgoingTexts(peerUid);
      for (final row in rows) {
        final msgId = row['id'] as String;
        // Deleted while we were offline — skip, don't re-enqueue.
        if (!await ChatRepository.instance.messageExists(msgId)) continue;
        final body = row['body'] as String? ?? '';
        final created =
            row['created_at'] as int? ?? DateTime.now().millisecondsSinceEpoch;
        if (body.isEmpty) continue;
        try {
          final env = await _textEnvelope(peerUid, msgId, body, created);
          // Older queued envelopes must go first — queue behind them
          // rather than overtaking.
          final queued = await ChatRepository.instance.outboxFor(peerUid);
          if (queued.isNotEmpty) {
            await ChatRepository.instance.enqueueOutbox(
              id: msgId,
              peerUid: peerUid,
              envelopeJson: env.encode(),
            );
            // Outbox owns it now — stop pending-retry from re-enqueueing.
            await ChatRepository.instance.updateMessageStatus(msgId, 'sending');
            continue;
          }
          final ok = await _deliver(
            peerUid,
            env,
            timeout: const Duration(seconds: 15),
          );
          if (ok) {
            await ChatRepository.instance.updateMessageStatus(msgId, 'sent');
            _patchStatus(peerUid, msgId, MessageStatus.sent);
          } else {
            await ChatRepository.instance.enqueueOutbox(
              id: msgId,
              peerUid: peerUid,
              envelopeJson: env.encode(),
            );
            await ChatRepository.instance.updateMessageStatus(msgId, 'sending');
          }
        } catch (_) {
          // Still failing (e.g. no published keys) — leave 'pending';
          // the next trigger retries again.
        }
      }
    } catch (_) {
    } finally {
      _retryingTexts.remove(peerUid);
    }
  }

  /// Global chats-doc listener: discovers conversations we're a member
  /// of (new peer → stub conversation + message subscription) and reads
  /// typing flags for every chat at once.
  void _onChatsSnapshot(QuerySnapshot<Map<String, dynamic>> snap) {
    for (final doc in snap.docs) {
      final data = doc.data();
      final members =
          (data['members'] as List?)?.whereType<String>().toList() ??
          const <String>[];
      if (members.length != 2) continue;
      final other = members.firstWhere((m) => m != _uid, orElse: () => '');
      if (other.isEmpty || SettingsStore.instance.isBlocked(other)) {
        continue;
      }

      // Typing flag — {uid: {active, at}}; fresh = active && <15 s old.
      final typingMap = data['typing'] as Map?;
      final t = typingMap?[other];
      var typing = false;
      if (t is Map && t['active'] == true) {
        final at = t['at'];
        if (at is Timestamp) {
          typing = DateTime.now().difference(at.toDate()).inSeconds < 15;
        }
      }
      if ((_typing[other] ?? false) != typing) {
        _typing[other] = typing;
        if (typing) {
          _typingTimers[other]?.cancel();
          _typingTimers[other] = Timer(const Duration(seconds: 6), () {
            _typing[other] = false;
            notifyListeners();
          });
        }
        notifyListeners();
      }

      // New conversation discovery — create a local stub so the peer
      // appears in the chat list even before any message arrives.
      if (!_knownConvUids.contains(other)) {
        _knownConvUids.add(other);
        unawaited(() async {
          try {
            final peer = await peerFor(other);
            await ChatRepository.instance.upsertConversation(
              peerUid: other,
              peerName: peer.name,
              peerHandle: peer.handle,
            );
          } catch (_) {}
        }());
      }
    }
  }

  /// The whole conversation lives in one Firestore doc, so the live
  /// listener always has full history — there is no older page to fetch.
  bool hasEarlier(String peerUid) => false;

  /// No-op kept for the chat UI's "load earlier" affordance.
  Future<void> loadEarlier(String peerUid) async {}

  // ------------------------------------------------------------------
  // Conversation flags — mute / archive / pin (local SQLite)
  // ------------------------------------------------------------------

  Future<void> _ensureConvMeta(String peerUid) async {
    if (_metaLoaded.contains(peerUid)) return;
    _metaLoaded.add(peerUid);
    try {
      final row = await ChatRepository.instance.conversationRow(peerUid);
      if (row != null) {
        _convMuted[peerUid] = row['muted'] == 1;
        _convArchived[peerUid] = row['archived'] == 1;
        _convPinned[peerUid] = row['pinned'] == 1;
      }
    } catch (_) {}
  }

  /// Public wrapper so screens can await flag state before showing UI.
  Future<void> loadConvMeta(String peerUid) => _ensureConvMeta(peerUid);

  bool isMuted(String uid) => _convMuted[uid] ?? false;
  bool isArchived(String uid) => _convArchived[uid] ?? false;
  bool isPinned(String uid) => _convPinned[uid] ?? false;

  Future<void> toggleMute(String uid) =>
      _setConvFlag(uid, muted: !isMuted(uid));
  Future<void> toggleArchive(String uid) =>
      _setConvFlag(uid, archived: !isArchived(uid));
  Future<void> togglePin(String uid) =>
      _setConvFlag(uid, pinned: !isPinned(uid));

  Future<void> _setConvFlag(
    String uid, {
    bool? muted,
    bool? archived,
    bool? pinned,
  }) async {
    await _ensureConvMeta(uid);
    if (muted != null) _convMuted[uid] = muted;
    if (archived != null) _convArchived[uid] = archived;
    if (pinned != null) _convPinned[uid] = pinned;
    try {
      await ChatRepository.instance.setConvFlag(
        uid,
        muted: muted,
        archived: archived,
        pinned: pinned,
      );
    } catch (_) {}
    notifyListeners();
  }

  /// Unarchive — used by the archived-chats sheet.
  Future<void> unarchive(String uid) => _setConvFlag(uid, archived: false);

  /// Delete one message for THIS user only. Local-only now that message
  /// content never touches Firestore — removes the SQLite row (and the
  /// media file is left for the storage screen's orphan cleanup).
  ///
  /// Exception: an OUTGOING message the peer hasn't confirmed receiving
  /// is also unsent — its queued outbox envelope is dropped and any
  /// in-flight media transfer is cancelled, so the peer never sees a
  /// message the sender already deleted. Once 'delivered'/'seen' the
  /// bytes are gone; deletion is local-only from then on.
  Future<void> deleteMessage(String peerUid, String msgId) async {
    final row = await ChatRepository.instance.messageById(msgId);
    if (row != null && row['direction'] == 1) {
      final status = row['status'] as String? ?? '';
      if (status == 'sending' ||
          status == 'pending' ||
          status == 'sent' ||
          status == 'failed') {
        // Outbox rows linger after send until the receipt arrives —
        // removing it also blocks the lost-ack resend window.
        unawaited(
          ChatRepository.instance.removeOutbox(msgId).catchError((_) {}),
        );
        if (msgId.startsWith('media-')) {
          cancelTransfer(msgId.substring(6));
        }
      }
    }
    await ChatRepository.instance.deleteMessage(msgId);
    _messages[peerUid]?.removeWhere((m) => m.id == msgId);
    notifyListeners();
  }

  /// Delete the whole conversation for THIS user only — wipes local
  /// history. New incoming messages still arrive (P2P has no
  /// subscription; the next envelope recreates the conversation row).
  Future<void> deleteConversation(String peerUid) async {
    await ChatRepository.instance.deleteConversation(peerUid);
    _messages.remove(peerUid);
    _typing.remove(peerUid);
    _typingTimers.remove(peerUid)?.cancel();
    notifyListeners();
  }

  /// Remove a contact entirely: local history + queued sends + transfer
  /// manifests + media files, and every cached runtime trace (session,
  /// presence watch, profile cache, dial eligibility). The peer is NOT
  /// blocked — if they message again the conversation row is recreated;
  /// re-adding works via handle/QR lookup.
  Future<void> deleteContact(String peerUid) async {
    // Media files referenced by this peer's messages — delete the files
    // themselves, not just the DB paths (deletePeerData wipes the rows).
    List<String> mediaPaths = const [];
    try {
      mediaPaths = await ChatRepository.instance.mediaPathsForPeer(peerUid);
    } catch (_) {}

    // Cancel in-flight transfers with this peer (outgoing sends stop;
    // incoming reassembly rows are wiped by deletePeerData below).
    for (final e in _transferPeers.entries.toList()) {
      if (e.value == peerUid) {
        if (e.key.startsWith('media-')) cancelTransfer(e.key.substring(6));
        _clearTransfer(e.key);
      }
    }

    await ChatRepository.instance.deletePeerData(peerUid);
    for (final path in mediaPaths) {
      try {
        await File(path).delete();
      } catch (_) {}
    }

    // Drop the live session + all cached per-peer state.
    final s = _sessions.remove(peerUid);
    if (s != null) unawaited(s.dispose());
    _linkStates.remove(peerUid);
    _peers.remove(peerUid);
    _peerStubAt.remove(peerUid);
    _peerFetchedAt.remove(peerUid);
    _eligiblePeers.remove(peerUid);
    _pendingCalls.remove(peerUid);
    _presenceSubs.remove(peerUid)?.cancel();
    peerOnline.remove(peerUid);
    _typing.remove(peerUid);
    _typingTimers.remove(peerUid)?.cancel();
    _openChats.remove(peerUid);
    _messages.remove(peerUid);
    notifyListeners();
  }

  // ------------------------------------------------------------------
  // Helpers
  // ------------------------------------------------------------------

  ProtocolAddress _addr(
    String uid, {
    int deviceId = SignalCryptoService.deviceIdP2p,
  }) => ProtocolAddress(name: uid, deviceId: deviceId);

  void _patchStatus(String uid, String id, MessageStatus status) {
    final list = _messages[uid];
    if (list == null) return;
    final i = list.indexWhere((m) => m.id == id);
    if (i < 0) return;
    final old = list[i];
    list[i] = ChatMessage(
      id: old.id,
      text: old.text,
      isMine: old.isMine,
      timestamp: old.timestamp,
      status: status,
      type: old.type,
      duration: old.duration,
      mediaPath: old.mediaPath,
      mediaName: old.mediaName,
      mediaMime: old.mediaMime,
      mediaSize: old.mediaSize,
      transfer: _transfers[old.id],
    );
    notifyListeners();
  }

  ChatMessage _rowToMessage(Map<String, dynamic> r) {
    final created = r['created_at'] as int? ?? 0;
    final type = switch (r['type'] as String? ?? 'text') {
      'image' => MessageType.image,
      'video' => MessageType.video,
      'audio' => MessageType.voice,
      'file' => MessageType.file,
      _ => MessageType.text,
    };
    final status = switch (r['status'] as String? ?? 'sent') {
      'sending' => MessageStatus.sending,
      'pending' => MessageStatus.sending,
      'delivered' => MessageStatus.delivered,
      'seen' => MessageStatus.seen,
      'failed' => MessageStatus.failed,
      'cancelled' => MessageStatus.cancelled,
      _ => MessageStatus.sent,
    };
    final id = r['id'] as String;
    final mediaPath = r['media_path'] as String?;
    return ChatMessage(
      id: id,
      text: r['body'] as String? ?? '',
      isMine: (r['direction'] as int? ?? 0) == 1,
      timestamp: _hhmm(created),
      status: status,
      type: type,
      mediaPath: mediaPath,
      mediaName: r['media_name'] as String?,
      mediaMime: r['media_mime'] as String?,
      mediaSize: r['media_size'] as int?,
      transfer: _transfers[id],
    );
  }

  static String _hhmm(int ms) {
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    final h = d.hour.toString().padLeft(2, '0');
    final m = d.minute.toString().padLeft(2, '0');
    return '$h:$m';
  }

  static String _mediaLabel(String kind, String name) => switch (kind) {
    'images' => 'Photo · $name',
    'videos' => 'Video · $name',
    'audio' => 'Audio · $name',
    _ => 'Document · $name',
  };

  static String _messageTypeFor(String kind) => switch (kind) {
    'images' => 'image',
    'videos' => 'video',
    'audio' => 'audio',
    _ => 'file',
  };

  static MessageType _chatTypeFor(String kind) => switch (kind) {
    'images' => MessageType.image,
    'videos' => MessageType.video,
    'audio' => MessageType.voice,
    _ => MessageType.file,
  };

  static String _safeName(String name) =>
      name.replaceAll(RegExp(r'[^\w.\- ]'), '_');

  static Future<String> _sha256File(String path) async {
    final file = File(path);
    final sink = _DigestSink();
    final conv = sha256.startChunkedConversion(sink);
    await for (final chunk in file.openRead()) {
      conv.add(chunk);
    }
    conv.close();
    return sink.digest?.toString() ?? '';
  }
}

class _DigestSink implements Sink<Digest> {
  Digest? digest;
  @override
  void add(Digest data) => digest = data;
  void addError(Object error, [StackTrace? stackTrace]) {}
  @override
  void close() {}
}

class _IncomingMedia {
  _IncomingMedia({
    required this.transferId,
    required this.peerUid,
    required this.msgId,
    required this.name,
    required this.mime,
    required this.size,
    required this.sha256,
    required this.chunkCount,
    required this.kind,
    required this.caption,
    required this.sentAt,
  });

  final String transferId;
  final String peerUid;
  final String msgId;
  final String name;
  final String mime;
  final int size;
  final String sha256;
  final int chunkCount;
  final String kind;
  final String? caption;
  final int sentAt;

  /// Bitmap of received chunk indexes — dedupe without holding chunk
  /// bytes. The DataChannel is ordered + reliable, so [nextIndex] tracks
  /// the sequential write position into the spool file.
  late final List<bool> receivedIdx = List.filled(
    chunkCount,
    false,
    growable: false,
  );
  int received = 0;
  DateTime lastChunkAt = DateTime.now();

  /// Spool file — plaintext chunks appended in index order. Keeps
  /// multi-hundred-MB transfers out of memory entirely.
  RandomAccessFile? raf;
  String? tmpPath;
  int writeOffset = 0;
  int nextIndex = 0;
  final Map<int, Uint8List> pending = {};
}
