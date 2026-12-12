import 'dart:typed_data';

/// Directs browser readers to the byte API.
Future<Uint8List?> readPhoto(String path, {bool createSidecar = false}) async => throw UnsupportedError('Use PhotoMetadata.fromBytes on this platform.');

/// Directs browser writers to the byte API.
Future<void> savePhoto(String path, Uint8List bytes) async => throw UnsupportedError('Use PhotoMetadata.writeBytes on this platform.');
