import 'package:material_ui/material_ui.dart';

import '../models/peer.dart';

/// Mock data for the design preview.
abstract final class MockData {
  static const me = Peer(
    id: 'me',
    name: 'Alex Rivera',
    handle: '@alex_r',
    status: PeerStatus.online,
    avatarColor: Color(0xFF254EDB),
    isVerified: true,
    keyId: '9F3A·7C2E·B41D·88K0',
  );

  static const peers = <Peer>[
    Peer(
      id: 'p1',
      name: 'Maya Chen',
      handle: '@maya.codes',
      status: PeerStatus.online,
      avatarColor: Color(0xFF7C3AED),
      isVerified: true,
      keyId: '2B7F·91D4·E6A0·3C58',
    ),
    Peer(
      id: 'p2',
      name: 'Jonas Berg',
      handle: '@jonasb',
      status: PeerStatus.online,
      avatarColor: Color(0xFF0EA5E9),
      keyId: '5C1E·A8F2·74D9·B603',
    ),
    Peer(
      id: 'p3',
      name: 'Priya Nair',
      handle: '@priya.n',
      status: PeerStatus.away,
      avatarColor: Color(0xFF16A34A),
      isVerified: true,
      keyId: '8D4B·2F7A·C9E1·5A72',
    ),
    Peer(
      id: 'p4',
      name: 'Tomás Silva',
      handle: '@tomas.s',
      status: PeerStatus.offline,
      avatarColor: Color(0xFFEA580C),
      lastSeen: 'last seen today at 14:32',
      keyId: '1E9A·6B3C·F8D2·47E1',
    ),
    Peer(
      id: 'p5',
      name: 'Ingrid Larsen',
      handle: '@ingrid.l',
      status: PeerStatus.online,
      avatarColor: Color(0xFFDB2777),
      isVerified: true,
      keyId: '6F2C·8E5B·A1D7·9C34',
    ),
    Peer(
      id: 'p6',
      name: 'Ken Watanabe',
      handle: '@ken.w',
      status: PeerStatus.offline,
      avatarColor: Color(0xFF475569),
      lastSeen: 'last seen yesterday',
      keyId: '3A7D·9F1E·B6C4·82D5',
    ),
    Peer(
      id: 'p7',
      name: 'Sofia Marchetti',
      handle: '@sofia.m',
      status: PeerStatus.away,
      avatarColor: Color(0xFF65A30D),
      keyId: '7B5E·2D9A·F3C8·1E64',
    ),
  ];

  static final chats = <ChatPreview>[
    ChatPreview(
      peer: peers[0],
      lastMessage: 'The key rotation script is ready for review',
      timestamp: '09:41',
      unread: 3,
      isPinned: true,
    ),
    ChatPreview(
      peer: peers[1],
      lastMessage: 'typing…',
      timestamp: '09:38',
      isTyping: true,
    ),
    ChatPreview(
      peer: peers[2],
      lastMessage: 'Sent you the updated fingerprint card',
      timestamp: 'Yesterday',
      unread: 1,
      isMuted: true,
    ),
    ChatPreview(
      peer: peers[3],
      lastMessage: 'Voice message · 0:42',
      timestamp: 'Yesterday',
    ),
    ChatPreview(
      peer: peers[4],
      lastMessage: 'Are we still on for the sync call?',
      timestamp: 'Mon',
      unread: 12,
    ),
    ChatPreview(
      peer: peers[5],
      lastMessage: 'Design tokens exported to the repo',
      timestamp: 'Sun',
      isArchived: true,
    ),
    ChatPreview(
      peer: peers[6],
      lastMessage: 'See you at the meetup',
      timestamp: 'Dec 1',
    ),
  ];

  static const activePeers = [peers, me];

  static const List<ChatMessage> messages = [
    ChatMessage(
      id: 'm1',
      text: 'Hey Maya — did the relay handshake finish on your end?',
      isMine: true,
      timestamp: '09:12',
      status: MessageStatus.seen,
    ),
    ChatMessage(
      id: 'm2',
      text: 'Yes, clean session. Verified fingerprint matches the card I sent.',
      isMine: false,
      timestamp: '09:14',
      status: MessageStatus.seen,
    ),
    ChatMessage(
      id: 'm3',
      text: 'Great. I pushed the new session keys to the vault.',
      isMine: true,
      timestamp: '09:15',
      status: MessageStatus.seen,
    ),
    ChatMessage(
      id: 'm4',
      text: 'Can you review the rotation script when you get a sec?',
      isMine: true,
      timestamp: '09:15',
      status: MessageStatus.seen,
    ),
    ChatMessage(
      id: 'm5',
      text: 'On it. Give me ten minutes.',
      isMine: false,
      timestamp: '09:38',
      status: MessageStatus.seen,
    ),
    ChatMessage(
      id: 'm6',
      text: 'The key rotation script is ready for review',
      isMine: false,
      timestamp: '09:41',
      status: MessageStatus.seen,
    ),
  ];

  static const storageChats = [
    ('Maya Chen', '12.7 MB'),
    ('Jonas Berg', '6.8 MB'),
    ('Priya Nair', '3.0 MB'),
    ('Tomás Silva', '2.7 MB'),
  ];
}
