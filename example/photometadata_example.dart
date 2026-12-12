import 'dart:convert';
import 'dart:typed_data';

import 'package:photometadata/photometadata.dart';

/// Edits a caption while keeping a lab's private scan identifier.
///
/// Pass an input and output path to save a copy of a real photo.
Future<void> main(List<String> arguments) async {
  if (arguments.length == 2) {
    final PhotoMetadata saved = await PhotoMetadata.updateFile(
      arguments.first,
      (photo) => photo.copyWith(title: 'Winter light', rating: 4),
      outputPath: arguments.last,
    );
    print(saved.title);
    return;
  }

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
