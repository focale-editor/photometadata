import 'dart:convert';
import 'dart:typed_data';

import 'package:checks/checks.dart';
import 'package:photometadata/photometadata.dart';
import 'package:test/test.dart';

/// Exercises raw TIFF, JPEG APP1 and IPTC-IIM application records.
void main() {
  for (final Endian order in [Endian.big, Endian.little]) {
    final String byteOrder = order == Endian.big ? 'big-endian' : 'little-endian';
    for (final bool prefixed in [true, false]) {
      test('reads $byteOrder capture values with APP1 prefix $prefixed', () {
        final Uint8List raw = _exif(order);
        final Uint8List bytes = Uint8List.fromList([0, if (prefixed) ...ascii.encode('Exif\x00\x00'), ...raw]);
        final ExifMetadataValues capture = ExifMetadataCodec.decode(Uint8List.sublistView(bytes, 1));
        check(capture.cameraMake).equals('Sky');
        check(capture.cameraModel).equals('Model A');
        check(capture.lens).equals('Prime');
        check(capture.capturedAt).equals(DateTime(2026, 3, 4, 15, 6, 7));
        check(capture.exposureSeconds).equals(1 / 125);
        check(capture.aperture).equals(2.8);
        check(capture.focalLength).equals(50);
        check(capture.iso).equals(320);
      });
    }

    test('follows a HEIF Exif item offset in a $byteOrder packet', () {
      final Uint8List raw = _exif(order);
      for (final int skip in [0, 6]) {
        final Uint8List item = Uint8List.fromList([0, 0, 0, skip, if (skip > 0) ...ascii.encode('Exif\x00\x00'), ...raw]);
        check(ExifMetadataCodec.decode(item).cameraMake).equals('Sky');
        check(ExifMetadataCodec.imageInfo(item).orientation).equals(6);
        item[1] = 255;
        check(ExifMetadataCodec.decode(item).cameraMake).isEmpty;
      }
    });

    test('clears TIFF fallback fields without retaining the file as EXIF', () {
      final Uint8List bytes = _exif(order);
      check(PhotoMetadata.fromBytes(bytes).cameraMake).equals('Sky');
      final PhotoMetadata result = PhotoMetadata.fromBytes(PhotoMetadata.empty.writeBytes(bytes));
      check(result.cameraMake).isEmpty;
      check(result.iso).isNull;
      check(result.exifPacket).isNull;
    });

    test('normalizes rendered dimensions without changing the $byteOrder original', () {
      final Uint8List original = _exif(order);
      final Uint8List output = ExifMetadataCodec.normalizeRenderedPixels(original, width: 640, height: 480)!;
      final ByteData data = ByteData.sublistView(output);
      check(data.getUint16(42, order)).equals(1);
      check(data.getUint32(54, order)).equals(640);
      check(data.getUint32(66, order)).equals(480);
      check(data.getUint32(82, order)).equals(0);
      check(data.getUint32(168, order)).equals(640);
      check(data.getUint32(180, order)).equals(480);
      check(original).deepEquals(_exif(order));
      check(ExifMetadataCodec.decode(output)).equals(ExifMetadataCodec.decode(original));
    });
  }

  test('rejects placeholder and out-of-range capture dates instead of shifting them', () {
    check(ExifMetadataCodec.parseDate('2026:03:04 15:06:07')).equals(DateTime(2026, 3, 4, 15, 6, 7));
    check(ExifMetadataCodec.parseDate('2026-03-04T15:06:07Z')).equals(DateTime.utc(2026, 3, 4, 15, 6, 7));
    check(ExifMetadataCodec.parseDate('2026-03-04T15:06+02:00')).equals(DateTime.utc(2026, 3, 4, 13, 6));
    for (final String invalid in [
      '0000:00:00 00:00:00',
      '2026:13:01 00:00:00',
      '2026:02:30 00:00:00',
      '2026:03:04 24:00:00',
      '2026:03:04 nonsense',
      '2026:03-04 15:06:07',
      '2026-02-30',
      '    :  :     :  :  ',
      '',
    ]) {
      check(because: invalid, ExifMetadataCodec.parseDate(invalid)).isNull;
    }
  });

  test('converts resolution units and ignores a resolution without unit', () {
    /// Builds a big-endian root directory with a horizontal resolution of 300 and [unit].
    Uint8List resolution(int unit) {
      final Uint8List bytes = Uint8List(46);
      ByteData.sublistView(bytes)
        ..setUint16(0, 0x4d4d)
        ..setUint16(2, 42)
        ..setUint32(4, 8)
        ..setUint16(8, 2)
        ..setUint16(10, 282)
        ..setUint16(12, 5)
        ..setUint32(14, 1)
        ..setUint32(18, 38)
        ..setUint16(22, 296)
        ..setUint16(24, 3)
        ..setUint32(26, 1)
        ..setUint16(30, unit)
        ..setUint32(38, 300)
        ..setUint32(42, 1);
      return bytes;
    }

    check(ExifMetadataCodec.imageInfo(resolution(2)).horizontalPixelsPerInch).equals(300);
    check(ExifMetadataCodec.imageInfo(resolution(3)).horizontalPixelsPerInch).equals(762);
    check(ExifMetadataCodec.imageInfo(resolution(1)).horizontalPixelsPerInch).isNull;
  });

  test('ignores zero and invalid fractions without losing valid metadata', () {
    final Uint8List bytes = _exif(Endian.big);
    ByteData.sublistView(bytes)
      ..setUint32(196, 0)
      ..setUint32(200, 0)
      ..setUint16(120, 0);
    final PhotoMetadata photo = XmpMetadataCodec.fromPackets(exifPacket: bytes);
    check(photo.exposureSeconds).isNull;
    check(photo.aperture).isNull;
    check(photo.iso).isNull;
    check(photo.cameraModel).equals('Model A');
    check(photo.lens).equals('Prime');
  });

  test('retains the root directory when the EXIF subdirectory is corrupt', () {
    final Uint8List bytes = _exif(Endian.big);
    ByteData.sublistView(bytes).setUint32(78, 0xfffffff0);
    final ExifMetadataValues capture = ExifMetadataCodec.decode(bytes);
    check(capture.cameraMake).equals('Sky');
    check(capture.iso).isNull;
  });

  test('accepts truncated optional packets at every field boundary', () {
    final Uint8List bytes = _exif(Endian.little);
    for (int end = 0; end < bytes.length; end++) {
      final Uint8List prefix = Uint8List.sublistView(bytes, 0, end);
      check(XmpMetadataCodec.fromPackets(exifPacket: prefix).exifPacket).isNotNull().deepEquals(prefix);
    }
  });

  test('reads repeated keywords, extended lengths, UTF-8 and legacy Latin-1', () {
    final Uint8List packet = Uint8List.fromList([
      ..._dataset(5, 'Lever de soleil'),
      ..._dataset(25, 'été'),
      ..._dataset(25, 'aube'),
      ..._dataset(80, 'Renée'),
      ..._dataset(80, 'Other'),
      ..._dataset(95, 'Normandie'),
      ..._dataset(101, 'France'),
      ..._dataset(105, 'Headline'),
      ..._dataset(110, 'Credit'),
      ..._dataset(115, 'Source'),
      ..._dataset(116, '© 2026'),
      0x1c,
      2,
      90,
      0,
      4,
      ...latin1.encode('Sées'),
      0x1c,
      2,
      120,
      0x80,
      4,
      0,
      0,
      0,
      5,
      ...ascii.encode('Dawn.'),
      0x1c,
      2,
      25,
      0x80,
      4,
      0xff,
    ]);
    final IptcMetadataValues fields = IptcMetadataCodec.decode(packet);
    check(fields.title).equals('Lever de soleil');
    check(fields.keywords).deepEquals(['été', 'aube']);
    check(fields.author).equals('Renée');
    check(fields.state).equals('Normandie');
    check(fields.country).equals('France');
    check(fields.headline).equals('Headline');
    check(fields.credit).equals('Credit');
    check(fields.source).equals('Source');
    check(fields.copyrightNotice).equals('© 2026');
    check(fields.city).equals('Sées');
    check(fields.description).equals('Dawn.');
  });

  test('bounds repeated IPTC keywords', () {
    final Uint8List bytes = Uint8List.fromList([
      for (int index = 0; index <= PhotoMetadata.maximumKeywordCount; index++) ..._dataset(25, 'key'),
    ]);
    check(IptcMetadataCodec.decode(bytes).keywords.length).equals(PhotoMetadata.maximumKeywordCount);
  });
}

/// Builds a TIFF header, two directories and out-of-line strings and rationals.
Uint8List _exif(Endian order) {
  final ByteData data = ByteData(260);
  final Uint8List bytes = data.buffer.asUint8List();
  void word(int offset, int value) => data.setUint16(offset, value, order);
  void long(int offset, int value) => data.setUint32(offset, value, order);
  void field(int offset, int tag, int type, int value, {int count = 1}) {
    word(offset, tag);
    word(offset + 2, type);
    long(offset + 4, count);
    if (type == 3) {
      word(offset + 8, value);
    } else {
      long(offset + 8, value);
    }
  }

  word(0, order == Endian.big ? 0x4d4d : 0x4949);
  word(2, 42);
  long(4, 8);
  word(8, 6);
  field(10, 0x010f, 2, 0, count: 4);
  bytes.setAll(18, ascii.encode('Sky'));
  field(22, 0x0110, 2, 216, count: 8);
  field(34, 0x0112, 3, 6);
  field(46, 0x0100, 4, 40);
  field(58, 0x0101, 4, 30);
  field(70, 0x8769, 4, 86);
  long(82, 258);
  word(86, 8);
  field(88, 0x829a, 5, 192);
  field(100, 0x829d, 5, 200);
  field(112, 0x8827, 3, 320);
  field(124, 0x920a, 5, 208);
  field(136, 0x9003, 2, 224, count: 20);
  field(148, 0xa434, 2, 244, count: 6);
  field(160, 0xa002, 4, 40);
  field(172, 0xa003, 4, 30);
  long(192, 1);
  long(196, 125);
  long(200, 28);
  long(204, 10);
  long(208, 50);
  long(212, 1);
  bytes.setAll(216, ascii.encode('Model A'));
  bytes.setAll(224, ascii.encode('2026:03:04 15:06:07'));
  bytes.setAll(244, ascii.encode('Prime'));
  return bytes;
}

/// Encodes a short textual application dataset.
List<int> _dataset(int tag, String text) {
  final Uint8List bytes = utf8.encode(text);
  return [0x1c, 2, tag, 0, bytes.length, ...bytes];
}
