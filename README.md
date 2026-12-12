<p align="center">
  <img src="screenshots/overview.png" alt="PhotoMetadata package illustration" width="180">
</p>

# PhotoMetadata

PhotoMetadata reads EXIF, IPTC-IIM and XMP in pure Dart. An editor can change a
title, credit or rating in XMP while keeping camera settings, translated text
and fields written by other applications.

Open JPEG, PNG, WebP, classic TIFF and UTF-8 XMP sidecar files directly. The
writer changes XMP without decoding or recompressing pixels. The same API
works with encoded bytes in a browser. Codecs can also pass individual packets.

## Supported features

- Read camera and lens details, capture time, exposure, aperture, ISO and focal length from EXIF.
- Read IPTC captions, bylines, keywords, location, credit and copyright.
- Combine the three sources into an immutable value, giving XMP priority.
- Edit XMP by namespace URI, keeping unknown properties and additional creators.
- Merge standard and reassembled Extended XMP, or save the complete metadata as JSON.

## Installation

```sh
dart pub add photometadata
```

For Flutter projects, use `flutter pub add photometadata`.

## Edit a file

`updateFile` reads the file once. Use `copyWith` for the fields you want to
change. Pass `outputPath` to keep the original or omit it to update in place.

```dart
import 'package:photometadata/photometadata.dart';

Future<void> main() async {
  final PhotoMetadata saved = await PhotoMetadata.updateFile(
    'winter.jpg',
    (photo) => photo.copyWith(title: 'Winter light', rating: 4),
    outputPath: 'selected.jpg',
  );
  print(saved.cameraModel);
}
```

For separate steps, use `await PhotoMetadata.readFile(path)` and
`await edited.writeFile(path)`. Writing to a new `.xmp` path creates a
sidecar. In a browser use `PhotoMetadata.fromBytes(bytes)` and
`edited.writeBytes(bytes)`. The encoded file must fit in memory.

## Edit a packet

This example adds a title, an author and a rating to a scan. The result still
contains the lab's original `lab:scan="A17"` property.

```dart
import 'dart:convert';
import 'dart:typed_data';

import 'package:photometadata/photometadata.dart';

/// Edits a caption while keeping a lab's private scan identifier.
void main() {
  final Uint8List packet = utf8.encode(
    '<rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">'
    '<rdf:Description xmlns:lab="urn:lab" lab:scan="A17"/>'
    '</rdf:RDF>',
  );
  final PhotoMetadata original = XmpMetadataCodec.fromPackets(xmpPacket: packet);
  final PhotoMetadata edited = XmpMetadataCodec.synchronize(
    original.copyWith(title: 'Winter light', author: 'Ada', rating: 4),
  );
  print(utf8.decode(edited.xmpPacket!));
}
```

For a photo with multiple packets, pass `exifPacket`, `iptcPacket` and
`xmpPacket` to `XmpMetadataCodec.fromPackets`. Use the returned `xmpPacket`
from `synchronize` when saving. The original EXIF and IPTC bytes stay intact.
XML formatting can change. Keeping private fields may also retain personal
information such as location data.

## More documentation

- [Packet formats, field mapping and limits](docs/metadata.md)
- [API reference](https://pub.dev/documentation/photometadata/latest/)

## Example and development

Run the [example](example/photometadata_example.dart) from a local checkout.

```sh
dart pub get
dart run example/photometadata_example.dart
```

See the [contributing guidelines](CONTRIBUTING.md) for development setup and checks.

---

Built for **[Focale](https://focale-editor.app)**, an advanced local image editor. Discover what these packages make possible in a real creative workflow.
