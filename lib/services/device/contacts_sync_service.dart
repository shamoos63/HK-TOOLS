import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:path/path.dart' as p;

import 'device_toolchain.dart';

/// A phone number or email address of a [DeviceContact].
class ContactField {
  const ContactField({this.id = '', required this.value, this.label = ''});

  /// Device record id; empty for a new one.
  final String id;
  final String value;
  final String label;

  factory ContactField.fromJson(Map<String, dynamic> j) => ContactField(
    id: '${j['id'] ?? ''}',
    value: '${j['value'] ?? ''}',
    label: '${j['label'] ?? ''}',
  );

  Map<String, dynamic> toJson() => {'id': id, 'value': value, 'label': label};
}

/// A contact as stored on the iPhone (read and written live).
class DeviceContact {
  const DeviceContact({
    this.id = '',
    this.first = '',
    this.last = '',
    this.middle = '',
    this.company = '',
    this.note = '',
    this.phones = const [],
    this.emails = const [],
  });

  /// Device record id; empty for a contact that is not on the iPhone yet.
  final String id;
  final String first;
  final String last;
  final String middle;
  final String company;
  final String note;
  final List<ContactField> phones;
  final List<ContactField> emails;

  String get displayName {
    final n = [first, middle, last].where((s) => s.isNotEmpty).join(' ');
    return n.isNotEmpty ? n : (company.isNotEmpty ? company : '—');
  }

  factory DeviceContact.fromJson(Map<String, dynamic> j) => DeviceContact(
    id: '${j['id'] ?? ''}',
    first: '${j['first'] ?? ''}',
    last: '${j['last'] ?? ''}',
    middle: '${j['middle'] ?? ''}',
    company: '${j['company'] ?? ''}',
    note: '${j['note'] ?? ''}',
    phones: [
      for (final f in (j['phones'] as List? ?? const []))
        ContactField.fromJson((f as Map).cast()),
    ],
    emails: [
      for (final f in (j['emails'] as List? ?? const []))
        ContactField.fromJson((f as Map).cast()),
    ],
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'first': first,
    'last': last,
    'middle': middle,
    'company': company,
    'note': note,
    'phones': [for (final f in phones) f.toJson()],
    'emails': [for (final f in emails) f.toJson()],
  };

  /// Same person, by name and any phone number / email (for imports).
  bool sameAs(DeviceContact o) {
    String digits(String s) => s.replaceAll(RegExp(r'\D'), '');
    final name = displayName.toLowerCase() == o.displayName.toLowerCase();
    final phone = phones.any(
      (a) => o.phones.any((b) {
        final x = digits(a.value), y = digits(b.value);
        return x.length >= 7 &&
            y.length >= 7 &&
            (x.endsWith(y.substring(y.length - 7)) &&
                y.endsWith(x.substring(x.length - 7)));
      }),
    );
    final email = emails.any(
      (a) =>
          o.emails.any((b) => a.value.toLowerCase() == b.value.toLowerCase()),
    );
    return name && (phones.isEmpty && emails.isEmpty || phone || email) ||
        phone ||
        email;
  }
}

class ContactsSyncException implements Exception {
  ContactsSyncException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Reads and writes the iPhone's contacts directly over its sync service
/// (`com.apple.mobilesync`, what Finder / iTunes contact sync and 3uTools
/// use). The protocol runs in `assets/scripts/hk_contacts.py` on the Python
/// that pymobiledevice3 is installed with.
class ContactsSyncService {
  ContactsSyncService(this.tools, {required this.workDir});

  final DeviceToolchain tools;
  final String workDir;

  /// The Python interpreter pymobiledevice3 runs on (pipx / uv / pip).
  String? python() {
    final exe = tools.resolve(DeviceTool.pymobiledevice3);
    if (exe == null) return null;
    final real = File(exe).resolveSymbolicLinksSync();
    final dir = p.dirname(real);
    final candidates = <String>[
      if (Platform.isWindows) ...[
        p.join(dir, 'python.exe'),
        // uv tool install: <base>/uv/tools/pymobiledevice3/Scripts/python.exe
        p.join(
          p.dirname(dir),
          'uv',
          'tools',
          'pymobiledevice3',
          'Scripts',
          'python.exe',
        ),
      ] else ...[
        p.join(dir, 'python3'),
        p.join(dir, 'python'),
      ],
    ];
    // Script shims name their interpreter on the first lines
    // (`#!/…/python` or pipx's `'''exec' "/…/python" "$0"`).
    if (!Platform.isWindows) {
      try {
        final head = File(real).readAsLinesSync().take(3).join('\n');
        final m =
            RegExp(r"exec'\s+\x22([^\x22]+)\x22").firstMatch(head) ??
            RegExp(r'^#!\s*(\S*python\S*)', multiLine: true).firstMatch(head);
        if (m != null) candidates.insert(0, m.group(1)!);
      } on Object {
        // Binary launcher.
      }
    }
    return candidates.where((c) => File(c).existsSync()).firstOrNull;
  }

  Future<String> _script() async {
    final f = File(p.join(workDir, 'scripts', 'hk_contacts.py'));
    final text = await rootBundle.loadString('assets/scripts/hk_contacts.py');
    if (!f.existsSync() || f.readAsStringSync() != text) {
      await f.parent.create(recursive: true);
      await f.writeAsString(text);
    }
    return f.path;
  }

  Future<Map<String, dynamic>> _run(List<String> args) async {
    final py = python();
    if (py == null) {
      throw ContactsSyncException(
        'pymobiledevice3 is needed to read and write contacts on the device. '
        'Install it from Settings › Device tools › Setup assistant.',
      );
    }
    final r = await Process.run(
      py,
      [await _script(), ...args],
      environment: const {'PYTHONIOENCODING': 'utf-8', 'PYTHONUTF8': '1'},
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
    ).timeout(const Duration(minutes: 3));
    if (r.exitCode != 0) {
      final err = '${r.stderr}'
          .trim()
          .split('\n')
          .lastWhere(
            (l) => l.trim().isNotEmpty,
            orElse: () => 'exit code ${r.exitCode}',
          );
      throw ContactsSyncException(err.replaceFirst('ERROR: ', ''));
    }
    return jsonDecode('${r.stdout}') as Map<String, dynamic>;
  }

  Future<List<DeviceContact>> read(String udid) async {
    final out = await _run(['read', udid]);
    return [
      for (final c in (out['contacts'] as List? ?? const []))
        DeviceContact.fromJson((c as Map).cast()),
    ];
  }

  /// Adds new contacts (empty id), updates existing ones and deletes the
  /// records in [delete] (contact ids, or single phone / email ids).
  Future<int> write(
    String udid,
    List<DeviceContact> contacts, {
    List<String> delete = const [],
  }) async {
    final f = File(
      p.join(
        workDir,
        'scripts',
        'changes-${DateTime.now().millisecondsSinceEpoch}.json',
      ),
    );
    await f.parent.create(recursive: true);
    await f.writeAsString(
      jsonEncode({
        'upsert': [for (final c in contacts) c.toJson()],
        'delete': delete,
      }),
    );
    try {
      final out = await _run(['write', udid, f.path]);
      return (out['written'] as num?)?.toInt() ?? contacts.length;
    } finally {
      if (f.existsSync()) f.deleteSync();
    }
  }
}

/// Decodes a vCard file that may be UTF-8, UTF-16, or a Windows Arabic
/// code page. Reading every file as UTF-8 turns Arabic names into garbage.
String decodeVCardBytes(Uint8List bytes) {
  if (bytes.length >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE) {
    return _utf16(bytes.sublist(2), littleEndian: true);
  }
  if (bytes.length >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF) {
    return _utf16(bytes.sublist(2), littleEndian: false);
  }
  // UTF-16 without a BOM: ASCII vCard keys leave a 0x00 beside each letter.
  if (bytes.length >= 8 && bytes.length.isEven) {
    var zerosOdd = 0, zerosEven = 0;
    final n = bytes.length < 64 ? bytes.length : 64;
    for (var i = 0; i < n; i++) {
      if (bytes[i] != 0) continue;
      if (i.isOdd) {
        zerosOdd++;
      } else {
        zerosEven++;
      }
    }
    if (zerosOdd > n ~/ 4) return _utf16(bytes, littleEndian: true);
    if (zerosEven > n ~/ 4) return _utf16(bytes, littleEndian: false);
  }
  var start = 0;
  if (bytes.length >= 3 &&
      bytes[0] == 0xEF &&
      bytes[1] == 0xBB &&
      bytes[2] == 0xBF) {
    start = 3;
  }
  final body = start == 0 ? bytes : bytes.sublist(start);
  try {
    return utf8.decode(body);
  } on FormatException {
    return _windows1256(body);
  }
}

String _utf16(Uint8List bytes, {required bool littleEndian}) {
  final codes = <int>[];
  for (var i = 0; i + 1 < bytes.length; i += 2) {
    codes.add(
      littleEndian
          ? bytes[i] | (bytes[i + 1] << 8)
          : (bytes[i] << 8) | bytes[i + 1],
    );
  }
  return String.fromCharCodes(codes);
}

/// Windows-1256 (Arabic) bytes that are not valid UTF-8.
String _windows1256(Uint8List bytes) {
  const high = <int>[
    0x20AC,
    0x067E,
    0x201A,
    0x0192,
    0x201E,
    0x2026,
    0x2020,
    0x2021,
    0x02C6,
    0x2030,
    0x0679,
    0x2039,
    0x0152,
    0x0686,
    0x0698,
    0x0688,
    0x06AF,
    0x2018,
    0x2019,
    0x201C,
    0x201D,
    0x2022,
    0x2013,
    0x2014,
    0x06A9,
    0x2122,
    0x0691,
    0x203A,
    0x0153,
    0x200C,
    0x200D,
    0x06BA,
    0x00A0,
    0x060C,
    0x00A2,
    0x00A3,
    0x00A4,
    0x00A5,
    0x00A6,
    0x00A7,
    0x00A8,
    0x00A9,
    0x06BE,
    0x00AB,
    0x00AC,
    0x00AD,
    0x00AE,
    0x00AF,
    0x00B0,
    0x00B1,
    0x00B2,
    0x00B3,
    0x00B4,
    0x00B5,
    0x00B6,
    0x00B7,
    0x00B8,
    0x00B9,
    0x061B,
    0x00BB,
    0x00BC,
    0x00BD,
    0x00BE,
    0x061F,
    0x06C1,
    0x0621,
    0x0622,
    0x0623,
    0x0624,
    0x0625,
    0x0626,
    0x0627,
    0x0628,
    0x0629,
    0x062A,
    0x062B,
    0x062C,
    0x062D,
    0x062E,
    0x062F,
    0x0630,
    0x0631,
    0x0632,
    0x0633,
    0x0634,
    0x0635,
    0x0636,
    0x00D7,
    0x0637,
    0x0638,
    0x0639,
    0x063A,
    0x0640,
    0x0641,
    0x0642,
    0x0643,
    0x00E0,
    0x0644,
    0x00E2,
    0x0645,
    0x0646,
    0x0647,
    0x0648,
    0x00E7,
    0x00E8,
    0x00E9,
    0x00EA,
    0x00EB,
    0x0649,
    0x064A,
    0x00EE,
    0x00EF,
    0x064B,
    0x064C,
    0x064D,
    0x064E,
    0x00F4,
    0x064F,
    0x0650,
    0x00F7,
    0x0651,
    0x00F9,
    0x0652,
    0x00FB,
    0x00FC,
    0x200E,
    0x200F,
    0x06D2,
  ];
  return String.fromCharCodes([
    for (final b in bytes) b < 0x80 ? b : high[b - 0x80],
  ]);
}

Uint8List _quotedPrintable(String value) {
  final out = BytesBuilder(copy: false);
  for (var i = 0; i < value.length; i++) {
    final c = value.codeUnitAt(i);
    if (c == 0x3D && i + 2 < value.length) {
      // Soft line breaks were already unfolded; leftover "=" ends the line.
      if (value[i + 1] == '\n' || value[i + 1] == '\r') {
        i +=
            value[i + 1] == '\r' && i + 2 < value.length && value[i + 2] == '\n'
            ? 2
            : 1;
        continue;
      }
      final hex = int.tryParse(value.substring(i + 1, i + 3), radix: 16);
      if (hex != null) {
        out.addByte(hex);
        i += 2;
        continue;
      }
    }
    out.addByte(c & 0xFF);
  }
  return out.takeBytes();
}

String _decodeVCardValue(String head, String rawValue) {
  final upper = head.toUpperCase();
  var value = rawValue;
  if (upper.contains('QUOTED-PRINTABLE')) {
    final bytes = _quotedPrintable(value);
    final charset = RegExp(
      r'CHARSET=([^;:]+)',
      caseSensitive: false,
    ).firstMatch(head)?.group(1)?.toUpperCase();
    value = switch (charset) {
      'WINDOWS-1256' || 'CP1256' || 'ISO-8859-6' => decodeVCardBytes(bytes),
      'UTF-16' || 'UTF-16LE' => decodeVCardBytes(
        Uint8List.fromList([0xFF, 0xFE, ...bytes]),
      ),
      _ => utf8.decode(bytes, allowMalformed: true),
    };
  }
  return value;
}

/// Contacts in a vCard file (2.1 / 3.0 / 4.0): names, organisation, note,
/// phone numbers and emails.
List<DeviceContact> parseVCards(String text) {
  final unfolded = text
      .replaceAll(RegExp(r'=\r?\n'), '')
      .replaceAll(RegExp(r'\r?\n[ \t]'), '');
  final out = <DeviceContact>[];
  for (final block
      in unfolded.split(RegExp(r'BEGIN:VCARD', caseSensitive: false)).skip(1)) {
    var first = '', last = '', middle = '', company = '', note = '', fn = '';
    final phones = <ContactField>[], emails = <ContactField>[];
    for (final raw in block.split(RegExp(r'\r?\n'))) {
      final i = raw.indexOf(':');
      if (i <= 0) continue;
      final head = raw.substring(0, i);
      final rawValue = _decodeVCardValue(head, raw.substring(i + 1).trim());
      final headUpper = head.toUpperCase();
      String unescape(String v) => v
          .replaceAll(r'\n', '\n')
          .replaceAll(r'\,', ',')
          .replaceAll(r'\;', ';')
          .replaceAll(r'\\', r'\');
      // Structured values (N, ORG) split on unescaped semicolons.
      List<String> parts() =>
          rawValue.split(RegExp(r'(?<!\\);')).map(unescape).toList();
      final value = unescape(rawValue);
      final name = headUpper.split(';').first.split('.').last;
      String label() {
        final m = RegExp(r'TYPE=([^;:]+)').firstMatch(headUpper);
        final t = (m?.group(1) ?? head.split(';').skip(1).join(','))
            .toLowerCase()
            .split(',')
            .where((x) => x != 'pref' && x != 'voice' && x != 'internet')
            .firstOrNull;
        return switch (t) {
          'cell' => 'mobile',
          null || '' => '',
          _ => t,
        };
      }

      switch (name) {
        case 'N':
          final n = parts();
          last = n.isNotEmpty ? n[0] : '';
          first = n.length > 1 ? n[1] : '';
          middle = n.length > 2 ? n[2] : '';
        case 'FN':
          fn = value;
        case 'ORG':
          company = parts().first;
        case 'NOTE':
          note = value;
        case 'TEL':
          if (value.isNotEmpty) {
            phones.add(ContactField(value: value, label: label()));
          }
        case 'EMAIL':
          if (value.isNotEmpty) {
            emails.add(ContactField(value: value, label: label()));
          }
      }
    }
    if (first.isEmpty && last.isEmpty && fn.isNotEmpty && company != fn) {
      first = fn;
    }
    final c = DeviceContact(
      first: first,
      last: last,
      middle: middle,
      company: company,
      note: note,
      phones: phones,
      emails: emails,
    );
    if (c.displayName != '—' || phones.isNotEmpty || emails.isNotEmpty) {
      out.add(c);
    }
  }
  return out;
}

/// vCard 3.0 for [contacts] (CRLF line endings).
String deviceContactsToVCard(List<DeviceContact> contacts) {
  String esc(String v) => v
      .replaceAll(r'\', r'\\')
      .replaceAll('\n', r'\n')
      .replaceAll(',', r'\,')
      .replaceAll(';', r'\;');
  final b = StringBuffer();
  void line(String s) => b.write('$s\r\n');
  for (final c in contacts) {
    line('BEGIN:VCARD');
    line('VERSION:3.0');
    line('N:${esc(c.last)};${esc(c.first)};${esc(c.middle)};;');
    line('FN:${esc(c.displayName == '—' ? '' : c.displayName)}');
    if (c.company.isNotEmpty) line('ORG:${esc(c.company)}');
    for (final f in c.phones) {
      final t = f.label == 'mobile' ? 'CELL' : f.label.toUpperCase();
      line('TEL${t.isEmpty ? '' : ';TYPE=$t'}:${f.value}');
    }
    for (final f in c.emails) {
      final t = f.label.toUpperCase();
      line('EMAIL;TYPE=INTERNET${t.isEmpty ? '' : ',$t'}:${f.value}');
    }
    if (c.note.isNotEmpty) line('NOTE:${esc(c.note)}');
    line('END:VCARD');
  }
  return b.toString();
}
