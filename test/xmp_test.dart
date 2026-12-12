import 'dart:convert';
import 'dart:typed_data';

import 'package:checks/checks.dart';
import 'package:photometadata/photometadata.dart';
import 'package:test/test.dart';
import 'package:xml/xml.dart';

/// Exercises namespace-aware edits across packets from different producers.
void main() {
  test('round trips the full projection with escaping and a UTC capture date', () {
    final PhotoMetadata source = PhotoMetadata(
      title: 'Lumière & <ombre>',
      author: 'A. L.',
      description: 'First line\nSecond line',
      keywords: const [' été ', 'glace', '🌙'],
      headline: 'A "headline"',
      copyrightNotice: '© 2026',
      credit: 'Photo lab',
      source: 'Archive',
      city: 'Paris',
      state: 'Île-de-France',
      country: 'France',
      cameraMake: 'Aurora',
      cameraModel: 'Winter',
      lens: 'Prime 50',
      capturedAt: DateTime.utc(2026, 12, 4, 17, 26, 43, 123),
      exposureSeconds: 1 / 125,
      aperture: 2.8,
      iso: 320,
      focalLength: 50,
      rating: -1,
    );
    final PhotoMetadata written = XmpMetadataCodec.synchronize(source);
    final PhotoMetadata read = XmpMetadataCodec.fromPackets(xmpPacket: written.xmpPacket);
    check(read).equals(written);
    check(utf8.decode(written.xmpPacket!)).contains('Lumière &amp; &lt;ombre');
    check(XmpMetadataCodec.synchronize(read)).equals(written);
  });

  test('keeps alternate languages, secondary creators and private qualifiers', () {
    final PhotoMetadata original = _read(
      '<r:Description x:Rating="3" v:Rating="1" v:Creator="private">'
      '<d:title><r:Alt><r:li xml:lang="fr">Hiver</r:li><r:li xml:lang="x-default" v:id="42">Winter</r:li></r:Alt></d:title>'
      '<d:creator><r:Seq><r:li>Ada</r:li><r:li>Grace</r:li></r:Seq></d:creator>'
      '<v:private v:key="one"><x:Rating>2</x:Rating><d:title>Private title</d:title></v:private>'
      '<v:title><![CDATA[</rdf:RDF>]]></v:title>'
      '<v:Rating>4</v:Rating></r:Description>'
      '<r:Description r:about="urn:other" x:Rating="5"/>',
    );
    check(original.title).equals('Winter');
    check(original.author).equals('Ada');
    check(original.rating).equals(3);

    final PhotoMetadata edited = XmpMetadataCodec.synchronize(original.copyWith(title: 'Snow', author: 'Jane', rating: 0));
    final String xml = utf8.decode(edited.xmpPacket!);
    check(xml).contains('xml:lang="fr">Hiver');
    check(xml).contains('v:id="42">Snow');
    check(xml).contains('<r:li>Jane</r:li><r:li>Grace</r:li>');
    check(xml).contains('v:Rating="1"');
    check(xml).contains('v:Creator="private"');
    check(xml).contains('<v:Rating>4</v:Rating>');
    check(xml).contains('<v:private v:key="one"><x:Rating>2</x:Rating><d:title>Private title</d:title></v:private>');
    check(xml).contains('<![CDATA[</rdf:RDF>]]>');
    check(xml).contains('r:about="urn:other" x:Rating="5"');
    check(xml.contains('>Winter<')).isFalse;
    check(XmpMetadataCodec.fromPackets(xmpPacket: edited.xmpPacket)).equals(edited);
  });

  test('retains a named subject when editing and adding properties', () {
    final PhotoMetadata source = _read(
      '<r:Description r:about="uuid:photo" x:Rating="2"/>'
      '<r:Description r:about="uuid:other" x:Rating="4"/>',
    );
    check(source.rating).equals(2);
    final PhotoMetadata edited = XmpMetadataCodec.synchronize(source.copyWith(rating: 3, title: 'Winter'));
    final String xml = utf8.decode(edited.xmpPacket!);
    check(xml).contains('r:about="uuid:photo" x:Rating="3"');
    check(xml).contains('r:about="uuid:other" x:Rating="4"');
    check(xml).contains('rdf:about="uuid:photo"');
    check(XmpMetadataCodec.fromPackets(xmpPacket: edited.xmpPacket)).equals(edited);
  });

  test('uses the namespace URI even with a conflicting conventional prefix', () {
    final PhotoMetadata original = _read('<r:Description xmlns:xmp="urn:vendor" xmp:Rating="5" v:Model="Unknown" v:Lens="123"/>');
    check(original.rating).equals(0);
    check(original.cameraModel).equals('');
    check(original.lens).equals('');
    final PhotoMetadata edited = XmpMetadataCodec.synchronize(original.copyWith(rating: 3, title: 'A'));
    check(utf8.decode(edited.xmpPacket!)).contains('xmp:Rating="5"');
    check(XmpMetadataCodec.fromPackets(xmpPacket: edited.xmpPacket).rating).equals(3);
  });

  test('edits qualified values and keeps siblings and extra localized entries', () {
    final PhotoMetadata original = _read(
      '<r:Description><d:title><r:Alt><r:li xml:lang="it">Neve</r:li></r:Alt></d:title>'
      '<x:Rating r:parseType="Resource"><r:value>2</r:value><v:Reviewed>true</v:Reviewed></x:Rating>'
      '</r:Description>',
    );
    check(original.rating).equals(2);
    check(original.title).equals('Neve');
    final PhotoMetadata result = XmpMetadataCodec.synchronize(original.copyWith(title: 'Snow', rating: 5));
    final String xml = utf8.decode(result.xmpPacket!);
    check(xml).contains('<r:value>5</r:value><v:Reviewed>true</v:Reviewed>');
    check(xml).contains('xml:lang="it">Neve');
    check(xml).contains('xml:lang="x-default">Snow');
    check(XmpMetadataCodec.fromPackets(xmpPacket: result.xmpPacket).title).equals('Snow');
  });

  test('reads rational EXIF and the primary ISO sequence value before fallback', () {
    final PhotoMetadata source = _read(
      '<r:Description e:ExposureTime="1/125" e:FNumber="28/10" e:FocalLength="1/0">'
      '<e:ISOSpeedRatings><r:Seq><r:li>200</r:li><r:li>400</r:li></r:Seq></e:ISOSpeedRatings>'
      '</r:Description>',
    );
    check(source.exposureSeconds).equals(1 / 125);
    check(source.aperture).equals(2.8);
    check(source.iso).equals(200);
    check(source.focalLength).isNull;
  });

  test('reads legacy duplicate properties and never revives cleared values', () {
    final PhotoMetadata original = _read(
      '<r:Description d:title="First" x:Rating="1"/>'
      '<!-- Focale metadata begin -->'
      '<r:Description x:Rating="3" v:note="preserve"><d:title>Last</d:title></r:Description>'
      '<!-- Focale metadata end -->',
    );
    check(original.title).equals('Last');
    check(original.rating).equals(3);
    final PhotoMetadata edited = XmpMetadataCodec.synchronize(original.copyWith(title: '', rating: -1));
    final String xml = utf8.decode(edited.xmpPacket!);
    check(xml).contains('v:note="preserve"');
    check(xml.contains('First')).isFalse;
    check(xml.contains('Last')).isFalse;
    check(XmpMetadataCodec.fromPackets(xmpPacket: edited.xmpPacket)).equals(edited);
    check(XmpMetadataCodec.synchronize(edited)).equals(edited);
  });

  test('clears XMP keywords without deleting private nodes or restoring IPTC values', () {
    final Uint8List iptc = Uint8List.fromList([0x1c, 2, 25, 0, 3, ...utf8.encode('old')]);
    final PhotoMetadata original = XmpMetadataCodec.fromPackets(
      iptcPacket: iptc,
      xmpPacket: _packet('<r:Description><d:subject><r:Bag><r:li>A</r:li><r:li>B</r:li><v:extra>keep</v:extra></r:Bag></d:subject></r:Description>'),
    );
    check(original.keywords).deepEquals(['A', 'B']);
    final PhotoMetadata edited = XmpMetadataCodec.synchronize(original.copyWith(keywords: const []));
    check(utf8.decode(edited.xmpPacket!)).contains('<v:extra>keep</v:extra>');
    check(XmpMetadataCodec.fromPackets(iptcPacket: iptc, xmpPacket: edited.xmpPacket).keywords).isEmpty;
    check(identical(edited.iptcPacket, original.iptcPacket)).isTrue;
  });

  test('merges extended data with inherited prefixes and removes only the XMP link', () {
    final Uint8List standard = _packet(
      '<r:Description xmlns:n="http://ns.adobe.com/xmp/note/" n:HasExtendedXMP="id" v:HasExtendedXMP="private" x:Rating="4"/>',
    );
    final Uint8List extension = _packet('<r:Description d:title="Extended"><v:custom v:id="a">Preserved</v:custom></r:Description>');
    final Uint8List result = XmpMetadataCodec.mergeExtendedPackets(standardPacket: standard, extendedPacket: extension)!;
    final XmlDocument document = XmlDocument.parse(utf8.decode(result));
    final PhotoMetadata photo = XmpMetadataCodec.fromPackets(xmpPacket: result);
    check(photo.rating).equals(4);
    check(photo.title).equals('Extended');
    check(document.findAllElements('custom', namespaceUri: 'urn:vendor').single.innerText).equals('Preserved');
    check(document.toXmlString()).contains('v:HasExtendedXMP="private"');
    check(document.toXmlString().contains('n:HasExtendedXMP=')).isFalse;
  });

  test('an empty JPEG extension pointer does not mask a named resource', () {
    final Uint8List standard = _packet(
      '<r:Description r:about="" xmlns:n="http://ns.adobe.com/xmp/note/" n:HasExtendedXMP="id"/>',
    );
    final Uint8List extension = _packet('<r:Description r:about="uuid:photo" d:title="Winter" v:private="retained"/>');
    final Uint8List merged = XmpMetadataCodec.mergeExtendedPackets(standardPacket: standard, extendedPacket: extension)!;
    check(merged).deepEquals(extension);
    final PhotoMetadata source = XmpMetadataCodec.fromPackets(xmpPacket: merged);
    check(source.title).equals('Winter');
    final PhotoMetadata edited = XmpMetadataCodec.synchronize(source.copyWith(title: 'Snow'));
    check(utf8.decode(edited.xmpPacket!)).contains('v:private="retained"');
    check(XmpMetadataCodec.fromPackets(xmpPacket: edited.xmpPacket).title).equals('Snow');
  });

  test('keeps spaces inside literals but ignores formatting whitespace', () {
    final PhotoMetadata read = _read(
      '<r:Description x:Rating=" 4 " e:FNumber=" 28/10 "><d:title>\n  <r:Alt>\n    <r:li xml:lang="x-default">  Centered  </r:li>\n  </r:Alt>\n</d:title>'
      '<p:City xmlns:p="http://ns.adobe.com/photoshop/1.0/">\n  </p:City></r:Description>',
    );
    check(read.title).equals('  Centered  ');
    check(read.city).equals('');
    check(read.rating).equals(4);
    check(read.aperture).equals(2.8);
    final PhotoMetadata written = XmpMetadataCodec.synchronize(PhotoMetadata(title: ' padded ', city: 'trailing '));
    check(XmpMetadataCodec.fromPackets(xmpPacket: written.xmpPacket)).equals(written);
  });

  test('reads real ratings and writes capture values as XMP rationals', () {
    check(_read('<r:Description x:Rating="4.0"/>').rating).equals(4);
    check(_read('<r:Description x:Rating="NaN"/>').rating).equals(0);
    final PhotoMetadata edited = XmpMetadataCodec.synchronize(PhotoMetadata(exposureSeconds: 1 / 250, aperture: 2.8, focalLength: 50, iso: 100), dpi: 72);
    final String xml = utf8.decode(edited.xmpPacket!);
    check(xml)
      ..contains('ExposureTime="1/250"')
      ..contains('FNumber="14/5"')
      ..contains('FocalLength="50/1"')
      ..contains('XResolution="72/1"')
      ..contains('<rdf:li>100</rdf:li>');
    final PhotoMetadata read = XmpMetadataCodec.fromPackets(xmpPacket: edited.xmpPacket);
    check(read.exposureSeconds).equals(1 / 250);
    check(read.aperture).equals(2.8);
    check(read.focalLength).equals(50);
    final PhotoMetadata adobe = _read('<r:Description e:FNumber="28/10" e:ExposureTime="0.3"/>');
    final String unchanged = utf8.decode(XmpMetadataCodec.synchronize(adobe).xmpPacket!);
    check(unchanged).contains('e:FNumber="28/10"');
    check(unchanged).contains('e:ExposureTime="0.3"');
  });

  test('keeps a small finite exposure when its reciprocal overflows', () {
    final PhotoMetadata source = PhotoMetadata(exposureSeconds: 1e-310);
    final PhotoMetadata written = XmpMetadataCodec.synchronize(source);
    check(XmpMetadataCodec.fromPackets(xmpPacket: written.xmpPacket).exposureSeconds).equals(source.exposureSeconds);
  });

  test('keeps the standard packet when the merged result would be too large', () {
    final Uint8List standard = _packet('<r:Description d:title="Standard"/>');
    final Uint8List header = _packet('<r:Description v:large=""/>');
    final Uint8List extension = _packet('<r:Description v:large="${'x' * (PhotoMetadata.maximumPacketBytes - header.length)}"/>');
    check(extension.length).equals(PhotoMetadata.maximumPacketBytes);
    final Uint8List result = XmpMetadataCodec.mergeExtendedPackets(standardPacket: standard, extendedPacket: extension)!;
    check(result).deepEquals(standard);
  });

  test('retains the usable packet when one part cannot be parsed', () {
    final Uint8List good = _packet('<r:Description x:Rating="4"/>');
    final Uint8List malformed = utf8.encode('<broken');
    check(XmpMetadataCodec.mergeExtendedPackets(standardPacket: good, extendedPacket: malformed)).isNotNull().deepEquals(good);
    check(XmpMetadataCodec.mergeExtendedPackets(standardPacket: malformed, extendedPacket: good)).isNotNull().deepEquals(good);
    check(XmpMetadataCodec.fromPackets(xmpPacket: malformed).xmpPacket).isNotNull().deepEquals(malformed);
    check(XmpMetadataCodec.fromPackets(xmpPacket: Uint8List.fromList([255])).rating).equals(0);
  });

  test('fails explicitly when adding a property would evict opaque data', () {
    final String content = 'x' * (PhotoMetadata.maximumPacketBytes - 1024);
    final Uint8List packet = _packet('<r:Description v:large="$content"/>');
    final PhotoMetadata source = XmpMetadataCodec.fromPackets(xmpPacket: packet);
    check(() => XmpMetadataCodec.synchronize(source.copyWith(title: 'y' * 2048))).throws<RangeError>();
    check(source.xmpPacket).isNotNull().deepEquals(packet);
  });
}

/// Returns a graph using noncanonical prefixes for the known namespaces.
Uint8List _packet(String children) => utf8.encode(
  '<r:RDF xmlns:r="http://www.w3.org/1999/02/22-rdf-syntax-ns#" '
  'xmlns:d="http://purl.org/dc/elements/1.1/" xmlns:x="http://ns.adobe.com/xap/1.0/" '
  'xmlns:e="http://ns.adobe.com/exif/1.0/" xmlns:v="urn:vendor">$children</r:RDF>',
);

/// Reads a synthetic graph.
PhotoMetadata _read(String children) => XmpMetadataCodec.fromPackets(xmpPacket: _packet(children));
