import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../config/turn_config.dart';
import 'signaling_service.dart';

enum PeerLinkState {
  idle,
  ringing,
  connecting,
  connected,
  reconnecting,
  failed,
  closed,
}

/// One WebRTC peer connection + its `chat` DataChannel.
///
/// Responsibilities:
///  - SDP offer/answer + ICE exchange via SignalingService (ephemeral docs)
///  - DataChannel lifecycle (ordered, reliable — required for ratchet order
///    and media chunk reassembly)
///  - Connection state machine, ICE restart on network change, reconnect
///
/// This class moves *opaque envelopes* only — encryption is handled above
/// it by SignalCryptoService.
class PeerSession {
  PeerSession({required this.localUid})
    : _signaling = SignalingService.instance;

  final String localUid;
  final SignalingService _signaling;

  RTCPeerConnection? _pc;
  RTCDataChannel? _channel;
  String? _sessionId;
  String? _peerUid;
  bool _isCaller = false;

  final _incoming = StreamController<String>.broadcast();
  final _state = StreamController<PeerLinkState>.broadcast();

  /// Fires every time the DataChannel reaches RTCDataChannelOpen —
  /// including when PeerLinkState was already 'connected' (ICE can
  /// report connected before the channel opens, and _setState won't
  /// re-emit an unchanged state). This is the only trustworthy "safe
  /// to send" signal for queued envelopes.
  final _ready = StreamController<void>.broadcast();
  Stream<void> get readyEvents => _ready.stream;
  final _seenRemoteIce = <String>{};
  final _pendingIce = <Map<String, dynamic>>[];

  /// Per-side count of remote ICE candidates already handed to
  /// addCandidate. The signaling arrays only grow (arrayUnion appends),
  /// so each snapshot only needs to process the tail past this index —
  /// no more O(n²) full-array rescans per candidate write.
  final _iceOffsets = <String, int>{};

  /// True once the session doc is deleted (connected/declined/closed) —
  /// late ICE candidates must not be written (they'd fail rules or, on
  /// older rule sets, resurrect the deleted doc).
  bool _signalingDone = false;
  final _random = Random();

  // ------------------------------------------------------------------
  // Connection diagnostics counters (per session)
  // ------------------------------------------------------------------
  int pcCreations = 0;
  int dcCreations = 0;
  int negotiationCount = 0;
  int reconnectCount = 0;
  int localCandidateCount = 0;
  int remoteCandidateCount = 0;
  int transportLostCount = 0;

  /// Non-loopback candidates gathered for the current attempt. Zero at
  /// gathering-complete means no network route exists (radio off, dead
  /// Wi-Fi, emulator without NAT) — loopback candidates can never reach
  /// a remote peer, so the attempt is doomed regardless of signaling.
  int _usableCandidates = 0;

  /// When the current connection was established (null while down).
  DateTime? connectedAt;
  int _uptimeMs = 0;

  /// Uptime of the current/most recent connection in ms.
  int get uptimeMs =>
      _uptimeMs +
      (connectedAt == null
          ? 0
          : DateTime.now().difference(connectedAt!).inMilliseconds);

  /// Connection timing metrics (ms) — populated during setup.
  final _metrics = <String, int>{};
  Map<String, int> get metrics => Map.unmodifiable(_metrics);

  /// 'direct' | 'relay' | null — detected from the selected ICE pair.
  String? _connectionPath;
  String? get connectionPath => _connectionPath;

  DateTime _t0 = DateTime.now();
  String? _pendingOfferSdp;

  StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>? _docSub;
  Timer? _connectTimer;
  Timer? _reconnectTimer;
  int _reconnectAttempts = 0;

  /// Bumped by every lifecycle entry point (startCall/acceptCall/close).
  /// Async continuations compare against the value captured at entry —
  /// a superseded attempt (glare resolution, close, re-dial) must not
  /// resurrect _sessionId/_pc or write to orphan signal docs.
  int _epoch = 0;

  Stream<String> get incomingEnvelopes => _incoming.stream;
  Stream<PeerLinkState> get states => _state.stream;
  PeerLinkState _current = PeerLinkState.idle;
  PeerLinkState get current => _current;

  bool get isConnected =>
      _current == PeerLinkState.connected &&
      (_channel?.state == RTCDataChannelState.RTCDataChannelOpen);

  /// Exposed for glare handling: which peer this session targets,
  /// whether we are the caller, and whether a call is in flight.
  String? get peerUid => _peerUid;
  bool get isCallerRole => _isCaller;
  /// True while a call handshake is actually in flight. 'reconnecting'
  /// is deliberately NOT in-progress: it means "between retries" — the
  /// transport is already lost — so startCall/acceptCall/reconnect must
  /// be allowed to proceed. (Treating it as in-progress deadlocked the
  /// reconnect loop: the retry timer's startCall no-op'd forever.)
  bool get inProgress =>
      _current == PeerLinkState.ringing ||
      _current == PeerLinkState.connecting;

  void _setState(PeerLinkState s) {
    if (_current != s) {
      debugPrint('PeerSession[$localUid→$_peerUid] $_current → $s');
    }
    _current = s;
    if (!_state.isClosed) _state.add(s);
  }

  // ------------------------------------------------------------------
  // Outgoing call (caller role)
  // ------------------------------------------------------------------

  /// Start a call to [peerUid]: creates the ephemeral signal doc, builds
  /// the offer, and waits for the answer + ICE.
  ///
  /// The Firestore session doc and the local PeerConnection/offer are
  /// created CONCURRENTLY — they don't depend on each other. ICE
  /// candidates that arrive before the doc id exists are buffered in
  /// [_pendingIce] and flushed once signaling is ready.
  Future<void> startCall(String peerUid) async {
    // Guard INSIDE the session too — _warmLink/_ensureConnected/
    // _scheduleReconnect/openChat can all race to call this; tearing
    // down a live handshake because a second caller showed up was the
    // connect→closed→connect churn seen in logs.
    if (_current == PeerLinkState.connected || inProgress) return;
    final epoch = ++_epoch;
    // Claim caller role + ringing state BEFORE the teardown await —
    // otherwise an incoming doc landing in that gap sees inProgress==
    // false and both sides accept each other's calls (double-callee
    // deadlock). _teardownPeerConnection doesn't touch these fields.
    _peerUid = peerUid;
    _isCaller = true;
    _signalingDone = false;
    _setState(PeerLinkState.ringing);
    await _teardownPeerConnection();
    if (epoch != _epoch) return; // superseded during teardown
    // A previous attempt's signal doc may still be live ('offered',
    // unanswered) — delete it so the peer can't acceptCall a corpse.
    final staleId = _sessionId;
    _sessionId = null;
    if (staleId != null) unawaited(_signaling.endSession(staleId));
    negotiationCount++;
    _t0 = DateTime.now();
    _metrics.clear();
    _armConnectTimeout();

    final sessionFuture = _signaling.createSession(
      callerUid: localUid,
      calleeUid: peerUid,
    );
    try {
      await _createPeerConnection(isCaller: true, epoch: epoch);
    } catch (e) {
      // Don't leave the session-doc future unhandled — its rejection
      // would surface as an uncaught async error.
      unawaited(sessionFuture.catchError((_) => ''));
      rethrow;
    }

    final sessionId = await sessionFuture;
    if (epoch != _epoch) {
      // A newer attempt (glare acceptCall, close, re-dial) took over
      // while signaling was in flight — delete the orphan doc so the
      // peer can't answer a corpse, and don't clobber live state.
      unawaited(_signaling.endSession(sessionId));
      return;
    }
    _sessionId = sessionId;
    _metrics['signalingMs'] = DateTime.now().difference(_t0).inMilliseconds;
    _listenToSessionDoc();
    _flushPendingIce();
    if (epoch != _epoch) return;
    // Offer SDP was produced inside _createPeerConnection — publish it now
    // that the doc exists.
    final sdp = _pendingOfferSdp;
    if (sdp != null) {
      await _signaling.setOffer(_sessionId!, sdp);
      _pendingOfferSdp = null;
    }
  }

  void _flushPendingIce() {
    final id = _sessionId;
    if (id == null) return;
    for (final c in _pendingIce) {
      _signaling.addIceCandidate(id, _isCaller ? 'caller' : 'callee', c);
    }
    _pendingIce.clear();
  }

  // ------------------------------------------------------------------
  // Incoming call (callee role)
  // ------------------------------------------------------------------

  /// Accept an incoming session. [doc] is the signal doc snapshot.
  Future<void> acceptCall(
    String sessionId,
    String peerUid,
    Map<String, dynamic> doc,
  ) async {
    // A second incoming doc must not restart a live handshake — the
    // glare path declines (→ closed) before calling this, so inProgress
    // here always means "someone else already won this race".
    //
    // 'connected' does NOT block: a fresh offer means the peer rebuilt
    // its PeerConnection (app restart / transport loss), so our session
    // is a zombie even if our ICE hasn't noticed yet — accept and
    // replace it rather than ignoring the call until timeout.
    if (inProgress) return;
    final epoch = ++_epoch;
    // Claim callee role + connecting state before the teardown await —
    // same gap as startCall: a concurrent startCall/re-dial must see
    // inProgress and back off instead of racing the accept.
    _peerUid = peerUid;
    _isCaller = false;
    _signalingDone = false;
    _connectionPath = null;
    _setState(PeerLinkState.connecting);
    await _teardownPeerConnection();
    if (epoch != _epoch) return; // superseded during teardown
    // Same orphan cleanup as startCall — a stale outgoing doc must not
    // linger for the peer to answer.
    final staleId = _sessionId;
    _sessionId = null;
    if (staleId != null && staleId != sessionId) {
      unawaited(_signaling.endSession(staleId));
    }
    _sessionId = sessionId;
    negotiationCount++;
    _t0 = DateTime.now();
    _metrics.clear();
    _armConnectTimeout();
    _listenToSessionDoc();
    await _createPeerConnection(isCaller: false, epoch: epoch);
    if (epoch != _epoch) return;
    // The offer should already be in the doc; process what exists now and
    // keep listening for late ICE candidates.
    await _handleRemoteDescription(doc);
  }

  /// Decline / cancel: removes the ephemeral doc.
  Future<void> decline() async {
    final id = _sessionId;
    await close();
    if (id != null) await _signaling.endSession(id);
  }

  /// Force a fresh call attempt — used when internet connectivity is
  /// restored. No-op while a call is already in flight or connected.
  Future<void> reconnect() async {
    final peer = _peerUid;
    if (peer == null) return;
    if (_current == PeerLinkState.connected ||
        _current == PeerLinkState.connecting ||
        _current == PeerLinkState.ringing) {
      return;
    }
    _reconnectAttempts = 0;
    reconnectCount++;
    try {
      await startCall(peer);
    } catch (_) {
      // Offline / signaling unreachable — the retry loop takes over.
    }
  }

  // ------------------------------------------------------------------
  // Data channel I/O — envelopes are opaque JSON strings
  // ------------------------------------------------------------------

  /// SCTP bufferedAmount — bytes queued but not yet transmitted.
  /// Used for backpressure: chunk senders pause while this is high.
  int get bufferedAmount => _channel?.bufferedAmount ?? 0;

  /// Returns true when the envelope was handed to the DataChannel.
  /// False means it was dropped (channel not open) — caller should
  /// enqueue it in the outbox instead.
  bool sendEnvelope(String envelopeJson) {
    final ch = _channel;
    if (ch == null || ch.state != RTCDataChannelState.RTCDataChannelOpen) {
      return false;
    }
    ch.send(RTCDataChannelMessage(envelopeJson));
    return true;
  }

  // ------------------------------------------------------------------
  // Internals
  // ------------------------------------------------------------------

  Future<void> _createPeerConnection({
    required bool isCaller,
    int? epoch,
  }) async {
    pcCreations++;
    final pc = await createPeerConnection({
      'iceServers': TurnConfig.iceServers,
    }, {});
    if (epoch != null && epoch != _epoch) {
      // Superseded while the PeerConnection was being built — a stale
      // attempt must not steal _pc/_channel from the live one.
      await pc.close();
      return;
    }
    _pc = pc;

    // Every callback is guarded by identical(_pc, pc): a torn-down
    // PeerConnection can still deliver queued events (disconnected,
    // failed, late ICE candidates) AFTER a new session has started —
    // without this, a stale 'failed' would kill the healthy handshake.
    pc.onIceCandidate = (RTCIceCandidate c) {
      if (!identical(_pc, pc)) return;
      final raw = c.candidate ?? '';
      // 127.x / ::1 host candidates only reach this same device — they
      // don't count as a usable route to the remote peer.
      if (!raw.contains('127.') && !raw.contains('::1')) {
        _usableCandidates++;
      }
      // Session already ended — the doc is deleted; writing would fail
      // rules at best or resurrect the doc at worst.
      if (_signalingDone) return;
      final cand = <String, dynamic>{
        'candidate': c.candidate,
        'sdpMid': c.sdpMid,
        'sdpMLineIndex': c.sdpMLineIndex,
      };
      final id = _sessionId;
      // Session doc may still be creating (parallel startup) — buffer
      // instead of dropping early candidates.
      if (id == null) {
        _pendingIce.add(cand);
        return;
      }
      localCandidateCount++;
      _signaling.addIceCandidate(id, _isCaller ? 'caller' : 'callee', cand);
    };

    // ICE gathering finished — flush whatever candidates are still
    // buffered so the peer gets the complete set without waiting for
    // the next 200 ms tick.
    pc.onIceGatheringState = (RTCIceGatheringState s) {
      if (!identical(_pc, pc)) return;
      if (s == RTCIceGatheringState.RTCIceGatheringStateComplete) {
        final id = _sessionId;
        if (id != null && !_signalingDone) {
          unawaited(_signaling.flushIceCandidates(id));
        }
        // Only loopback candidates → no route to ANY peer. Fail fast
        // instead of burning the 60 s connect timeout per attempt; the
        // backoff loop + ConnectivityService restore still apply.
        if (_usableCandidates == 0 &&
            (_current == PeerLinkState.ringing ||
                _current == PeerLinkState.connecting)) {
          debugPrint(
            'PeerSession[$localUid→$_peerUid] ICE gathering produced '
            'only loopback candidates — no network route, failing fast',
          );
          _setState(PeerLinkState.failed);
          _scheduleReconnect();
        }
      }
    };

    pc.onConnectionState = (RTCPeerConnectionState s) {
      if (!identical(_pc, pc)) return;
      switch (s) {
        case RTCPeerConnectionState.RTCPeerConnectionStateConnected:
          _onConnected();
          break;
        case RTCPeerConnectionState.RTCPeerConnectionStateFailed:
        case RTCPeerConnectionState.RTCPeerConnectionStateDisconnected:
          _onTransportLost();
          break;
        case RTCPeerConnectionState.RTCPeerConnectionStateClosed:
          _setState(PeerLinkState.closed);
          break;
        default:
          break;
      }
    };

    pc.onIceConnectionState = (RTCIceConnectionState s) {
      if (!identical(_pc, pc)) return;
      debugPrint('PeerSession[$localUid→$_peerUid] ICE: $s');
      // First ICE connected/completed — timestamp for perf comparison.
      if ((s == RTCIceConnectionState.RTCIceConnectionStateConnected ||
              s == RTCIceConnectionState.RTCIceConnectionStateCompleted) &&
          !_metrics.containsKey('iceMs')) {
        _metrics['iceMs'] = DateTime.now().difference(_t0).inMilliseconds;
      }
      if (s == RTCIceConnectionState.RTCIceConnectionStateFailed) {
        _onTransportLost();
      }
    };

    if (isCaller) {
      _channel = await pc.createDataChannel('chat', RTCDataChannelInit());
      dcCreations++;
      _wireChannel(_channel!);
      final offer = await pc.createOffer();
      await pc.setLocalDescription(offer);
      // setOffer is deferred to startCall — the signal doc id may not
      // exist yet while createSession is still in flight.
      _pendingOfferSdp = offer.sdp ?? '';
    } else {
      pc.onDataChannel = (RTCDataChannel ch) {
        if (!identical(_pc, pc)) return;
        _channel = ch;
        dcCreations++;
        _wireChannel(ch);
      };
    }
  }

  void _wireChannel(RTCDataChannel ch) {
    ch.onMessage = (RTCDataChannelMessage msg) {
      // Ignore events from a channel that was replaced by a newer
      // session — its messages belong to a dead handshake.
      if (!identical(_channel, ch)) return;
      final text = msg.isBinary
          ? utf8.decode(msg.binary, allowMalformed: true)
          : msg.text;
      if (text.isNotEmpty && !_incoming.isClosed) _incoming.add(text);
    };
    ch.onDataChannelState = (RTCDataChannelState s) {
      if (!identical(_channel, ch)) return;
      // Caller sits in 'ringing' until ICE connects; callee in
      // 'connecting'. Accept open from either.
      debugPrint('PeerSession[$localUid→$_peerUid] channel: $s');
      if (s == RTCDataChannelState.RTCDataChannelOpen) {
        if (!_ready.isClosed) _ready.add(null);
        if (!_metrics.containsKey('channelOpenMs')) {
          _metrics['channelOpenMs'] = DateTime.now()
              .difference(_t0)
              .inMilliseconds;
        }
        if (_current == PeerLinkState.connecting ||
            _current == PeerLinkState.ringing) {
          _onConnected();
        }
      } else if ((s == RTCDataChannelState.RTCDataChannelClosed ||
              s == RTCDataChannelState.RTCDataChannelClosing) &&
          _current == PeerLinkState.connected) {
        // DataChannel died while the link looked healthy — the SCTP
        // association is gone even if ICE hasn't reported failed yet.
        // Treat as transport loss so the reconnect loop rebuilds.
        _onTransportLost();
      }
    };
  }

  void _listenToSessionDoc() {
    final id = _sessionId;
    if (id == null) return;
    final epoch = _epoch;
    _docSub = _signaling.watchSession(id).listen((snap) {
      // A newer attempt owns the session now — this listener's doc is
      // dead; its snapshots (or its deletion) must not touch live state.
      if (epoch != _epoch) return;
      if (!snap.exists) {
        // Doc deleted. Participants delete it on successful connect —
        // if we already applied the remote SDP our ICE is still
        // legitimately in flight and closing here would kill a healthy
        // handshake (this was the "connects then drops to standby" bug).
        // Only a missing doc BEFORE SDP exchange means decline/timeout.
        if (!_remoteDescSet &&
            (_current == PeerLinkState.ringing ||
                _current == PeerLinkState.connecting ||
                _current == PeerLinkState.reconnecting)) {
          unawaited(close());
        }
        return;
      }
      unawaited(_handleRemoteDescription(snap.data() ?? {}));
    });
  }

  Future<void> _handleRemoteDescription(Map<String, dynamic> data) async {
    final pc = _pc;
    final id = _sessionId;
    if (pc == null || id == null) return;

    // Answer (caller side) — apply once.
    if (_isCaller &&
        data['answer'] is Map &&
        _remoteSdpApplied != (data['answer']['sdp'] as String? ?? '')) {
      debugPrint('PeerSession[$localUid→$_peerUid] got answer');
      final a = data['answer'] as Map;
      _remoteSdpApplied = a['sdp'] as String? ?? '';
      _metrics['sdpMs'] = DateTime.now().difference(_t0).inMilliseconds;
      await pc.setRemoteDescription(
        RTCSessionDescription(_remoteSdpApplied, 'answer'),
      );
      _remoteDescSet = true;
    }
    // Offer (callee side) — apply once.
    if (!_isCaller &&
        data['offer'] is Map &&
        !_calleeOfferApplied &&
        _current == PeerLinkState.connecting) {
      debugPrint('PeerSession[$localUid→$_peerUid] got offer');
      _calleeOfferApplied = true;
      _metrics['sdpMs'] = DateTime.now().difference(_t0).inMilliseconds;
      final o = data['offer'] as Map;
      await pc.setRemoteDescription(
        RTCSessionDescription(o['sdp'] as String? ?? '', 'offer'),
      );
      _remoteDescSet = true;
      final answer = await pc.createAnswer();
      await pc.setLocalDescription(answer);
      await _signaling.setAnswer(id, answer.sdp ?? '');
    }
    // ICE candidates keep arriving after SDP exchange — only the tail
    // past the last processed index is new (arrays only grow).
    // addCandidate requires the remote description first.
    if (_remoteDescSet) {
      try {
        await _syncRemoteIce(data, _isCaller ? 'callee' : 'caller');
      } catch (e) {
        debugPrint('remote ICE sync failed ($localUid): $e');
      }
    }
  }

  String _remoteSdpApplied = '';
  bool _calleeOfferApplied = false;
  bool _remoteDescSet = false;

  Future<void> _syncRemoteIce(Map<String, dynamic> data, String side) async {
    final pc = _pc;
    if (pc == null) return;
    final list = _signaling.iceCandidatesOf(data, side);
    // Process only candidates appended since the last snapshot. The
    // array is append-only (arrayUnion), so index order == arrival order.
    var i = _iceOffsets[side] ?? 0;
    if (i > list.length) i = 0; // doc recreated — rescan defensively
    for (; i < list.length; i++) {
      final c = list[i];
      final key = '${c['candidate']}|${c['sdpMid']}';
      if (_seenRemoteIce.add(key)) {
        remoteCandidateCount++;
        await pc.addCandidate(
          RTCIceCandidate(
            c['candidate'] as String?,
            c['sdpMid'] as String?,
            c['sdpMLineIndex'] as int?,
          ),
        );
      }
    }
    _iceOffsets[side] = list.length;
  }

  void _onConnected() {
    _connectTimer?.cancel();
    _connectTimer = null;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _reconnectAttempts = 0;
    _metrics['totalMs'] = DateTime.now().difference(_t0).inMilliseconds;
    _metrics['localCandidates'] = localCandidateCount;
    _metrics['remoteCandidates'] = remoteCandidateCount;
    _setState(PeerLinkState.connected);
    connectedAt = DateTime.now();
    unawaited(_detectPath());
    debugPrint(
      'PeerSession[$localUid→$_peerUid] connected '
      'in ${_metrics['totalMs']}ms '
      '(signaling ${_metrics['signalingMs'] ?? '-'}, '
      'sdp ${_metrics['sdpMs'] ?? '-'}, '
      'ice ${_metrics['iceMs'] ?? '-'}, '
      'channel ${_metrics['channelOpenMs'] ?? '-'}ms, '
      'cands ${_metrics['localCandidates'] ?? 0}+${_metrics['remoteCandidates'] ?? 0}) '
      'path=$_connectionPath',
    );
    // Signaling is done — stop listening and drop late candidates so
    // they can't write to the doc we're about to delete.
    _signalingDone = true;
    unawaited(_docSub?.cancel());
    _docSub = null;
    // Ephemeral doc has done its job — delete it immediately.
    final id = _sessionId;
    if (id != null) unawaited(_signaling.endSession(id));
  }

  /// Inspect the selected ICE candidate pair via getStats() to learn
  /// whether media flows direct P2P or through a TURN relay.
  Future<void> _detectPath() async {
    try {
      final pc = _pc;
      if (pc == null) return;
      final stats = await pc.getStats();
      // Selected/nominated candidate-pair → its local candidate type.
      String? localId;
      for (final r in stats) {
        final v = r.values;
        if (r.type == 'candidate-pair' &&
            (v['nominated'] == true || v['selected'] == true)) {
          localId = v['localCandidateId'] as String?;
          break;
        }
      }
      localId ??= () {
        for (final r in stats) {
          if (r.type == 'candidate-pair' && r.values['state'] == 'succeeded') {
            return r.values['localCandidateId'] as String?;
          }
        }
        return null;
      }();
      if (localId == null) return;
      for (final r in stats) {
        if (r.type == 'local-candidate' && r.id == localId) {
          _connectionPath = r.values['candidateType'] == 'relay'
              ? 'relay'
              : 'direct';
          debugPrint(
            'PeerSession[$localUid→$_peerUid] '
            'path=$_connectionPath',
          );
          return;
        }
      }
    } catch (_) {}
  }

  void _onTransportLost() {
    transportLostCount++;
    if (connectedAt != null) {
      _uptimeMs += DateTime.now().difference(connectedAt!).inMilliseconds;
      connectedAt = null;
    }
    if (_current == PeerLinkState.connected ||
        _current == PeerLinkState.connecting) {
      _setState(PeerLinkState.reconnecting);
      _scheduleReconnect();
    }
  }

  /// Give up after this many consecutive failed attempts — beyond that
  /// the session stays 'failed' until [reconnect] is called externally
  /// (e.g. on internet restore).
  static const _maxReconnectAttempts = 8;

  void _scheduleReconnect() {
    _reconnectTimer?.cancel();
    if (_reconnectAttempts >= _maxReconnectAttempts) {
      _setState(PeerLinkState.failed);
      return;
    }
    // Exponential backoff with jitter: base 1,2,4,8,16,32s + up to 50%
    // random — prevents both devices retrying in lockstep.
    final baseMs = (1 << _reconnectAttempts.clamp(0, 5)) * 1000;
    final delayMs = baseMs + _random.nextInt(baseMs ~/ 2 + 1);
    _reconnectAttempts++;
    _setState(PeerLinkState.reconnecting);
    _reconnectTimer = Timer(Duration(milliseconds: delayMs), () {
      // Never disturb a healthy connection OR an in-flight handshake —
      // a live attempt has its own connect-timeout to reschedule us.
      if (_current == PeerLinkState.connected ||
          _current == PeerLinkState.closed ||
          _current == PeerLinkState.ringing ||
          _current == PeerLinkState.connecting ||
          _peerUid == null) {
        return;
      }
      reconnectCount++;
      unawaited(startCall(_peerUid!).catchError((_) {}));
    });
  }

  void _armConnectTimeout() {
    _connectTimer?.cancel();
    _connectTimer = Timer(TurnConfig.connectTimeout, () {
      if (_current != PeerLinkState.connected) {
        // Don't close — keep peer/session ids so the retry loop (or an
        // internet-restore kick) can re-dial.
        _setState(PeerLinkState.failed);
        _scheduleReconnect();
      }
    });
  }

  Future<void> _teardownPeerConnection() async {
    // Flush uptime when replacing a live connection (startCall /
    // acceptCall on a zombie-'connected' session). close() already
    // does this — the null check keeps it idempotent.
    if (connectedAt != null) {
      _uptimeMs += DateTime.now().difference(connectedAt!).inMilliseconds;
      connectedAt = null;
    }
    _docSub?.cancel();
    _docSub = null;
    _connectTimer?.cancel();
    _connectTimer = null;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _seenRemoteIce.clear();
    _iceOffsets.clear();
    _pendingIce.clear();
    _signalingDone = false;
    _pendingOfferSdp = null;
    _connectionPath = null;
    _usableCandidates = 0;
    _remoteSdpApplied = '';
    _calleeOfferApplied = false;
    _remoteDescSet = false;
    try {
      await _channel?.close();
    } catch (_) {}
    _channel = null;
    try {
      await _pc?.close();
    } catch (_) {}
    _pc = null;
  }

  /// Full close: transport + signal doc cleanup.
  Future<void> close() async {
    ++_epoch; // invalidate any in-flight startCall/acceptCall continuation
    final id = _sessionId;
    _sessionId = null;
    _peerUid = null;
    if (connectedAt != null) {
      _uptimeMs += DateTime.now().difference(connectedAt!).inMilliseconds;
      connectedAt = null;
    }
    await _teardownPeerConnection();
    _setState(PeerLinkState.closed);
    if (id != null) await _signaling.endSession(id);
  }

  Future<void> dispose() async {
    await close();
    await _incoming.close();
    await _state.close();
    await _ready.close();
  }
}
