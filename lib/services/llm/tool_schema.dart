/// Tool-parameter schemas in the form each provider's API accepts.
///
/// An MCP server may send any JSON Schema 2020-12 keyword, including `$ref`
/// (MCP_PLAN §5.0), while provider APIs take a narrower form: an object at
/// the top, no references, and for Gemini an OpenAPI 3.0 subset. Buddy's own
/// tools already have most of that form and pass through nearly unchanged.
library;

/// Which provider form [toolParameters] produces.
enum ToolSchemaDialect {
  /// OpenAI (Chat Completions and Responses) and Anthropic, and Gemini's
  /// `parametersJsonSchema` for third-party tools: JSON Schema with local
  /// `$ref`s inlined, the identifier keywords dropped, and a plain object at
  /// the top: no `allOf`/`anyOf`/`oneOf`, `not`, `enum`, `const` or
  /// `if`/`then`/`else` there, which the APIs refuse or don't document.
  jsonSchema,

  /// Gemini's `FunctionDeclaration.parameters`, for Buddy's own tools: the
  /// OpenAPI 3.0 Schema subset https://ai.google.dev/api/caching#Schema lists
  /// (checked 2026-11-14): `oneOf` and `allOf` become `anyOf` and a merged
  /// schema, type lists and null branches become `nullable`, `const` becomes
  /// a one-value `enum`, and keywords outside the subset are dropped.
  gemini,
}

/// [schema] (a tool's parameters) in [dialect]'s form.
Map<String, dynamic> toolParameters(
  Map<String, dynamic> schema,
  ToolSchemaDialect dialect,
) => _Normalizer(schema, dialect).parameters();

/// Keywords that only name or describe the schema document, never the value.
const _identifierKeys = {
  r'$schema',
  r'$id',
  r'$anchor',
  r'$dynamicAnchor',
  r'$dynamicRef',
  r'$comment',
  r'$vocabulary',
  r'$defs',
  'definitions',
};

/// Keywords whose value is one subschema.
const _schemaKeys = {
  'additionalProperties',
  'unevaluatedProperties',
  'propertyNames',
  'contains',
  'not',
  'if',
  'then',
  'else',
  'unevaluatedItems',
};

/// Keywords whose value maps names to subschemas.
const _schemaMapKeys = {'properties', 'patternProperties', 'dependentSchemas'};

/// Keywords whose value is a list of subschemas.
const _schemaListKeys = {'anyOf', 'oneOf', 'allOf', 'prefixItems'};

/// The Schema fields Gemini's `parameters` takes.
const _geminiKeys = {
  'type',
  'format',
  'title',
  'description',
  'nullable',
  'enum',
  'items',
  'minItems',
  'maxItems',
  'properties',
  'required',
  'minProperties',
  'maxProperties',
  'minimum',
  'maximum',
  'minLength',
  'maxLength',
  'pattern',
  'example',
  'anyOf',
  'propertyOrdering',
  'default',
};

/// The formats Gemini has always accepted, per type; the rest are dropped.
const _geminiFormats = {
  'string': {'enum', 'date-time'},
  'integer': {'int32', 'int64'},
  'number': {'float', 'double'},
};

class _Normalizer {
  _Normalizer(this._root, this._dialect);

  final Map<String, dynamic> _root;
  final ToolSchemaDialect _dialect;

  /// Subschemas still allowed: inlining a reference used in many places can
  /// grow a schema without bound, so past this a reference is left out.
  int _budget = 2000;

  bool get _gemini => _dialect == ToolSchemaDialect.gemini;

  Map<String, dynamic> parameters() {
    var top = _schema(_root, const {});
    final allOf = top.remove('allOf');
    if (allOf is List) {
      for (final sub in allOf) {
        top = _merge(top, _asMap(sub) ?? const {});
      }
    }
    // An object with alternatives: the union of every branch's properties.
    // Only the top's own `required` stays, since no branch's is certain.
    for (final key in const ['anyOf', 'oneOf']) {
      final branches = top.remove(key);
      if (branches is! List) continue;
      final properties = {...?_asMap(top['properties'])};
      for (final branch in branches) {
        final more = _asMap(_asMap(branch)?['properties']) ?? const {};
        for (final e in more.entries) {
          properties.putIfAbsent(e.key, () => e.value);
        }
      }
      top['properties'] = properties;
    }
    // Constraints on the whole argument object that no API takes at the top.
    for (final key in const ['not', 'enum', 'const', 'if', 'then', 'else']) {
      top.remove(key);
    }
    final type = top['type'];
    final isObject =
        type == null ||
        type == 'object' ||
        (type is List && type.contains('object'));
    if (!isObject) return {'type': 'object', 'properties': <String, dynamic>{}};
    top
      ..remove('nullable')
      ..['type'] = 'object'
      ..putIfAbsent('properties', () => <String, dynamic>{});
    return top;
  }

  Map<String, dynamic> _schema(Object? raw, Set<String> refs) {
    final m = _asMap(raw);
    if (m == null) return {};
    _budget--;
    final ref = m[r'$ref'];
    if (ref is String) {
      final siblings = {...m}..remove(r'$ref');
      final target = _budget > 0 && !refs.contains(ref) ? _resolve(ref) : null;
      // An unresolvable or recursive reference keeps only its own siblings
      // (its description, say): "any value" is the honest reading.
      if (target == null) return _schema(siblings, refs);
      return _schema({...target, ...siblings}, {...refs, ref});
    }
    if (_gemini) {
      final allOf = m['allOf'];
      if (allOf is List) {
        var merged = {...m}..remove('allOf');
        for (final sub in allOf) {
          merged = _merge(merged, _schema(sub, refs));
        }
        return _schema(merged, refs);
      }
    }
    final out = <String, dynamic>{};
    for (final MapEntry(:key, :value) in m.entries) {
      if (_identifierKeys.contains(key)) continue;
      if (_schemaMapKeys.contains(key)) {
        if (_gemini && key != 'properties') continue;
        final map = _asMap(value);
        if (map != null) {
          out[key] = {
            for (final e in map.entries) e.key: _schema(e.value, refs),
          };
        }
      } else if (_schemaListKeys.contains(key)) {
        if (value is! List) continue;
        if (!_gemini) {
          out[key] = [for (final v in value) _schema(v, refs)];
        } else if (key == 'anyOf' || key == 'oneOf') {
          (out['anyOf'] ??= <Map<String, dynamic>>[]).addAll([
            for (final v in value) _schema(v, refs),
          ]);
        }
      } else if (_schemaKeys.contains(key)) {
        if (!_gemini) out[key] = value is Map ? _schema(value, refs) : value;
      } else if (key == 'items') {
        if (value is List) {
          // The pre-2020 tuple form: Gemini takes one item schema.
          if (!_gemini) {
            out[key] = [for (final v in value) _schema(v, refs)];
          } else if (value.isNotEmpty) {
            out[key] = _schema(value.first, refs);
          }
        } else {
          out[key] = _schema(value, refs);
        }
      } else if (!_gemini) {
        out[key] = value;
      } else if (key == 'const') {
        if (value is String) out['enum'] = [value];
      } else if (key == 'examples') {
        if (value is List && value.isNotEmpty) {
          out.putIfAbsent('example', () => value.first);
        }
      } else if (_geminiKeys.contains(key)) {
        out[key] = value;
      }
    }
    if (_gemini) _toGemini(out);
    return out;
  }

  /// The type, null, enum, format and required rules of Gemini's subset.
  void _toGemini(Map<String, dynamic> s) {
    final type = s['type'];
    if (type is List) {
      final types = [
        for (final t in type)
          if (t is String && t != 'null') t,
      ];
      if (type.contains('null')) s['nullable'] = true;
      if (types.length == 1) {
        s['type'] = types.single;
      } else {
        s.remove('type');
        if (types.isNotEmpty) {
          (s['anyOf'] ??= <Map<String, dynamic>>[]).addAll([
            for (final t in types) {'type': t},
          ]);
        }
      }
    }
    final anyOf = s['anyOf'];
    if (anyOf is List) {
      bool isNull(Object? b) =>
          b is Map && b.length == 1 && b['type'] == 'null';
      if (anyOf.any(isNull)) s['nullable'] = true;
      final branches = anyOf.where((b) => !isNull(b)).toList();
      if (branches.isEmpty) {
        s.remove('anyOf');
      } else if (branches.length == 1) {
        s.remove('anyOf');
        final only = _asMap(branches.single) ?? const {};
        for (final e in only.entries) {
          s.putIfAbsent(e.key, () => e.value);
        }
      } else {
        s['anyOf'] = branches;
      }
    }
    final values = s['enum'];
    if (values is List) {
      if (values.every((v) => v is String)) {
        s.putIfAbsent('type', () => 'string');
      } else {
        s.remove('enum');
      }
    }
    final format = s['format'];
    if (format != null &&
        !(_geminiFormats[s['type']]?.contains(format) ?? false)) {
      s.remove('format');
    }
    final required = s['required'];
    if (required != null) {
      final properties = _asMap(s['properties']) ?? const {};
      final kept = [
        if (required is List)
          for (final name in required)
            if (name is String && properties.containsKey(name)) name,
      ];
      if (kept.isEmpty) {
        s.remove('required');
      } else {
        s['required'] = kept;
      }
    }
  }

  /// The local JSON Pointer [ref] names in the root schema, or null.
  Map<String, dynamic>? _resolve(String ref) {
    if (!ref.startsWith('#')) return null;
    final String pointer;
    try {
      pointer = Uri.decodeComponent(ref.substring(1));
    } on ArgumentError {
      return null;
    }
    if (pointer.isEmpty) return _root;
    // `#name` anchors are not resolved.
    if (!pointer.startsWith('/')) return null;
    Object? node = _root;
    for (final raw in pointer.substring(1).split('/')) {
      final token = raw.replaceAll('~1', '/').replaceAll('~0', '~');
      if (node is Map) {
        node = node[token];
      } else if (node is List) {
        final i = int.tryParse(token);
        node = i != null && i >= 0 && i < node.length ? node[i] : null;
      } else {
        return null;
      }
    }
    return node == true ? const {} : _asMap(node);
  }
}

/// [a] with [b]'s constraints added: properties and required are unions, any
/// other keyword keeps [a]'s value.
Map<String, dynamic> _merge(Map<String, dynamic> a, Map<String, dynamic> b) {
  final out = {...b, ...a};
  final pa = _asMap(a['properties']);
  final pb = _asMap(b['properties']);
  if (pa != null || pb != null) out['properties'] = {...?pb, ...?pa};
  final ra = a['required'];
  final rb = b['required'];
  if (ra is List || rb is List) {
    out['required'] = {if (ra is List) ...ra, if (rb is List) ...rb}.toList();
  }
  return out;
}

Map<String, dynamic>? _asMap(Object? v) =>
    v is Map ? {for (final e in v.entries) '${e.key}': e.value} : null;
