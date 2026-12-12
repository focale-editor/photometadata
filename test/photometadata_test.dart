import 'dart:convert';
import 'dart:typed_data';

import 'package:checks/checks.dart';
import 'package:photometadata/photometadata.dart';
import 'package:test/test.dart';

/// Covers immutability, admission limits and persistence of source packets.
void main() {
  test('copies inputs once and shares opaque packet bytes across edits', () {
    final Uint8List bytes = Uint8List.fromList([1, 2, 3]);
    final List<String> keywords = [' cold ', '', 'snow'];
    final PhotoMetadata source = PhotoMetadata(title: 'Snow', keywords: keywords, exifPacket: bytes, iptcPacket: bytes);
    bytes.first = 0;
    keywords.clear();
    final PhotoMetadata edited = XmpMetadataCodec.synchronize(source.copyWith(title: 'Ice'));
    check(edited.keywords).deepEquals(['cold', 'snow']);
    check(edited.exifPacket).isNotNull().deepEquals([1, 2, 3]);
    check(() => edited.exifPacket![0] = 9).throws<UnsupportedError>();
    check(edited.keywords.clear).throws<UnsupportedError>();
    check(identical(edited.exifPacket, source.exifPacket)).isTrue;
    check(identical(edited.iptcPacket, source.iptcPacket)).isTrue;
    check(source.xmpPacket).isNull;
    check(source.retainedByteLengthExcludingSharedWith(source)).equals(0);
    check(edited.retainedByteLengthExcludingSharedWith(source)).isLessThan(edited.retainedByteLength);
  });

  test('persists edited fields and binary data as a compact JSON object', () {
    final PhotoMetadata source = XmpMetadataCodec.synchronize(
      PhotoMetadata(
        title: 'Rocks',
        capturedAt: DateTime.utc(2026, 8, 24),
        rating: 4,
        keywords: const ['sea'],
        exifPacket: Uint8List.fromList([1, 2, 3]),
        iptcPacket: Uint8List.fromList([4, 5, 6]),
      ),
    );
    final Object? stored = jsonDecode(jsonEncode(source.toJson()));
    check(PhotoMetadata.fromJson(stored)).equals(source);
    check(PhotoMetadata.empty.toJson()).isNull;
    check(PhotoMetadata.fromJson(null).isEmpty).isTrue;
  });

  test('rejects invalid serialized values before using them', () {
    for (final Object value in const [
      {
        'keywords': [1],
      },
      {'title': false},
      {'rating': 6},
      {'capturedAt': 'tomorrow'},
      {'iso': -1},
      {'xmp': 'not base64'},
      {'iptc': 123},
    ]) {
      check(() => PhotoMetadata.fromJson(value)).throws<FormatException>();
    }
  });

  test('checks field and packet limits on direct construction and decoding', () {
    final Uint8List bytes = Uint8List(PhotoMetadata.maximumPacketBytes + 1);
    check(() => PhotoMetadata(title: 'a' * (PhotoMetadata.maximumTextLength + 1))).throws<RangeError>();
    check(() => PhotoMetadata(keywords: List.filled(PhotoMetadata.maximumKeywordCount + 1, 'a'))).throws<RangeError>();
    check(() => PhotoMetadata(iso: double.nan)).throws<ArgumentError>();
    check(() => PhotoMetadata(exifPacket: bytes)).throws<RangeError>();
    check(() => XmpMetadataCodec.fromPackets(xmpPacket: bytes)).throws<RangeError>();
    check(() => XmpMetadataCodec.mergeExtendedPackets(extendedPacket: bytes)).throws<RangeError>();
    check(() => PhotoMetadata.fromJson({'xmp': base64.encode(bytes)})).throws<FormatException>();
  });

  test('rejects malformed or unsupported XMP edits unless explicitly replaced', () {
    for (final String xml in ['<broken', '<other/>', '<a>' * 130 + '</a>' * 130]) {
      final PhotoMetadata source = PhotoMetadata(title: 'A', xmpPacket: utf8.encode(xml));
      check(() => XmpMetadataCodec.synchronize(source)).throws<FormatException>();
      check(utf8.decode(source.xmpPacket!)).equals(xml);
      final PhotoMetadata recovered = XmpMetadataCodec.synchronize(source, replaceMalformed: true);
      check(XmpMetadataCodec.fromPackets(xmpPacket: recovered.xmpPacket).title).equals('A');
    }
    check(() => XmpMetadataCodec.synchronize(PhotoMetadata(title: '\x00'))).throws<FormatException>();
  });

  test('clearing original IPTC values survives another import', () {
    final Uint8List bytes = Uint8List.fromList([0x1c, 2, 5, 0, 3, 65, 66, 67, 0x1c, 2, 25, 0, 1, 65]);
    final PhotoMetadata source = XmpMetadataCodec.fromPackets(iptcPacket: bytes);
    check(source.title).equals('ABC');
    check(source.keywords).deepEquals(['A']);
    final PhotoMetadata edited = XmpMetadataCodec.synchronize(source.copyWith(title: '', keywords: const []));
    final PhotoMetadata restored = XmpMetadataCodec.fromPackets(iptcPacket: bytes, xmpPacket: edited.xmpPacket);
    check(restored.title).equals('');
    check(restored.keywords).isEmpty;
    check(edited.iptcPacket).isNotNull().deepEquals(bytes);
  });

  test('export properties are opt-in and have a defined orientation', () {
    final PhotoMetadata input = PhotoMetadata();
    final PhotoMetadata output = XmpMetadataCodec.synchronize(input, width: 20, height: 10, dpi: 300, titleFallback: 'Fallback');
    final String xml = utf8.decode(output.xmpPacket!);
    check(xml.contains('CreatorTool')).isFalse;
    check(xml).contains('tiff:Orientation="1"');
    check(xml).contains('tiff:XResolution="300/1"');
    check(XmpMetadataCodec.fromPackets(xmpPacket: output.xmpPacket).title).equals('Fallback');
    check(() => XmpMetadataCodec.synchronize(input, dpi: double.infinity)).throws<ArgumentError>();
    check(() => XmpMetadataCodec.synchronize(input, height: -1)).throws<ArgumentError>();
  });
}
