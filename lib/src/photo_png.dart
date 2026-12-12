part of 'xmp_metadata_codec.dart';

/// Registered keyword and terminating null of an XMP international text chunk.
const String _keyword = 'XML:com.adobe.xmp\u0000';

/// Decodes the standard PNG iTXt fields with a bounded zlib decoder.
Uint8List? _pngText(Uint8List payload, int maximumBytes) {
  if (!_matches(payload, 0, _keyword) || payload.length < _keyword.length + 4) {
    return null;
  }
  final int flag = payload[_keyword.length];
  final int language = payload.indexOf(0, _keyword.length + 2);
  final int translated = language < 0 ? -1 : payload.indexOf(0, language + 1);
  if (translated < 0) {
    return null;
  }
  final Uint8List text = Uint8List.sublistView(payload, translated + 1);
  if (flag == 0) {
    if (text.length > maximumBytes) {
      throw const FormatException('PNG XMP metadata exceeds the configured limit');
    }
    return Uint8List.fromList(text);
  }
  if (flag != 1 || payload[_keyword.length + 1] != 0) {
    throw const FormatException('PNG XMP uses unsupported compression');
  }
  try {
    return ZlibCodec(maxOutputBytes: maximumBytes).decode(text);
  } on FormatException {
    throw const FormatException('Could not decompress PNG XMP');
  }
}

/// Reads EXIF and XMP without inflating the PNG pixel stream.
PhotoContainer _png(Uint8List bytes) {
  final ByteData data = ByteData.sublistView(bytes);
  Uint8List? exif;
  Uint8List? xmp;
  final List<(int, int)> ranges = [];
  int? insert;
  int start = 8;
  while (start + 12 <= bytes.length) {
    final int length = data.getUint32(start);
    final int end = start + length + 12;
    if (end > bytes.length) {
      break;
    }
    final String type = String.fromCharCodes(bytes, start + 4, start + 8);
    if (start == 8 && (type != 'IHDR' || length != 13)) {
      break;
    }
    final Uint8List payload = Uint8List.sublistView(bytes, start + 8, end - 4);
    if (type == 'eXIf') {
      exif = payload;
    } else if (type == 'iTXt' && _matches(payload, 0, _keyword)) {
      if (xmp != null || data.getUint32(end - 4) != crc32(Uint8List.sublistView(bytes, start + 4, end - 4))) {
        throw const FormatException('Duplicate or damaged PNG XMP.');
      }
      xmp = _pngText(payload, PhotoMetadata.maximumPacketBytes);
      if (xmp == null) {
        throw const FormatException('Truncated PNG XMP.');
      }
      ranges.add((start, end));
    } else if (type == 'IDAT') {
      insert ??= start;
    } else if (type == 'IEND' && length == 0 && insert != null) {
      final int position = insert;
      return PhotoContainer(
        XmpMetadataCodec.fromPackets(exifPacket: exif, xmpPacket: xmp),
        (packet) => _splice(bytes, ranges, position, [_pngChunk(packet)]),
      );
    }
    start = end;
  }
  throw const FormatException('Invalid or truncated PNG.');
}

/// Encodes an uncompressed XMP text chunk with a fresh CRC.
Uint8List _pngChunk(Uint8List packet) {
  const String header = 'iTXt$_keyword\u0000\u0000\u0000\u0000';
  final Uint8List result = Uint8List(header.length + packet.length + 8)
    ..setAll(4, header.codeUnits)
    ..setAll(4 + header.length, packet);
  ByteData.sublistView(result)
    ..setUint32(0, result.length - 12)
    ..setUint32(result.length - 4, crc32(Uint8List.sublistView(result, 4, result.length - 4)));
  return result;
}
