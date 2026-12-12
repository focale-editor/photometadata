import 'dart:convert';
import 'dart:typed_data';

import 'package:photometadata/src/photometadata.dart';

/// Capture values recovered from a TIFF-compatible EXIF packet.
typedef ExifMetadataValues = ({
  double? aperture,
  String cameraMake,
  String cameraModel,
  DateTime? capturedAt,
  double? exposureSeconds,
  double? focalLength,
  double? iso,
  String lens,
});

/// Orientation and physical resolution used by a raster decoder.
typedef ExifImageInfo = ({int orientation, double? horizontalPixelsPerInch, double? verticalPixelsPerInch});

/// Reads camera, lens and exposure fields from a TIFF or JPEG EXIF payload.
abstract final class ExifMetadataCodec {
  /// Empty result used for absent and malformed packets.
  static const ExifMetadataValues _empty = (
    aperture: null,
    cameraMake: '',
    cameraModel: '',
    capturedAt: null,
    exposureSeconds: null,
    focalLength: null,
    iso: null,
    lens: '',
  );

  /// Whether a JPEG APP1 payload starts with the EXIF identifier.
  static bool isJpegExif(Uint8List payload) => payload.length >= 6 && payload[0] == 0x45 && payload[1] == 0x78 && payload[2] == 0x69 && payload[3] == 0x66 && payload[4] == 0 && payload[5] == 0;

  /// Reads display orientation and density without parsing capture fields.
  ///
  /// Accepts TIFF, JPEG EXIF and HEIF Exif payloads. Missing or invalid
  /// values default to normal orientation and unknown resolution.
  static ExifImageInfo imageInfo(Uint8List? packet) {
    const ExifImageInfo empty = (orientation: 1, horizontalPixelsPerInch: null, verticalPixelsPerInch: null);
    final _ExifReader? reader = _ExifReader.tryCreate(packet);
    if (reader == null) {
      return empty;
    }
    try {
      final Map<int, _ExifField> fields = reader.directory(reader.firstDirectory, displayOnly: true);

      /// Reads a single unsigned short tag.
      int? scalar(int tag) {
        final _ExifField? field = fields[tag];
        return field?.type == 3 && field?.count == 1 ? reader.unsigned(field) : null;
      }

      /// Converts a rational resolution in inches or centimetres to DPI.
      ///
      /// A resolution without an absolute unit only gives the pixel aspect
      /// ratio, so it yields no density.
      double? density(int tag) {
        final _ExifField? field = fields[tag];
        final int unit = scalar(296) ?? 2;
        if (field?.type != 5 || field?.count != 1 || unit != 2 && unit != 3) {
          return null;
        }
        final double? value = reader.number(field);
        return value == null ? null : value * (unit == 3 ? 2.54 : 1);
      }

      final int orientation = scalar(274) ?? 1;
      return (orientation: orientation >= 1 && orientation <= 8 ? orientation : 1, horizontalPixelsPerInch: density(282), verticalPixelsPerInch: density(283));
    } on FormatException {
      return empty;
    }
  }

  /// Reads IFD0 and its EXIF subdirectory, returning empty values on corruption.
  static ExifMetadataValues decode(Uint8List? packet) {
    if (packet != null && packet.lengthInBytes > PhotoMetadata.maximumPacketBytes) {
      return _empty;
    }
    return _decode(packet);
  }

  /// Reads just the referenced fields, including in large TIFF images.
  static ExifMetadataValues _decode(Uint8List? packet) {
    final _ExifReader? reader = _ExifReader.tryCreate(packet);
    if (reader == null) {
      return _empty;
    }
    try {
      final Map<int, _ExifField> root = reader.directory(reader.firstDirectory);
      final int? exifOffset = reader.unsigned(root[0x8769]);
      Map<int, _ExifField> exif = const {};
      if (exifOffset != null) {
        try {
          exif = reader.directory(exifOffset);
        } on FormatException {
          // A damaged capture directory does not invalidate the camera model.
        }
      }
      return (
        cameraMake: reader.text(root[0x010f]),
        cameraModel: reader.text(root[0x0110]),
        lens: reader.text(exif[0xa434]),
        capturedAt: parseDate(reader.text(exif[0x9003])),
        exposureSeconds: reader.number(exif[0x829a]),
        aperture: reader.number(exif[0x829d]),
        iso: reader.number(exif[0x8827]),
        focalLength: reader.number(exif[0x920a]),
      );
    } on Object {
      return _empty;
    }
  }

  /// Normalizes metadata for pixels already rendered in display orientation.
  ///
  /// Use this when the decoder has already applied the EXIF orientation.
  /// An exported image must therefore advertise orientation `1`, otherwise a
  /// later decoder transforms the already-oriented pixels a second time. Image
  /// dimensions are refreshed and the source thumbnail directory is detached
  /// because that thumbnail no longer represents the rendered output.
  static Uint8List? normalizeRenderedPixels(
    Uint8List? packet, {
    required int width,
    required int height,
  }) {
    if (packet == null) {
      return null;
    }
    RangeError.checkValueInInterval(packet.lengthInBytes, 0, PhotoMetadata.maximumPacketBytes, 'packet.length');
    if (width <= 0 || height <= 0) {
      throw ArgumentError('Rendered EXIF dimensions must be positive.');
    }
    final Uint8List normalized = Uint8List.fromList(packet);
    final _ExifReader? reader = _ExifReader.tryCreate(normalized);
    if (reader == null) {
      return normalized;
    }
    try {
      final Map<int, _ExifField> root = reader.directory(
        reader.firstDirectory,
      );
      reader.writeUnsigned(root[0x0112], 1);
      reader.writeUnsigned(root[0x0100], width);
      reader.writeUnsigned(root[0x0101], height);
      final int? exifOffset = reader.unsigned(root[0x8769]);
      if (exifOffset != null) {
        try {
          final Map<int, _ExifField> exif = reader.directory(exifOffset);
          reader.writeUnsigned(exif[0xa002], width);
          reader.writeUnsigned(exif[0xa003], height);
        } on Object {
          // IFD0 can still be normalized when an optional EXIF subdirectory is
          // corrupt or references bytes outside the preserved packet.
        }
      }
      reader.clearNextDirectory(reader.firstDirectory);
    } on Object {
      // A malformed optional field must not prevent descriptive metadata from
      // being exported. The validated prefix is retained byte-for-byte.
    }
    return normalized;
  }

  /// Parses EXIF's fixed date-time spelling or an ISO 8601 date-time.
  ///
  /// Returns `null` for the zero placeholder that cameras write when the date
  /// is unknown, and for out-of-range fields that [DateTime] would otherwise
  /// carry into the following month or year.
  static DateTime? parseDate(String value) {
    final RegExpMatch? match = RegExp(r'^(\d{4})[:-](\d{2})[:-](\d{2})(?:[ T](\d{2}):(\d{2})(?::(\d{2}))?)?').firstMatch(value);
    if (match == null) {
      return null;
    }
    final int year = int.parse(match[1]!);
    final int month = int.parse(match[2]!);
    final int day = int.parse(match[3]!);
    final int hour = int.parse(match[4] ?? '0');
    final int minute = int.parse(match[5] ?? '0');
    final int second = int.parse(match[6] ?? '0');
    if (year == 0 || month < 1 || month > 12 || day < 1 || day > DateTime(year, month + 1, 0).day || hour > 23 || minute > 59 || second > 59) {
      return null;
    }
    if (value[4] == ':') {
      if (value.length != 19 || match.end != value.length || value[7] != ':' || value[10] != ' ') {
        return null;
      }
      return DateTime(year, month, day, hour, minute, second);
    }
    return DateTime.tryParse(value);
  }
}

/// Bounds-checked TIFF directory reader used by [ExifMetadataCodec].
final class _ExifReader {
  /// Storage width of the TIFF field types understood by this reader.
  static const Map<int, int> _typeSizes = {
    1: 1,
    2: 1,
    3: 2,
    4: 4,
    5: 8,
  };

  /// Complete EXIF packet.
  final Uint8List bytes;

  /// Typed view over [bytes].
  final ByteData data;

  /// Byte order declared by the TIFF header.
  final Endian endian;

  /// Offset of the TIFF header within [bytes].
  final int baseOffset;

  /// First image-file-directory offset relative to [baseOffset].
  final int firstDirectory;

  /// Creates one validated reader.
  const _ExifReader({
    required this.bytes,
    required this.data,
    required this.endian,
    required this.baseOffset,
    required this.firstDirectory,
  });

  /// Creates a reader for a raw TIFF packet or JPEG `Exif` application payload.
  static _ExifReader? tryCreate(Uint8List? packet) {
    if (packet == null || packet.lengthInBytes < 8) {
      return null;
    }
    int baseOffset = ExifMetadataCodec.isJpegExif(packet) ? 6 : 0;
    // A HEIF Exif item prefixes the TIFF header with a big-endian offset
    // measured from the end of the offset itself.
    if (baseOffset == 0 && packet[0] != 0x49 && packet[0] != 0x4d) {
      baseOffset = 4 + ByteData.sublistView(packet).getUint32(0);
    }
    if (packet.lengthInBytes - baseOffset < 8) {
      return null;
    }
    final Endian? endian = switch ((
      packet[baseOffset],
      packet[baseOffset + 1],
    )) {
      (0x49, 0x49) => Endian.little,
      (0x4d, 0x4d) => Endian.big,
      _ => null,
    };
    if (endian == null) {
      return null;
    }
    final ByteData data = ByteData.sublistView(packet);
    if (data.getUint16(baseOffset + 2, endian) != 42) {
      return null;
    }
    final int firstDirectory = data.getUint32(baseOffset + 4, endian);
    return _ExifReader(
      bytes: packet,
      data: data,
      endian: endian,
      baseOffset: baseOffset,
      firstDirectory: firstDirectory,
    );
  }

  /// Reads one TIFF directory keyed by tag identifier.
  Map<int, _ExifField> directory(int relativeOffset, {bool displayOnly = false}) {
    final int offset = baseOffset + relativeOffset;
    _ensure(offset, 2);
    final int count = data.getUint16(offset, endian);
    if (!displayOnly && count > 4096) {
      throw const FormatException('EXIF directory is too large');
    }
    _ensure(offset + 2, count * 12 + (displayOnly ? 0 : 4));
    final Map<int, _ExifField> fields = {};
    for (int index = 0; index < count; index++) {
      final int entry = offset + 2 + index * 12;
      final int tag = data.getUint16(entry, endian);
      if (displayOnly && tag != 274 && tag != 282 && tag != 283 && tag != 296) {
        continue;
      }
      final int type = data.getUint16(entry + 2, endian);
      final int valueCount = data.getUint32(entry + 4, endian);
      final int? typeSize = _typeSizes[type];
      if (typeSize == null || valueCount > bytes.lengthInBytes) {
        continue;
      }
      final int length = valueCount * typeSize;
      final int valueOffset = length <= 4 ? entry + 8 : baseOffset + data.getUint32(entry + 8, endian);
      if (valueOffset > bytes.lengthInBytes - length) {
        continue;
      }
      fields[tag] = _ExifField(
        type: type,
        count: valueCount,
        offset: valueOffset,
      );
    }
    return fields;
  }

  /// Reads one unsigned scalar or offset.
  int? unsigned(_ExifField? field) {
    if (field == null || field.count < 1) {
      return null;
    }
    return switch (field.type) {
      1 => bytes[field.offset],
      3 => data.getUint16(field.offset, endian),
      4 => data.getUint32(field.offset, endian),
      _ => null,
    };
  }

  /// Reads one ASCII value without its null terminator.
  String text(_ExifField? field) {
    if (field == null || field.type != 2 || field.count < 1 || field.count > PhotoMetadata.maximumTextLength + 1) {
      return '';
    }
    final String value = ascii
        .decode(
          bytes.sublist(field.offset, field.offset + field.count),
          allowInvalid: true,
        )
        .replaceAll('\u0000', '')
        .trim();
    return value.length <= PhotoMetadata.maximumTextLength ? value : '';
  }

  /// Reads one numeric scalar or unsigned rational.
  double? number(_ExifField? field) {
    if (field == null || field.count < 1) {
      return null;
    }
    if (field.type == 5) {
      final int numerator = data.getUint32(field.offset, endian);
      final int denominator = data.getUint32(field.offset + 4, endian);
      return numerator == 0 || denominator == 0 ? null : numerator / denominator;
    }
    final int? value = unsigned(field);
    return value == null || value == 0 ? null : value.toDouble();
  }

  /// Writes one unsigned scalar when its TIFF representation can hold [value].
  void writeUnsigned(_ExifField? field, int value) {
    if (field == null || field.count < 1 || value < 0) {
      return;
    }
    switch (field.type) {
      case 1 when value <= 0xff:
        data.setUint8(field.offset, value);
      case 3 when value <= 0xffff:
        data.setUint16(field.offset, value, endian);
      case 4 when value <= 0xffffffff:
        data.setUint32(field.offset, value, endian);
    }
  }

  /// Detaches the following IFD, which conventionally owns the EXIF thumbnail.
  void clearNextDirectory(int relativeOffset) {
    final int offset = baseOffset + relativeOffset;
    _ensure(offset, 2);
    final int count = data.getUint16(offset, endian);
    if (count > 4096) {
      throw const FormatException('EXIF directory is too large');
    }
    final int nextDirectoryOffset = offset + 2 + count * 12;
    _ensure(nextDirectoryOffset, 4);
    data.setUint32(nextDirectoryOffset, 0, endian);
  }

  /// Ensures an offset and length remain inside the packet.
  void _ensure(int offset, int length) {
    if (offset < 0 || length < 0 || offset > bytes.lengthInBytes - length) {
      throw const FormatException('EXIF offset exceeds its packet');
    }
  }
}

/// Location and representation of one EXIF field value.
final class _ExifField {
  /// TIFF field type.
  final int type;

  /// Number of stored values.
  final int count;

  /// Absolute packet offset of the value bytes.
  final int offset;

  /// Creates one parsed EXIF field.
  const _ExifField({
    required this.type,
    required this.count,
    required this.offset,
  });
}

/// Reads capture fields in place without retaining the TIFF image as EXIF.
ExifMetadataValues readTiffCapture(Uint8List bytes) => ExifMetadataCodec._decode(bytes);
