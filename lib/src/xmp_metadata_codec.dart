import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:hashlib/hashlib.dart' show md5;
import 'package:photometadata/src/exif_metadata_codec.dart';
import 'package:photometadata/src/iptc_metadata_codec.dart';
import 'package:photometadata/src/photometadata.dart';
import 'package:xml/xml.dart';
import 'package:xml/xml_events.dart';
import 'package:zcodec/zcodec.dart';

part 'photo_container.dart';
part 'photo_jpeg.dart';
part 'photo_png.dart';
part 'photo_tiff.dart';
part 'photo_webp.dart';
part 'xmp_packet.dart';

/// Combines photographic metadata and edits UTF-8 XMP without decoding pixels.
abstract final class XmpMetadataCodec {
  /// Encodes complete JPEG APP1 segments, splitting large XMP into extensions.
  static Iterable<Uint8List> jpegSegments(Uint8List packet) => _jpegSegments(packet);

  /// Places [packet] in the first directory of a classic TIFF image.
  ///
  /// The caller supplies already synchronized XMP, for example after rendering.
  static Uint8List writeTiff(Uint8List bytes, Uint8List packet) => _TiffDirectory(bytes).write(packet);

  /// Extracts the XMP in a PNG iTXt payload, including compressed text.
  ///
  /// Returns null for other keywords or missing fields. Invalid compression
  /// and payloads exceeding [maximumBytes] raise [FormatException].
  static Uint8List? fromPngText(Uint8List payload, {int maximumBytes = PhotoMetadata.maximumPacketBytes}) => _pngText(payload, maximumBytes);

  /// Combines standard and reassembled Extended XMP from the same image.
  ///
  /// The container reader must validate chunk offsets and the extension ID.
  /// If either packet is malformed, the other packet takes precedence.
  /// A standard packet containing only a pointer yields the complete extension.
  /// Otherwise, if the merged data exceeds the limit, the standard packet wins.
  static Uint8List? mergeExtendedPackets({
    Uint8List? standardPacket,
    Uint8List? extendedPacket,
  }) {
    _checkSize(standardPacket);
    _checkSize(extendedPacket);
    if (extendedPacket == null || extendedPacket.isEmpty) {
      return standardPacket;
    }
    if (standardPacket == null || standardPacket.isEmpty) {
      return extendedPacket;
    }
    final _XmpPacket? extended = _XmpPacket.parse(extendedPacket);
    if (extended == null || extended.rdf.childElements.isEmpty) {
      return standardPacket;
    }
    final _XmpPacket? standard = _XmpPacket.parse(standardPacket);
    if (standard == null || standard.isExtensionPointer) {
      return extendedPacket;
    }
    if (!standard.append(extended)) {
      return standardPacket;
    }
    final Uint8List merged = standard.encode();
    return merged.lengthInBytes <= PhotoMetadata.maximumPacketBytes ? merged : standardPacket;
  }

  /// Reads original packets, preferring XMP to IPTC descriptions and EXIF capture data.
  ///
  /// Supply raw metadata payloads, not an image file. Missing or malformed
  /// metadata is optional. A packet larger than 4 MiB raises a [RangeError].
  static PhotoMetadata fromPackets({
    Uint8List? exifPacket,
    Uint8List? iptcPacket,
    Uint8List? xmpPacket,
  }) => _read(exifPacket: exifPacket, iptcPacket: iptcPacket, xmpPacket: xmpPacket);

  /// Combines packet data with optional capture fields from a TIFF directory.
  static PhotoMetadata _read({
    Uint8List? exifPacket,
    Uint8List? iptcPacket,
    Uint8List? xmpPacket,
    ExifMetadataValues? capture,
  }) {
    _checkSize(exifPacket);
    _checkSize(iptcPacket);
    _checkSize(xmpPacket);
    final ExifMetadataValues exif = capture ?? ExifMetadataCodec.decode(exifPacket);
    final IptcMetadataValues iptc = IptcMetadataCodec.decode(iptcPacket);
    final _XmpPacket? xmp = _XmpPacket.parse(xmpPacket);

    /// Reads an XMP property, or [fallback] when it is absent or too long.
    String text(String key, [String fallback = '']) {
      final String? value = xmp?.text(key);
      return value == null || value.length > PhotoMetadata.maximumTextLength ? fallback : value;
    }

    /// Reads a positive XMP number. An empty property clears [fallback].
    double? number(String key, double? fallback) {
      final String? raw = xmp?.text(key)?.trim();
      return raw == '' ? null : _parseNumber(raw ?? '') ?? fallback;
    }

    final String? date = (xmp?.text('exif:DateTimeOriginal') ?? xmp?.text('xmp:CreateDate'))?.trim();
    return PhotoMetadata(
      title: text('dc:title', iptc.title),
      author: text('dc:creator', text('pdf:Creator', iptc.author)),
      description: text('dc:description', iptc.description),
      keywords: xmp?.keywords ?? iptc.keywords,
      headline: text('photoshop:Headline', iptc.headline),
      copyrightNotice: text('dc:rights', iptc.copyrightNotice),
      credit: text('photoshop:Credit', iptc.credit),
      source: text('photoshop:Source', iptc.source),
      city: text('photoshop:City', iptc.city),
      state: text('photoshop:State', iptc.state),
      country: text('photoshop:Country', iptc.country),
      cameraMake: text('tiff:Make', exif.cameraMake),
      cameraModel: text('tiff:Model', exif.cameraModel),
      lens: text('aux:Lens', text('exifEX:LensModel', exif.lens)),
      capturedAt: date == '' ? null : ExifMetadataCodec.parseDate(date ?? '') ?? exif.capturedAt,
      exposureSeconds: number('exif:ExposureTime', exif.exposureSeconds),
      aperture: number('exif:FNumber', exif.aperture),
      iso: number('exif:ISOSpeedRatings', exif.iso),
      focalLength: number('exif:FocalLength', exif.focalLength),
      rating: _parseRating(text('xmp:Rating').trim()),
      exifPacket: exifPacket,
      iptcPacket: iptcPacket,
      xmpPacket: xmpPacket,
    );
  }

  /// Writes the semantic fields into a new immutable XMP packet.
  ///
  /// Updates properties by namespace URI, retaining other properties, alternate
  /// languages and additional creators. XML formatting can change. EXIF and
  /// IPTC storage remains shared with [metadata]. Only supply both [width] and
  /// [height] for pixels already in display orientation.
  ///
  /// A missing source starts a fresh packet. A nonempty packet that cannot be
  /// parsed raises [FormatException] unless [replaceMalformed] explicitly
  /// permits replacing it. An oversized result raises [RangeError].
  static PhotoMetadata synchronize(
    PhotoMetadata metadata, {
    String? creatorTool,
    String? titleFallback,
    int? width,
    int? height,
    double? dpi,
    bool replaceMalformed = false,
  }) => _synchronize(metadata, creatorTool: creatorTool, titleFallback: titleFallback, width: width, height: height, dpi: dpi, replaceMalformed: replaceMalformed);

  /// Also accepts capture fields stored directly in a TIFF image directory.
  static PhotoMetadata _synchronize(
    PhotoMetadata metadata, {
    String? creatorTool,
    String? titleFallback,
    int? width,
    int? height,
    double? dpi,
    bool replaceMalformed = false,
    ExifMetadataValues? capture,
  }) {
    if ((width != null && width <= 0) || (height != null && height <= 0) || (dpi != null && (!dpi.isFinite || dpi <= 0))) {
      throw ArgumentError('Image dimensions and resolution must be positive and finite.');
    }
    final _XmpPacket? original = _XmpPacket.parse(metadata.xmpPacket);
    if (original == null && (metadata.xmpPacket?.isNotEmpty ?? false) && !replaceMalformed) {
      throw const FormatException('Cannot edit this XMP packet without losing its contents.');
    }
    final _XmpPacket packet = original ?? _XmpPacket.create();
    if (creatorTool != null) {
      packet.set('xmp:CreatorTool', creatorTool);
    }
    if (width != null) {
      packet.set('tiff:ImageWidth', width.toString());
    }
    if (height != null) {
      packet.set('tiff:ImageLength', height.toString());
    }
    if (width != null && height != null) {
      packet.set('tiff:Orientation', '1');
    }
    if (dpi != null) {
      packet
        ..set('tiff:XResolution', _rational(dpi))
        ..set('tiff:YResolution', _rational(dpi))
        ..set('tiff:ResolutionUnit', '2');
    }
    // Empty overrides keep a cleared field from reappearing on the next import.
    final IptcMetadataValues iptc = IptcMetadataCodec.decode(metadata.iptcPacket);
    final ExifMetadataValues exif = capture ?? ExifMetadataCodec.decode(metadata.exifPacket);
    final String? captured = (packet.text('exif:DateTimeOriginal') ?? packet.text('xmp:CreateDate'))?.trim();
    if (metadata.capturedAt != ExifMetadataCodec.parseDate(captured ?? '') || (captured == null && exif.capturedAt != null)) {
      final String date = metadata.capturedAt?.toIso8601String() ?? '';
      packet
        ..set('xmp:CreateDate', date)
        ..set('exif:DateTimeOriginal', date, writeEmpty: exif.capturedAt != null);
    }
    packet
      ..set('xmp:Rating', metadata.rating.toString())
      ..set('photoshop:Headline', metadata.headline, writeEmpty: iptc.headline.isNotEmpty)
      ..set('photoshop:Credit', metadata.credit, writeEmpty: iptc.credit.isNotEmpty)
      ..set('photoshop:Source', metadata.source, writeEmpty: iptc.source.isNotEmpty)
      ..set('photoshop:City', metadata.city, writeEmpty: iptc.city.isNotEmpty)
      ..set('photoshop:State', metadata.state, writeEmpty: iptc.state.isNotEmpty)
      ..set('photoshop:Country', metadata.country, writeEmpty: iptc.country.isNotEmpty)
      ..set('tiff:Make', metadata.cameraMake, writeEmpty: exif.cameraMake.isNotEmpty)
      ..set('tiff:Model', metadata.cameraModel, writeEmpty: exif.cameraModel.isNotEmpty)
      ..set('aux:Lens', metadata.lens, writeEmpty: exif.lens.isNotEmpty || packet.text('exifEX:LensModel') != null)
      ..set('exif:ExposureTime', _rational(metadata.exposureSeconds, current: packet.text('exif:ExposureTime')), writeEmpty: exif.exposureSeconds != null)
      ..set('exif:FNumber', _rational(metadata.aperture, current: packet.text('exif:FNumber')), writeEmpty: exif.aperture != null)
      ..set('exif:ISOSpeedRatings', _number(metadata.iso), writeEmpty: exif.iso != null)
      ..set('exif:FocalLength', _rational(metadata.focalLength, current: packet.text('exif:FocalLength')), writeEmpty: exif.focalLength != null)
      ..set('dc:title', metadata.title.isEmpty ? titleFallback ?? '' : metadata.title, writeEmpty: iptc.title.isNotEmpty)
      ..set('dc:creator', metadata.author, writeEmpty: iptc.author.isNotEmpty || packet.text('pdf:Creator') != null)
      ..set('dc:description', metadata.description, writeEmpty: iptc.description.isNotEmpty)
      ..set('dc:rights', metadata.copyrightNotice, writeEmpty: iptc.copyrightNotice.isNotEmpty)
      ..setKeywords(metadata.keywords, writeEmpty: iptc.keywords.isNotEmpty);
    final Uint8List encoded = packet.encode();
    _checkSize(encoded);
    return metadata.withXmpPacket(encoded);
  }

  /// Rejects oversized input before it reaches any decoder.
  static void _checkSize(Uint8List? bytes) {
    if (bytes != null) {
      RangeError.checkValueInInterval(bytes.lengthInBytes, 0, PhotoMetadata.maximumPacketBytes, 'packet.length');
    }
  }

  /// Parses a positive decimal or rational value.
  static double? _parseNumber(String value) {
    final int slash = value.indexOf('/');
    final double? numerator = double.tryParse(slash < 0 ? value : value.substring(0, slash));
    final double? denominator = slash < 0 ? 1 : double.tryParse(value.substring(slash + 1));
    if (numerator == null || denominator == null || denominator == 0) {
      return null;
    }
    final double result = numerator / denominator;
    return result.isFinite && result > 0 ? result : null;
  }

  /// Reads XMP's real rating, rounded and limited to the supported range.
  static int _parseRating(String value) {
    final double? rating = double.tryParse(value);
    return rating == null || !rating.isFinite ? 0 : rating.round().clamp(-1, 5);
  }

  /// Writes an integral value such as an ISO speed without a decimal point.
  static String _number(double? value) => value?.toString().replaceFirst(RegExp(r'\.0$'), '') ?? '';

  /// Writes an XMP rational, such as `1/250` for an exposure or `14/5` for an f-number.
  ///
  /// [current] is kept when it already spells the same value, so an unchanged
  /// `28/10` is not rewritten. Values are rounded to six decimals, and very
  /// large values keep a decimal spelling, which [fromPackets] also accepts.
  static String _rational(double? value, {String? current}) {
    if (value == null) {
      return '';
    }
    if (current != null && _parseNumber(current) == value) {
      return current;
    }
    if (value >= 1e9) {
      return _number(value);
    }
    if (value < 1) {
      final double inverse = 1 / value;
      if (inverse <= 0xffffffff && (inverse - inverse.round()).abs() <= inverse * 1e-9) {
        return '1/${inverse.round()}';
      }
    }
    int denominator = 1;
    while (denominator < 1000000 && (value * denominator - (value * denominator).round()).abs() > 1e-9 * denominator) {
      denominator *= 10;
    }
    final int numerator = (value * denominator).round();
    if (numerator == 0) {
      return _number(value);
    }
    final int divisor = numerator.gcd(denominator);
    return '${numerator ~/ divisor}/${denominator ~/ divisor}';
  }
}
