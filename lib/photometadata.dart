/// Reads photographic metadata and updates XMP in files, buffers and packets.
library;

export 'package:photometadata/src/exif_metadata_codec.dart' show ExifImageInfo, ExifMetadataCodec, ExifMetadataValues;
export 'package:photometadata/src/iptc_metadata_codec.dart';
export 'package:photometadata/src/photometadata.dart';
export 'package:photometadata/src/xmp_metadata_codec.dart' show JpegMetadataReader, XmpMetadataCodec;
