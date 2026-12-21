import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hk_ipsw_manager/services/whatsapp/wa_android_restore.dart';
import 'package:hk_ipsw_manager/services/whatsapp/wa_android_writer.dart';
import 'package:hk_ipsw_manager/services/whatsapp/wa_crypt.dart';
import 'package:hk_ipsw_manager/services/whatsapp/wa_ios_reader.dart';
import 'package:hk_ipsw_manager/services/whatsapp/wa_parser.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

/// The core tables of a current Android msgstore.db (schema as WhatsApp 2.26
/// creates it), with one chat already on the phone.
void _createAndroidStore(String path) {
  final db = sqlite3.open(path);
  db.execute('''
    CREATE TABLE jid(_id INTEGER PRIMARY KEY AUTOINCREMENT,user TEXT NOT NULL,
      server TEXT NOT NULL,agent INTEGER,device INTEGER,type INTEGER,
      raw_string TEXT);
    CREATE TABLE chat(_id INTEGER PRIMARY KEY AUTOINCREMENT,
      jid_row_id INTEGER UNIQUE,hidden INTEGER,subject TEXT,
      created_timestamp INTEGER,display_message_row_id INTEGER,
      last_message_row_id INTEGER,last_read_message_row_id INTEGER,
      archived INTEGER,sort_timestamp INTEGER,
      unseen_important_message_count INTEGER NOT NULL DEFAULT 0,
      group_type INTEGER NOT NULL DEFAULT 0,last_message_sort_id INTEGER,
      display_message_sort_id INTEGER);
    CREATE TABLE message(_id INTEGER PRIMARY KEY AUTOINCREMENT,
      chat_row_id INTEGER NOT NULL,from_me INTEGER NOT NULL,
      key_id TEXT NOT NULL,sender_jid_row_id INTEGER,status INTEGER,
      broadcast INTEGER,recipient_count INTEGER,origination_flags INTEGER,
      origin INTEGER,timestamp INTEGER,received_timestamp INTEGER,
      receipt_server_timestamp INTEGER,message_type INTEGER,text_data TEXT,
      starred INTEGER,lookup_tables INTEGER,
      sort_id INTEGER NOT NULL DEFAULT 0);
    CREATE UNIQUE INDEX message_key ON message(chat_row_id, from_me, key_id);
    CREATE TABLE message_media(message_row_id INTEGER PRIMARY KEY,
      chat_row_id INTEGER,transferred INTEGER,file_path TEXT,
      file_size INTEGER,mime_type TEXT,media_name TEXT,
      media_duration INTEGER,media_caption TEXT,file_length INTEGER);
    INSERT INTO jid VALUES (1,'15551234567','s.whatsapp.net',0,0,0,
      '15551234567@s.whatsapp.net');
    INSERT INTO chat (_id,jid_row_id,hidden,sort_timestamp) VALUES (1,1,0,0);
    INSERT INTO message (_id,chat_row_id,from_me,key_id,timestamp,
      message_type,text_data,sort_id)
      VALUES (1,1,0,'ANDROID1',1800000000000,0,'newest, on Android',1);
  ''');
  db.close();
}

/// A minimal crypt15 header ({3: {1: iv}}) + body, as WhatsApp writes it.
Uint8List _template(Uint8List db, WaBackupKey key) {
  final stub = Uint8List.fromList([
    5,
    0x1A,
    18,
    0x0A,
    16,
    ...List.filled(16, 7),
  ]);
  // Build a valid file by encrypting through our own writer from a stub
  // header (with the IV field in place).
  final header = Uint8List.fromList([stub.length - 1 + 16, ...stub.sublist(1)]);
  return encryptWhatsAppDb(
    db,
    key,
    Uint8List.fromList([...header, ...List.filled(48, 0)]),
  );
}

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('hk_wa_to_android_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  final iphone = WaIosReader.readFile('test/fixtures/wa_chatstorage.sqlite');

  test('iPhone chats go into the Android database, in date order', () {
    final path = p.join(tmp.path, 'msgstore.db');
    _createAndroidStore(path);
    final r = WaAndroidWriter.importFile(path, iphone);
    expect(r.chatsMerged, 1); // Alice's chat already on the phone
    expect(r.chatsCreated, 1); // the group
    expect(r.messagesAdded, greaterThan(0));

    final back = WaParser.parseFile(path);
    final alice = back.messagesFor('15551234567@s.whatsapp.net');
    expect(alice.map((m) => m.text), [
      'Hello from Alice',
      'Reply from me',
      'newest, on Android',
    ]);
    final db = sqlite3.open(path, mode: OpenMode.readOnly);
    // sort_id follows the dates, newest last.
    final order = db.select(
      'SELECT text_data FROM message WHERE chat_row_id=1 ORDER BY sort_id',
    );
    expect(order.last['text_data'], 'newest, on Android');
    final chat = db.select('SELECT last_message_row_id FROM chat WHERE _id=1');
    expect(chat.first['last_message_row_id'], 1);
    db.close();

    // Again: nothing doubles.
    expect(WaAndroidWriter.importFile(path, iphone).messagesAdded, 0);
  });

  test('document titles with newlines and long captions become safe file names', () {
    final path = p.join(tmp.path, 'msgstore.db');
    _createAndroidStore(path);
    final doc = File(p.join(tmp.path, 'blob'))
      ..writeAsBytesSync(List.filled(32, 7));
    const title =
        '‏_القرار لك عند تبادل الرسائل مع الأنشطة التجارية 📩_‏\n'
        '‏ما عليك سوى الضغط على أيقونة الإعجاب أو عدم الإعجاب أسفل العروض والإعلامات لمشاركة مدى اهتمامك. سترى المزيد من الأشياء التي تلائم اهتماماتك، وتحدّ من الأشياء التي لا تلائمها.‏';
    final archive = WaArchive(
      chats: const [
        WaChat(
          jid: '15550001111@s.whatsapp.net',
          name: 'Docs',
          isGroup: false,
          messageCount: 1,
        ),
      ],
      messages: [
        WaMessage(
          chatJid: '15550001111@s.whatsapp.net',
          fromMe: false,
          timestampMs: 1700000000000,
          kind: WaMediaKind.document,
          mediaName: title,
          mediaPath: 'Message/Media/blob',
          keyId: 'DOC1',
        ),
      ],
    );
    final r = WaAndroidWriter.importFile(path, archive, media: (_) => doc.path);
    expect(r.mediaFiles, hasLength(1));
    final rel = r.mediaFiles.single.relativePath;
    expect(rel, startsWith('Media/WhatsApp Documents/'));
    expect(rel.contains('\n'), isFalse);
    expect(rel.split('/').last.length, lessThanOrEqualTo(100));
    final staged = File(p.joinAll([tmp.path, 'out', ...rel.split('/')]))
      ..parent.createSync(recursive: true);
    File(r.mediaFiles.single.localPath).copySync(staged.path);
    expect(staged.existsSync(), isTrue);

    final db = sqlite3.open(path, mode: OpenMode.readOnly);
    final row = db
        .select('SELECT file_path, media_name FROM message_media')
        .single;
    expect(row['file_path'], rel);
    expect(row['media_name'], title);
    db.close();
  });

  test('LID mapping keeps contact names and writes jid_map', () {
    final path = p.join(tmp.path, 'msgstore.db');
    createTemplateMsgstore(path);
    final archive = WaArchive(
      chats: const [
        WaChat(
          jid: '15550001111@s.whatsapp.net',
          name: 'Samira',
          isGroup: false,
          messageCount: 1,
        ),
      ],
      messages: const [
        WaMessage(
          chatJid: '15550001111@s.whatsapp.net',
          fromMe: false,
          timestampMs: 1700000000000,
          kind: WaMediaKind.none,
          text: 'hello',
          keyId: 'LID1',
        ),
      ],
      phoneToLid: const {'15550001111@s.whatsapp.net': '111@lid'},
    );
    WaAndroidWriter.importFile(path, archive);
    final db = sqlite3.open(path, mode: OpenMode.readOnly);
    final chat = db
        .select(
          'SELECT j.raw_string, c.subject FROM chat c JOIN jid j ON j._id=c.jid_row_id',
        )
        .single;
    expect(chat['raw_string'], '111@lid');
    expect(chat['subject'], 'Samira');
    final map = db
        .select(
          'SELECT lid.raw_string AS lid, pn.raw_string AS pn FROM jid_map m '
          'JOIN jid lid ON lid._id=m.lid_row_id '
          'JOIN jid pn ON pn._id=m.jid_row_id',
        )
        .single;
    expect(map['lid'], '111@lid');
    expect(map['pn'], '15550001111@s.whatsapp.net');
    final name = db.select('SELECT display_name FROM lid_display_name').single;
    expect(name['display_name'], 'Samira');
    db.close();
  });

  test('hashed iPhone documents restore with their original filename', () {
    final backup = Directory(p.join(tmp.path, 'UDID'))..createSync();
    File(p.join(backup.path, 'Info.plist')).writeAsStringSync(
      '<?xml version="1.0"?><plist version="1.0"><dict></dict></plist>',
    );
    File(p.join(backup.path, 'Manifest.plist')).writeAsStringSync(
      '<?xml version="1.0"?><plist version="1.0"><dict>'
      '<key>IsEncrypted</key><false/></dict></plist>',
    );
    const domain = 'AppDomainGroup-group.net.whatsapp.WhatsApp.shared';
    const dbId = '7c7fba66680ef796b916b067077cc246adacf01d';
    const lidId = 'e794f6ffcc3c222535f47684a63d5178da3c4500';
    const pdfId = 'aa00000000000000000000000000000000000001';
    final chat = sqlite3.open(
      (File(p.join(backup.path, '7c', dbId))..parent.createSync()).path,
    );
    chat.execute('''
      CREATE TABLE ZWACHATSESSION(Z_PK INTEGER PRIMARY KEY, ZCONTACTJID TEXT,
        ZCONTACTIDENTIFIER TEXT, ZPARTNERNAME TEXT, ZSESSIONTYPE INTEGER);
      CREATE TABLE ZWAMESSAGE(Z_PK INTEGER PRIMARY KEY, ZCHATSESSION INTEGER,
        ZMEDIAITEM INTEGER, ZISFROMME INTEGER, ZMESSAGETYPE INTEGER,
        ZMESSAGEDATE REAL, ZTEXT TEXT, ZSTANZAID TEXT, ZFLAGS INTEGER);
      CREATE TABLE ZWAMEDIAITEM(Z_PK INTEGER PRIMARY KEY, ZMESSAGE INTEGER,
        ZMEDIALOCALPATH TEXT, ZFILESIZE INTEGER, ZTITLE TEXT);
      INSERT INTO ZWACHATSESSION VALUES
        (1,'15550001111@s.whatsapp.net','111@lid','Samira',0);
      INSERT INTO ZWAMESSAGE VALUES
        (1,1,1,0,8,721692800,'notes.pdf','DOC1',0);
      INSERT INTO ZWAMEDIAITEM VALUES
        (1,1,'Media/15550001111@s.whatsapp.net/a/b/uuid.pdf',4,NULL);
    ''');
    chat.close();
    File(p.join(backup.path, 'aa', pdfId))
      ..parent.createSync()
      ..writeAsBytesSync([1, 2, 3, 4]);
    final lid = sqlite3.open(
      (File(p.join(backup.path, 'e7', lidId))..parent.createSync()).path,
    );
    lid.execute(
      'CREATE TABLE ZWAZACCOUNT(ZIDENTIFIER TEXT, ZPHONENUMBER TEXT, '
      'ZDISPLAYNAME TEXT)',
    );
    lid.execute(
      "INSERT INTO ZWAZACCOUNT VALUES('111@lid','15550001111','Samira')",
    );
    lid.close();
    final m = sqlite3.open(p.join(backup.path, 'Manifest.db'));
    m.execute(
      'CREATE TABLE Files(fileID TEXT PRIMARY KEY, domain TEXT, '
      'relativePath TEXT, flags INTEGER, file BLOB)',
    );
    m.execute('INSERT INTO Files VALUES(?,?,?,1,NULL)', [
      dbId,
      domain,
      'ChatStorage.sqlite',
    ]);
    m.execute('INSERT INTO Files VALUES(?,?,?,1,NULL)', [
      lidId,
      domain,
      'LID.sqlite',
    ]);
    m.execute('INSERT INTO Files VALUES(?,?,?,1,NULL)', [
      pdfId,
      domain,
      'Message/Media/15550001111@s.whatsapp.net/a/b/uuid.pdf',
    ]);
    m.close();

    final pkg = WaAndroidRestore.prepare(
      iphoneBackupDir: backup.path,
      outDir: p.join(tmp.path, 'out'),
      appVersion: '2.26.41.7',
      jidSuffix: '11',
    );
    expect(pkg.result.mediaMissing, 0);
    expect(pkg.result.mediaFiles, hasLength(1));
    expect(pkg.result.mediaFiles.single.relativePath, contains('notes.pdf'));
    final staged = File(
      p.joinAll([
        tmp.path,
        'out',
        ...pkg.result.mediaFiles.single.relativePath.split('/'),
      ]),
    );
    expect(staged.readAsBytesSync(), [1, 2, 3, 4]);

    final zero = WaBackupKey.fromKeyFile(
      Uint8List.fromList(waZeroKeyHex.codeUnits),
    );
    final plain = decryptWhatsAppDb(
      File(pkg.crypt15Path).readAsBytesSync(),
      zero,
    );
    final check = File(p.join(tmp.path, 'doc.db'))..writeAsBytesSync(plain);
    final db = sqlite3.open(check.path, mode: OpenMode.readOnly);
    final media = db
        .select('SELECT mime_type, media_name, file_path FROM message_media')
        .single;
    expect(media['mime_type'], 'application/pdf');
    expect(media['media_name'], 'notes.pdf');
    final msg = db.select(
      'SELECT message_type, text_data FROM message WHERE key_id=?',
      ['DOC1'],
    ).single;
    expect(msg['message_type'], 9);
    expect(msg['text_data'], isNot(contains('Document')));
    db.close();
  });

  test('empty iPhone chats do not abort the Android import', () {
    final path = p.join(tmp.path, 'msgstore.db');
    _createAndroidStore(path);
    final archive = WaArchive(
      chats: [
        ...iphone.chats,
        const WaChat(
          jid: '15550009999@s.whatsapp.net',
          name: 'Empty',
          isGroup: false,
          messageCount: 0,
        ),
      ],
      messages: iphone.messages,
    );
    final r = WaAndroidWriter.importFile(path, archive);
    expect(r.messagesAdded, greaterThan(0));
    expect(r.chatsCreated, 2); // the group, plus the empty chat
    expect(
      WaParser.parseFile(path).chats
          .any((c) => c.jid == '15550009999@s.whatsapp.net'),
      isTrue,
    );
  });

  test('full package: decrypt, merge, re-encrypt, stage media', () {
    // iPhone backup with the WhatsApp database and one photo.
    final backup = Directory(p.join(tmp.path, 'UDID'))..createSync();
    File(p.join(backup.path, 'Info.plist')).writeAsStringSync(
      '<?xml version="1.0"?><plist version="1.0"><dict></dict></plist>',
    );
    File(p.join(backup.path, 'Manifest.plist')).writeAsStringSync(
      '<?xml version="1.0"?><plist version="1.0"><dict>'
      '<key>IsEncrypted</key><false/></dict></plist>',
    );
    const domain = 'AppDomainGroup-group.net.whatsapp.WhatsApp.shared';
    const dbId = '7c7fba66680ef796b916b067077cc246adacf01d';
    const photoId = 'ab00000000000000000000000000000000000001';
    File('test/fixtures/wa_chatstorage.sqlite').copySync(
      (File(p.join(backup.path, '7c', dbId))..parent.createSync()).path,
    );
    final photo = File(p.join(backup.path, 'ab', photoId))
      ..parent.createSync()
      ..writeAsBytesSync(List.filled(321, 9));
    final m = sqlite3.open(p.join(backup.path, 'Manifest.db'));
    m.execute(
      'CREATE TABLE Files(fileID TEXT PRIMARY KEY, domain TEXT, '
      'relativePath TEXT, flags INTEGER, file BLOB)',
    );
    m.execute('INSERT INTO Files VALUES(?,?,?,1,NULL)', [
      dbId,
      domain,
      'ChatStorage.sqlite',
    ]);
    m.execute('INSERT INTO Files VALUES(?,?,?,1,NULL)', [
      photoId,
      domain,
      'Message/Media/photo.jpg',
    ]);
    m.close();

    // The Android phone's own encrypted backup.
    const keyHex =
        '00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff';
    final key = WaBackupKey.fromKeyFile(Uint8List.fromList(keyHex.codeUnits));
    final androidDb = p.join(tmp.path, 'android.db');
    _createAndroidStore(androidDb);
    final crypt = File(p.join(tmp.path, 'msgstore.db.crypt15'))
      ..writeAsBytesSync(_template(File(androidDb).readAsBytesSync(), key));

    final pkg = WaAndroidRestore.prepare(
      iphoneBackupDir: backup.path,
      outDir: p.join(tmp.path, 'out'),
      appVersion: '2.26.41.7',
      jidSuffix: '03',
      baseCrypt15Path: crypt.path,
      baseKeyHex: keyHex,
    );
    expect(pkg.result.mediaFiles, hasLength(1));
    expect(pkg.result.mediaMissing, 0);
    final rel = pkg.result.mediaFiles.single.relativePath;
    expect(rel, startsWith('Media/WhatsApp Images/'));
    final staged = File(p.joinAll([tmp.path, 'out', ...rel.split('/')]));
    expect(staged.readAsBytesSync(), photo.readAsBytesSync());

    // The new backup opens with the same key and holds both phones' chats.
    // Encrypted with the all-zeros key the user types on the phone.
    final zero = WaBackupKey.fromKeyFile(
      Uint8List.fromList(waZeroKeyHex.codeUnits),
    );
    final plain = decryptWhatsAppDb(
      File(pkg.crypt15Path).readAsBytesSync(),
      zero,
    );
    final check = File(p.join(tmp.path, 'check.db'))..writeAsBytesSync(plain);
    final merged = WaParser.parseFile(check.path);
    final texts = merged.messages.map((m) => m.text).toList();
    expect(texts, contains('Hello from Alice'));
    expect(texts, contains('newest, on Android'));
    final img = merged.messages.singleWhere((m) => m.kind == WaMediaKind.image);
    expect(img.mediaPath, rel);
  });

  test('without the phone backup: built-in WhatsApp template + zero key', () {
    final backup = _iphoneBackup(tmp);
    final pkg = WaAndroidRestore.prepare(
      iphoneBackupDir: backup,
      outDir: p.join(tmp.path, 'out'),
      appVersion: '2.26.41.7',
      jidSuffix: '42',
    );
    final enc = File(pkg.crypt15Path).readAsBytesSync();
    final zero = WaBackupKey.fromKeyFile(
      Uint8List.fromList(waZeroKeyHex.codeUnits),
    );
    final plain = decryptWhatsAppDb(enc, zero);
    final check = File(p.join(tmp.path, 'c.db'))..writeAsBytesSync(plain);
    final a = WaParser.parseFile(check.path);
    expect(a.messages.map((m) => m.text), contains('Hello from Alice'));
    expect(a.chats.any((c) => c.name == 'Family Group'), isTrue);
    // The template is WhatsApp's full schema, not just the core tables.
    final db = sqlite3.open(check.path, mode: OpenMode.readOnly);
    final tables =
        db
                .select(
                  "SELECT COUNT(*) c FROM sqlite_master WHERE type='table'",
                )
                .first['c']
            as int;
    expect(tables, greaterThan(250));
    db.close();
    // Header carries the app version and the number's last two digits.
    final header = String.fromCharCodes(enc.sublist(0, 160));
    expect(header, contains('2.26.41.7'));
    expect(header, contains('42'));
  });

  test('crypt15 header from scratch matches the wa-crypt-tools layout', () {
    final h = buildCrypt15Header(
      appVersion: '2.24.12.79',
      jidSuffix: '03',
      iv: Uint8List(16),
    );
    // Same size as the header Dr.Fone wrote for 2.24.12.79 (130 bytes),
    // give or take the feature list.
    expect(h.length, inInclusiveRange(120, 142));
    final start = h[0] & 0x80 == 0 ? 1 : 2; // varint length prefix
    expect(h[start], 0x08); // field 1 varint
    expect(h[start + 1], 0x01); // key_type_deprecated = 1
    expect(h.sublist(h.length - 2), [0x30, 0x03]); // key_type_new = 3
  });
}

/// A minimal iPhone backup with the WhatsApp fixture database.
String _iphoneBackup(Directory tmp) {
  final backup = Directory(p.join(tmp.path, 'UDID2'))..createSync();
  File(p.join(backup.path, 'Info.plist')).writeAsStringSync(
    '<?xml version="1.0"?><plist version="1.0"><dict></dict></plist>',
  );
  File(p.join(backup.path, 'Manifest.plist')).writeAsStringSync(
    '<?xml version="1.0"?><plist version="1.0"><dict>'
    '<key>IsEncrypted</key><false/></dict></plist>',
  );
  const dbId = '7c7fba66680ef796b916b067077cc246adacf01d';
  File(
    'test/fixtures/wa_chatstorage.sqlite',
  ).copySync((File(p.join(backup.path, '7c', dbId))..parent.createSync()).path);
  final m = sqlite3.open(p.join(backup.path, 'Manifest.db'));
  m.execute(
    'CREATE TABLE Files(fileID TEXT PRIMARY KEY, domain TEXT, '
    'relativePath TEXT, flags INTEGER, file BLOB)',
  );
  m.execute('INSERT INTO Files VALUES(?,?,?,1,NULL)', [
    dbId,
    'AppDomainGroup-group.net.whatsapp.WhatsApp.shared',
    'ChatStorage.sqlite',
  ]);
  m.close();
  return backup.path;
}
