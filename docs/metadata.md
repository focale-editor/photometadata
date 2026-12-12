# Photographic metadata

[PhotoMetadata](../README.md) · [Example](../example/photometadata_example.dart)

## Inputs

Pass each raw payload as a `Uint8List` to `XmpMetadataCodec.fromPackets`.
A file reader handles JPEG segments, PNG chunks, TIFF tags and other framing.
An XMP sidecar can be read directly as bytes.

| Argument | Payload |
| --- | --- |
| `exifPacket` | TIFF header in either byte order, optionally preceded by the six-byte JPEG `Exif\0\0` identifier |
| `iptcPacket` | IPTC-IIM records with short or extended lengths, outside any Photoshop resource wrapper |
| `xmpPacket` | UTF-8 RDF/XML, optionally wrapped in `x:xmpmeta` and packet processing instructions |

`ExifMetadataCodec.decode` and `IptcMetadataCodec.decode` also work independently.
The IPTC reader tries UTF-8 first, then Latin-1. It keeps keyword order and the
first nonempty value of each other supported dataset.

## Field mapping

The XMP reader resolves properties by namespace URI. The prefixes in this table
are conventional. XMP takes precedence over the fallback column.

| Value | XMP property | Fallback |
| --- | --- | --- |
| Title | `dc:title` | IPTC 2:5 |
| Primary author | `dc:creator` | `pdf:Creator`, IPTC 2:80 |
| Caption | `dc:description` | IPTC 2:120 |
| Keywords | `dc:subject` | IPTC 2:25 |
| Copyright | `dc:rights` | IPTC 2:116 |
| Headline, credit, source | `photoshop:Headline`, `Credit`, `Source` | IPTC 2:105, 2:110, 2:115 |
| City, state, country | `photoshop:City`, `State`, `Country` | IPTC 2:90, 2:95, 2:101 |
| Camera make and model | `tiff:Make`, `tiff:Model` | IFD0 Make and Model |
| Lens | `aux:Lens` | `exifEX:LensModel`, EXIF LensModel |
| Capture date | `exif:DateTimeOriginal` | `xmp:CreateDate`, EXIF DateTimeOriginal |
| Exposure in seconds, aperture | `exif:ExposureTime`, `exif:FNumber` | EXIF ExposureTime and FNumber |
| ISO, focal length in millimeters | `exif:ISOSpeedRatings`, `exif:FocalLength` | EXIF ISOSpeedRatings and FocalLength |
| Rating | `xmp:Rating` | 0 for unrated, −1 for rejected, 1–5 stars |

## Editing and saving

1. Read the packets once. The result keeps immutable copies of the input bytes.
2. Use `copyWith` for selected fields. An empty string or list clears the field.
   Use `withEditableValues` to replace the entire projection, including nullable
   capture values, and pass the current XMP packet to keep private properties.
3. Call `XmpMetadataCodec.synchronize` and save the returned `xmpPacket`.
   Use `creatorTool` to identify the writing application. Pass both `width` and
   `height` only after orienting the pixels for display. This sets XMP
   orientation to 1. The optional `dpi` applies to both axes.

The writer updates attributes or child elements on the photographed resource.
It changes the default language in localized text, the first creator in a
sequence and the items in the keyword bag. It keeps other translations,
additional creators, private namespaces and nested vendor data. For legacy
packets with duplicate properties, the last definition supplies the value and
an edit updates all corresponding definitions. XML spacing, entity spelling
and attribute quoting may change.

EXIF maker notes and IPTC records are never rewritten by XMP synchronization.
`ExifMetadataCodec.normalizeRenderedPixels` is a separate export operation.
It updates existing dimension and orientation tags where they fit, detaches
the obsolete thumbnail directory and returns a copy.

For JPEG Extended XMP, validate the extension identifier, offsets and chunk
coverage in the container reader before calling `mergeExtendedPackets`.
The merger carries inherited namespaces into the result and removes the
standard extension link. If either packet is unreadable, it uses the other.
If the combined packet is too large, it keeps the extension alone.

## Limits and failure handling

Each packet can contain up to 4 MiB. A field can contain up to 1,048,576 UTF-16
code units and a photo can have up to 4,096 keywords. The XMP reader accepts
up to 128 levels of nesting and excludes document type declarations.

A malformed optional input can still be retained as bytes. By default, editing
an unreadable XMP packet raises `FormatException`. Set `replaceMalformed` only
when discarding that source is acceptable. An oversized result raises
`RangeError` without changing the original. These operations preserve data
and should never be used to anonymize a photograph.

`toJson` and `PhotoMetadata.fromJson` store the semantic values and base64
packets together. Empty metadata is represented by `null`.
