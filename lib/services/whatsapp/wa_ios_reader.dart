import 'package:sqlite3/sqlite3.dart';

import 'wa_parser.dart';
import '../../core/l10n/l10n.dart';

/// Reads an iOS WhatsApp `ChatStorage.sqlite` (the Core Data store) into the
/// same [WaArchive] model the Android reader produces, so the browse/export UI
/// is shared.
///
/// iOS uses a completely different schema from Android: `ZWACHATSESSION`,
/// `ZWAMESSAGE`, `ZWAGROUPMEMBER`, `ZWAMEDIAITEM`, with Apple Core Data
/// timestamps (seconds since 2001-01-01).
abstract final class WaIosReader {
  // Core Data epoch (2001-01-01) in Unix seconds.
  static const _appleEpoch = 978307200;

  static int _toUnixMs(num? appleSeconds) =>
      appleSeconds == null ? 0 : ((appleSeconds + _appleEpoch) * 1000).round();

  static WaArchive readFile(
    String chatStorageDbPath, {
    String? lidDbPath,
    String? contactsDbPath,
  }) {
    final db = sqlite3.open(chatStorageDbPath, mode: OpenMode.readOnly);
    Database? lidDb;
    Database? contactsDb;
    try {
      if (lidDbPath != null) {
        lidDb = sqlite3.open(lidDbPath, mode: OpenMode.readOnly);
      }
      if (contactsDbPath != null) {
        contactsDb = sqlite3.open(contactsDbPath, mode: OpenMode.readOnly);
      }
      return read(db, lidDb: lidDb, contactsDb: contactsDb);
    } finally {
      db.close();
      lidDb?.close();
      contactsDb?.close();
    }
  }

  static WaArchive read(Database db, {Database? lidDb, Database? contactsDb}) {
    final tables = {
      for (final r in db.select(
        "SELECT name FROM sqlite_master WHERE type='table'",
      ))
        r['name'] as String,
    };
    if (!tables.contains('ZWAMESSAGE') || !tables.contains('ZWACHATSESSION')) {
      throw WaParseException(
        tr('This file is not an iOS WhatsApp ChatStorage.sqlite.'),
      );
    }

    final chatCols = _columns(db, 'ZWACHATSESSION');
    final msgCols = _columns(db, 'ZWAMESSAGE');
    final ids = _Identity.load(db, chatCols, lidDb, contactsDb);

    // Chat sessions: Z_PK → (jid, name, isGroup).
    final sessionJid = <int, String>{};
    final sessions = <int, WaChat>{};
    final nameCol = chatCols.contains('ZPARTNERNAME') ? 'ZPARTNERNAME' : null;
    final typeCol = chatCols.contains('ZSESSIONTYPE') ? 'ZSESSIONTYPE' : null;
    final identCol = chatCols.contains('ZCONTACTIDENTIFIER')
        ? 'ZCONTACTIDENTIFIER'
        : null;
    for (final row in db.select(
      'SELECT Z_PK, ZCONTACTJID'
      '${nameCol == null ? '' : ', ZPARTNERNAME'}'
      '${typeCol == null ? '' : ', ZSESSIONTYPE'}'
      '${identCol == null ? '' : ', ZCONTACTIDENTIFIER'} FROM ZWACHATSESSION',
    )) {
      final raw = row['ZCONTACTJID'] as String?;
      if (raw == null || raw.isEmpty) continue;
      if (_skipChat(raw, typeCol == null ? 0 : row['ZSESSIONTYPE'] as int?)) {
        continue;
      }
      final ident = identCol == null
          ? null
          : row['ZCONTACTIDENTIFIER'] as String?;
      ids.pair(raw, ident);
      final jid = ids.chatJid(raw);
      final pk = row['Z_PK'] as int;
      sessionJid[pk] = jid;
      final isGroup =
          jid.endsWith('@g.us') ||
          raw.endsWith('@g.us') ||
          (typeCol != null && (row['ZSESSIONTYPE'] as int? ?? 0) == 1);
      final name = nameCol == null ? null : row['ZPARTNERNAME'] as String?;
      sessions[pk] = WaChat(
        jid: jid,
        name: ids.nameFor(jid, name) ?? _display(jid),
        isGroup: isGroup,
        messageCount: 0,
      );
    }

    // Group member Z_PK → sender JID.
    final memberJid = <int, String>{};
    if (tables.contains('ZWAGROUPMEMBER')) {
      final gmCols = _columns(db, 'ZWAGROUPMEMBER');
      final jidCol = gmCols.contains('ZMEMBERJID') ? 'ZMEMBERJID' : null;
      if (jidCol != null) {
        for (final row in db.select(
          'SELECT Z_PK, ZMEMBERJID FROM ZWAGROUPMEMBER',
        )) {
          final j = row['ZMEMBERJID'] as String?;
          if (j != null) memberJid[row['Z_PK'] as int] = ids.chatJid(j);
        }
      }
    }

    // Media item Z_PK → details.
    final media = <int, _IosMedia>{};
    if (tables.contains('ZWAMEDIAITEM')) {
      final miCols = _columns(db, 'ZWAMEDIAITEM');
      String? pick(List<String> c) => c.where(miCols.contains).firstOrNull;
      final pathCol = pick(['ZMEDIALOCALPATH']);
      final sizeCol = pick(['ZFILESIZE']);
      final titleCol = pick(['ZTITLE', 'ZVCARDNAME']);
      final durCol = pick(['ZMOVIEDURATION']);
      final cols = ['Z_PK', ?pathCol, ?sizeCol, ?titleCol, ?durCol];
      for (final row in db.select(
        'SELECT ${cols.join(', ')} FROM ZWAMEDIAITEM',
      )) {
        final path = pathCol == null ? null : row[pathCol] as String?;
        media[row['Z_PK'] as int] = _IosMedia(
          path: (path != null && path.trim().isNotEmpty) ? path : null,
          size: sizeCol == null ? null : (row[sizeCol] as num?)?.toInt(),
          name: titleCol == null ? null : row[titleCol] as String?,
          duration: durCol == null ? null : (row[durCol] as num?)?.round(),
        );
      }
    }

    final hasGroupMember = msgCols.contains('ZGROUPMEMBER');
    final hasMediaItem = msgCols.contains('ZMEDIAITEM');
    final textCol = msgCols.contains('ZTEXT') ? 'ZTEXT' : null;
    final typeMsgCol = msgCols.contains('ZMESSAGETYPE') ? 'ZMESSAGETYPE' : null;
    final stanzaCol = msgCols.contains('ZSTANZAID') ? 'ZSTANZAID' : null;
    final flagsCol = msgCols.contains('ZFLAGS') ? 'ZFLAGS' : null;

    final select = [
      'ZCHATSESSION',
      'ZISFROMME',
      'ZMESSAGEDATE',
      ?textCol,
      ?typeMsgCol,
      ?stanzaCol,
      ?flagsCol,
      if (hasGroupMember) 'ZGROUPMEMBER',
      if (hasMediaItem) 'ZMEDIAITEM',
    ].join(', ');

    final messages = <WaMessage>[];
    final counts = <String, int>{};
    final lastTs = <String, int>{};
    for (final row in db.select(
      'SELECT $select FROM ZWAMESSAGE WHERE ZCHATSESSION IS NOT NULL '
      'ORDER BY ZMESSAGEDATE ASC',
    )) {
      final jid = sessionJid[row['ZCHATSESSION'] as int?];
      if (jid == null) continue;
      final ts = _toUnixMs(row['ZMESSAGEDATE'] as num?);
      final m = hasMediaItem ? media[row['ZMEDIAITEM'] as int?] : null;
      final type = typeMsgCol == null ? 0 : (row[typeMsgCol] as int? ?? 0);
      final flags = flagsCol == null ? 0 : (row[flagsCol] as int? ?? 0);
      final text = textCol == null ? null : row[textCol] as String?;
      // Type 14, and empty type 12 rows flagged deleted-for-everyone, are
      // revoke placeholders. Type 12 used to be treated as a document, so
      // those chats filled up with "[Document]".
      final revoked =
          type == 14 ||
          (type == 12 &&
              (m?.path == null) &&
              (text == null || text.trim().isEmpty)) ||
          ((flags & 16777216) != 0 &&
              (m?.path == null) &&
              (text == null || text.trim().isEmpty) &&
              type != 0);
      if (revoked) {
        messages.add(
          WaMessage(
            chatJid: jid,
            fromMe: ((row['ZISFROMME'] as int?) ?? 0) != 0,
            timestampMs: ts,
            kind: WaMediaKind.none,
            sender: hasGroupMember
                ? memberJid[row['ZGROUPMEMBER'] as int?]
                : null,
            text: 'This message was deleted',
            keyId: stanzaCol == null ? null : row[stanzaCol] as String?,
          ),
        );
        counts[jid] = (counts[jid] ?? 0) + 1;
        if (ts > (lastTs[jid] ?? 0)) lastTs[jid] = ts;
        continue;
      }
      final kind = _kind(type, m);
      messages.add(
        WaMessage(
          chatJid: jid,
          fromMe: ((row['ZISFROMME'] as int?) ?? 0) != 0,
          timestampMs: ts,
          kind: kind,
          sender: hasGroupMember
              ? memberJid[row['ZGROUPMEMBER'] as int?]
              : null,
          text: kind == WaMediaKind.document ? _documentCaption(m, text) : text,
          mediaName: _mediaName(kind, m, text),
          mediaPath: m?.path,
          mediaSize: m?.size,
          keyId: stanzaCol == null ? null : row[stanzaCol] as String?,
          mediaDurationSec: m?.duration,
        ),
      );
      counts[jid] = (counts[jid] ?? 0) + 1;
      if (ts > (lastTs[jid] ?? 0)) lastTs[jid] = ts;
    }

    final chats =
        [
          for (final s in sessions.values)
            WaChat(
              jid: s.jid,
              name: s.name,
              isGroup: s.isGroup,
              messageCount: counts[s.jid] ?? 0,
              lastTimestampMs: lastTs[s.jid],
            ),
        ]..sort(
          (a, b) => (b.lastTimestampMs ?? 0).compareTo(a.lastTimestampMs ?? 0),
        );

    return WaArchive(
      chats: chats,
      messages: messages,
      phoneToLid: ids.phoneToLid,
    );
  }

  static bool _skipChat(String jid, int? sessionType) =>
      jid.endsWith('@broadcast') ||
      jid.endsWith('@status') ||
      jid.endsWith('@lid.status') ||
      sessionType == 2 ||
      sessionType == 3;

  /// Documents keep the original filename in `ZTEXT`; photos keep a caption
  /// in `ZTITLE`.
  static String? _mediaName(WaMediaKind kind, _IosMedia? media, String? text) {
    if (kind == WaMediaKind.document) {
      final file = text?.trim();
      if (file != null && file.isNotEmpty) return file;
    }
    final title = media?.name?.trim();
    if (title != null && title.isNotEmpty) return title;
    return media?.path?.split('/').last;
  }

  static String? _documentCaption(_IosMedia? media, String? text) {
    final title = media?.name?.trim();
    if (title == null || title.isEmpty) return null;
    final file = text?.trim();
    if (file != null && file == title) return null;
    return title;
  }

  static Set<String> _columns(Database db, String table) => {
    for (final r in db.select('PRAGMA table_info($table)')) r['name'] as String,
  };

  static String _display(String jid) {
    final user = jid.split('@').first;
    return jid.endsWith('@g.us') ? 'Group $user' : '+$user';
  }

  // iOS ZMESSAGETYPE values differ from Android's.
  static WaMediaKind _kind(int type, _IosMedia? media) {
    switch (type) {
      case 0:
      case 6:
      case 7:
      case 10:
        return WaMediaKind.none;
      case 1:
        return WaMediaKind.image;
      case 2:
        return WaMediaKind.video;
      case 3:
        return WaMediaKind.voice;
      case 4:
        return WaMediaKind.contact;
      case 5:
        return WaMediaKind.location;
      case 8:
        return WaMediaKind.document;
      case 11:
      case 13:
        return WaMediaKind.gif;
      case 15:
        return WaMediaKind.sticker;
    }
    if (media?.path == null) return WaMediaKind.none;
    return _kindFromPath(media!.path!);
  }

  static WaMediaKind _kindFromPath(String path) {
    final ext = path.split('.').last.toLowerCase();
    return switch (ext) {
      'jpg' || 'jpeg' || 'png' || 'heic' || 'webp' => WaMediaKind.image,
      'mp4' || 'mov' || 'm4v' => WaMediaKind.video,
      'opus' || 'ogg' || 'm4a' || 'aac' || 'mp3' => WaMediaKind.audio,
      'gif' => WaMediaKind.gif,
      _ => WaMediaKind.document,
    };
  }
}

/// LID ↔ phone-number mapping from ChatStorage, LID.sqlite and ContactsV2.
class _Identity {
  _Identity();

  final phoneToLid = <String, String>{};
  final lidToPhone = <String, String>{};
  final names = <String, String>{};

  static _Identity load(
    Database chatDb,
    Set<String> chatCols,
    Database? lidDb,
    Database? contactsDb,
  ) {
    final ids = _Identity();
    if (chatCols.contains('ZCONTACTJID') &&
        chatCols.contains('ZCONTACTIDENTIFIER')) {
      for (final row in chatDb.select(
        'SELECT ZCONTACTJID, ZCONTACTIDENTIFIER FROM ZWACHATSESSION',
      )) {
        ids.pair(
          row['ZCONTACTJID'] as String?,
          row['ZCONTACTIDENTIFIER'] as String?,
        );
      }
    }
    if (lidDb != null) ids._readLid(lidDb);
    if (contactsDb != null) ids._readContacts(contactsDb);
    return ids;
  }

  void pair(String? a, String? b) {
    pairLidPhone(_asLid(a) ?? _asLid(b), _asPhone(a) ?? _asPhone(b));
  }

  void pairLidPhone(String? lidRaw, String? phoneRaw) {
    final lid = _asLid(lidRaw, bareOk: true);
    final phone = _asPhone(phoneRaw);
    if (lid == null || phone == null) return;
    lidToPhone.putIfAbsent(lid, () => phone);
    phoneToLid.putIfAbsent(phone, () => lid);
  }

  String chatJid(String raw) {
    if (raw.endsWith('@g.us') || raw.endsWith('@s.whatsapp.net')) return raw;
    final lid = _asLid(raw);
    if (lid != null) return lidToPhone[lid] ?? raw;
    return raw;
  }

  String? nameFor(String jid, String? partner) {
    final trimmed = partner?.trim();
    if (trimmed != null && trimmed.isNotEmpty) return trimmed;
    return names[jid] ??
        names[phoneToLid[jid] ?? ''] ??
        names[lidToPhone[jid] ?? ''];
  }

  void _readLid(Database db) {
    final tables = {
      for (final r in db.select(
        "SELECT name FROM sqlite_master WHERE type='table'",
      ))
        r['name'] as String,
    };
    if (tables.contains('ZWAPHONENUMBERLIDPAIR')) {
      final cols = {
        for (final r in db.select('PRAGMA table_info(ZWAPHONENUMBERLIDPAIR)'))
          r['name'] as String,
      };
      if (cols.contains('ZLID') && cols.contains('ZPHONENUMBER')) {
        for (final row in db.select(
          'SELECT ZLID, ZPHONENUMBER FROM ZWAPHONENUMBERLIDPAIR',
        )) {
          pairLidPhone(row['ZLID'] as String?, row['ZPHONENUMBER'] as String?);
        }
      }
    }
    if (tables.contains('ZWAZACCOUNT')) {
      final cols = {
        for (final r in db.select('PRAGMA table_info(ZWAZACCOUNT)'))
          r['name'] as String,
      };
      if (cols.contains('ZIDENTIFIER') && cols.contains('ZPHONENUMBER')) {
        for (final row in db.select(
          'SELECT ZIDENTIFIER, ZPHONENUMBER'
          '${cols.contains('ZDISPLAYNAME') ? ', ZDISPLAYNAME' : ''}'
          ' FROM ZWAZACCOUNT',
        )) {
          pairLidPhone(
            row['ZIDENTIFIER'] as String?,
            row['ZPHONENUMBER'] as String?,
          );
          final name = cols.contains('ZDISPLAYNAME')
              ? (row['ZDISPLAYNAME'] as String?)?.trim()
              : null;
          if (name != null && name.isNotEmpty) {
            final phone = _asPhone(row['ZPHONENUMBER'] as String?);
            final lid = _asLid(row['ZIDENTIFIER'] as String?);
            if (phone != null) names.putIfAbsent(phone, () => name);
            if (lid != null) names.putIfAbsent(lid, () => name);
          }
        }
      }
    }
    if (tables.contains('ZWALIDPROPERTIES')) {
      final cols = {
        for (final r in db.select('PRAGMA table_info(ZWALIDPROPERTIES)'))
          r['name'] as String,
      };
      if (cols.contains('ZLID') && cols.contains('ZDISPLAYNAME')) {
        for (final row in db.select(
          'SELECT ZLID, ZDISPLAYNAME FROM ZWALIDPROPERTIES',
        )) {
          final lid = _asLid(row['ZLID'] as String?, bareOk: true);
          final name = (row['ZDISPLAYNAME'] as String?)?.trim();
          if (lid != null && name != null && name.isNotEmpty) {
            names.putIfAbsent(lid, () => name);
          }
        }
      }
    }
  }

  void _readContacts(Database db) {
    final tables = {
      for (final r in db.select(
        "SELECT name FROM sqlite_master WHERE type='table'",
      ))
        r['name'] as String,
    };
    if (!tables.contains('ZWAADDRESSBOOKCONTACT')) return;
    final cols = {
      for (final r in db.select('PRAGMA table_info(ZWAADDRESSBOOKCONTACT)'))
        r['name'] as String,
    };
    final select = [
      if (cols.contains('ZWHATSAPPID')) 'ZWHATSAPPID',
      if (cols.contains('ZLID')) 'ZLID',
      if (cols.contains('ZPHONENUMBER')) 'ZPHONENUMBER',
      if (cols.contains('ZFULLNAME')) 'ZFULLNAME',
    ];
    if (select.isEmpty) return;
    for (final row in db.select(
      'SELECT ${select.join(', ')} FROM ZWAADDRESSBOOKCONTACT',
    )) {
      final wa = cols.contains('ZWHATSAPPID')
          ? row['ZWHATSAPPID'] as String?
          : null;
      final lid = cols.contains('ZLID') ? row['ZLID'] as String? : null;
      final phone = cols.contains('ZPHONENUMBER')
          ? row['ZPHONENUMBER'] as String?
          : null;
      pair(wa, lid);
      pair(wa, phone);
      pairLidPhone(lid, phone);
      pairLidPhone(wa, phone);
      final name = cols.contains('ZFULLNAME')
          ? (row['ZFULLNAME'] as String?)?.trim()
          : null;
      if (name == null || name.isEmpty) continue;
      for (final jid in [
        _asPhone(wa),
        _asPhone(phone),
        _asLid(lid, bareOk: true),
        _asLid(wa),
      ]) {
        if (jid != null) names.putIfAbsent(jid, () => name);
      }
    }
  }

  static String? _asLid(String? raw, {bool bareOk = false}) {
    if (raw == null) return null;
    final s = raw.trim();
    if (s.isEmpty) return null;
    if (s.endsWith('@lid')) return s;
    if (s.endsWith('@lid.status')) return null;
    if (bareOk && !s.contains('@') && RegExp(r'^\d{6,}$').hasMatch(s)) {
      return '$s@lid';
    }
    return null;
  }

  static String? _asPhone(String? raw) {
    if (raw == null) return null;
    final s = raw.trim();
    if (s.isEmpty) return null;
    if (s.endsWith('@s.whatsapp.net')) return s;
    if (s.contains('@')) return null;
    final digits = s.replaceAll(RegExp(r'\D'), '');
    if (digits.length >= 6) return '$digits@s.whatsapp.net';
    return null;
  }
}

class _IosMedia {
  const _IosMedia({this.path, this.size, this.name, this.duration});

  final String? path;
  final int? size;
  final String? name;
  final int? duration;
}
