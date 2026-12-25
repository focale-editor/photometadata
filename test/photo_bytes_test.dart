import 'dart:convert';
import 'dart:typed_data';

import 'package:checks/checks.dart';
import 'package:photometadata/photometadata.dart';
import 'package:test/test.dart';
import 'package:zcodec/zcodec.dart';

import 'fixtures.dart';

/// Exercises the browser-compatible container readers and writers.
void main() {
  for (final String name in ['tiny.jpg', 'tiny.png', 'tiny.webp', 'alpha.webp', 'tiny.tif', 'big.tif']) {
    test('edits $name in a buffer view without mutating the source', () {
      final Uint8List original = sample(name);
      final Uint8List padded = Uint8List.fromList([7, ...original, 8]);
      final Uint8List view = Uint8List.sublistView(padded, 1, padded.length - 1);
      final Uint8List packet = utf8.encode(
        '<rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">'
        '<rdf:Description xmlns:v="urn:lab" v:scan="A17"/></rdf:RDF>',
      );
      final Uint8List saved = PhotoMetadata(title: 'Étude', xmpPacket: packet).writeBytes(view);
      final PhotoMetadata result = PhotoMetadata.fromBytes(saved);
      check(result.title).equals('Étude');
      final Uint8List updated = PhotoMetadata(title: 'Nuit & lumière', rating: 5).writeBytes(saved);
      final PhotoMetadata edited = PhotoMetadata.fromBytes(updated);
      check(edited.title).equals('Nuit & lumière');
      check(edited.rating).equals(5);
      check(utf8.decode(edited.xmpPacket!)).contains('v:scan="A17"');
      check(edited.writeBytes(updated)).deepEquals(updated);
      check(view).deepEquals(original);
      check(() => PhotoMetadata.fromBytes(view.sublist(0, view.length ~/ 3))).throws<FormatException>();
    });
  }

  test('promotes VP8L without dropping the alpha flag or shifting the frame', () {
    final Uint8List source = sample('alpha.webp');
    final Uint8List output = PhotoMetadata(title: 'Alpha').writeBytes(source);
    check(output[20]).equals(0x14);
    check(output[24]).equals(7);
    check(output[27]).equals(2);
    check(output.sublist(30, source.length + 18)).deepEquals(source.sublist(12));
  });

  test('uses the uppercase MD5 of the entire XMP packet in every JPEG segment', () {
    final Uint8List packet = utf8.encode('<rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">${' ' * 65536}</rdf:RDF>');
    // Computed independently with md5sum.
    const String guid = '496C35332F26F388DBFB40F6E16D0329';
    final List<Uint8List> segments = XmpMetadataCodec.jpegSegments(packet).toList();
    check(segments.length).equals(3);
    check(utf8.decode(segments.first.sublist(4))).contains('xmpNote:HasExtendedXMP="$guid"');
    for (final Uint8List segment in segments.skip(1)) {
      check(latin1.decode(segment.sublist(4))).startsWith('http://ns.adobe.com/xmp/extension/\u0000$guid');
    }
  });

  test('edits an out-of-order extension and rejects gaps, overlap and tampering', () {
    final Uint8List source = sample('tiny.jpg');
    final PhotoMetadata large = XmpMetadataCodec.synchronize(PhotoMetadata(description: 'A' * 170000));
    final List<Uint8List> segments = XmpMetadataCodec.jpegSegments(large.xmpPacket!).toList();

    /// Inserts complete APP1 segments after SOI.
    Uint8List jpeg(Iterable<Uint8List> parts) => Uint8List.fromList([0xff, 0xd8, for (final Uint8List part in parts) ...part, ...source.skip(2)]);

    final Uint8List encoded = jpeg(segments.reversed);
    check(PhotoMetadata.fromBytes(encoded).description).equals(large.description);
    final Uint8List small = large.copyWith(description: 'Short').writeBytes(encoded);
    check(PhotoMetadata.fromBytes(small).description).equals('Short');
    check(small.length < 4096).isTrue;
    check(() => PhotoMetadata.fromBytes(jpeg(segments.take(2)))).throws<FormatException>();
    check(() => PhotoMetadata.fromBytes(jpeg([...segments, segments.last]))).throws<FormatException>();
    segments.last.last ^= 1;
    check(() => PhotoMetadata.fromBytes(jpeg(segments))).throws<FormatException>();
    check(() => PhotoMetadata.fromBytes(jpeg([segments.first]))).throws<FormatException>();
  });

  test('keeps scan bytes intact and refuses unreadable XMP on write', () {
    final Uint8List bytes = sample('tiny.jpg');
    final Uint8List invalid = XmpMetadataCodec.jpegSegments(utf8.encode('<broken')).single;
    final Uint8List input = Uint8List.fromList([0xff, 0xd8, ...invalid, ...bytes.skip(2)]);
    check(() => PhotoMetadata.empty.writeBytes(input)).throws<FormatException>();
    final Uint8List output = PhotoMetadata(title: 'Scan').writeBytes(bytes);
    check(output.sublist(output.length - 32)).deepEquals(bytes.sublist(bytes.length - 32));
    check(() => PhotoMetadata.fromBytes(bytes.sublist(0, bytes.length - 1))).throws<FormatException>();
  });

  test('honours Photoshop padding and configured APP13 limits', () {
    final Uint8List iim = Uint8List.fromList([28, 2, 5, 0, 1, 65]);
    final Uint8List payload = Uint8List.fromList([
      ...ascii.encode('Photoshop 3.0\x008BIM'),
      0,
      1,
      0,
      0,
      0,
      0,
      0,
      1,
      65,
      0,
      ...ascii.encode('8BIM'),
      4,
      4,
      2,
      65,
      66,
      0,
      0,
      0,
      0,
      6,
      ...iim,
    ]);
    final JpegMetadataReader reader = JpegMetadataReader()..addSegment(0xed, payload);
    check(reader.iptc).isNotNull().deepEquals(iim);
    check(() => JpegMetadataReader(maximumBytes: 5).addSegment(0xed, payload)).throws<FormatException>();
  });

  test('bounds compressed iTXt output and validates the XMP chunk CRC', () {
    final Uint8List png = sample('tiny.png');
    final Uint8List packet = XmpMetadataCodec.synchronize(PhotoMetadata(title: 'Snow')).xmpPacket!;
    final Uint8List text = Uint8List.fromList([
      ...ascii.encode('XML:com.adobe.xmp\x00\x01\x00en\x00Title\x00'),
      ...const ZlibCodec().encode(packet),
    ]);
    final Uint8List chunk = Uint8List(text.length + 12)
      ..setAll(4, 'iTXt'.codeUnits)
      ..setAll(8, text);
    ByteData.sublistView(chunk)
      ..setUint32(0, text.length)
      ..setUint32(text.length + 8, crc32(chunk.sublist(4, text.length + 8)));
    final Uint8List input = Uint8List.fromList([...png.take(33), ...chunk, ...png.skip(33)]);
    check(PhotoMetadata.fromBytes(input).title).equals('Snow');
    check(() => XmpMetadataCodec.fromPngText(text, maximumBytes: 20)).throws<FormatException>();
    input[33 + chunk.length - 1] ^= 1;
    check(() => PhotoMetadata.empty.writeBytes(input)).throws<FormatException>();
  });

  test('refuses unrelated XML and unsupported image signatures', () {
    check(() => PhotoMetadata.fromBytes(utf8.encode('<svg><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"/></svg>'))).throws<FormatException>();
    check(() => PhotoMetadata.fromBytes(utf8.encode('GIF89a'))).throws<FormatException>();
  });
}
