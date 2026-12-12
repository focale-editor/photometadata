part of 'xmp_metadata_codec.dart';

/// Identifier of a complete standard XMP packet in APP1.
const String _standard = 'http://ns.adobe.com/xap/1.0/\u0000';

/// Identifier of an offset-addressed Extended XMP segment.
const String _extension = 'http://ns.adobe.com/xmp/extension/\u0000';

/// Collects EXIF, IPTC and both XMP packets during a JPEG codec's marker scan.
///
/// Pass APP1 and APP13 payloads to [addSegment] in file order. The reader
/// borrows views of these buffers. Keep the input unchanged until the returned
/// data has been consumed. Call [assembleExtension] after the last segment.
final class JpegMetadataReader {
  /// Largest permitted size of any one packet after assembly.
  final int maximumBytes;

  /// Backing value of [exif].
  Uint8List? _exif;

  /// Backing value of [iptc].
  Uint8List? _iptc;

  /// Backing value of [xmp].
  Uint8List? _xmp;

  /// Fragments indexed by byte offset in the complete packet.
  final Map<int, Uint8List> _chunks = {};

  /// Declared size of the reassembled extension.
  int? _length;

  /// Hexadecimal extension identifier shared by all fragments.
  String? _guid;

  /// Number of bytes collected so far.
  int _received = 0;

  /// Starts an independent scan for one JPEG.
  JpegMetadataReader({this.maximumBytes = PhotoMetadata.maximumPacketBytes}) {
    RangeError.checkNotNegative(maximumBytes, 'maximumBytes');
  }

  /// Complete EXIF payload including the six-byte JPEG identifier.
  Uint8List? get exif => _exif;

  /// Raw IIM bytes from Photoshop resource 0x0404.
  Uint8List? get iptc => _iptc;

  /// Standard XMP without the JPEG identifier.
  Uint8List? get xmp => _xmp;

  /// Reads a marker payload without the prefix, marker code or length.
  ///
  /// Returns true for an XMP segment. Invalid extensions or excessive packet
  /// sizes raise [FormatException]. Other markers are ignored.
  bool addSegment(int marker, Uint8List payload) {
    if (marker == 0xed) {
      final Uint8List? packet = _photoshopIptc(payload);
      if (packet != null) {
        _iptc = _bounded(packet, 'IPTC');
      }
    } else if (marker == 0xe1) {
      if (ExifMetadataCodec.isJpegExif(payload)) {
        _exif = _bounded(payload, 'EXIF');
      } else if (_matches(payload, 0, _standard)) {
        _xmp = _bounded(Uint8List.sublistView(payload, _standard.length), 'XMP');
        return true;
      } else if (_matches(payload, 0, _extension) && payload.length >= _extension.length + 40) {
        _addChunk(Uint8List.sublistView(payload, _extension.length));
        return true;
      }
    }
    return false;
  }

  /// Rejects excessive packets before allocating any copies.
  Uint8List _bounded(Uint8List packet, String label) {
    if (packet.length > maximumBytes) {
      throw FormatException('JPEG $label metadata exceeds the configured limit');
    }
    return packet;
  }

  /// Validates one chunk before retaining a view into its bytes.
  void _addChunk(Uint8List bytes) {
    final String guid = String.fromCharCodes(bytes, 0, 32).toUpperCase();
    if (!RegExp(r'^[0-9A-F]{32}$').hasMatch(guid)) {
      throw const FormatException('JPEG Extended XMP has an invalid GUID');
    }
    final ByteData header = ByteData.sublistView(bytes);
    final int length = header.getUint32(32);
    final int offset = header.getUint32(36);
    final int size = bytes.length - 40;
    if (length > maximumBytes || size < 1 || offset > length - size || _guid != null && guid != _guid || _length != null && length != _length) {
      throw const FormatException('JPEG Extended XMP framing is invalid');
    }
    if (_chunks.containsKey(offset) || _received + size > length) {
      throw const FormatException('JPEG Extended XMP chunks overlap');
    }
    _guid = guid;
    _length = length;
    _received += size;
    _chunks[offset] = Uint8List.sublistView(bytes, 40);
  }

  /// Assembles a gap-free extension and checks its standard packet reference.
  ///
  /// Enable [verifyDigest] when editing to require the actual MD5 digest and
  /// the corresponding namespace-qualified property in the standard packet.
  Uint8List? assembleExtension({bool verifyDigest = false}) {
    final String? guid = _guid;
    if (guid == null) {
      return null;
    }
    if (_received != _length) {
      throw const FormatException('JPEG Extended XMP is incomplete');
    }
    final Uint8List result = Uint8List(_received);
    int offset = 0;
    while (offset < result.length) {
      final Uint8List? chunk = _chunks[offset];
      if (chunk == null) {
        throw const FormatException('JPEG Extended XMP is incomplete');
      }
      result.setAll(offset, chunk);
      offset += chunk.length;
    }
    final Uint8List? standard = _xmp;
    if (verifyDigest
        ? md5.convert(result).toString().toUpperCase() != guid || _XmpPacket.parse(standard)?.text('xmpNote:HasExtendedXMP')?.trim().toUpperCase() != guid
        : standard != null && !String.fromCharCodes(standard).toUpperCase().contains(guid)) {
      throw const FormatException('JPEG Extended XMP does not match its standard packet');
    }
    return result;
  }

  /// Reads the EXIF orientation alone, returning 1 for invalid or missing EXIF.
  static int orientation(Uint8List jpeg) {
    try {
      for (final ({int end, int marker, Uint8List payload, int start}) segment in _jpegHeaders(jpeg)) {
        if (segment.marker == 0xe1 && ExifMetadataCodec.isJpegExif(segment.payload)) {
          return ExifMetadataCodec.imageInfo(segment.payload).orientation;
        }
      }
    } on FormatException {
      return 1;
    }
    return 1;
  }
}

/// Reads the first IIM image resource, accounting for padded names and data.
Uint8List? _photoshopIptc(Uint8List bytes) {
  const String header = 'Photoshop 3.0\u0000';
  if (!_matches(bytes, 0, header)) {
    return null;
  }
  final ByteData data = ByteData.sublistView(bytes);
  int offset = header.length;
  while (offset <= bytes.length - 12 && _matches(bytes, offset, '8BIM')) {
    final int id = data.getUint16(offset + 4);
    final int name = bytes[offset + 6] + 1;
    offset += 6 + name + name % 2;
    if (offset > bytes.length - 4) {
      return null;
    }
    final int length = data.getUint32(offset);
    offset += 4;
    if (length > bytes.length - offset) {
      return null;
    }
    if (id == 0x0404) {
      return Uint8List.sublistView(bytes, offset, offset + length);
    }
    offset += length + length % 2;
  }
  return null;
}

/// Iterates only marker headers up to the first scan.
Iterable<({int marker, int start, int end, Uint8List payload})> _jpegHeaders(Uint8List bytes) sync* {
  final ByteData data = ByteData.sublistView(bytes);
  int offset = 2;
  while (offset + 4 <= bytes.length && bytes[offset] == 0xff) {
    while (offset < bytes.length && bytes[offset] == 0xff) {
      offset++;
    }
    if (offset + 3 > bytes.length) {
      break;
    }
    final int start = offset - 1;
    final int marker = bytes[offset++];
    if (marker == 0x01 || marker >= 0xd0 && marker <= 0xd7) {
      continue;
    }
    final int length = data.getUint16(offset);
    if (length < 2 || offset + length > bytes.length || marker == 0xd9 || marker == 0) {
      break;
    }
    final int end = offset + length;
    yield (marker: marker, start: start, end: end, payload: Uint8List.sublistView(bytes, offset + 2, end));
    if (marker == 0xda) {
      return;
    }
    offset = end;
  }
  throw const FormatException('Invalid or truncated JPEG header.');
}

/// Accepts trailing application data after the end of the image.
bool _hasEndMarker(Uint8List bytes, int start) {
  for (int i = bytes.length - 2; i >= start; i--) {
    if (bytes[i] == 0xff && bytes[i + 1] == 0xd9) {
      return true;
    }
  }
  return false;
}

/// Collects photographic APP segments while retaining all unrelated bytes.
PhotoContainer _jpeg(Uint8List bytes) {
  final JpegMetadataReader reader = JpegMetadataReader();
  final List<(int, int)> ranges = [];
  int insert = 2;
  bool frame = false;
  for (final ({int end, int marker, Uint8List payload, int start}) segment in _jpegHeaders(bytes)) {
    final int marker = segment.marker;
    final Uint8List payload = segment.payload;
    if (marker == 0xda) {
      if (!frame || payload.length < 4 || !_hasEndMarker(bytes, segment.end)) {
        throw const FormatException('JPEG is missing its frame or scan.');
      }
    } else if (marker >= 0xc0 && marker <= 0xcf && marker != 0xc4 && marker != 0xc8 && marker != 0xcc) {
      frame = payload.length >= 6;
    } else if (marker == 0xe1 || marker == 0xed) {
      if (marker == 0xe1 && (_matches(payload, 0, _standard) && reader.xmp != null || _matches(payload, 0, _extension) && payload.length < _extension.length + 40)) {
        throw const FormatException('Duplicate or malformed JPEG XMP.');
      }
      if (reader.addSegment(marker, payload)) {
        ranges.add((segment.start, segment.end));
      } else if (marker == 0xe1) {
        insert = segment.end;
      }
    } else if (marker == 0xe0) {
      insert = segment.end;
    }
  }
  final Uint8List? extended = reader.assembleExtension(verifyDigest: true);
  final Uint8List? standard = reader.xmp;
  final Uint8List? packet = XmpMetadataCodec.mergeExtendedPackets(standardPacket: standard, extendedPacket: extended);
  if (extended != null && identical(packet, standard) || extended == null && _XmpPacket.parse(standard)?.text('xmpNote:HasExtendedXMP') != null) {
    throw const FormatException('Cannot preserve the complete JPEG Extended XMP.');
  }
  return PhotoContainer(
    XmpMetadataCodec.fromPackets(exifPacket: reader.exif, iptcPacket: reader.iptc, xmpPacket: packet),
    (xmp) => _splice(bytes, ranges, insert, _jpegSegments(xmp)),
  );
}

/// Builds APP1 headers without disturbing the encoded raster.
Uint8List _app1(String prefix, Uint8List packet) {
  final Uint8List segment = Uint8List(4 + prefix.length + packet.length);
  ByteData.sublistView(segment)
    ..setUint16(0, 0xffe1)
    ..setUint16(2, segment.length - 2);
  return segment
    ..setAll(4, prefix.codeUnits)
    ..setAll(4 + prefix.length, packet);
}

/// Splits XMP that exceeds the unsigned JPEG segment length.
Iterable<Uint8List> _jpegSegments(Uint8List packet) sync* {
  XmpMetadataCodec._checkSize(packet);
  const int maximum = 65533;
  if (packet.length + _standard.length <= maximum) {
    yield _app1(_standard, packet);
    return;
  }
  final String guid = md5.convert(packet).toString().toUpperCase();
  yield _app1(
    _standard,
    utf8.encode(
      '<?xpacket begin="\uFEFF" id="W5M0MpCehiHzreSzNTczkc9d"?>\n'
      '<x:xmpmeta xmlns:x="adobe:ns:meta/">\n'
      '<rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">\n'
      '<rdf:Description rdf:about="" xmlns:xmpNote="http://ns.adobe.com/xmp/note/" xmpNote:HasExtendedXMP="$guid"/>\n'
      '</rdf:RDF>\n</x:xmpmeta>\n<?xpacket end="w"?>',
    ),
  );
  const int stride = maximum - _extension.length - 40;
  for (int offset = 0; offset < packet.length; offset += stride) {
    final int end = math.min(packet.length, offset + stride);
    final Uint8List chunk = Uint8List(8 + end - offset)..setRange(8, 8 + end - offset, packet, offset);
    ByteData.sublistView(chunk)
      ..setUint32(0, packet.length)
      ..setUint32(4, offset);
    yield _app1('$_extension$guid', chunk);
  }
}
