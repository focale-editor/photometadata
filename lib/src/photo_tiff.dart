part of 'xmp_metadata_codec.dart';

/// First classic TIFF directory in either byte order.
final class _TiffDirectory {
  /// Original file, including pixel strips or tiles.
  final Uint8List bytes;

  /// Integer view of the complete image.
  late final ByteData _data = ByteData.sublistView(bytes);

  /// Byte order from the TIFF header.
  late final Endian _order = bytes.first == 73 ? Endian.little : Endian.big;

  /// Original first image directory.
  late final int _directory = _data.getUint32(4, _order);

  /// Offset of the pointer to the next page.
  late final int _next;

  /// Original entry position for each tag.
  final Map<int, int> _entries = {};

  /// Indexes the root without following offsets into opaque values.
  _TiffDirectory(this.bytes) {
    if (bytes.length < 8 || bytes[0] != bytes[1] || bytes[0] != 73 && bytes[0] != 77 || _data.getUint16(2, _order) != 42 || _directory < 8 || _directory + 2 > bytes.length) {
      throw const FormatException('Invalid classic TIFF header.');
    }
    _next = _directory + 2 + _data.getUint16(_directory, _order) * 12;
    if (_next + 4 > bytes.length) {
      throw const FormatException('Truncated TIFF directory.');
    }
    for (int entry = _directory + 2; entry < _next; entry += 12) {
      final int tag = _data.getUint16(entry, _order);
      if (_entries.containsKey(tag)) {
        throw const FormatException('Duplicate TIFF tag.');
      }
      _entries[tag] = entry;
    }
  }

  /// Reads only the relevant values, without retaining image bytes as EXIF.
  PhotoContainer open() {
    final ExifMetadataValues capture = readTiffCapture(bytes);
    return PhotoContainer(
      XmpMetadataCodec._read(capture: capture, iptcPacket: _packet(33723), xmpPacket: _packet(700)),
      write,
      capture: capture,
    );
  }

  /// Retrieves an inline or external packet, including word-oriented IPTC.
  Uint8List? _packet(int tag) {
    final int? entry = _entries[tag];
    if (entry == null) {
      return null;
    }
    final int type = _data.getUint16(entry + 2, _order);
    final int size = switch (type) {
      1 || 2 || 7 => 1,
      4 when tag == 33723 => 4,
      _ => throw const FormatException('Unsupported TIFF metadata type.'),
    };
    final int length = _data.getUint32(entry + 4, _order) * size;
    final int offset = length <= 4 ? entry + 8 : _data.getUint32(entry + 8, _order);
    if (offset > bytes.length - length) {
      throw const FormatException('Truncated TIFF metadata.');
    }
    final Uint8List packet = Uint8List.sublistView(bytes, offset, offset + length);
    XmpMetadataCodec._checkSize(packet);
    if (size == 4 && length >= 4 && packet[0] != 0x1c && packet[3] == 0x1c) {
      return Uint8List.fromList(List.generate(length, (i) => packet[i ^ 3]));
    }
    return packet;
  }

  /// Relocates only the root directory so all existing offsets remain valid.
  Uint8List write(Uint8List packet) {
    XmpMetadataCodec._checkSize(packet);
    final List<int> tags = {..._entries.keys, 700}.toList()..sort();
    final int? previous = _entries[700];
    // Reuse a trailing directory and packet on subsequent saves.
    final bool trailing =
        previous != null && _data.getUint16(previous + 2, _order) == 1 && _data.getUint32(previous + 8, _order) == _next + 4 && _data.getUint32(previous + 4, _order) == bytes.length - _next - 4;
    final int root = trailing ? _directory : bytes.length + bytes.length % 2;
    final int payload = root + 6 + tags.length * 12;
    if (tags.length > 65535 || payload + packet.length > 0xffffffff) {
      throw const FormatException('TIFF metadata exceeds classic directory limits.');
    }
    final Uint8List result = Uint8List(payload + packet.length)..setRange(0, trailing ? root : bytes.length, bytes);
    final ByteData output = ByteData.sublistView(result)
      ..setUint32(4, root, _order)
      ..setUint16(root, tags.length, _order)
      ..setUint32(payload - 4, _data.getUint32(_next, _order), _order);
    int destination = root + 2;
    for (final int tag in tags) {
      if (tag == 700) {
        output
          ..setUint16(destination, 700, _order)
          ..setUint16(destination + 2, 1, _order)
          ..setUint32(destination + 4, packet.length, _order);
        if (packet.length > 4) {
          output.setUint32(destination + 8, payload, _order);
        }
        result.setAll(packet.length > 4 ? payload : destination + 8, packet);
      } else {
        result.setRange(destination, destination + 12, bytes, _entries[tag]!);
      }
      destination += 12;
    }
    return result;
  }
}
