import 'dart:convert';

import 'package:flutter_qjs/flutter_qjs.dart';
import 'package:html/dom.dart';
import 'package:html/parser.dart' as html;

import 'metadata_module.dart';

/// A fresh synchronous sandbox for each adapter call. The adapter only receives
/// pure text parsing helpers; the host performs and validates all networking.
class MetadataModuleRuntime {
  const MetadataModuleRuntime();

  static const _maximumSourceBytes = 256 * 1024;
  static const _maximumInputBytes = 5 * 1024 * 1024;
  static const _maximumOutputBytes = 512 * 1024;
  static const _runtimeFailure = MetadataModuleException(
    'Metadata module could not run.',
  );

  void validate(MetadataModule module) {
    _execute(module, null, null);
  }

  Map<String, dynamic> invoke(
    MetadataModule module,
    String method,
    Map<String, dynamic> input,
  ) {
    if (method != 'buildRequest' && method != 'parseResponse') {
      throw _runtimeFailure;
    }
    final result = _execute(module, method, input);
    if (result is! Map<String, dynamic>) throw _runtimeFailure;
    return result;
  }

  Object? _execute(
    MetadataModule module,
    String? method,
    Map<String, dynamic>? input,
  ) {
    if (module.source.isEmpty ||
        utf8.encode(module.source).length > _maximumSourceBytes) {
      throw _runtimeFailure;
    }
    FlutterQjs? runtime;
    JSInvokable? validateInterface;
    try {
      final inputText = input == null ? null : jsonEncode(input);
      if (inputText != null &&
          utf8.encode(inputText).length > _maximumInputBytes) {
        throw _runtimeFailure;
      }
      runtime = FlutterQjs(
        timeout: 1000,
        memoryLimit: 64 * 1024 * 1024,
        stackSize: 512 * 1024,
        hostPromiseRejectionHandler: (_) {},
      );
      final helpers = _MetadataParsingHelpers();
      final install = runtime.evaluate(_installHelpers) as JSInvokable;
      try {
        JSRef.freeRecursive(install([helpers.call]));
      } finally {
        install.free();
      }
      // Capture the intrinsic before evaluating the downloaded module. Async
      // and generator functions cannot implement the synchronous module ABI.
      validateInterface = runtime.evaluate(_validateInterface) as JSInvokable;
      JSRef.freeRecursive(
        runtime.evaluate(
          '${module.source}\n;void 0;',
          name: '<metadata-module>',
        ),
      );
      final valid = validateInterface([]);
      try {
        if (valid != true) throw _runtimeFailure;
      } finally {
        JSRef.freeRecursive(valid);
      }
      if (method == null) return null;
      final encoded = runtime.evaluate('''(() => {
        const input = JSON.parse(${jsonEncode(inputText)});
        const value = globalThis.MetadataModule[${jsonEncode(method)}](input);
        if (value === null || typeof value !== 'object' ||
            Array.isArray(value) || typeof value.then === 'function') {
          throw new Error('Invalid metadata module result');
        }
        return JSON.stringify(value);
      })()''', name: '<metadata-call>');
      try {
        if (encoded is! String ||
            utf8.encode(encoded).length > _maximumOutputBytes) {
          throw _runtimeFailure;
        }
        final value = jsonDecode(encoded);
        if (value is! Map<String, dynamic>) throw _runtimeFailure;
        return value;
      } finally {
        JSRef.freeRecursive(encoded);
      }
    } catch (_) {
      // Script exception messages can contain downloaded pages or references.
      throw _runtimeFailure;
    } finally {
      try {
        validateInterface?.free();
        runtime?.close();
      } catch (_) {
        // Release the port even if QuickJS reports an interrupted pending job.
      } finally {
        runtime?.port.close();
      }
    }
  }

  static const _validateInterface = r'''(() => {
    const prototypeOf = Object.getPrototypeOf;
    const functionPrototype = Function.prototype;
    const synchronous = value =>
      typeof value === 'function' && prototypeOf(value) === functionPrototype;
    return () => {
      const module = globalThis.MetadataModule;
      return typeof module === 'object' && module !== null &&
        synchronous(module.buildRequest) && synchronous(module.parseResponse);
    };
  })()''';

  static const _installHelpers = r'''(call) => {
    const callHost = (name, args) => JSON.parse(call(name, JSON.stringify(args)));
    Object.defineProperty(globalThis, 'MetadataHost', {
      value: Object.freeze({
        decodeJson: text => callHost('decodeJson', [text]),
        decodeEntities: text => callHost('decodeEntities', [text]),
        decodeBase64: text => callHost('decodeBase64', [text]),
        selectHtml: (text, selector) => callHost('selectHtml', [text, selector]),
      }),
      writable: false,
      configurable: false,
    });
  }''';
}

class _MetadataParsingHelpers {
  static const _maximumTextBytes = 4 * 1024 * 1024;
  static const _maximumHostResultBytes = 8 * 1024 * 1024;
  static const _maximumCalls = 64;
  static const _maximumElements = 2048;
  static final _safeInteger = BigInt.from(9007199254740991);
  static final _integerPattern = RegExp(r'^-?(?:0|[1-9][0-9]*)$');

  int _calls = 0;
  final _documents = <String, Document>{};

  String call(String name, String arguments) {
    if (++_calls > _maximumCalls ||
        utf8.encode(arguments).length > _maximumHostResultBytes) {
      throw const FormatException('Metadata parsing limit exceeded');
    }
    final values = jsonDecode(arguments);
    if (values is! List || values.isEmpty || values[0] is! String) {
      throw const FormatException('Invalid metadata helper input');
    }
    final text = values[0] as String;
    if (utf8.encode(text).length > _maximumTextBytes) {
      throw const FormatException('Metadata parsing limit exceeded');
    }
    final Object? result;
    switch (name) {
      case 'decodeJson':
        result = jsonDecode(_preserveLargeIntegers(text));
      case 'decodeEntities':
        result = html.parseFragment(text).text;
      case 'decodeBase64':
        final bytes = base64.decode(text);
        if (bytes.length > _maximumTextBytes) {
          throw const FormatException('Metadata parsing limit exceeded');
        }
        result = utf8.decode(bytes);
      case 'selectHtml':
        if (values.length != 2 ||
            values[1] is! String ||
            (values[1] as String).length > 512) {
          throw const FormatException('Invalid metadata selector');
        }
        if (!_documents.containsKey(text) && _documents.length >= 4) {
          throw const FormatException('Metadata parsing limit exceeded');
        }
        final document = _documents.putIfAbsent(text, () => html.parse(text));
        final elements = document.querySelectorAll(values[1] as String);
        if (elements.length > _maximumElements) {
          throw const FormatException('Metadata parsing limit exceeded');
        }
        result = [
          for (final element in elements)
            {
              'text': element.text,
              'attributes': {
                for (final entry in element.attributes.entries)
                  entry.key.toString(): entry.value,
              },
              'nextText': element.nextElementSibling?.text,
            },
        ];
      default:
        throw const FormatException('Unknown metadata helper');
    }
    final encoded = jsonEncode(result);
    if (utf8.encode(encoded).length > _maximumHostResultBytes) {
      throw const FormatException('Metadata parsing limit exceeded');
    }
    return encoded;
  }

  /// JSON IDs can be 18 decimal digits. Quote integer tokens outside JS's exact
  /// range before the JSON crosses the native/JS boundary, retaining all digits.
  static String _preserveLargeIntegers(String text) {
    final output = StringBuffer();
    var inString = false;
    var escaped = false;
    var index = 0;
    while (index < text.length) {
      final character = text[index];
      if (inString) {
        output.write(character);
        if (escaped) {
          escaped = false;
        } else if (character == r'\') {
          escaped = true;
        } else if (character == '"') {
          inString = false;
        }
        index++;
        continue;
      }
      if (character == '"') {
        inString = true;
        output.write(character);
        index++;
        continue;
      }
      final unit = character.codeUnitAt(0);
      if (character == '-' || (unit >= 48 && unit <= 57)) {
        final start = index;
        do {
          index++;
        } while (index < text.length &&
            !const {
              ' ',
              '\n',
              '\r',
              '\t',
              ',',
              ']',
              '}',
            }.contains(text[index]));
        final token = text.substring(start, index);
        final integer = _integerPattern.hasMatch(token)
            ? BigInt.tryParse(token)
            : null;
        output.write(
          integer != null && integer.abs() > _safeInteger
              ? jsonEncode(token)
              : token,
        );
        continue;
      }
      output.write(character);
      index++;
    }
    return output.toString();
  }
}
