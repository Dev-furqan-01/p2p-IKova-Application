import 'package:material_ui/material_ui.dart';

enum PeerStatus { online, away, offline }

class Peer {
  const Peer({
    required this.id,
    required this.name,
    required this.handle,
    required this.status,
    required this.avatarColor,
    this.isVerified = false,
    this.keyId,
    this.lastSeen,
  });

  final String id;
  final String name;
  final String handle;
  final PeerStatus status;
  final Color avatarColor;
  final bool isVerified;
  final String? keyId;
  final String? lastSeen;

  bool get isOnline => status == PeerStatus.online;
}

class ChatPreview {
  const ChatPreview({
    required this.peer,
    required this.lastMessage,
    required this.timestamp,
    this.unread = 0,
    this.isTyping = false,
    this.isMuted = false,
    this.isPinned = false,
    this.isArchived = false,
  });

  final Peer peer;
  final String lastMessage;
  final String timestamp;
  final int unread;
  final bool isTyping;
  final bool isMuted;
  final bool isPinned;
  final bool isArchived;
}

enum MessageStatus { sending, sent, delivered, seen, failed, cancelled }

enum MessageType { text, image, video, voice, file }

/// Live progress of an in-flight media transfer, keyed by message id
/// (`media-<transferId>`) on both sender and receiver.
class MediaTransferProgress {
  const MediaTransferProgress({
    required this.sent,
    required this.total,
    required this.state,
  });

  /// Bytes sent/received so far (sender) or chunks→bytes estimate (receiver
  /// uses chunk counts scaled by total size).
  final int sent;
  final int total;

  /// preparing | sending | receiving | completed | failed | cancelled
  final String state;

  double get fraction => total <= 0 ? 0 : (sent / total).clamp(0.0, 1.0);

  bool get active =>
      state == 'preparing' || state == 'sending' || state == 'receiving';
}

class ChatMessage {
  const ChatMessage({
    required this.id,
    required this.text,
    required this.isMine,
    required this.timestamp,
    this.status = MessageStatus.seen,
    this.type = MessageType.text,
    this.duration,
    this.mediaPath,
    this.mediaName,
    this.mediaMime,
    this.mediaSize,
    this.transfer,
  });

  final String id;
  final String text;
  final bool isMine;
  final String timestamp;
  final MessageStatus status;
  final MessageType type;
  final String? duration;

  /// Local file path for image/video/file bubbles (send: source file,
  /// receive: reassembled file in the media store).
  final String? mediaPath;
  final String? mediaName;
  final String? mediaMime;
  final int? mediaSize;

  /// Live transfer state while sending/receiving; null when done.
  final MediaTransferProgress? transfer;
}
