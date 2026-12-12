part of 'photometadata.dart';

/// Serializes bounded descriptive metadata as JSON.
abstract final class _PhotoMetadataJson {
  /// Largest number of keywords accepted from one untrusted manifest.
  static const int maximumKeywordCount = PhotoMetadata.maximumKeywordCount;

  /// Largest authored text field accepted from one untrusted manifest.
  static const int maximumTextLength = PhotoMetadata.maximumTextLength;

  /// Encodes non-empty [metadata], including preserved binary packets.
  static Map<String, Object?>? toJson(PhotoMetadata metadata) {
    if (metadata.isEmpty) {
      return null;
    }
    return {
      if (metadata.title.isNotEmpty) 'title': metadata.title,
      if (metadata.author.isNotEmpty) 'author': metadata.author,
      if (metadata.description.isNotEmpty) 'description': metadata.description,
      if (metadata.keywords.isNotEmpty) 'keywords': metadata.keywords,
      if (metadata.headline.isNotEmpty) 'headline': metadata.headline,
      if (metadata.copyrightNotice.isNotEmpty) 'copyrightNotice': metadata.copyrightNotice,
      if (metadata.credit.isNotEmpty) 'credit': metadata.credit,
      if (metadata.source.isNotEmpty) 'source': metadata.source,
      if (metadata.city.isNotEmpty) 'city': metadata.city,
      if (metadata.state.isNotEmpty) 'state': metadata.state,
      if (metadata.country.isNotEmpty) 'country': metadata.country,
      if (metadata.cameraMake.isNotEmpty) 'cameraMake': metadata.cameraMake,
      if (metadata.cameraModel.isNotEmpty) 'cameraModel': metadata.cameraModel,
      if (metadata.lens.isNotEmpty) 'lens': metadata.lens,
      if (metadata.capturedAt case final DateTime value) 'capturedAt': value.toIso8601String(),
      if (metadata.exposureSeconds case final double value) 'exposureSeconds': value,
      if (metadata.aperture case final double value) 'aperture': value,
      if (metadata.iso case final double value) 'iso': value,
      if (metadata.focalLength case final double value) 'focalLength': value,
      if (metadata.rating != 0) 'rating': metadata.rating,
      if (metadata.exifPacket case final Uint8List value) 'exif': base64.encode(value),
      if (metadata.iptcPacket case final Uint8List value) 'iptc': base64.encode(value),
      if (metadata.xmpPacket case final Uint8List value) 'xmp': base64.encode(value),
    };
  }

  /// Decodes metadata and rejects malformed or oversized manifest values.
  static PhotoMetadata fromJson(Object? json) {
    if (json == null) {
      return PhotoMetadata.empty;
    }
    if (json is! Map<Object?, Object?>) {
      throw const FormatException('Malformed document metadata');
    }
    final Map<String, Object?> values = json.cast<String, Object?>();
    try {
      final Object? rawKeywords = values['keywords'];
      if (rawKeywords != null && rawKeywords is! List) {
        throw const FormatException('Metadata keywords must be a list');
      }
      final List<Object?> keywordValues = rawKeywords is List ? rawKeywords.cast<Object?>() : const [];
      if (keywordValues.length > maximumKeywordCount) {
        throw const FormatException('Metadata contains too many keywords');
      }
      if (keywordValues.any((value) => value is! String)) {
        throw const FormatException('Metadata keywords must contain text');
      }
      return PhotoMetadata(
        title: _text(values, 'title'),
        author: _text(values, 'author'),
        description: _text(values, 'description'),
        keywords: [
          for (final Object? value in keywordValues) _bounded(value as String, 'keyword'),
        ],
        headline: _text(values, 'headline'),
        copyrightNotice: _text(values, 'copyrightNotice'),
        credit: _text(values, 'credit'),
        source: _text(values, 'source'),
        city: _text(values, 'city'),
        state: _text(values, 'state'),
        country: _text(values, 'country'),
        cameraMake: _text(values, 'cameraMake'),
        cameraModel: _text(values, 'cameraModel'),
        lens: _text(values, 'lens'),
        capturedAt: _date(values['capturedAt']),
        exposureSeconds: _positiveNumber(values['exposureSeconds']),
        aperture: _positiveNumber(values['aperture']),
        iso: _positiveNumber(values['iso']),
        focalLength: _positiveNumber(values['focalLength']),
        rating: _rating(values['rating']),
        exifPacket: _packet(values['exif'], 'exif'),
        iptcPacket: _packet(values['iptc'], 'iptc'),
        xmpPacket: _packet(values['xmp'], 'xmp'),
      );
    } on Object catch (error) {
      throw FormatException('Malformed document metadata: $error');
    }
  }

  /// Reads a bounded optional string.
  static String _text(Map<String, Object?> json, String key) {
    final Object? value = json[key];
    if (value == null) {
      return '';
    }
    if (value is! String) {
      throw FormatException('Metadata $key must be text');
    }
    return _bounded(value, key);
  }

  /// Rejects unexpectedly large authored values.
  static String _bounded(String value, String name) {
    if (value.length > maximumTextLength) {
      throw FormatException('Metadata $name is too long');
    }
    return value;
  }

  /// Reads one positive finite optional number.
  static double? _positiveNumber(Object? value) {
    if (value == null) {
      return null;
    }
    if (value is! num || !value.isFinite || value <= 0) {
      throw const FormatException('Capture metadata number is invalid');
    }
    return value.toDouble();
  }

  /// Reads one optional ISO date-time.
  static DateTime? _date(Object? value) {
    if (value == null) {
      return null;
    }
    if (value is! String) {
      throw const FormatException('Capture date must be text');
    }
    final DateTime? parsed = DateTime.tryParse(value);
    if (parsed == null) {
      throw const FormatException('Capture date is invalid');
    }
    return parsed;
  }

  /// Reads one bounded XMP rating.
  static int _rating(Object? value) {
    if (value == null) {
      return 0;
    }
    if (value is! int || value < -1 || value > 5) {
      throw const FormatException('Metadata rating is invalid');
    }
    return value;
  }

  /// Decodes one bounded base64 packet.
  static Uint8List? _packet(Object? value, String name) {
    if (value == null) {
      return null;
    }
    if (value is! String || value.length > (PhotoMetadata.maximumPacketBytes * 4 ~/ 3) + 8) {
      throw FormatException('Metadata $name packet is invalid');
    }
    final Uint8List decoded = base64.decode(value);
    if (decoded.lengthInBytes > PhotoMetadata.maximumPacketBytes) {
      throw FormatException('Metadata $name packet exceeds its size limit');
    }
    return decoded;
  }
}
