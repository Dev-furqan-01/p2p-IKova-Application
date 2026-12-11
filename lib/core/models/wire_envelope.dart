import 'dart:convert';

/// Wire-format envelope for everything sent over the WebRTC DataChannel.
///
/// The [body] field always contains Signal Protocol ciphertext (base64).
/// Envelope *metadata* (type, ids, sizes) is visible to a relay; content is not.
class WireEnvelope {
  const WireEnvelope({
    required this.v,
    required this.type,
    required this.msgId,
    required this.sentAt,
    required this.body,
    this.cipherType,
    this.media,
  });

  /// Protocol version — bump on incompatible changes.
  final int v;

  /// text | media-meta | media-chunk | media-nack | receipt | typing | key-exchange
  final String type;
  final String msgId;
  final int sentAt;

  /// Base64 payload. For text: Signal ciphertext of the UTF-8 body.
  /// For media-chunk: Signal ciphertext of the raw chunk bytes.
  final String body;

  /// libsignal CiphertextMessageType.value (2 = signal, 3 = prekey).
  /// Required to reconstruct the CiphertextMessage on the receiving side.
  final int? cipherType;

  final MediaMeta? media;

  Map<String, dynamic> toJson() => {
    'v': v,
    'type': type,
    'msgId': msgId,
    'sentAt': sentAt,
    'body': body,
    if (cipherType != null) 'cipherType': cipherType,
    if (media != null) 'media': media!.toJson(),
  };

  String encode() => jsonEncode(toJson());

  factory WireEnvelope.decode(String raw) {
    final j = jsonDecode(raw) as Map<String, dynamic>;
    return WireEnvelope(
      v: j['v'] as int? ?? 1,
      type: j['type'] as String,
      msgId: j['msgId'] as String,
      sentAt: j['sentAt'] as int? ?? 0,
      body: j['body'] as String? ?? '',
      cipherType: j['cipherType'] as int?,
      media: j['media'] != null
          ? MediaMeta.fromJson(j['media'] as Map<String, dynamic>)
          : null,
    );
  }
}

class MediaMeta {
  const MediaMeta({
    required this.name,
    required this.mime,
    required this.size,
    required this.sha256,
    required this.chunkCount,
    required this.transferId,
    this.kind,
  });

  final String name;
  final String mime;
  final int size;
  final String sha256;
  final int chunkCount;
  final String transferId;

  /// images | videos | audio | docs — selects the storage subdirectory.
  final String? kind;

  Map<String, dynamic> toJson() => {
    'name': name,
    'mime': mime,
    'size': size,
    'sha256': sha256,
    'chunkCount': chunkCount,
    'transferId': transferId,
    if (kind != null) 'kind': kind,
  };

  factory MediaMeta.fromJson(Map<String, dynamic> j) => MediaMeta(
    name: j['name'] as String? ?? 'file',
    mime: j['mime'] as String? ?? 'application/octet-stream',
    size: j['size'] as int? ?? 0,
    sha256: j['sha256'] as String? ?? '',
    chunkCount: j['chunkCount'] as int? ?? 0,
    transferId: j['transferId'] as String? ?? '',
    kind: j['kind'] as String?,
  );
}
