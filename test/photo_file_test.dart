@TestOn('vm')
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:checks/checks.dart';
import 'package:photometadata/photometadata.dart';
import 'package:test/test.dart';

import 'fixtures.dart';

/// Exercises actual file replacement, failures and sidecar creation.
void main() {
  late Directory directory;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('photometadata-test-');
  });
  tearDown(() async {
    await directory.delete(recursive: true);
  });

  test('reads by signature, edits a copy and updates in place', () async {
    final File input = File.fromUri(directory.uri.resolve('source.bin'));
    final File output = File.fromUri(directory.uri.resolve('copy.jpg'));
    final Uint8List bytes = sample('tiny.jpg');
    await input.writeAsBytes(bytes);
    await PhotoMetadata.updateFile(input.path, (original) => original.copyWith(title: 'First'), outputPath: output.path);
    check(await input.readAsBytes()).deepEquals(bytes);
    final PhotoMetadata saved = await PhotoMetadata.updateFile(output.path, (value) => value.copyWith(rating: 3));
    check(saved.title).equals('First');
    check((await PhotoMetadata.readFile(output.path)).rating).equals(3);
    check(await directory.list().length).equals(2);
  });

  test('creates an XMP sidecar and updates it with writeFile', () async {
    final String path = File.fromUri(directory.uri.resolve('photo.XMP')).path;
    await PhotoMetadata(title: 'Nord', author: 'Ada').writeFile(path);
    final PhotoMetadata before = await PhotoMetadata.readFile(path);
    await before.copyWith(title: 'Sud').writeFile(path);
    final PhotoMetadata after = await PhotoMetadata.readFile(path);
    check(after.title).equals('Sud');
    check(after.author).equals('Ada');
  });

  test('failed edits leave both files and the directory intact', () async {
    final File source = File.fromUri(directory.uri.resolve('source.jpg'));
    final File broken = File.fromUri(directory.uri.resolve('broken.xmp'));
    await source.writeAsBytes(sample('tiny.jpg'));
    await broken.writeAsString('<broken');
    await check(PhotoMetadata.empty.writeFile(broken.path)).throws<FormatException>();
    await check(PhotoMetadata.updateFile(source.path, (value) => throw StateError('cancelled'), outputPath: broken.path)).throws<StateError>();
    check(await broken.readAsString()).equals('<broken');
    check(await source.readAsBytes()).deepEquals(sample('tiny.jpg'));
    check(await directory.list().length).equals(2);
  });
}
