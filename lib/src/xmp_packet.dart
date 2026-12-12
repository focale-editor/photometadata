part of 'xmp_metadata_codec.dart';

/// Edits only direct properties of the photographed resource.
final class _XmpPacket {
  /// Names used for new properties. Existing prefixes are resolved by URI.
  static const Map<String, String> _namespaces = {
    'rdf': 'http://www.w3.org/1999/02/22-rdf-syntax-ns#',
    'dc': 'http://purl.org/dc/elements/1.1/',
    'xmp': 'http://ns.adobe.com/xap/1.0/',
    'photoshop': 'http://ns.adobe.com/photoshop/1.0/',
    'tiff': 'http://ns.adobe.com/tiff/1.0/',
    'exif': 'http://ns.adobe.com/exif/1.0/',
    'aux': 'http://ns.adobe.com/exif/1.0/aux/',
    'exifEX': 'http://cipa.jp/exif/1.0/',
    'pdf': 'http://ns.adobe.com/pdf/1.3/',
    'xmpNote': 'http://ns.adobe.com/xmp/note/',
  };

  /// RDF containers used when creating list and localized properties.
  static const Map<String, String> _containers = {
    'dc:title': 'rdf:Alt',
    'dc:description': 'rdf:Alt',
    'dc:rights': 'rdf:Alt',
    'dc:creator': 'rdf:Seq',
    'dc:subject': 'rdf:Bag',
    'exif:ISOSpeedRatings': 'rdf:Seq',
  };

  /// Complete packet, including processing instructions and vendor elements.
  final XmlDocument document;

  /// Top-level RDF graph.
  final XmlElement rdf;

  /// Resource named by the existing descriptions, reused by added properties.
  ///
  /// XMP requires every top-level description to describe the same resource.
  /// Older Adobe applications name it with a UUID rather than an empty string.
  final String _about;

  /// Direct property nodes in source order, including legacy duplicate values.
  final Map<XmlName, List<XmlNode>> _properties = {};

  /// Separate description with local namespace declarations for new properties.
  late final XmlElement _added = _addDescription();

  /// Indexes attributes and elements without interpreting nested vendor data.
  _XmpPacket(this.document, this.rdf) : _about = _subject(rdf) {
    for (final XmlElement description in rdf.childElements) {
      if (description.name != _name('rdf:Description')) {
        continue;
      }
      // A legacy editor can append an unnamed override to a named subject.
      // An explicitly different resource remains opaque.
      final String subject = _descriptionSubject(description);
      if (subject.isNotEmpty && subject != _about) {
        continue;
      }
      for (final XmlAttribute attribute in description.attributes) {
        _properties.putIfAbsent(attribute.name, () => []).add(attribute);
      }
      for (final XmlElement element in description.childElements) {
        _properties.putIfAbsent(element.name, () => []).add(element);
      }
    }
  }

  /// Starts an empty XMP packet for a new image.
  factory _XmpPacket.create() {
    final XmlDocument document = XmlDocument.parse(
      '<?xpacket begin="\uFEFF" id="W5M0MpCehiHzreSzNTczkc9d"?>\n'
      '<x:xmpmeta xmlns:x="adobe:ns:meta/">\n'
      '<rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">\n'
      '</rdf:RDF>\n</x:xmpmeta>\n<?xpacket end="w"?>',
    );
    return _XmpPacket(document, document.rootElement.childElements.single);
  }

  /// Resolves one of the known qualified names using standard namespace URIs.
  static XmlName _name(String key) => XmlName.parse(key, namespaceUris: _namespaces);

  /// Reads the resource of the first description, written `rdf:about` or `about` by older tools.
  static String _subject(XmlElement rdf) {
    for (final XmlElement description in rdf.childElements) {
      if (description.name != _name('rdf:Description')) {
        continue;
      }
      // A JPEG extension pointer can leave an empty description ahead of the actual subject.
      final String subject = _descriptionSubject(description);
      if (subject.isNotEmpty || description.childElements.isNotEmpty || description.attributes.any(_isProperty)) {
        return subject;
      }
    }
    return '';
  }

  /// Distinguishes property attributes from namespace and subject declarations.
  static bool _isProperty(XmlAttribute attribute) =>
      attribute.name.prefix != 'xmlns' && attribute.name.qualified != 'xmlns' && attribute.name.qualified != 'about' && attribute.name != _name('rdf:about');

  /// Returns the declared subject or the empty identifier of an unnamed resource.
  static String _descriptionSubject(XmlElement description) => description.getAttribute('about', namespaceUri: _namespaces['rdf']) ?? description.getAttribute('about') ?? '';

  /// Parses one optional UTF-8 packet with bounded nesting.
  static _XmpPacket? parse(Uint8List? bytes) {
    if (bytes == null || bytes.isEmpty) {
      return null;
    }
    try {
      final String source = utf8.decode(bytes).trim();
      final Iterable<XmlEvent> events = parseEvents(source, validateDocument: true, validateNesting: true, withNamespace: true);
      final List<XmlEvent> bounded = [];
      int depth = 0;
      for (final XmlEvent event in events) {
        if (event is XmlStartElementEvent && !event.isSelfClosing) {
          depth++;
        } else if (event is XmlEndElementEvent) {
          depth--;
        }
        if (depth > 128 || event is XmlDoctypeEvent) {
          return null;
        }
        bounded.add(event);
      }
      final XmlDocument document = XmlDocument(const XmlNodeDecoder().convert(bounded));
      final XmlElement root = document.rootElement;
      final XmlElement? rdf = root.name == _name('rdf:RDF') ? root : root.getElement('RDF', namespaceUri: _namespaces['rdf']);
      return rdf == null ? null : _XmpPacket(document, rdf);
    } on XmlException {
      return null;
    } on FormatException {
      return null;
    }
  }

  /// Whether this graph merely points at a complete packet in JPEG extension chunks.
  ///
  /// Returning the original extension avoids adding a wrapper that can exceed
  /// the packet limit and leave the caller with only an empty pointer.
  bool get isExtensionPointer {
    final XmlElement root = document.rootElement;
    if (root != rdf && (root.childElements.length != 1 || root.attributes.any(_isProperty))) {
      return false;
    }
    final XmlElement? description = rdf.childElements.singleOrNull;
    if (description == null || description.name != _name('rdf:Description') || _about.isNotEmpty || description.childElements.isNotEmpty) {
      return false;
    }
    final XmlAttribute? property = description.attributes.where(_isProperty).singleOrNull;
    return property?.name == _name('xmpNote:HasExtendedXMP') && !rdf.attributes.any(_isProperty);
  }

  /// Appends a second graph without losing namespaces declared on its ancestors.
  bool append(_XmpPacket extended) {
    int declarationLength = 0;
    for (final XmlNode marker in _properties[_name('xmpNote:HasExtendedXMP')] ?? const <XmlNode>[]) {
      if (marker is XmlAttribute) {
        marker.parent?.attributes.remove(marker);
      } else {
        marker.parent?.children.remove(marker);
      }
    }
    for (final XmlElement child in extended.rdf.childElements) {
      final XmlElement copy = child.copy();
      for (final XmlNamespace namespace in child.namespaces) {
        final String prefix = namespace.prefix;
        final XmlName declaration = XmlName.namespace(name: prefix.isEmpty ? null : prefix);
        if (prefix != 'xml' && !copy.attributes.any((attribute) => attribute.name.qualified == declaration.qualified)) {
          declarationLength += declaration.qualified.length + namespace.uri.length;
          if (declarationLength > PhotoMetadata.maximumPacketBytes) {
            return false;
          }
          copy.attributes.add(XmlAttribute(declaration, namespace.uri));
        }
      }
      rdf.children.add(copy);
    }
    return true;
  }

  /// Adds missing properties independently of the source's prefix choices.
  XmlElement _addDescription() {
    final XmlElement description = XmlElement(_name('rdf:Description'), [
      for (final MapEntry<String, String> entry in _namespaces.entries)
        if (!const {'pdf', 'exifEX', 'xmpNote'}.contains(entry.key)) XmlAttribute(XmlName.namespace(name: entry.key), entry.value),
      XmlAttribute(_name('rdf:about'), _about),
    ]);
    rdf.children.add(description);
    return description;
  }

  /// Reads the last definition, matching packets written by older editors.
  ///
  /// An RDF literal keeps its surrounding spaces. A value made only of
  /// whitespace is the indentation of a pretty-printed packet and reads as empty.
  String? text(String key) {
    final XmlNode? node = _properties[_name(key)]?.lastOrNull;
    if (node == null) {
      return null;
    }
    if (node is XmlAttribute) {
      return _literal(node.value);
    }
    final XmlElement? container = _container(node);
    if (container == null) {
      return _value(node);
    }
    final Iterable<XmlElement> items = _items(container);
    final XmlElement? selected = _defaultLanguage(items) ?? items.firstOrNull;
    return selected == null ? '' : _value(selected);
  }

  /// Reads a bag of subjects without including labels from nested structures.
  List<String>? get keywords {
    final XmlNode? node = _properties[_name('dc:subject')]?.lastOrNull;
    if (node == null) {
      return null;
    }
    final XmlElement? container = _container(node);
    final Iterable<String> values = container == null ? [text('dc:subject') ?? ''] : _items(container).map(_value);
    return values.where((value) => value.isNotEmpty && value.length <= PhotoMetadata.maximumTextLength).take(PhotoMetadata.maximumKeywordCount).toList();
  }

  /// Finds a direct RDF list, ignoring similarly named vendor containers.
  static XmlElement? _container(XmlNode node) =>
      node.childElements.where((element) => element.namespaceUri == _namespaces['rdf'] && const {'Alt', 'Bag', 'Seq'}.contains(element.localName)).firstOrNull;

  /// Selects direct list items only.
  static Iterable<XmlElement> _items(XmlElement container) => container.childElements.where((element) => element.name == _name('rdf:li'));

  /// Selects the editable language while preserving all translations.
  static XmlElement? _defaultLanguage(Iterable<XmlElement> items) => items.where((item) => item.getAttribute('xml:lang') == 'x-default').firstOrNull;

  /// Locates a qualified value without changing its sibling qualifiers.
  static XmlNode _target(XmlNode node) => node.getElement('value', namespaceUri: _namespaces['rdf']) ?? node;

  /// Reads direct text, excluding qualifiers and comments.
  static String _value(XmlNode node) => _literal(_target(node).children.where(_isText).map((child) => child.value).join());

  /// Keeps a literal exactly, except formatting whitespace with no other content.
  static String _literal(String value) => value.trim().isEmpty ? '' : value;

  /// Whether this node carries character data.
  static bool _isText(XmlNode node) => node is XmlText || node is XmlCDATA;

  /// Replaces only character data, leaving qualifiers and attributes in place.
  static void _replace(XmlNode node, String value) {
    final XmlNode target = _target(node);
    target.children.removeWhere(_isText);
    if (value.isNotEmpty) {
      target.children.insert(0, XmlText(value));
    }
  }

  /// Creates a new list property in the description owned by this write.
  XmlElement _addContainer(String key) {
    final XmlElement container = XmlElement(_name(_containers[key]!));
    final XmlElement property = XmlElement(_name(key), [], [container]);
    _added.children.add(property);
    return container;
  }

  /// Creates a list entry using the parent container's in-scope RDF prefix.
  static XmlElement _item(XmlElement container, String value, {bool localized = false}) => XmlElement(
    XmlName.parts('li', prefix: container.namespacePrefix, namespaceUri: container.namespaceUri),
    [if (localized) XmlAttribute(const XmlName.parts('lang', prefix: 'xml'), 'x-default')],
    [XmlText(value)],
  );

  /// Updates a scalar, a primary creator, or a default language alternative.
  void set(String key, String value, {bool writeEmpty = false}) {
    final List<XmlNode>? nodes = _properties[_name(key)];
    _validateText(value, copies: nodes?.length ?? 1);
    if (nodes == null) {
      if (value.isEmpty && !writeEmpty) {
        return;
      }
      if (_containers.containsKey(key)) {
        final XmlElement container = _addContainer(key);
        container.children.add(_item(container, value, localized: container.localName == 'Alt'));
      } else {
        _added.attributes.add(XmlAttribute(_name(key), value));
      }
      return;
    }
    if (nodes.length == 1 && text(key) == value) {
      return;
    }
    for (final XmlNode node in nodes) {
      if (node is XmlAttribute) {
        node.value = value;
        continue;
      }
      final XmlElement? container = _container(node);
      if (container == null) {
        _replace(node, value);
        continue;
      }
      final bool localized = container.localName == 'Alt';
      final Iterable<XmlElement> items = _items(container);
      final XmlElement? item = localized ? _defaultLanguage(items) : items.firstOrNull;
      if (item == null) {
        container.children.insert(0, _item(container, value, localized: localized));
      } else {
        _replace(item, value);
      }
    }
  }

  /// Rejects invalid XML characters and excessive output before expanding duplicates.
  static void _validateText(String value, {required int copies}) {
    RangeError.checkValueInInterval(value.length * copies, 0, PhotoMetadata.maximumPacketBytes, 'text length');
    if (RegExp(r'[\x00-\x08\x0B\x0C\x0E-\x1F\uFFFE\uFFFF]').hasMatch(value)) {
      throw const FormatException('Invalid XML character in metadata.');
    }
  }

  /// Updates only the RDF items of the subject bag, retaining unknown siblings.
  void setKeywords(List<String> values, {required bool writeEmpty}) {
    final List<XmlNode>? nodes = _properties[_name('dc:subject')];
    if (nodes == null && values.isEmpty && !writeEmpty) {
      return;
    }
    if (nodes?.length == 1) {
      final List<String>? current = keywords;
      if (current != null && current.length == values.length && current.indexed.every((entry) => values[entry.$1] == entry.$2)) {
        return;
      }
    }
    int length = 0;
    for (final String value in values) {
      _validateText(value, copies: 1);
      length += value.length + 1;
    }
    RangeError.checkValueInInterval(length * (nodes?.length ?? 1), 0, PhotoMetadata.maximumPacketBytes, 'keywords length');
    if (nodes == null) {
      _writeItems(_addContainer('dc:subject'), values);
      return;
    }
    for (final XmlNode node in nodes) {
      if (node is XmlAttribute) {
        node.parent?.attributes.remove(node);
        _writeItems(_addContainer('dc:subject'), values);
      } else {
        _writeItems(_container(node) ?? _makeBag(node), values);
      }
    }
  }

  /// Converts a plain subject to a bag without replacing its property element.
  static XmlElement _makeBag(XmlNode node) {
    final XmlElement container = XmlElement(_name('rdf:Bag'), [XmlAttribute(const XmlName.namespace(name: 'rdf'), _namespaces['rdf']!)]);
    node.children
      ..removeWhere(_isText)
      ..add(container);
    return container;
  }

  /// Leaves annotations on existing items when updating the list.
  static void _writeItems(XmlElement container, List<String> values) {
    final List<XmlElement> items = _items(container).toList();
    for (int index = 0; index < values.length; index++) {
      if (index < items.length) {
        _replace(items[index], values[index]);
      } else {
        container.children.add(_item(container, values[index]));
      }
    }
    for (final XmlElement item in items.skip(values.length)) {
      if (item.attributes.isEmpty && item.childElements.isEmpty) {
        container.children.remove(item);
      } else {
        _replace(item, '');
      }
    }
  }

  /// Serializes the entire graph, preserving unknown XML content.
  Uint8List encode() => utf8.encode(document.toXmlString());
}
