import 'dart:convert';
import 'dart:typed_data';

import 'package:photometadata/src/exif_metadata_codec.dart';
import 'package:photometadata/src/iptc_metadata_codec.dart';
import 'package:photometadata/src/photometadata.dart';
import 'package:xml/xml.dart';
import 'package:xml/xml_events.dart';

part 'xmp_packet.dart';

/// Combines photographic metadata and edits UTF-8 XMP without decoding pixels.
abstract final class XmpMetadataCodec {
  /// Combines standard and reassembled Extended XMP from the same image.
  ///
  /// The container reader must validate chunk offsets and the extension ID.
  /// If either packet is malformed, the other packet takes precedence. If the
  /// combined result exceeds the size limit, the extension is retained alone.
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
      return extendedPacket;
    }
    final Uint8List merged = standard.encode();
    return merged.lengthInBytes <= PhotoMetadata.maximumPacketBytes ? merged : extendedPacket;
  }

  /// Reads original packets, preferring XMP to IPTC descriptions and EXIF capture data.
  ///
  /// Supply raw metadata payloads, not an image file. Missing or malformed
  /// metadata is optional. A packet larger than 4 MiB raises a [RangeError].
  static PhotoMetadata fromPackets({
    Uint8List? exifPacket,
    Uint8List? iptcPacket,
    Uint8List? xmpPacket,
  }) {
    _checkSize(exifPacket);
    _checkSize(iptcPacket);
    _checkSize(xmpPacket);
    final ExifMetadataValues exif = ExifMetadataCodec.decode(exifPacket);
    final IptcMetadataValues iptc = IptcMetadataCodec.decode(iptcPacket);
    final _XmpPacket? xmp = _XmpPacket.parse(xmpPacket);

    String text(String key, [String fallback = '']) {
      final String? value = xmp?.text(key);
      return value == null || value.length > PhotoMetadata.maximumTextLength ? fallback : value;
    }

    double? number(String key, double? fallback) {
      final String? raw = xmp?.text(key);
      return raw == '' ? null : _parseNumber(raw ?? '') ?? fallback;
    }

    final String? date = xmp?.text('exif:DateTimeOriginal') ?? xmp?.text('xmp:CreateDate');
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
      rating: int.tryParse(text('xmp:Rating'))?.clamp(-1, 5) ?? 0,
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
        ..set('tiff:XResolution', _number(dpi))
        ..set('tiff:YResolution', _number(dpi))
        ..set('tiff:ResolutionUnit', '2');
    }
    // Empty overrides keep a cleared field from reappearing on the next import.
    final IptcMetadataValues iptc = IptcMetadataCodec.decode(metadata.iptcPacket);
    final ExifMetadataValues exif = ExifMetadataCodec.decode(metadata.exifPacket);
    final String? captured = packet.text('exif:DateTimeOriginal') ?? packet.text('xmp:CreateDate');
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
      ..set('exif:ExposureTime', _number(metadata.exposureSeconds), writeEmpty: exif.exposureSeconds != null)
      ..set('exif:FNumber', _number(metadata.aperture), writeEmpty: exif.aperture != null)
      ..set('exif:ISOSpeedRatings', _number(metadata.iso), writeEmpty: exif.iso != null)
      ..set('exif:FocalLength', _number(metadata.focalLength), writeEmpty: exif.focalLength != null)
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

  /// Avoids rounding a short exposure to zero or writing an integral ISO with a decimal point.
  static String _number(double? value) => value?.toString().replaceFirst(RegExp(r'\.0$'), '') ?? '';
}
