# Photographic metadata

[PhotoMetadata](../README.md) · [Example](../example/photometadata_example.dart)

## Files and byte buffers

`PhotoMetadata.readFile(path)` and `PhotoMetadata.fromBytes(bytes)` detect
the format from the data. The file methods require Dart IO. The byte methods
also work with JavaScript and WebAssembly.

| Format | Read | Write |
| --- | --- | --- |
| JPEG | APP1 EXIF, standard and Extended XMP, Photoshop APP13 IPTC | APP1 XMP, split into extensions when needed |
| PNG | eXIf and compressed or plain XMP iTXt | Uncompressed XMP iTXt with CRC |
| WebP | EXIF and XMP RIFF chunks | XMP with VP8X flags, including simple VP8 and VP8L inputs |
| Classic TIFF | First image directory, EXIF subdirectory, IPTC and XMP | Tag 700 in the first directory, preserving strip, tile and page offsets |
| XMP sidecar | UTF-8 RDF/XML | UTF-8 RDF/XML |

Use `PhotoMetadata.updateFile(path, (photo) => photo.copyWith(rating: 5))`
for a partial edit. `metadata.writeFile(path)` and `metadata.writeBytes(bytes)`
replace **all** editable values. Existing private XMP properties come from
the target. If the target has no packet, the supplied XMP is retained.
Original EXIF and IPTC bytes stay in the image. TIFF capture tags are read
in place and the image itself is never copied into `exifPacket`.

Both file writers accept `outputPath` for a copy in the original format.
An existing destination will be replaced. A missing `.xmp` passed directly
to `writeFile` creates a new sidecar. A temporary file beside the destination
is flushed before replacement. Symbolic links are refused as destinations.
Allow memory for the encoded input and output and disk space for staging.
Replacement can change file identity, permissions and filesystem attributes.
Coordinate concurrent writers externally.

The reader checks metadata framing without validating the compressed pixel
stream. It rejects unsupported formats, including BigTIFF. A damaged or
incomplete Extended XMP sequence fails the edit. The classic TIFF writer may
leave unreferenced data from an old directory. Use a separate redaction
workflow when removing sensitive information.

## Individual packets

Pass each raw payload as a `Uint8List` to `XmpMetadataCodec.fromPackets`.
A file reader handles JPEG segments, PNG chunks, TIFF tags and other framing.
An XMP sidecar can be read directly as bytes.

| Argument | Payload |
| --- | --- |
| `exifPacket` | TIFF header in either byte order, optionally preceded by the six-byte JPEG `Exif\0\0` identifier, or a HEIF Exif item with its four-byte TIFF offset |
| `iptcPacket` | IPTC-IIM records with short or extended lengths, outside any Photoshop resource wrapper |
| `xmpPacket` | UTF-8 RDF/XML, optionally wrapped in `x:xmpmeta` and packet processing instructions |

`ExifMetadataCodec.decode` and `IptcMetadataCodec.decode` also work independently.
The IPTC reader tries UTF-8 first, then Latin-1. It keeps keyword order and the
first nonempty value of each other supported dataset.

## Field mapping

The XMP reader resolves properties by namespace URI. The prefixes in this table
are conventional. XMP takes precedence over the fallback column.

XMP text is read exactly, including leading and trailing spaces, so a value
survives a round trip unchanged. A value made only of whitespace, such as the
indentation of a pretty-printed packet, reads as empty. Keywords are trimmed,
and EXIF and IPTC strings lose the padding their formats add.

Capture dates must be valid calendar dates. The `0000:00:00 00:00:00`
placeholder that cameras write for an unknown date, and fields out of range
such as a thirteenth month, read as no date rather than a shifted one.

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
| Rating | `xmp:Rating`, rounded to the nearest whole star | 0 for unrated, −1 for rejected, 1–5 stars |

## Editing and saving

1. Read the packets once. The result keeps immutable copies of the input bytes.
2. Use `copyWith` for selected fields. An empty string or list clears the field.
   Use `withEditableValues` to replace the entire projection, including nullable
   capture values, and pass the current XMP packet to keep private properties.
3. Call `XmpMetadataCodec.synchronize` and save the returned `xmpPacket`.
   Use `creatorTool` to identify the writing application. Pass both `width` and
   `height` only after orienting the pixels for display. This sets XMP
   orientation to 1. The optional `dpi` applies to both axes.

Exposure time, aperture, focal length and resolution are written as XMP
rationals, such as `1/250` or `14/5`. An existing value that already spells
the same number, such as `28/10`, is left as it is.

The writer updates attributes or child elements on the photographed resource.
It changes the default language in localized text, the first creator in a
sequence and the items in the keyword bag. It keeps other translations,
additional creators, private namespaces and nested vendor data. For legacy
packets with duplicate properties, the last definition supplies the value and
an edit updates all corresponding definitions. XML spacing, entity spelling
and attribute quoting may change.

Older Adobe applications name the photographed resource with
`rdf:about="uuid:…"`. The reader accepts these descriptions, and properties
added by an edit reuse the same name, so the packet keeps a single subject.

EXIF maker notes and IPTC records are never rewritten by XMP synchronization.
`ExifMetadataCodec.normalizeRenderedPixels` is a separate export operation.
It updates existing dimension and orientation tags where they fit, detaches
the obsolete thumbnail directory and returns a copy.

For JPEG Extended XMP, validate the extension identifier, offsets and chunk
coverage in the container reader before calling `mergeExtendedPackets`.
The merger carries inherited namespaces into the result and removes the
standard extension link. If either packet is unreadable, it uses the other.
When the standard packet only points to the extension, the extension is
returned unchanged. If both packets hold properties and their combined size
exceeds the limit, only the standard packet is kept.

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
