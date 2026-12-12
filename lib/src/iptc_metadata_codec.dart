import 'dart:convert';
import 'dart:typed_data';

import 'package:photometadata/src/photometadata.dart';

/// Semantic values recovered from a bounded IPTC-IIM packet.
typedef IptcMetadataValues = ({
  String author,
  String city,
  String copyrightNotice,
  String country,
  String credit,
  String description,
  String headline,
  List<String> keywords,
  String source,
  String state,
  String title,
});

/// Reads common editable IPTC-IIM datasets without interpreting image pixels.
abstract final class IptcMetadataCodec {
  /// Supported application datasets, excluding arbitrary binary data.
  static const Set<int> _datasets = {5, 25, 80, 90, 95, 101, 105, 110, 115, 116, 120};

  /// Reads application-record fields and ignores malformed trailing datasets.
  static IptcMetadataValues decode(Uint8List? packet) {
    final Map<int, List<String>> values = {};
    if (packet != null && packet.lengthInBytes <= PhotoMetadata.maximumPacketBytes) {
      int offset = 0;
      while (offset <= packet.lengthInBytes - 5) {
        if (packet[offset] != 0x1c) {
          offset++;
          continue;
        }
        final int record = packet[offset + 1];
        final int dataset = packet[offset + 2];
        int length = packet[offset + 3] << 8 | packet[offset + 4];
        offset += 5;
        // The high bit selects an extended length encoded in the next bytes.
        if (length & 0x8000 != 0) {
          final int count = length & 0x7fff;
          if (count < 1 || count > 4 || count > packet.lengthInBytes - offset) {
            break;
          }
          length = 0;
          for (int index = 0; index < count; index++) {
            length = length * 256 + packet[offset++];
          }
        }
        if (length > packet.lengthInBytes - offset) {
          break;
        }
        if (record == 2 && _datasets.contains(dataset) && (values[dataset]?.length ?? 0) < (dataset == 25 ? PhotoMetadata.maximumKeywordCount : 1)) {
          final Uint8List bytes = Uint8List.sublistView(packet, offset, offset + length);
          final String value = _text(bytes).replaceAll('\u0000', '').trim();
          if (value.isNotEmpty && value.length <= PhotoMetadata.maximumTextLength) {
            values.putIfAbsent(dataset, () => []).add(value);
          }
        }
        offset += length;
      }
    }

    /// Returns the first value of [dataset], or an empty string.
    String first(int dataset) => values[dataset]?.firstOrNull ?? '';
    return (
      title: first(5),
      keywords: List.unmodifiable(values[25] ?? const []),
      city: first(90),
      state: first(95),
      country: first(101),
      headline: first(105),
      credit: first(110),
      source: first(115),
      copyrightNotice: first(116),
      description: first(120),
      author: first(80),
    );
  }

  /// Uses Latin-1 for legacy text that is not valid UTF-8.
  static String _text(Uint8List bytes) {
    try {
      return utf8.decode(bytes);
    } on FormatException {
      return latin1.decode(bytes);
    }
  }
}
