import 'dart:convert';
import 'dart:typed_data';

import 'package:equatable/equatable.dart';
import 'package:meta/meta.dart';
import 'package:photometadata/src/file_stub.dart' if (dart.library.io) 'package:photometadata/src/file_io.dart' as files;
import 'package:photometadata/src/xmp_metadata_codec.dart';

part 'photometadata_json.dart';

/// Stores editable authorship, location, capture, and original metadata packets.
@immutable
final class PhotoMetadata with Equatable {
  /// Canonical empty metadata value.
  static const PhotoMetadata empty = PhotoMetadata._empty();

  /// Largest individual EXIF, IPTC, or XMP packet retained by a document.
  static const int maximumPacketBytes = 4 * 1024 * 1024;

  /// Largest number of authored keywords retained by one document.
  static const int maximumKeywordCount = 4096;

  /// Largest number of UTF-16 code units retained by one authored field.
  static const int maximumTextLength = 1024 * 1024;

  /// Authored title, independently of the document file name.
  final String title;

  /// Primary author or creator.
  final String author;

  /// Long-form description or caption.
  final String description;

  /// Searchable subject terms in authored order.
  final List<String> keywords;

  /// Editorial headline.
  final String headline;

  /// Copyright statement.
  final String copyrightNotice;

  /// Credit line for the image provider.
  final String credit;

  /// Original source or agency.
  final String source;

  /// City associated with the depicted or captured location.
  final String city;

  /// State, province, or administrative region.
  final String state;

  /// Country associated with the image.
  final String country;

  /// Camera manufacturer reported by the source.
  final String cameraMake;

  /// Camera model reported by the source.
  final String cameraModel;

  /// Lens description reported by the source.
  final String lens;

  /// Original capture time, when known.
  final DateTime? capturedAt;

  /// Exposure duration in seconds.
  final double? exposureSeconds;

  /// Aperture f-number.
  final double? aperture;

  /// ISO sensitivity.
  final double? iso;

  /// Lens focal length in millimetres.
  final double? focalLength;

  /// XMP rating from zero through five, or minus one when rejected.
  final int rating;

  /// Original EXIF payload retained for round-trip export.
  final Uint8List? exifPacket;

  /// Original IPTC-IIM payload retained for round-trip export.
  final Uint8List? iptcPacket;

  /// Current XMP packet carrying semantic edits and unknown source properties.
  final Uint8List? xmpPacket;

  /// Creates validated document metadata with defensive packet copies.
  PhotoMetadata({
    this.title = '',
    this.author = '',
    this.description = '',
    List<String> keywords = const [],
    this.headline = '',
    this.copyrightNotice = '',
    this.credit = '',
    this.source = '',
    this.city = '',
    this.state = '',
    this.country = '',
    this.cameraMake = '',
    this.cameraModel = '',
    this.lens = '',
    this.capturedAt,
    this.exposureSeconds,
    this.aperture,
    this.iso,
    this.focalLength,
    this.rating = 0,
    Uint8List? exifPacket,
    Uint8List? iptcPacket,
    Uint8List? xmpPacket,
  }) : keywords = List.unmodifiable(
         keywords
             .map((keyword) => keyword.trim())
             .where(
               (keyword) => keyword.isNotEmpty,
             ),
       ),
       exifPacket = _copyPacket(exifPacket, 'exifPacket'),
       iptcPacket = _copyPacket(iptcPacket, 'iptcPacket'),
       xmpPacket = _copyPacket(xmpPacket, 'xmpPacket') {
    if (rating < -1 || rating > 5) {
      throw RangeError.range(rating, -1, 5, 'rating');
    }
    _validatePositiveFinite(exposureSeconds, 'exposureSeconds');
    _validatePositiveFinite(aperture, 'aperture');
    _validatePositiveFinite(iso, 'iso');
    _validatePositiveFinite(focalLength, 'focalLength');
    if (this.keywords.length > maximumKeywordCount) {
      throw RangeError.range(
        this.keywords.length,
        0,
        maximumKeywordCount,
        'keywords.length',
      );
    }
    for (final MapEntry<String, String> field in _textFields.entries) {
      if (field.value.length > maximumTextLength) {
        throw RangeError.range(
          field.value.length,
          0,
          maximumTextLength,
          field.key,
        );
      }
    }
    for (final String keyword in this.keywords) {
      if (keyword.length > maximumTextLength) {
        throw RangeError.range(
          keyword.length,
          0,
          maximumTextLength,
          'keyword',
        );
      }
    }
  }

  /// Reuses already immutable values while replacing the XMP packet.
  PhotoMetadata._withXmpPacket(
    PhotoMetadata source,
    Uint8List packet,
  ) : this._fromValidatedValues(
        source,
        exifPacket: source.exifPacket,
        iptcPacket: source.iptcPacket,
        xmpPacket: _copyPacket(packet, 'xmpPacket'),
      );

  /// Reuses validated semantic values and already immutable packet storage.
  PhotoMetadata._fromValidatedValues(
    PhotoMetadata source, {
    required this.exifPacket,
    required this.iptcPacket,
    required this.xmpPacket,
  }) : title = source.title,
       author = source.author,
       description = source.description,
       keywords = source.keywords,
       headline = source.headline,
       copyrightNotice = source.copyrightNotice,
       credit = source.credit,
       source = source.source,
       city = source.city,
       state = source.state,
       country = source.country,
       cameraMake = source.cameraMake,
       cameraModel = source.cameraModel,
       lens = source.lens,
       capturedAt = source.capturedAt,
       exposureSeconds = source.exposureSeconds,
       aperture = source.aperture,
       iso = source.iso,
       focalLength = source.focalLength,
       rating = source.rating;

  /// Empty metadata used by newly created documents.
  const PhotoMetadata._empty()
    : title = '',
      author = '',
      description = '',
      keywords = const [],
      headline = '',
      copyrightNotice = '',
      credit = '',
      source = '',
      city = '',
      state = '',
      country = '',
      cameraMake = '',
      cameraModel = '',
      lens = '',
      capturedAt = null,
      exposureSeconds = null,
      aperture = null,
      iso = null,
      focalLength = null,
      rating = 0,
      exifPacket = null,
      iptcPacket = null,
      xmpPacket = null;

  /// Reads bounded descriptive values independently of their file container.
  factory PhotoMetadata.fromJson(Object? value) => _PhotoMetadataJson.fromJson(value);

  /// Reads a JPEG, PNG, WebP, classic TIFF or UTF-8 XMP sidecar by signature.
  ///
  /// The encoded pixels are never decoded. Unsupported or corrupt containers
  /// throw [FormatException]. On the web use this constructor with file bytes.
  factory PhotoMetadata.fromBytes(Uint8List bytes) => PhotoContainer.open(bytes).metadata;

  /// Reads an encoded image or XMP sidecar into memory on a Dart IO platform.
  static Future<PhotoMetadata> readFile(String path) async => PhotoMetadata.fromBytes((await files.readPhoto(path))!);

  /// Returns a copy of [original] with this complete set of editable fields.
  ///
  /// Preserves the original image, EXIF, IPTC and private XMP properties.
  /// Use [copyWith] on the result of [PhotoMetadata.fromBytes] for a partial
  /// edit. Unreadable or ambiguous XMP raises [FormatException].
  Uint8List writeBytes(Uint8List original) => PhotoContainer.open(original).write(this).bytes;

  /// Replaces editable fields in [path], or creates a missing `.xmp` sidecar.
  ///
  /// Set [outputPath] to write a copy in the same format. An existing output
  /// file is replaced. Use [updateFile] to change only selected fields.
  Future<PhotoMetadata> writeFile(String path, {String? outputPath}) async {
    final Uint8List? bytes = await files.readPhoto(path, createSidecar: outputPath == null);
    if (bytes == null) {
      final PhotoMetadata sidecar = XmpMetadataCodec.synchronize(this);
      await files.savePhoto(path, sidecar.xmpPacket!);
      return sidecar;
    }
    return _save(PhotoContainer.open(bytes), outputPath ?? path);
  }

  /// Reads [path] once, applies [edit] and saves the synchronized metadata.
  ///
  /// By default the original is replaced after the new file is fully written.
  /// Specify [outputPath] to keep the original and save a separate copy.
  static Future<PhotoMetadata> updateFile(String path, PhotoMetadata Function(PhotoMetadata metadata) edit, {String? outputPath}) async {
    final PhotoContainer source = PhotoContainer.open((await files.readPhoto(path))!);
    return edit(source.metadata)._save(source, outputPath ?? path);
  }

  /// Builds the complete result before opening any output file.
  Future<PhotoMetadata> _save(PhotoContainer source, String path) async {
    final ({Uint8List bytes, PhotoMetadata metadata}) result = source.write(this);
    await files.savePhoto(path, result.bytes);
    return result.metadata;
  }

  /// Whether no authored field or source packet is present.
  bool get isEmpty =>
      title.isEmpty &&
      author.isEmpty &&
      description.isEmpty &&
      keywords.isEmpty &&
      headline.isEmpty &&
      copyrightNotice.isEmpty &&
      credit.isEmpty &&
      source.isEmpty &&
      city.isEmpty &&
      state.isEmpty &&
      country.isEmpty &&
      cameraMake.isEmpty &&
      cameraModel.isEmpty &&
      lens.isEmpty &&
      capturedAt == null &&
      exposureSeconds == null &&
      aperture == null &&
      iso == null &&
      focalLength == null &&
      rating == 0 &&
      exifPacket == null &&
      iptcPacket == null &&
      xmpPacket == null;

  /// Conservative bytes retained by semantic strings and source packets.
  int get retainedByteLength {
    final int characterCount = _textFields.values.fold(
      0,
      (total, value) => total + value.length,
    );
    final int keywordCharacterCount = keywords.fold(
      0,
      (total, keyword) => total + keyword.length,
    );
    return 128 + (characterCount + keywordCharacterCount) * 2 + (exifPacket?.lengthInBytes ?? 0) + (iptcPacket?.lengthInBytes ?? 0) + (xmpPacket?.lengthInBytes ?? 0);
  }

  /// Returns bytes retained by this value but not shared with [other].
  int retainedByteLengthExcludingSharedWith(PhotoMetadata? other) {
    if (identical(this, other)) {
      return 0;
    }
    int characterCount = 0;
    for (final MapEntry<String, String> field in _textFields.entries) {
      if (!identical(field.value, other?._textFields[field.key])) {
        characterCount += field.value.length;
      }
    }
    final int keywordCharacterCount = identical(keywords, other?.keywords) ? 0 : keywords.fold(0, (total, keyword) => total + keyword.length);
    return 128 +
        (characterCount + keywordCharacterCount) * 2 +
        (identical(exifPacket, other?.exifPacket) ? 0 : exifPacket?.lengthInBytes ?? 0) +
        (identical(iptcPacket, other?.iptcPacket) ? 0 : iptcPacket?.lengthInBytes ?? 0) +
        (identical(xmpPacket, other?.xmpPacket) ? 0 : xmpPacket?.lengthInBytes ?? 0);
  }

  /// Replaces selected values while sharing all three immutable source packets.
  ///
  /// Omitted and null arguments retain the current value. Pass an empty string
  /// or list to clear text or keywords. To clear a nullable capture value, use
  /// [withEditableValues]. Write the changes with `XmpMetadataCodec.synchronize`.
  PhotoMetadata copyWith({
    String? title,
    String? author,
    String? description,
    List<String>? keywords,
    String? headline,
    String? copyrightNotice,
    String? credit,
    String? source,
    String? city,
    String? state,
    String? country,
    String? cameraMake,
    String? cameraModel,
    String? lens,
    DateTime? capturedAt,
    double? exposureSeconds,
    double? aperture,
    double? iso,
    double? focalLength,
    int? rating,
  }) => withEditableValues(
    PhotoMetadata(
      title: title ?? this.title,
      author: author ?? this.author,
      description: description ?? this.description,
      keywords: keywords ?? this.keywords,
      headline: headline ?? this.headline,
      copyrightNotice: copyrightNotice ?? this.copyrightNotice,
      credit: credit ?? this.credit,
      source: source ?? this.source,
      city: city ?? this.city,
      state: state ?? this.state,
      country: country ?? this.country,
      cameraMake: cameraMake ?? this.cameraMake,
      cameraModel: cameraModel ?? this.cameraModel,
      lens: lens ?? this.lens,
      capturedAt: capturedAt ?? this.capturedAt,
      exposureSeconds: exposureSeconds ?? this.exposureSeconds,
      aperture: aperture ?? this.aperture,
      iso: iso ?? this.iso,
      focalLength: focalLength ?? this.focalLength,
      rating: rating ?? this.rating,
    ),
    xmpPacket: xmpPacket,
  );

  /// Returns a copy whose current XMP packet is [packet].
  PhotoMetadata withXmpPacket(Uint8List packet) => PhotoMetadata._withXmpPacket(this, packet);

  /// Replaces editable fields while retaining this value's opaque packets.
  ///
  /// [values] supplies only validated semantic fields. [xmpPacket] can retain,
  /// replace, or clear the editable XMP representation; unchanged immutable
  /// bytes are shared so a metadata history entry does not duplicate them.
  PhotoMetadata withEditableValues(
    PhotoMetadata values, {
    required Uint8List? xmpPacket,
  }) => PhotoMetadata._fromValidatedValues(
    values,
    exifPacket: exifPacket,
    iptcPacket: iptcPacket,
    xmpPacket: identical(xmpPacket, this.xmpPacket) ? this.xmpPacket : _copyPacket(xmpPacket, 'xmpPacket'),
  );

  /// Authored string fields indexed by their validation names.
  Map<String, String> get _textFields => {
    'title': title,
    'author': author,
    'description': description,
    'headline': headline,
    'copyrightNotice': copyrightNotice,
    'credit': credit,
    'source': source,
    'city': city,
    'state': state,
    'country': country,
    'cameraMake': cameraMake,
    'cameraModel': cameraModel,
    'lens': lens,
  };

  /// Copies and bounds one untrusted container packet.
  static Uint8List? _copyPacket(Uint8List? packet, String name) {
    if (packet == null) {
      return null;
    }
    if (packet.lengthInBytes > maximumPacketBytes) {
      throw RangeError.range(
        packet.lengthInBytes,
        0,
        maximumPacketBytes,
        name,
      );
    }
    return Uint8List.fromList(packet).asUnmodifiableView();
  }

  /// Rejects invalid positive numeric capture values.
  static void _validatePositiveFinite(double? value, String name) {
    if (value != null && (!value.isFinite || value <= 0)) {
      throw ArgumentError.value(value, name, 'Must be finite and positive');
    }
  }

  /// Encodes nonempty metadata, including preserved binary packets.
  Map<String, Object?>? toJson() => _PhotoMetadataJson.toJson(this);

  @override
  List<Object?> get props => [
    title,
    author,
    description,
    keywords,
    headline,
    copyrightNotice,
    credit,
    source,
    city,
    state,
    country,
    cameraMake,
    cameraModel,
    lens,
    capturedAt,
    exposureSeconds,
    aperture,
    iso,
    focalLength,
    rating,
    exifPacket,
    iptcPacket,
    xmpPacket,
  ];
}
