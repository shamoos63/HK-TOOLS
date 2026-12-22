import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:sqlite3/sqlite3.dart';

import 'wa_parser.dart';
import '../../core/l10n/l10n.dart';

/// Result of [WaIosWriter.import].
class WaIosImportResult {
  const WaIosImportResult({
    required this.chatsCreated,
    required this.chatsMerged,
    required this.messagesAdded,
    required this.messagesSkipped,
    this.mediaFiles = const [],
    this.mediaMissing = 0,
    this.callsAdded = 0,
  });

  final int chatsCreated;
  final int chatsMerged;
  final int messagesAdded;

  /// Already present (same message id), or empty system events.
  final int messagesSkipped;

  /// Media files to place in the iPhone backup (one per media message).
  final List<WaIosMediaFile> mediaFiles;

  /// Media messages whose file wasn't on the Android phone (never downloaded,
  /// or deleted); these arrive as a labelled text message.
  final int mediaMissing;

  /// Calls added to the iPhone's call history.
  final int callsAdded;

  WaIosImportResult withCalls(int calls) => WaIosImportResult(
    chatsCreated: chatsCreated,
    chatsMerged: chatsMerged,
    messagesAdded: messagesAdded,
    messagesSkipped: messagesSkipped,
    mediaFiles: mediaFiles,
    mediaMissing: mediaMissing,
    callsAdded: calls,
  );
}

/// A media file to copy into the iPhone backup.
class WaIosMediaFile {
  const WaIosMediaFile({
    this.localPath,
    this.bytes,
    required this.relativePath,
    required this.size,
  }) : assert(localPath != null || bytes != null);

  /// The file pulled from the Android phone…
  final String? localPath;

  /// …or the content itself (thumbnails).
  final Uint8List? bytes;

  /// Path inside WhatsApp's shared container on the iPhone
  /// (`Message/Media/<jid>/x/y/<id>.<ext>`).
  final String relativePath;
  final int size;
}

/// Local file for a media message, or `null` when it isn't available.
typedef WaMediaResolver = String? Function(WaMessage message);

/// Writes chats read from an Android `msgstore.db` ([WaArchive]) into an iOS
/// WhatsApp `ChatStorage.sqlite` (Core Data store).
///
/// The target should be the iPhone's own `ChatStorage.sqlite`, taken from a
/// fresh backup with WhatsApp already registered, so the schema matches the
/// installed WhatsApp exactly. Rows are inserted the way Core Data would
/// (`Z_PK`, `Z_ENT`, `Z_OPT`, `Z_PRIMARYKEY.Z_MAX`), and only into columns
/// the store actually has, so it tolerates schema changes between versions.
///
/// Field values follow the proven open-source importer (watoi): sent messages
/// get status 5 (delivered) and `toJID`, received ones `fromJID`; the Android
/// `key_id` becomes `stanzaID`. Photos, videos, GIFs, voice notes, audio and
/// documents become real media messages (a `ZWAMEDIAITEM` pointing at
/// `Message/Media/…`, the folder iOS WhatsApp reads `ZMEDIALOCALPATH` from)
/// when [WaMediaResolver] finds the file; otherwise, and for stickers,
/// contacts and locations, a labelled text placeholder.
abstract final class WaIosWriter {
  static const _appleEpoch = 978307200;

  static WaIosImportResult importFile(
    String chatStoragePath,
    WaArchive a, {
    WaMediaResolver? media,
  }) {
    final db = sqlite3.open(chatStoragePath);
    try {
      // A single self-contained file: no WAL left behind next to it.
      db.execute('PRAGMA journal_mode=DELETE');
      return import(db, a, media: media);
    } finally {
      db.close();
    }
  }

  static WaIosImportResult import(
    Database db,
    WaArchive archive, {
    WaMediaResolver? media,
  }) {
    final s = _Store(db);
    final WaIosImportResult r;
    db.execute('BEGIN');
    try {
      r = _import(s, archive, media);
      s.saveMax();
      db.execute('COMMIT');
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    }
    // A corrupt or inconsistent store makes WhatsApp show "trouble reading
    // your chat history"; catch it here, before anything is sent to the phone.
    _verify(db);
    return r;
  }

  /// Fails if the merged store would not open cleanly in WhatsApp: a damaged
  /// SQLite file, or a Core Data relationship pointing at a missing row.
  static void _verify(Database db) {
    final check = db.select('PRAGMA integrity_check');
    final ok = check.length == 1 && check.first.values.first == 'ok';
    if (!ok) {
      throw WaParseException(
        tr(
          'The chat database failed its integrity check after the merge. Nothing was sent to the iPhone — please try again.',
        ),
      );
    }
    int dangling(String sql) {
      try {
        return db.select(sql).first['c'] as int;
      } on SqliteException {
        return 0; // The table or column isn't in this WhatsApp version.
      }
    }

    final broken =
        dangling(
          'SELECT COUNT(*) c FROM ZWAMESSAGE WHERE ZCHATSESSION IS NOT NULL '
          'AND ZCHATSESSION NOT IN (SELECT Z_PK FROM ZWACHATSESSION)',
        ) +
        dangling(
          'SELECT COUNT(*) c FROM ZWAMESSAGE WHERE ZMEDIAITEM IS NOT NULL '
          'AND ZMEDIAITEM NOT IN (SELECT Z_PK FROM ZWAMEDIAITEM)',
        ) +
        dangling(
          'SELECT COUNT(*) c FROM ZWAMEDIAITEM WHERE ZMESSAGE IS NOT NULL '
          'AND ZMESSAGE NOT IN (SELECT Z_PK FROM ZWAMESSAGE)',
        );
    if (broken > 0) {
      throw WaParseException(
        tr(
          'The merged chats came out inconsistent. Nothing was sent to the iPhone — please try again.',
        ),
      );
    }
  }

  static WaIosImportResult _import(
    _Store s,
    WaArchive archive,
    WaMediaResolver? resolve,
  ) {
    var created = 0, merged = 0, added = 0, skipped = 0, missing = 0;
    final files = <WaIosMediaFile>[];
    final canMedia = s.has('ZWAMEDIAITEM');

    final byChat = <String, List<WaMessage>>{};
    for (final m in archive.messages) {
      byChat.putIfAbsent(m.chatJid, () => []).add(m);
    }

    for (final chat in archive.chats) {
      final jid = chat.jid;
      if (jid.isEmpty || jid.endsWith('@broadcast') || jid == 'status') {
        continue;
      }
      final msgs = [...?byChat[jid]]
        ..sort((a, b) => a.timestampMs.compareTo(b.timestampMs));
      final isGroup = chat.isGroup || jid.endsWith('@g.us');
      // Current WhatsApp keys a one-to-one chat by the contact's privacy id.
      // The phone number stays in ZCONTACTIDENTIFIER so the chat still matches
      // the address book. Groups stay on their @g.us id.
      final lid = isGroup
          ? null
          : (jid.endsWith('@lid') ? jid : archive.phoneToLid[jid]);
      final sessionJid = lid ?? jid;
      final phoneJid = jid.endsWith('@s.whatsapp.net') ? jid : null;

      // ── chat session ──
      var sessionPk = s.existingSession(sessionJid, phoneJid: phoneJid);
      if (sessionPk != null) {
        s.hideEmptyDuplicates(sessionPk, sessionJid, phoneJid);
      }
      if (sessionPk == null) {
        sessionPk = s.insert('ZWACHATSESSION', 'WAChatSession', {
          'ZCONTACTJID': sessionJid,
          'ZCONTACTIDENTIFIER': ?phoneJid,
          'ZPARTNERNAME': chat.name.isNotEmpty
              ? chat.name
              : (phoneJid ?? sessionJid).split('@').first,
          'ZSESSIONTYPE': isGroup ? 1 : 0,
          'ZARCHIVED': 0,
          'ZHIDDEN': 0,
          'ZREMOVED': 0,
          'ZUNREADCOUNT': 0,
          'ZFLAGS': 0,
          'ZMESSAGECOUNTER': 0,
        });
        created++;
        if (isGroup && s.has('ZWAGROUPINFO')) {
          final first = msgs.isEmpty ? null : msgs.first.timestampMs;
          final infoPk = s.insert('ZWAGROUPINFO', 'WAGroupInfo', {
            'ZCHATSESSION': sessionPk,
            'ZCREATIONDATE': first == null ? null : _apple(first),
          });
          s.update('ZWACHATSESSION', sessionPk, {'ZGROUPINFO': infoPk});
        }
      } else {
        merged++;
        // A chat restored earlier under the phone number is the same person.
        // Point it at the privacy id so WhatsApp opens this thread.
        if (lid != null) {
          s.update('ZWACHATSESSION', sessionPk, {
            'ZCONTACTJID': lid,
            'ZCONTACTIDENTIFIER': ?phoneJid,
          });
        }
      }

      // ── messages ──
      final seen = s.stanzaIds(sessionPk);
      var sort = s.maxSort(sessionPk) + 1;
      int? lastPk;
      WaMessage? last;
      final members = <String, int?>{};
      for (var i = 0; i < msgs.length; i++) {
        final m = msgs[i];
        final text = _text(m);
        if (text == null) {
          skipped++;
          continue;
        }
        final stanza = (m.keyId != null && m.keyId!.isNotEmpty)
            ? m.keyId!
            : _syntheticId(jid, m, i);
        if (!seen.add(stanza)) {
          // The message is already on the iPhone from an earlier move. A
          // retry still has to attach the photo: the earlier move may have
          // stored only a label, and skipping here is why a second move
          // reported 0 messages and 0 photos.
          skipped++;
          final existing = s.messagePk(sessionPk, stanza);
          if (existing != null &&
              _iosMediaType(m.kind) != null &&
              canMedia &&
              !s.hasMedia(existing)) {
            final local = resolve?.call(m);
            if (local == null) {
              missing++;
            } else {
              _attachMedia(
                s,
                m,
                existing,
                local,
                sessionJid,
                jid,
                stanza,
                files,
              );
            }
          } else if (existing != null && s.hasMedia(existing)) {
            final local = resolve?.call(m);
            if (local != null) {
              _copyExistingMedia(s, existing, local, files);
            }
          }
          continue;
        }
        int? memberPk;
        if (isGroup && !m.fromMe && m.sender != null && m.sender!.isNotEmpty) {
          final memberJid = archive.phoneToLid[m.sender!] ?? m.sender!;
          memberPk = members[memberJid] ??= s.groupMember(sessionPk, memberJid);
        }
        final date = _apple(m.timestampMs);
        final iosType = _iosMediaType(m.kind);
        String? local;
        if (iosType != null && canMedia) {
          local = resolve?.call(m);
          if (local == null) missing++;
        }
        final caption = m.text?.trim();
        final pk = s.insert('ZWAMESSAGE', 'WAMessage', {
          'ZCHATSESSION': sessionPk,
          'ZISFROMME': m.fromMe ? 1 : 0,
          'ZMESSAGEDATE': date,
          'ZSENTDATE': date,
          'ZTEXT': local == null ? text : null,
          'ZMESSAGETYPE': local == null ? 0 : iosType,
          if (local != null) 'ZMEDIASECTIONID': _sectionId(m.timestampMs),
          'ZMESSAGESTATUS': m.fromMe ? 5 : 0,
          'ZFROMJID': m.fromMe ? null : sessionJid,
          'ZTOJID': m.fromMe ? sessionJid : null,
          'ZSTANZAID': stanza,
          'ZGROUPMEMBER': memberPk,
          'ZSORT': sort++,
          'ZDATAITEMVERSION': 2,
          'ZFLAGS': 0,
          'ZGROUPEVENTTYPE': 0,
          'ZSPOTLIGHTSTATUS': 0,
        });
        if (local != null) {
          _attachMedia(s, m, pk, local, sessionJid, jid, stanza, files);
        }
        added++;
        lastPk = pk;
        last = m;
      }

      // ── session summary ──
      if (last != null) {
        // Android history can be older than messages already on the iPhone
        // (e.g. the test message): put the whole chat back in date order.
        final nextSort = s.renumberSort(sessionPk);
        final lastDate = _apple(last.timestampMs);
        final current = s.lastMessageDate(sessionPk);
        if (s.hasColumn('ZWAMESSAGE', 'ZLASTSESSION')) {
          final latest = s.db.select(
            'SELECT Z_PK FROM ZWAMESSAGE WHERE ZCHATSESSION = ? '
            'ORDER BY ZMESSAGEDATE DESC, Z_PK DESC LIMIT 1',
            [sessionPk],
          ).firstOrNull?['Z_PK'];
          if (latest is int) {
            s.db.execute(
              'UPDATE ZWAMESSAGE SET ZLASTSESSION = NULL WHERE ZCHATSESSION = ?',
              [sessionPk],
            );
            s.update('ZWAMESSAGE', latest, {'ZLASTSESSION': sessionPk});
          }
        }
        s.update('ZWACHATSESSION', sessionPk, {
          // WhatsApp's counter is MAX(ZSORT)+1, not the message count.
          'ZMESSAGECOUNTER': nextSort ?? sort,
          if (current == null || current <= lastDate) ...{
            'ZLASTMESSAGE': lastPk,
            'ZLASTMESSAGEDATE': lastDate,
            'ZLASTMESSAGETEXT': _text(last),
          },
        });
      }
    }
    return WaIosImportResult(
      chatsCreated: created,
      chatsMerged: merged,
      messagesAdded: added,
      messagesSkipped: skipped,
      mediaFiles: files,
      mediaMissing: missing,
    );
  }

  /// Turns a message into a real media message and queues the file for the
  /// backup. Used both for a new message and for one an earlier move left as
  /// a label.
  static void _attachMedia(
    _Store s,
    WaMessage m,
    int pk,
    String local,
    String sessionJid,
    String jid,
    String stanza,
    List<WaIosMediaFile> files,
  ) {
    final iosType = _iosMediaType(m.kind);
    if (iosType == null) return;
    // Laid out like iPhone WhatsApp's own media (seen in a real backup):
    // Media/<jid>/<u0>/<u1>/<uuid>.<ext>, a .thumb JPEG next to photos and
    // videos, the MIME type in ZVCARDSTRING and the file's SHA-256 (base64)
    // in ZVCARDNAME.
    final f = File(local);
    final ext = _ext(local, m);
    final h = crypto.sha1.convert(utf8.encode('$jid|$stanza')).toString();
    final uuid =
        '${h.substring(0, 8)}-${h.substring(8, 12)}-'
        '4${h.substring(13, 16)}-a${h.substring(17, 20)}-'
        '${h.substring(20, 32)}';
    final base = 'Media/$sessionJid/${uuid[0]}/${uuid[1]}/$uuid';
    final rel = '$base$ext';
    final size = f.lengthSync();
    final bytesForHash = f.readAsBytesSync();
    final hash =
        m.mediaHash ?? base64.encode(crypto.sha256.convert(bytesForHash).bytes);
    final caption = m.text?.trim();
    final thumb =
        m.thumbnail ??
        (m.kind == WaMediaKind.image && (ext == '.jpg' || ext == '.jpeg')
            ? bytesForHash
            : null);
    final thumbRel = thumb == null ? null : '$base.thumb';
    final itemPk = s.insert('ZWAMEDIAITEM', 'WAMediaItem', {
      'ZMESSAGE': pk,
      'ZMEDIALOCALPATH': rel,
      'ZXMPPTHUMBPATH': thumbRel,
      'ZFILESIZE': size,
      'ZMEDIAORIGIN': 0,
      'ZMOVIEDURATION': m.mediaDurationSec,
      'ZVCARDSTRING': m.mediaMime ?? _mimeFor(ext, m.kind),
      'ZVCARDNAME': hash,
      'ZTITLE': m.kind == WaMediaKind.document
          ? (m.mediaName ?? local.split(Platform.pathSeparator).last)
          : ((caption == null || caption.isEmpty) ? null : caption),
    });
    s.update('ZWAMESSAGE', pk, {
      'ZMEDIAITEM': itemPk,
      'ZMESSAGETYPE': iosType,
      'ZTEXT': null,
      'ZMEDIASECTIONID': _sectionId(m.timestampMs),
    });
    files.add(
      WaIosMediaFile(
        localPath: local,
        relativePath: 'Message/$rel',
        size: size,
      ),
    );
    if (thumb != null) {
      files.add(
        WaIosMediaFile(
          bytes: thumb,
          relativePath: 'Message/$thumbRel',
          size: thumb.length,
        ),
      );
    }
  }

  /// Queues the file for a message that already points at a media path, so a
  /// later restore still puts the photo on the phone.
  static void _copyExistingMedia(
    _Store s,
    int messagePk,
    String local,
    List<WaIosMediaFile> files,
  ) {
    final path = s.mediaPath(messagePk);
    if (path == null || path.isEmpty) return;
    final rel = path.startsWith('Message/') ? path : 'Message/$path';
    files.add(
      WaIosMediaFile(
        localPath: local,
        relativePath: rel,
        size: File(local).lengthSync(),
      ),
    );
  }

  /// iOS `ZMESSAGETYPE` for media that is moved as a real file.
  static int? _iosMediaType(WaMediaKind k) => switch (k) {
    WaMediaKind.image => 1,
    WaMediaKind.video || WaMediaKind.gif => 2,
    WaMediaKind.voice || WaMediaKind.audio => 3,
    WaMediaKind.document => 8,
    _ => null,
  };

  static String _mimeFor(String ext, WaMediaKind k) => switch (ext) {
    '.jpg' || '.jpeg' => 'image/jpeg',
    '.png' => 'image/png',
    '.webp' => 'image/webp',
    '.mp4' => 'video/mp4',
    '.3gp' => 'video/3gpp',
    '.opus' => 'audio/ogg; codecs=opus',
    '.ogg' => 'audio/ogg',
    '.m4a' => 'audio/mp4',
    '.aac' => 'audio/aac',
    '.mp3' => 'audio/mpeg',
    '.pdf' => 'application/pdf',
    _ => switch (k) {
      WaMediaKind.image => 'image/jpeg',
      WaMediaKind.video || WaMediaKind.gif => 'video/mp4',
      WaMediaKind.voice || WaMediaKind.audio => 'audio/ogg; codecs=opus',
      _ => 'application/octet-stream',
    },
  };

  /// Media-gallery bucket (year-month).
  static String _sectionId(int unixMs) {
    final d = DateTime.fromMillisecondsSinceEpoch(unixMs, isUtc: true);
    return '${d.year}-${d.month.toString().padLeft(2, '0')}';
  }

  static String _ext(String local, WaMessage m) {
    final name = local.split(RegExp(r'[\\/]')).last;
    final dot = name.lastIndexOf('.');
    if (dot > 0 && name.length - dot <= 6) {
      return name.substring(dot).toLowerCase();
    }
    return switch (m.kind) {
      WaMediaKind.image => '.jpg',
      WaMediaKind.video || WaMediaKind.gif => '.mp4',
      WaMediaKind.voice => '.opus',
      WaMediaKind.audio => '.m4a',
      _ => '',
    };
  }

  static double _apple(int unixMs) => unixMs / 1000.0 - _appleEpoch;

  /// Text shown on the iPhone; media becomes a labelled placeholder (with the
  /// caption, if any). `null` for empty system events.
  static String? _text(WaMessage m) {
    final body = m.text?.trim();
    final label = switch (m.kind) {
      WaMediaKind.none => null,
      WaMediaKind.image => '📷 Photo',
      WaMediaKind.video => '🎥 Video',
      WaMediaKind.audio => '🎵 Audio',
      WaMediaKind.voice => '🎤 Voice message',
      WaMediaKind.document => '📄 ${m.mediaName ?? 'Document'}',
      WaMediaKind.sticker => 'Sticker',
      WaMediaKind.gif => 'GIF',
      WaMediaKind.contact => '👤 Contact',
      WaMediaKind.location => '📍 Location',
    };
    if (label == null) return (body == null || body.isEmpty) ? null : body;
    return (body == null || body.isEmpty) ? '[$label]' : '[$label] $body';
  }

  static String _syntheticId(String jid, WaMessage m, int i) {
    final h = crypto.sha1.convert(
      utf8.encode('$jid|${m.timestampMs}|${m.fromMe}|$i|${m.text}'),
    );
    return 'HK${h.toString().substring(0, 18).toUpperCase()}';
  }
}

/// Core Data bookkeeping over the raw SQLite store.
class _Store {
  _Store(this.db) {
    for (final r in db.select(
      "SELECT name FROM sqlite_master WHERE type='table' "
      "AND sql NOT LIKE 'CREATE VIRTUAL%'",
    )) {
      final t = r['name'] as String;
      _cols[t] = {
        for (final c in db.select('PRAGMA table_info("$t")'))
          c['name'] as String,
      };
    }
    if (!has('ZWAMESSAGE') || !has('ZWACHATSESSION') || !has('Z_PRIMARYKEY')) {
      throw WaParseException(
        tr('The iPhone database is not a WhatsApp ChatStorage.sqlite.'),
      );
    }
    for (final r in db.select(
      'SELECT Z_ENT, Z_NAME, Z_MAX FROM Z_PRIMARYKEY',
    )) {
      _ent[r['Z_NAME'] as String] = r['Z_ENT'] as int;
      _max[r['Z_NAME'] as String] = (r['Z_MAX'] as int?) ?? 0;
    }
  }

  final Database db;
  final _cols = <String, Set<String>>{};
  final _ent = <String, int>{};
  final _max = <String, int>{};

  bool has(String table) => _cols.containsKey(table);

  int _nextPk(String table, String entity) {
    // Z_MAX is shared across an entity hierarchy's table; never go below the
    // highest existing key either.
    final inTable =
        db.select('SELECT MAX(Z_PK) AS m FROM "$table"').first['m'] as int? ??
        0;
    final next = (_max[entity] ?? 0) > inTable
        ? _max[entity]! + 1
        : inTable + 1;
    _max[entity] = next;
    return next;
  }

  int insert(String table, String entity, Map<String, Object?> values) {
    final ent = _ent[entity];
    if (ent == null) {
      throw WaParseException(
        trf(
          'This WhatsApp version stores {0} differently; the transfer can\'t write to it.',
          [entity],
        ),
      );
    }
    final pk = _nextPk(table, entity);
    final cols = _cols[table]!;
    final row = <String, Object?>{
      'Z_PK': pk,
      'Z_ENT': ent,
      'Z_OPT': 1,
      for (final e in values.entries)
        if (cols.contains(e.key)) e.key: e.value,
    };
    db.execute(
      'INSERT INTO "$table" (${row.keys.join(', ')}) '
      'VALUES (${List.filled(row.length, '?').join(', ')})',
      row.values.toList(),
    );
    return pk;
  }

  void update(String table, int pk, Map<String, Object?> values) {
    final cols = _cols[table]!;
    final set = {
      for (final e in values.entries)
        if (cols.contains(e.key)) e.key: e.value,
    };
    if (set.isEmpty) return;
    db.execute(
      'UPDATE "$table" SET ${set.keys.map((k) => '$k = ?').join(', ')} '
      'WHERE Z_PK = ?',
      [...set.values, pk],
    );
  }

  bool hasColumn(String table, String column) =>
      _cols[table]?.contains(column) ?? false;

  /// The chat already on the iPhone for this person: by privacy id, by phone
  /// number, or by the phone number stored beside a privacy-id chat.
  /// When more than one row matches, the one that already holds messages wins
  /// so a retry does not open an empty chat and leave the history behind.
  int? existingSession(String jid, {String? phoneJid}) {
    final ids = <int>{};
    void add(String sql, String value) {
      for (final r in db.select(sql, [value])) {
        final pk = r['Z_PK'];
        if (pk is int) ids.add(pk);
      }
    }

    add('SELECT Z_PK FROM ZWACHATSESSION WHERE ZCONTACTJID = ?', jid);
    if (phoneJid != null && phoneJid != jid) {
      add('SELECT Z_PK FROM ZWACHATSESSION WHERE ZCONTACTJID = ?', phoneJid);
    }
    if (phoneJid != null && hasColumn('ZWACHATSESSION', 'ZCONTACTIDENTIFIER')) {
      add(
        'SELECT Z_PK FROM ZWACHATSESSION WHERE ZCONTACTIDENTIFIER = ?',
        phoneJid,
      );
    }
    if (ids.isEmpty) return null;
    int? best;
    var bestCount = -1;
    for (final pk in ids) {
      final n =
          db.select(
                'SELECT COUNT(*) c FROM ZWAMESSAGE WHERE ZCHATSESSION = ?',
                [pk],
              ).first['c']
              as int;
      if (n > bestCount) {
        best = pk;
        bestCount = n;
      }
    }
    return best;
  }

  /// Hides another row for the same person when that row has no messages.
  /// WhatsApp would otherwise open the empty one.
  void hideEmptyDuplicates(int keep, String jid, String? phoneJid) {
    final ids = <int>{};
    for (final r in db.select(
      'SELECT Z_PK FROM ZWACHATSESSION WHERE ZCONTACTJID = ? OR ZCONTACTJID = ?',
      [jid, phoneJid ?? jid],
    )) {
      final pk = r['Z_PK'];
      if (pk is int) ids.add(pk);
    }
    if (phoneJid != null && hasColumn('ZWACHATSESSION', 'ZCONTACTIDENTIFIER')) {
      for (final r in db.select(
        'SELECT Z_PK FROM ZWACHATSESSION WHERE ZCONTACTIDENTIFIER = ?',
        [phoneJid],
      )) {
        final pk = r['Z_PK'];
        if (pk is int) ids.add(pk);
      }
    }
    for (final pk in ids) {
      if (pk == keep) continue;
      final n =
          db.select(
                'SELECT COUNT(*) c FROM ZWAMESSAGE WHERE ZCHATSESSION = ?',
                [pk],
              ).first['c']
              as int;
      if (n > 0) continue;
      update('ZWACHATSESSION', pk, {'ZHIDDEN': 1, 'ZREMOVED': 1});
    }
  }

  int? messagePk(int session, String stanza) {
    if (!_cols['ZWAMESSAGE']!.contains('ZSTANZAID')) return null;
    return db.select(
          'SELECT Z_PK FROM ZWAMESSAGE WHERE ZCHATSESSION = ? AND ZSTANZAID = ? '
          'LIMIT 1',
          [session, stanza],
        ).firstOrNull?['Z_PK']
        as int?;
  }

  bool hasMedia(int messagePk) {
    if (!hasColumn('ZWAMESSAGE', 'ZMEDIAITEM')) return false;
    final item = db.select('SELECT ZMEDIAITEM FROM ZWAMESSAGE WHERE Z_PK = ?', [
      messagePk,
    ]).firstOrNull?['ZMEDIAITEM'];
    return item != null;
  }

  String? mediaPath(int messagePk) {
    if (!has('ZWAMEDIAITEM') || !hasColumn('ZWAMEDIAITEM', 'ZMEDIALOCALPATH')) {
      return null;
    }
    return db.select(
          'SELECT i.ZMEDIALOCALPATH p FROM ZWAMESSAGE m '
          'JOIN ZWAMEDIAITEM i ON i.Z_PK = m.ZMEDIAITEM WHERE m.Z_PK = ?',
          [messagePk],
        ).firstOrNull?['p']
        as String?;
  }

  Set<String> stanzaIds(int session) {
    if (!_cols['ZWAMESSAGE']!.contains('ZSTANZAID')) return {};
    return {
      for (final r in db.select(
        'SELECT ZSTANZAID FROM ZWAMESSAGE WHERE ZCHATSESSION = ? '
        'AND ZSTANZAID IS NOT NULL',
        [session],
      ))
        r['ZSTANZAID'] as String,
    };
  }

  int maxSort(int session) {
    if (!_cols['ZWAMESSAGE']!.contains('ZSORT')) return -1;
    return (db.select(
              'SELECT MAX(ZSORT) AS m FROM ZWAMESSAGE WHERE ZCHATSESSION = ?',
              [session],
            ).first['m']
            as int?) ??
        -1;
  }

  /// Renumbers `ZSORT` of a chat by message date, starting at 1, the way
  /// WhatsApp stores it. Returns `MAX(ZSORT)+1` for `ZMESSAGECOUNTER`, or
  /// `null` when the store has no `ZSORT`.
  int? renumberSort(int session) {
    if (!_cols['ZWAMESSAGE']!.contains('ZSORT')) return null;
    db.execute(
      'WITH r AS (SELECT Z_PK, ROW_NUMBER() OVER '
      '(ORDER BY ZMESSAGEDATE, Z_PK) AS rn FROM ZWAMESSAGE '
      'WHERE ZCHATSESSION = ?) '
      'UPDATE ZWAMESSAGE SET ZSORT = '
      '(SELECT rn FROM r WHERE r.Z_PK = ZWAMESSAGE.Z_PK) '
      'WHERE ZCHATSESSION = ?',
      [session, session],
    );
    final max =
        db.select(
              'SELECT MAX(ZSORT) AS m FROM ZWAMESSAGE WHERE ZCHATSESSION = ?',
              [session],
            ).first['m']
            as int?;
    return (max ?? 0) + 1;
  }

  double? lastMessageDate(int session) {
    if (!_cols['ZWACHATSESSION']!.contains('ZLASTMESSAGEDATE')) return null;
    return (db.select(
              'SELECT ZLASTMESSAGEDATE AS d FROM ZWACHATSESSION WHERE Z_PK = ?',
              [session],
            ).first['d']
            as num?)
        ?.toDouble();
  }

  int? groupMember(int session, String memberJid) {
    if (!has('ZWAGROUPMEMBER')) return null;
    final existing = db.select(
      'SELECT Z_PK FROM ZWAGROUPMEMBER WHERE ZCHATSESSION = ? '
      'AND ZMEMBERJID = ? LIMIT 1',
      [session, memberJid],
    ).firstOrNull;
    if (existing != null) return existing['Z_PK'] as int;
    return insert('ZWAGROUPMEMBER', 'WAGroupMember', {
      'ZCHATSESSION': session,
      'ZMEMBERJID': memberJid,
      'ZCONTACTNAME': memberJid.split('@').first,
      'ZISACTIVE': 0,
      'ZISADMIN': 0,
    });
  }

  void saveMax() {
    for (final e in _max.entries) {
      db.execute('UPDATE Z_PRIMARYKEY SET Z_MAX = ? WHERE Z_NAME = ?', [
        e.value,
        e.key,
      ]);
    }
    // Defensive: never leave an entity's Z_MAX below the largest key in its
    // table. If WhatsApp then created a row it would reuse a primary key, which
    // corrupts the Core Data store ("trouble reading your chat history").
    for (final r in db.select('SELECT Z_NAME FROM Z_PRIMARYKEY')) {
      final name = r['Z_NAME'] as String;
      final table = 'Z${name.toUpperCase()}';
      if (!has(table)) continue;
      final maxPk =
          db.select('SELECT MAX(Z_PK) AS m FROM "$table"').first['m'] as int?;
      if (maxPk == null) continue;
      db.execute(
        'UPDATE Z_PRIMARYKEY SET Z_MAX = ? WHERE Z_NAME = ? AND Z_MAX < ?',
        [maxPk, name, maxPk],
      );
    }
  }
}

/// Records Android phone-number ↔ privacy-id pairs in the iPhone's
/// `LID.sqlite`, so WhatsApp can match a restored chat to the address book.
abstract final class WaIosLidWriter {
  static int importFile(String path, Map<String, String> phoneToLid) {
    if (phoneToLid.isEmpty) return 0;
    final db = sqlite3.open(path);
    try {
      db.execute('PRAGMA journal_mode=DELETE');
      return import(db, phoneToLid);
    } finally {
      db.close();
    }
  }

  static int import(Database db, Map<String, String> phoneToLid) {
    final tables = {
      for (final r in db.select(
        "SELECT name FROM sqlite_master WHERE type='table'",
      ))
        r['name'] as String,
    };
    if (!tables.contains('Z_PRIMARYKEY')) return 0;
    var added = 0;
    db.execute('BEGIN');
    try {
      if (tables.contains('ZWAZACCOUNT')) {
        added += _accounts(db, phoneToLid);
      }
      if (tables.contains('ZWAPHONENUMBERLIDPAIR')) {
        added += _pairs(db, phoneToLid);
      }
      db.execute('COMMIT');
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    }
    return added;
  }

  static int _accounts(Database db, Map<String, String> phoneToLid) {
    final cols = {
      for (final c in db.select('PRAGMA table_info(ZWAZACCOUNT)'))
        c['name'] as String,
    };
    if (!cols.contains('ZIDENTIFIER') || !cols.contains('ZPHONENUMBER')) {
      return 0;
    }
    final ent = db
        .select(
          "SELECT Z_ENT, Z_MAX FROM Z_PRIMARYKEY WHERE Z_NAME = 'WAZAccount'",
        )
        .firstOrNull;
    if (ent == null) return 0;
    var next = (ent['Z_MAX'] as int? ?? 0) + 1;
    final known = {
      for (final r in db.select('SELECT ZIDENTIFIER FROM ZWAZACCOUNT'))
        r['ZIDENTIFIER'] as String?,
    };
    var added = 0;
    for (final e in phoneToLid.entries) {
      if (!known.add(e.value)) continue;
      final phone = e.key.split('@').first;
      db.execute(
        'INSERT INTO ZWAZACCOUNT (Z_PK, Z_ENT, Z_OPT, ZIDENTIFIER, ZPHONENUMBER) '
        'VALUES (?, ?, 1, ?, ?)',
        [next, ent['Z_ENT'], e.value, phone],
      );
      next++;
      added++;
    }
    if (added > 0) {
      db.execute(
        "UPDATE Z_PRIMARYKEY SET Z_MAX = ? WHERE Z_NAME = 'WAZAccount'",
        [next - 1],
      );
    }
    return added;
  }

  static int _pairs(Database db, Map<String, String> phoneToLid) {
    final cols = {
      for (final c in db.select('PRAGMA table_info(ZWAPHONENUMBERLIDPAIR)'))
        c['name'] as String,
    };
    if (!cols.contains('ZLID') || !cols.contains('ZPHONENUMBER')) return 0;
    final ent = db
        .select(
          "SELECT Z_ENT, Z_MAX FROM Z_PRIMARYKEY WHERE Z_NAME = 'WAPhoneNumberLIDPair'",
        )
        .firstOrNull;
    if (ent == null) return 0;
    var next = (ent['Z_MAX'] as int? ?? 0) + 1;
    final known = {
      for (final r in db.select('SELECT ZLID FROM ZWAPHONENUMBERLIDPAIR'))
        r['ZLID'] as String?,
    };
    var added = 0;
    for (final e in phoneToLid.entries) {
      if (!known.add(e.value)) continue;
      db.execute(
        'INSERT INTO ZWAPHONENUMBERLIDPAIR (Z_PK, Z_ENT, Z_OPT, ZLID, ZPHONENUMBER) '
        'VALUES (?, ?, 1, ?, ?)',
        [next, ent['Z_ENT'], e.value, e.key.split('@').first],
      );
      next++;
      added++;
    }
    if (added > 0) {
      db.execute(
        "UPDATE Z_PRIMARYKEY SET Z_MAX = ? WHERE Z_NAME = 'WAPhoneNumberLIDPair'",
        [next - 1],
      );
    }
    return added;
  }
}
