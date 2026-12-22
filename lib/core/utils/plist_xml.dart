import 'dart:convert';
import 'dart:typed_data';

/// Writes a property list as XML. Used when a BuildManifest has to be saved
/// after one integer is changed.
String encodePlistXml(Object? value) {
  final out = StringBuffer()
    ..writeln('<?xml version="1.0" encoding="UTF-8"?>')
    ..writeln(
      '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" '
      '"http://www.apple.com/DTDs/PropertyList-1.0.dtd">',
    )
    ..writeln('<plist version="1.0">');
  _write(out, value, 0);
  out.writeln('</plist>');
  return out.toString();
}

void _write(StringBuffer out, Object? value, int depth) {
  final pad = '\t' * depth;
  switch (value) {
    case null:
      out.writeln('$pad<string></string>');
    case bool():
      out.writeln('$pad<${value ? 'true' : 'false'}/>');
    case int():
      out.writeln('$pad<integer>$value</integer>');
    case double():
      out.writeln('$pad<real>$value</real>');
    case String():
      out.writeln('$pad<string>${_escape(value)}</string>');
    case DateTime():
      out.writeln('$pad<date>${value.toUtc().toIso8601String()}</date>');
    case Uint8List():
      out.writeln('$pad<data>${base64.encode(value)}</data>');
    case List():
      out.writeln('$pad<array>');
      for (final item in value) {
        _write(out, item, depth + 1);
      }
      out.writeln('$pad</array>');
    case Map():
      out.writeln('$pad<dict>');
      for (final entry in value.entries) {
        out.writeln('$pad\t<key>${_escape('${entry.key}')}</key>');
        _write(out, entry.value, depth + 1);
      }
      out.writeln('$pad</dict>');
    default:
      throw FormatException('Cannot write ${value.runtimeType} to a plist');
  }
}

String _escape(String value) => value
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;');
