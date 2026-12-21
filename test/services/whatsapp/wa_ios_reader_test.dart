import 'package:flutter_test/flutter_test.dart';
import 'package:hk_ipsw_manager/services/whatsapp/wa_export.dart';
import 'package:hk_ipsw_manager/services/whatsapp/wa_ios_reader.dart';
import 'package:hk_ipsw_manager/services/whatsapp/wa_parser.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  test('reads iOS ChatStorage.sqlite into the shared archive model', () {
    final a = WaIosReader.readFile('test/fixtures/wa_chatstorage.sqlite');
    expect(a.chatCount, 2);
    expect(a.messageCount, 4);
    expect(a.mediaCount, 1);

    final dm = a.chats.firstWhere((c) => !c.isGroup);
    expect(dm.name, 'Alice'); // ZPARTNERNAME, not just the number
    expect(dm.jid, '15551234567@s.whatsapp.net');

    final dmMsgs = a.messagesFor(dm.jid);
    expect(dmMsgs.map((m) => m.text), ['Hello from Alice', 'Reply from me']);
    expect(dmMsgs[0].fromMe, isFalse);
    expect(dmMsgs[1].fromMe, isTrue);
    // Apple epoch → Unix: 1700000000 s.
    expect(dmMsgs[0].timestampMs, 1700000000 * 1000);

    final group = a.chats.firstWhere((c) => c.isGroup);
    expect(group.name, 'Family Group');
    final media = a.messagesFor(group.jid).firstWhere((m) => m.isMedia);
    expect(media.kind, WaMediaKind.image);
    expect(media.mediaName, 'photo.jpg');
    expect(media.mediaSize, 45678);
    // Group sender resolved via ZGROUPMEMBER → ZMEMBERJID.
    expect(media.sender, '15559990000@s.whatsapp.net');
  });

  test('iOS chats export through the same HTML/CSV path', () {
    final a = WaIosReader.readFile('test/fixtures/wa_chatstorage.sqlite');
    expect(WaExport.toHtml(a), contains('Family Group'));
    final csv = WaExport.toCsv(a);
    expect(csv, contains('"Hello from Alice"'));
    expect('\r\n'.allMatches(csv).length, a.messageCount + 1);
  });

  test('rejects a non-ChatStorage database', () {
    final db = sqlite3.openInMemory();
    db.execute('CREATE TABLE ZABC(x)');
    expect(() => WaIosReader.read(db), throwsA(isA<WaParseException>()));
    db.close();
  });

  test('LID chats resolve to phone numbers, names, and document filenames', () {
    final db = sqlite3.openInMemory();
    db.execute('''
      CREATE TABLE ZWACHATSESSION(Z_PK INTEGER PRIMARY KEY, ZCONTACTJID TEXT,
        ZCONTACTIDENTIFIER TEXT, ZPARTNERNAME TEXT, ZSESSIONTYPE INTEGER);
      CREATE TABLE ZWAMESSAGE(Z_PK INTEGER PRIMARY KEY, ZCHATSESSION INTEGER,
        ZGROUPMEMBER INTEGER, ZMEDIAITEM INTEGER, ZISFROMME INTEGER,
        ZMESSAGETYPE INTEGER, ZMESSAGEDATE REAL, ZTEXT TEXT, ZSTANZAID TEXT,
        ZFLAGS INTEGER);
      CREATE TABLE ZWAMEDIAITEM(Z_PK INTEGER PRIMARY KEY, ZMESSAGE INTEGER,
        ZMEDIALOCALPATH TEXT, ZFILESIZE INTEGER, ZTITLE TEXT,
        ZMOVIEDURATION INTEGER);
      INSERT INTO ZWACHATSESSION VALUES
        (1,'111@lid','15550001111@s.whatsapp.net','Samira',0);
      INSERT INTO ZWAMESSAGE VALUES
        (1,1,NULL,1,0,8,721692800,'notes.pdf','DOC1',0),
        (2,1,NULL,NULL,0,12,721692801,NULL,'DEL1',16777216);
      INSERT INTO ZWAMEDIAITEM VALUES
        (1,1,'Media/111@lid/a/b/uuid.pdf',1200,NULL,0);
    ''');
    final a = WaIosReader.read(db);
    db.close();

    expect(a.chats.single.jid, '15550001111@s.whatsapp.net');
    expect(a.chats.single.name, 'Samira');
    expect(a.phoneToLid['15550001111@s.whatsapp.net'], '111@lid');
    final doc = a.messages.firstWhere((m) => m.kind == WaMediaKind.document);
    expect(doc.mediaName, 'notes.pdf');
    expect(doc.mediaPath, 'Media/111@lid/a/b/uuid.pdf');
    expect(a.messages.any((m) => m.text == 'This message was deleted'), isTrue);
    expect(
      a.messages.where((m) => m.kind == WaMediaKind.document),
      hasLength(1),
    );
  });
}
