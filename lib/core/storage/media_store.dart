import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Local media storage — app-private directories per media kind.
/// Files are never uploaded anywhere; they live only on this device.
class MediaStore {
  MediaStore._();
  static final MediaStore instance = MediaStore._();

  /// Default 16 KiB — fits one SCTP message. Configurable; receivers
  /// don't need to match the sender's value (each chunk is self-describing).
  static int chunkSize = 16 * 1024;

  Directory? _root;

  Future<Directory> _dir() async {
    if (_root != null) return _root!;
    final docs = await getApplicationDocumentsDirectory();
    _root = Directory(p.join(docs.path, 'media'));
    for (final kind in ['images', 'videos', 'audio', 'docs', 'tmp']) {
      await Directory(p.join(_root!.path, kind)).create(recursive: true);
    }
    // Spool files only exist for in-flight transfers — a process restart
    // means every transfer died with it, so leftovers are always garbage.
    try {
      await for (final f in Directory(
        p.join(_root!.path, 'tmp'),
      ).list()) {
        if (f is File) await f.delete();
      }
    } catch (_) {}
    return _root!;
  }

  /// Kind folder name for a mime type.
  static String kindForMime(String mime) {
    if (mime.startsWith('image/')) return 'images';
    if (mime.startsWith('video/')) return 'videos';
    if (mime.startsWith('audio/')) return 'audio';
    return 'docs';
  }

  /// Absolute path of the media root — for storage stats/cleanup.
  Future<String> rootPath() async => (await _dir()).path;

  /// Final path for a received/sent file.
  Future<String> filePathFor(String kind, String fileName) async {
    final root = await _dir();
    return p.join(root.path, kind, fileName);
  }

  /// Spool path for an in-flight incoming transfer — chunks are appended
  /// here so large files never sit in memory.
  Future<String> tempPathFor(String transferId) async {
    final root = await _dir();
    return p.join(root.path, 'tmp', '$transferId.part');
  }

  /// Move a completed spool file into its final kind folder.
  /// Returns the destination path.
  Future<String> moveIntoPlace(
    String tmpPath,
    String kind,
    String fileName,
  ) async {
    final dest = await filePathFor(kind, fileName);
    await File(dest).parent.create(recursive: true);
    await File(tmpPath).rename(dest);
    return dest;
  }

  /// Stream a file as encrypted-chunk-sized plaintext pieces.
  /// Caller encrypts each piece before sending.
  static Stream<List<int>> chunkFile(String path) async* {
    final file = File(path);
    await for (final chunk in file.openRead()) {
      for (var i = 0; i < chunk.length; i += chunkSize) {
        final end = (i + chunkSize).clamp(0, chunk.length);
        yield chunk.sublist(i, end);
      }
    }
  }

  /// Write reassembled plaintext bytes to [destPath].
  Future<File> writeFile(String destPath, List<int> bytes) async {
    final f = File(destPath);
    await f.parent.create(recursive: true);
    return f.writeAsBytes(bytes, flush: true);
  }
}
