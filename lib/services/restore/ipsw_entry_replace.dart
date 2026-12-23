import 'dart:io';
import 'dart:typed_data';

/// Windows refuses a single read of 2 GiB or more, and Dart then reports
/// errno 0. IPSW payloads are larger than that, so every read stays smaller.
const _readChunk = 8 * 1024 * 1024;

/// Replaces one file inside a ZIP / ZIP64 archive, leaving every other entry
/// byte-for-byte. The new entry is stored uncompressed.
Future<void> replaceZipEntry(
  String zipPath,
  String entryName,
  Uint8List replacement,
) async {
  final source = File(zipPath);
  final input = await source.open();
  final temp = File('$zipPath.rewrite');
  final output = await temp.open(mode: FileMode.write);
  try {
    final size = await input.length();
    final entries = await _readCentralDirectory(input, size);
    if (!entries.any((e) => e.name == entryName)) {
      throw StateError('$entryName is not in the archive');
    }

    final written = <_CdEntry>[];
    for (final entry in entries) {
      final offset = await output.position();
      if (entry.name == entryName) {
        final name = Uint8List.fromList(entry.name.codeUnits);
        final crc = _crc32(replacement);
        await output.writeFrom(_localHeader(name, replacement.length, crc));
        await output.writeFrom(name);
        await output.writeFrom(replacement);
        written.add(
          _CdEntry(
            name: entry.name,
            method: 0,
            crc: crc,
            compressed: replacement.length,
            uncompressed: replacement.length,
            localOffset: offset,
            extra: Uint8List(0),
          ),
        );
      } else {
        await _copyRawEntry(input, output, entry);
        written.add(entry.copyWith(localOffset: offset));
      }
    }

    final cdOffset = await output.position();
    for (final entry in written) {
      await output.writeFrom(_centralHeader(entry));
    }
    final cdSize = (await output.position()) - cdOffset;
    final needsZip64 =
        written.length >= 0xFFFF ||
        cdSize >= 0xFFFFFFFF ||
        cdOffset >= 0xFFFFFFFF ||
        written.any(
          (e) =>
              e.localOffset >= 0xFFFFFFFF ||
              e.compressed >= 0xFFFFFFFF ||
              e.uncompressed >= 0xFFFFFFFF,
        );
    if (needsZip64) {
      final zip64Offset = await output.position();
      await output.writeFrom(_zip64End(written.length, cdSize, cdOffset));
      await output.writeFrom(_zip64Locator(zip64Offset));
    }
    await output.writeFrom(
      _endRecord(
        count: written.length,
        cdSize: cdSize,
        cdOffset: cdOffset,
        zip64: needsZip64,
      ),
    );
  } finally {
    await input.close();
    await output.close();
  }
  await temp.rename(zipPath);
}

class _CdEntry {
  const _CdEntry({
    required this.name,
    required this.method,
    required this.crc,
    required this.compressed,
    required this.uncompressed,
    required this.localOffset,
    required this.extra,
  });

  final String name;
  final int method;
  final int crc;
  final int compressed;
  final int uncompressed;
  final int localOffset;
  final Uint8List extra;

  _CdEntry copyWith({int? localOffset}) => _CdEntry(
    name: name,
    method: method,
    crc: crc,
    compressed: compressed,
    uncompressed: uncompressed,
    localOffset: localOffset ?? this.localOffset,
    extra: extra,
  );
}

Future<List<_CdEntry>> _readCentralDirectory(
  RandomAccessFile input,
  int size,
) async {
  final tailLen = size < 65557 ? size : 65557;
  final tailStart = size - tailLen;
  await input.setPosition(tailStart);
  final tail = ByteData.sublistView(await _readExact(input, tailLen));
  var eocd = -1;
  for (var i = tailLen - 22; i >= 0; i--) {
    if (tail.getUint32(i, Endian.little) == 0x06054b50) {
      eocd = i;
      break;
    }
  }
  if (eocd < 0) throw const FormatException('ZIP end record not found');

  var count = tail.getUint16(eocd + 10, Endian.little);
  var cdSize = tail.getUint32(eocd + 12, Endian.little);
  var cdOffset = tail.getUint32(eocd + 16, Endian.little);
  if (count == 0xFFFF || cdSize == 0xFFFFFFFF || cdOffset == 0xFFFFFFFF) {
    final loc = eocd - 20;
    if (loc < 0 || tail.getUint32(loc, Endian.little) != 0x07064b50) {
      throw const FormatException('ZIP64 locator missing');
    }
    final z64Offset = _u64(tail, loc + 8);
    await input.setPosition(z64Offset);
    final z64 = ByteData.sublistView(await _readExact(input, 56));
    if (z64.getUint32(0, Endian.little) != 0x06064b50) {
      throw const FormatException('ZIP64 end record missing');
    }
    count = _u64(z64, 32);
    cdSize = _u64(z64, 40);
    cdOffset = _u64(z64, 48);
  }

  await input.setPosition(cdOffset);
  final cd = ByteData.sublistView(await _readExact(input, cdSize));
  final entries = <_CdEntry>[];
  var p = 0;
  for (var i = 0; i < count && p + 46 <= cd.lengthInBytes; i++) {
    if (cd.getUint32(p, Endian.little) != 0x02014b50) {
      throw const FormatException('Corrupt central directory');
    }
    final flags = cd.getUint16(p + 8, Endian.little);
    if ((flags & 0x8) != 0) {
      throw const FormatException(
        'This IPSW uses ZIP data descriptors, which cannot be rewritten.',
      );
    }
    final method = cd.getUint16(p + 10, Endian.little);
    final crc = cd.getUint32(p + 16, Endian.little);
    var compressed = cd.getUint32(p + 20, Endian.little);
    var uncompressed = cd.getUint32(p + 24, Endian.little);
    final nameLen = cd.getUint16(p + 28, Endian.little);
    final extraLen = cd.getUint16(p + 30, Endian.little);
    final commentLen = cd.getUint16(p + 32, Endian.little);
    var localOffset = cd.getUint32(p + 42, Endian.little);
    final nameBytes = Uint8List.sublistView(cd, p + 46, p + 46 + nameLen);
    final extra = Uint8List.fromList(
      Uint8List.sublistView(cd, p + 46 + nameLen, p + 46 + nameLen + extraLen),
    );
    var x = 0;
    while (x + 4 <= extra.length) {
      final id = extra.buffer.asByteData().getUint16(
        extra.offsetInBytes + x,
        Endian.little,
      );
      final len = extra.buffer.asByteData().getUint16(
        extra.offsetInBytes + x + 2,
        Endian.little,
      );
      if (id == 0x0001) {
        var q = x + 4;
        final view = ByteData.sublistView(extra);
        if (uncompressed == 0xFFFFFFFF) {
          uncompressed = _u64(view, q);
          q += 8;
        }
        if (compressed == 0xFFFFFFFF) {
          compressed = _u64(view, q);
          q += 8;
        }
        if (localOffset == 0xFFFFFFFF) localOffset = _u64(view, q);
      }
      x += 4 + len;
    }
    entries.add(
      _CdEntry(
        name: String.fromCharCodes(nameBytes),
        method: method,
        crc: crc,
        compressed: compressed,
        uncompressed: uncompressed,
        localOffset: localOffset,
        extra: extra,
      ),
    );
    p += 46 + nameLen + extraLen + commentLen;
  }
  return entries;
}

Future<void> _copyRawEntry(
  RandomAccessFile input,
  RandomAccessFile output,
  _CdEntry entry,
) async {
  await input.setPosition(entry.localOffset);
  final header = ByteData.sublistView(await _readExact(input, 30));
  if (header.getUint32(0, Endian.little) != 0x04034b50) {
    throw FormatException('Bad local header for ${entry.name}');
  }
  final nameLen = header.getUint16(26, Endian.little);
  final extraLen = header.getUint16(28, Endian.little);
  var left = 30 + nameLen + extraLen + entry.compressed;
  await input.setPosition(entry.localOffset);
  while (left > 0) {
    final n = left < _readChunk ? left : _readChunk;
    final bytes = await _readExact(input, n);
    await output.writeFrom(bytes);
    left -= bytes.length;
  }
}

Future<Uint8List> _readExact(RandomAccessFile file, int length) async {
  if (length <= 0) return Uint8List(0);
  final out = BytesBuilder(copy: false);
  var left = length;
  while (left > 0) {
    final n = left < _readChunk ? left : _readChunk;
    final chunk = await file.read(n);
    if (chunk.isEmpty) {
      throw FileSystemException('Could not read the firmware file', file.path);
    }
    out.add(chunk);
    left -= chunk.length;
  }
  return out.takeBytes();
}

Uint8List _localHeader(Uint8List name, int size, int crc) {
  final out = ByteData(30);
  out.setUint32(0, 0x04034b50, Endian.little);
  out.setUint16(4, 20, Endian.little);
  out.setUint16(8, 0, Endian.little);
  out.setUint32(14, crc, Endian.little);
  out.setUint32(18, size, Endian.little);
  out.setUint32(22, size, Endian.little);
  out.setUint16(26, name.length, Endian.little);
  return out.buffer.asUint8List();
}

Uint8List _centralHeader(_CdEntry entry) {
  final name = Uint8List.fromList(entry.name.codeUnits);
  final zip64 =
      entry.localOffset >= 0xFFFFFFFF ||
      entry.compressed >= 0xFFFFFFFF ||
      entry.uncompressed >= 0xFFFFFFFF ||
      _hasZip64Extra(entry.extra);
  final extra = zip64 ? _zip64Extra(entry) : entry.extra;
  final out = BytesBuilder();
  final head = ByteData(46);
  head.setUint32(0, 0x02014b50, Endian.little);
  head.setUint16(4, 45, Endian.little);
  head.setUint16(6, 45, Endian.little);
  head.setUint16(10, entry.method, Endian.little);
  head.setUint32(16, entry.crc, Endian.little);
  head.setUint32(20, zip64 ? 0xFFFFFFFF : entry.compressed, Endian.little);
  head.setUint32(24, zip64 ? 0xFFFFFFFF : entry.uncompressed, Endian.little);
  head.setUint16(28, name.length, Endian.little);
  head.setUint16(30, extra.length, Endian.little);
  head.setUint32(42, zip64 ? 0xFFFFFFFF : entry.localOffset, Endian.little);
  out.add(head.buffer.asUint8List());
  out.add(name);
  out.add(extra);
  return out.takeBytes();
}

bool _hasZip64Extra(Uint8List extra) {
  var x = 0;
  final view = ByteData.sublistView(extra);
  while (x + 4 <= extra.length) {
    final id = view.getUint16(x, Endian.little);
    final len = view.getUint16(x + 2, Endian.little);
    if (id == 0x0001) return true;
    x += 4 + len;
  }
  return false;
}

Uint8List _zip64Extra(_CdEntry entry) {
  final out = ByteData(28);
  out.setUint16(0, 0x0001, Endian.little);
  out.setUint16(2, 24, Endian.little);
  _setU64(out, 4, entry.uncompressed);
  _setU64(out, 12, entry.compressed);
  _setU64(out, 20, entry.localOffset);
  return out.buffer.asUint8List();
}

Uint8List _zip64End(int count, int cdSize, int cdOffset) {
  final out = ByteData(56);
  out.setUint32(0, 0x06064b50, Endian.little);
  _setU64(out, 4, 44);
  out.setUint16(12, 45, Endian.little);
  out.setUint16(14, 45, Endian.little);
  _setU64(out, 24, count);
  _setU64(out, 32, count);
  _setU64(out, 40, cdSize);
  _setU64(out, 48, cdOffset);
  return out.buffer.asUint8List();
}

Uint8List _zip64Locator(int zip64Offset) {
  final out = ByteData(20);
  out.setUint32(0, 0x07064b50, Endian.little);
  _setU64(out, 8, zip64Offset);
  out.setUint32(16, 1, Endian.little);
  return out.buffer.asUint8List();
}

Uint8List _endRecord({
  required int count,
  required int cdSize,
  required int cdOffset,
  required bool zip64,
}) {
  final out = ByteData(22);
  out.setUint32(0, 0x06054b50, Endian.little);
  out.setUint16(8, zip64 ? 0xFFFF : count, Endian.little);
  out.setUint16(10, zip64 ? 0xFFFF : count, Endian.little);
  out.setUint32(12, zip64 ? 0xFFFFFFFF : cdSize, Endian.little);
  out.setUint32(16, zip64 ? 0xFFFFFFFF : cdOffset, Endian.little);
  return out.buffer.asUint8List();
}

int _u64(ByteData data, int offset) =>
    data.getUint32(offset, Endian.little) +
    data.getUint32(offset + 4, Endian.little) * 0x100000000;

void _setU64(ByteData data, int offset, int value) {
  data.setUint32(offset, value & 0xFFFFFFFF, Endian.little);
  data.setUint32(offset + 4, value ~/ 0x100000000, Endian.little);
}

int _crc32(List<int> data) {
  var crc = 0xFFFFFFFF;
  for (final b in data) {
    crc ^= b;
    for (var i = 0; i < 8; i++) {
      crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xEDB88320 : crc >> 1;
    }
  }
  return (crc ^ 0xFFFFFFFF) & 0xFFFFFFFF;
}
