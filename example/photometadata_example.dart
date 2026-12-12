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
