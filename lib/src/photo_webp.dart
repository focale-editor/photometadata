part of 'xmp_metadata_codec.dart';

/// Reads RIFF chunks and retains the image data, padding, profiles and frames.
PhotoContainer _webp(Uint8List bytes) {
  final ByteData data = ByteData.sublistView(bytes);
  final int limit = data.getUint32(4, Endian.little) + 8;
  if (limit != bytes.length) {
    throw const FormatException('Invalid WebP RIFF length.');
  }
  Uint8List? exif;
  Uint8List? xmp;
  int start = 12;
  int width = 0;
  int height = 0;
  int flags = 4;
  bool extended = false;
  bool image = false;
  final List<(int, int)> ranges = [];
  while (start + 8 <= limit) {
    final String type = String.fromCharCodes(bytes, start, start + 4);
    final int length = data.getUint32(start + 4, Endian.little);
    final int offset = start + 8;
    final int end = offset + length + length % 2;
    if (end > limit) {
      break;
    }
    switch (type) {
      case 'VP8X':
        if (start != 12 || length != 10) {
          throw const FormatException('Invalid WebP extended header.');
        }
        extended = true;
      case 'VP8L' when length >= 5 && bytes[offset] == 0x2f:
        final int dimensions = data.getUint32(offset + 1, Endian.little);
        width = 1 + (dimensions & 0x3fff);
        height = 1 + ((dimensions >>> 14) & 0x3fff);
        flags |= (dimensions >>> 24) & 0x10;
        image = true;
      case 'VP8 ' when length >= 10 && _matches(bytes, offset + 3, '\x9d\x01\x2a'):
        width = data.getUint16(offset + 6, Endian.little) & 0x3fff;
        height = data.getUint16(offset + 8, Endian.little) & 0x3fff;
        image = width > 0 && height > 0;
      case 'ANMF' when extended && length >= 16:
        image = true;
      case 'ALPH':
        flags |= 0x10;
      case 'ICCP':
        flags |= 0x20;
      case 'EXIF':
        flags |= 8;
        exif = Uint8List.sublistView(bytes, offset, offset + length);
      case 'XMP ':
        if (xmp != null) {
          throw const FormatException('Duplicate WebP XMP.');
        }
        xmp = Uint8List.sublistView(bytes, offset, offset + length);
        ranges.add((start, end));
    }
    start = end;
  }
  if (start != limit || !image) {
    throw const FormatException('Invalid or truncated WebP.');
  }
  return PhotoContainer(
    XmpMetadataCodec.fromPackets(exifPacket: exif, xmpPacket: xmp),
    (packet) {
      final Uint8List chunk = Uint8List(8 + packet.length + packet.length % 2)
        ..setAll(0, 'XMP '.codeUnits)
        ..setAll(8, packet);
      ByteData.sublistView(chunk).setUint32(4, packet.length, Endian.little);
      final Uint8List output = extended
          ? _splice(bytes, ranges, limit, [chunk])
          : (BytesBuilder(copy: false)
                  ..add(Uint8List.sublistView(bytes, 0, 12))
                  ..add(_webpHeader(width, height, flags))
                  ..add(Uint8List.sublistView(bytes, 12, ranges.isEmpty ? limit : ranges.single.$1))
                  ..add(chunk)
                  ..add(Uint8List.sublistView(bytes, ranges.isEmpty ? limit : ranges.single.$2)))
                .takeBytes();
      output[20] |= 4;
      ByteData.sublistView(output).setUint32(4, output.length - 8, Endian.little);
      return output;
    },
  );
}

/// Promotes a simple VP8 or VP8L file to the extended container for metadata.
Uint8List _webpHeader(int width, int height, int flags) {
  final Uint8List header = Uint8List(18)..setAll(0, 'VP8X'.codeUnits);
  header[4] = 10;
  header[8] = flags;
  // Simple VP8 and VP8L frames use at most fourteen bits per dimension.
  ByteData.sublistView(header)
    ..setUint16(12, width - 1, Endian.little)
    ..setUint16(15, height - 1, Endian.little);
  return header;
}
