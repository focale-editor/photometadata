import 'dart:io';
import 'dart:typed_data';

/// Reads the encoded file once, allowing creation of a new XMP sidecar.
Future<Uint8List?> readPhoto(String path, {bool createSidecar = false}) async {
  final File file = File(path);
  if (createSidecar && path.toLowerCase().endsWith('.xmp') && await FileSystemEntity.type(path, followLinks: false) == FileSystemEntityType.notFound) {
    return null;
  }
  return file.readAsBytes();
}

/// Finishes writing beside the destination before replacing it.
Future<void> savePhoto(String path, Uint8List bytes) async {
  final File file = File(path);
  final FileSystemEntityType type = await FileSystemEntity.type(path, followLinks: false);
  if (type != FileSystemEntityType.file && type != FileSystemEntityType.notFound) {
    throw FileSystemException('Expected a regular file', path);
  }
  final Directory staging = await file.parent.createTemp('.photometadata-');
  try {
    final File staged = File.fromUri(staging.uri.resolve('output'));
    if (type == FileSystemEntityType.file && !Platform.isWindows) {
      // Keep restrictive Unix permissions when replacing an existing file.
      await file.copy(staged.path);
    }
    await staged.writeAsBytes(bytes, flush: true);
    await staged.rename(path);
  } finally {
    await staging.delete(recursive: true);
  }
}
