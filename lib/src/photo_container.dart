part of 'xmp_metadata_codec.dart';

/// Pairs a decoded projection with the offsets needed for a lossless edit.
final class PhotoContainer {
  /// Current editable fields and retained packets.
  final PhotoMetadata metadata;

  /// Replaces only the container's XMP storage.
  final Uint8List Function(Uint8List packet) _replace;

  /// Values from a TIFF image directory without a separate EXIF packet.
  final ExifMetadataValues? capture;

  /// Stores a parsed source for the lifetime of one read or edit.
  const PhotoContainer(this.metadata, this._replace, {this.capture});

  /// Selects the parser from the input signature.
  factory PhotoContainer.open(Uint8List bytes) {
    if (_matches(bytes, 0, '\xff\xd8')) {
      return _jpeg(bytes);
    }
    if (_matches(bytes, 0, '\x89PNG\r\n\x1a\n')) {
      return _png(bytes);
    }
    if (_matches(bytes, 0, 'RIFF') && _matches(bytes, 8, 'WEBP')) {
      return _webp(bytes);
    }
    if (_matches(bytes, 0, 'II') || _matches(bytes, 0, 'MM')) {
      return _TiffDirectory(bytes).open();
    }
    final _XmpPacket? packet = bytes.length <= PhotoMetadata.maximumPacketBytes ? _XmpPacket.parse(bytes) : null;
    final XmlElement? root = packet?.document.rootElement;
    if (packet == null || root != packet.rdf && root?.name != XmlName.parse('x:xmpmeta', namespaceUris: const {'x': 'adobe:ns:meta/'})) {
      throw const FormatException('Expected a JPEG, PNG, WebP, classic TIFF or UTF-8 XMP sidecar.');
    }
    return PhotoContainer(XmpMetadataCodec.fromPackets(xmpPacket: bytes), (xmp) => xmp);
  }

  /// Keeps the target's private properties, using supplied XMP for a new packet.
  ({PhotoMetadata metadata, Uint8List bytes}) write(PhotoMetadata values) {
    final PhotoMetadata result = XmpMetadataCodec._synchronize(
      metadata.withEditableValues(values, xmpPacket: metadata.xmpPacket ?? values.xmpPacket),
      capture: capture,
    );
    return (metadata: result, bytes: _replace(result.xmpPacket!));
  }
}

/// Tests a fixed byte signature without reading beyond the supplied view.
bool _matches(Uint8List bytes, int offset, String signature) {
  if (offset + signature.length > bytes.length) {
    return false;
  }
  for (int i = 0; i < signature.length; i++) {
    if (bytes[offset + i] != signature.codeUnitAt(i)) {
      return false;
    }
  }
  return true;
}

/// Replaces ordered byte ranges with one set of segments at the last range.
Uint8List _splice(Uint8List bytes, List<(int, int)> ranges, int fallback, Iterable<Uint8List> segments) {
  final BytesBuilder builder = BytesBuilder(copy: false);
  int cursor = 0;
  if (ranges.isEmpty) {
    builder.add(Uint8List.sublistView(bytes, 0, fallback));
    cursor = fallback;
  }
  for (final (int start, int end) in ranges) {
    builder.add(Uint8List.sublistView(bytes, cursor, start));
    cursor = end;
  }
  segments.forEach(builder.add);
  builder.add(Uint8List.sublistView(bytes, cursor));
  return builder.takeBytes();
}
