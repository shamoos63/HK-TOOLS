import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../../../core/theme/hud_theme.dart';
import '../../../core/utils/byte_format.dart';
import '../../../services/whatsapp/wa_export.dart';
import '../../../services/whatsapp/wa_parser.dart';
import '../../../services/whatsapp/wa_android.dart';
import '../../providers/whatsapp_android_providers.dart';
import '../../providers/whatsapp_providers.dart';
import '../../providers/whatsapp_transfer_providers.dart';
import '../../widgets/hud_widgets.dart';
import '../devices/device_widgets.dart';
import 'whatsapp_android_source.dart';
import 'whatsapp_backup_source.dart';
import 'whatsapp_transfer_card.dart';
import 'whatsapp_media.dart';
import '../../../services/whatsapp/wa_media_index.dart';
import '../../providers/whatsapp_backup_providers.dart';
import '../../providers/core_providers.dart';
import '../../../core/l10n/l10n.dart';

/// Decrypts a WhatsApp `.crypt15` backup with its key, reads the chats, and
/// exports them to a readable HTML page or CSV. Entirely local — nothing is
/// uploaded. (Inspired by wa-transfer; this is the archive/read half, which
/// works reliably, not the fragile "inject into an iPhone backup" half.)
class WhatsAppScreen extends ConsumerStatefulWidget {
  const WhatsAppScreen({super.key});

  @override
  ConsumerState<WhatsAppScreen> createState() => _WhatsAppScreenState();
}

/// Two pages: "Move & restore" (where the chats come from, and the step
/// cards that move them) and "Preview" (browse the chats and media).
class _WhatsAppScreenState extends ConsumerState<WhatsAppScreen> {
  int _page = 0;

  @override
  Widget build(BuildContext context) {
    final mode = ref.watch(waSourceModeProvider);
    final inputs = ref.watch(waInputsProvider);
    final archive = ref.watch(waArchiveProvider);
    final hasSource = switch (mode) {
      WaSourceMode.file => inputs.ready,
      WaSourceMode.android =>
        inputs.ready && ref.watch(waAndroidProvider).step == WaAndroidStep.done,
      WaSourceMode.iphone => ref.watch(waBackupDirProvider) != null,
    };
    final ready = hasSource && archive.value != null;
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 6, 24, 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: SegmentedButton<int>(
              showSelectedIcon: false,
              segments: [
                ButtonSegment(
                  value: 0,
                  icon: const Icon(Icons.swap_horiz_rounded),
                  label: Text(tr('Move & restore')),
                ),
                ButtonSegment(
                  value: 1,
                  icon: Badge(
                    isLabelVisible: ready && _page != 1,
                    smallSize: 8,
                    backgroundColor: HudColors.success,
                    child: const Icon(Icons.forum_rounded),
                  ),
                  label: Text(
                    ready
                        ? trf('Preview ({0} chats)', [archive.value!.chatCount])
                        : tr('Preview'),
                  ),
                ),
              ],
              selected: {_page},
              onSelectionChanged: (v) => setState(() => _page = v.first),
            ),
          ),
          const SizedBox(height: 14),
          const _SourceToggle(),
          const SizedBox(height: 10),
          Expanded(
            child: _page == 0
                ? switch (mode) {
                    WaSourceMode.file => SingleChildScrollView(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          const _InputCard(),
                          // Once the backup is loaded, offer to move it onto an
                          // iPhone — the same step as the Android flow's step 4.
                          if (inputs.ready) ...[
                            const SizedBox(height: 14),
                            const _FileMoveCard(),
                          ],
                        ],
                      ),
                    ),
                    WaSourceMode.android => const SingleChildScrollView(
                      child: WaAndroidSource(),
                    ),
                    WaSourceMode.iphone => const SingleChildScrollView(
                      child: WaBackupSource(),
                    ),
                  }
                : !hasSource
                ? GlassPanel(
                    child: Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          EmptyState(
                            icon: Icons.forum_rounded,
                            title: tr('Nothing to preview yet'),
                            message: tr(
                              'Pick where the chats come from in "Move & restore": an iPhone, iTunes or 3uTools backup, an Android phone, or a backup file. The chats and media then show here.',
                            ),
                          ),
                          const SizedBox(height: 14),
                          NeonButton(
                            label: tr('Go to Move & restore'),
                            icon: Icons.swap_horiz_rounded,
                            onPressed: () => setState(() => _page = 0),
                          ),
                        ],
                      ),
                    ),
                  )
                : archive.when(
                    loading: () => GlassPanel(
                      child: Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            CircularProgressIndicator(),
                            SizedBox(height: 12),
                            Text(
                              tr('Decrypting and reading chats…'),
                              style: TextStyle(color: HudColors.textMuted),
                            ),
                          ],
                        ),
                      ),
                    ),
                    error: (e, _) => GlassPanel(
                      child: DeviceError(
                        e,
                        onRetry: () => ref.invalidate(waArchiveProvider),
                      ),
                    ),
                    data: (a) => a == null
                        ? const SizedBox.shrink()
                        : _Browser(archive: a),
                  ),
          ),
        ],
      ),
    );
  }
}

class _SourceToggle extends ConsumerWidget {
  const _SourceToggle();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final mode = ref.watch(waSourceModeProvider);
    return Row(
      children: [
        HudChipTab(
          label: tr('From file'),
          active: mode == WaSourceMode.file,
          onTap: () =>
              ref.read(waSourceModeProvider.notifier).set(WaSourceMode.file),
        ),
        HudChipTab(
          label: tr('From Android'),
          active: mode == WaSourceMode.android,
          onTap: () =>
              ref.read(waSourceModeProvider.notifier).set(WaSourceMode.android),
        ),
        HudChipTab(
          label: tr('iPhone / iTunes / 3uTools'),
          active: mode == WaSourceMode.iphone,
          onTap: () =>
              ref.read(waSourceModeProvider.notifier).set(WaSourceMode.iphone),
        ),
      ],
    );
  }
}

/// Reads WhatsApp straight from a connected iPhone's local backup.
class _InputCard extends ConsumerWidget {
  const _InputCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final inputs = ref.watch(waInputsProvider);
    final ctl = ref.read(waInputsProvider.notifier);
    return GlassPanel(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.chat_rounded, size: 18, color: HudColors.cyan),
              const SizedBox(width: 8),
              Expanded(
                child: HudLabel(
                  tr('WhatsApp chat archive'),
                  color: HudColors.textPrimary,
                ),
              ),
              if (inputs.dbPath != null)
                NeonButton(
                  label: tr('Clear'),
                  variant: NeonVariant.ghost,
                  compact: true,
                  onPressed: () {
                    ctl.clear();
                    ref.read(waSelectedChatProvider.notifier).set(null);
                  },
                ),
            ],
          ),
          const SizedBox(height: 12),
          _FileRow(
            label: tr('Backup'),
            hint: tr('msgstore.db.crypt15 (or a decrypted msgstore.db)'),
            value: inputs.dbPath,
            onPick: () async {
              final f = await openFile(
                acceptedTypeGroups: [
                  XTypeGroup(
                    label: tr('WhatsApp database'),
                    extensions: ['crypt15', 'crypt14', 'crypt12', 'db'],
                  ),
                ],
              );
              if (f != null) {
                ctl.setDb(f.path);
                ref.read(waSelectedChatProvider.notifier).set(null);
              }
            },
          ),
          if (inputs.encrypted) ...[
            const SizedBox(height: 8),
            _FileRow(
              label: tr('Key file'),
              hint: inputs.keyHex?.length == 64
                  ? tr('Using the pasted 64-character key')
                  : tr('The WhatsApp "key" file, or paste a 64-char key →'),
              value: inputs.keyHex?.length == 64 ? null : inputs.keyPath,
              onPick: () async {
                final f = await openFile();
                if (f != null) {
                  ctl.setKey(f.path);
                  ctl.setKeyHex(null);
                }
              },
              trailing: SizedBox(
                width: 150,
                height: 34,
                child: TextField(
                  onChanged: (v) {
                    final hex = v.trim().toLowerCase();
                    ctl.setKeyHex(
                      hex.length == 64 ? hex : (hex.isEmpty ? null : hex),
                    );
                  },
                  style: HudTheme.telemetry(
                    size: 11,
                    color: HudColors.textPrimary,
                  ),
                  decoration: InputDecoration(
                    isDense: true,
                    hintText: tr('or hex key'),
                    border: OutlineInputBorder(),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 6),
            Text(
              tr(
                'The key file is at /data/data/com.whatsapp/files/key on the phone (needs root), or shown as a 64-digit code under WhatsApp → Chats → Chat backup → End-to-end encrypted backup.',
              ),
              style: TextStyle(
                color: HudColors.textMuted,
                fontSize: 11.5,
                height: 1.4,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Moves a chat backup loaded from a file onto a connected iPhone. Wraps the
/// shared [WaTransferCard] with a WhatsApp / WhatsApp Business toggle so the
/// chats land in the right app (a lone `.crypt15` has no media, so photos and
/// videos show as labels).
class _FileMoveCard extends ConsumerWidget {
  const _FileMoveCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final flavor = ref.watch(waAndroidProvider).flavor;
    final ctl = ref.read(waAndroidProvider.notifier);
    final running = ref.watch(waTransferProvider).running;
    return GlassPanel(
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.phone_iphone_rounded, size: 20, color: HudColors.cyan),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  tr('Move the chats to an iPhone'),
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              for (final f in WaFlavor.values)
                HudChipTab(
                  label: tr(f.label),
                  active: flavor == f,
                  enabled: !running,
                  onTap: () => ctl.setFlavor(f),
                ),
            ],
          ),
          const SizedBox(height: 12),
          const WaTransferCard(),
        ],
      ),
    );
  }
}

class _FileRow extends StatelessWidget {
  const _FileRow({
    required this.label,
    required this.hint,
    required this.value,
    required this.onPick,
    this.trailing,
  });

  final String label;
  final String hint;
  final String? value;
  final VoidCallback onPick;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      SizedBox(
        width: 72,
        child: Text(label, style: const TextStyle(fontSize: 12.5)),
      ),
      Expanded(
        child: Container(
          height: 34,
          alignment: Alignment.centerLeft,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(8),
            color: HudColors.overlay.withValues(alpha: 0.03),
            border: Border.all(
              color: HudColors.overlay.withValues(alpha: 0.08),
            ),
          ),
          child: Text(
            value ?? hint,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12,
              color: value == null
                  ? HudColors.textMuted
                  : HudColors.textPrimary,
            ),
          ),
        ),
      ),
      const SizedBox(width: 8),
      NeonButton(
        label: tr('Choose…'),
        icon: Icons.folder_open_rounded,
        variant: NeonVariant.ghost,
        compact: true,
        onPressed: onPick,
      ),
      if (trailing != null) ...[const SizedBox(width: 8), trailing!],
    ],
  );
}

/// Chats or the media grid.
final _mediaViewProvider = NotifierProvider<ValueController<bool>, bool>(
  () => ValueController(false),
);

class _Browser extends ConsumerWidget {
  const _Browser({required this.archive});

  final WaArchive archive;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final selected = ref.watch(waSelectedChatProvider);
    final chat =
        archive.chats.where((c) => c.jid == selected).firstOrNull ??
        archive.chats.firstOrNull;
    final index = ref.watch(waMediaIndexProvider).value;
    final hasMedia = index != null && !index.isEmpty;
    final mediaView = hasMedia && ref.watch(_mediaViewProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SummaryBar(archive: archive, hasMedia: hasMedia),
        const SizedBox(height: 10),
        if (mediaView)
          Expanded(
            child: WaMediaGallery(archive: archive, index: index),
          )
        else
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  width: 300,
                  child: _ChatList(archive: archive, selected: chat?.jid),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: chat == null
                      ? GlassPanel(
                          child: EmptyState(
                            icon: Icons.chat_outlined,
                            title: tr('No chats'),
                          ),
                        )
                      : _Thread(
                          key: ValueKey(chat.jid),
                          chat: chat,
                          messages: archive.messagesFor(chat.jid),
                          media: hasMedia ? index : null,
                        ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class _SummaryBar extends ConsumerWidget {
  const _SummaryBar({required this.archive, this.hasMedia = false});

  final WaArchive archive;
  final bool hasMedia;

  @override
  Widget build(BuildContext context, WidgetRef ref) => GlassPanel(
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
    child: Row(
      children: [
        Expanded(
          child: Text(
            trf('{0} chats · {1} messages · {2} media', [
              archive.chatCount,
              archive.messageCount,
              archive.mediaCount,
            ]),
            style: HudTheme.telemetry(size: 12.5, color: HudColors.textPrimary),
          ),
        ),
        if (hasMedia) ...[
          SegmentedButton<bool>(
            segments: [
              ButtonSegment(
                value: false,
                icon: const Icon(Icons.chat_rounded, size: 16),
                label: Text(tr('Chats')),
              ),
              ButtonSegment(
                value: true,
                icon: const Icon(Icons.photo_library_rounded, size: 16),
                label: Text(tr('Media')),
              ),
            ],
            selected: {ref.watch(_mediaViewProvider)},
            showSelectedIcon: false,
            style: const ButtonStyle(visualDensity: VisualDensity.compact),
            onSelectionChanged: (v) =>
                ref.read(_mediaViewProvider.notifier).set(v.first),
          ),
          const SizedBox(width: 12),
        ],
        NeonButton(
          label: tr('Export HTML'),
          icon: Icons.html_rounded,
          compact: true,
          onPressed: () => _export(context, archive, html: true),
        ),
        const SizedBox(width: 8),
        NeonButton(
          label: tr('Export CSV'),
          icon: Icons.table_chart_rounded,
          variant: NeonVariant.ghost,
          compact: true,
          onPressed: () => _export(context, archive, html: false),
        ),
      ],
    ),
  );

  Future<void> _export(
    BuildContext context,
    WaArchive archive, {
    required bool html,
  }) async {
    final stamp = DateTime.now().toIso8601String().split('T').first;
    final loc = await getSaveLocation(
      suggestedName: 'WhatsApp_$stamp.${html ? 'html' : 'csv'}',
      acceptedTypeGroups: [
        html
            ? XTypeGroup(label: tr('HTML'), extensions: ['html'])
            : XTypeGroup(label: tr('CSV'), extensions: ['csv']),
      ],
    );
    if (loc == null || !context.mounted) return;
    final ok = await runDeviceAction(
      context,
      trf('Exported {0} messages to {1}', [
        archive.messageCount,
        p.basename(loc.path),
      ]),
      () => File(loc.path).writeAsString(
        html ? WaExport.toHtml(archive) : WaExport.toCsv(archive),
      ),
    );
    if (ok) revealPath(loc.path);
  }
}

class _ChatList extends ConsumerStatefulWidget {
  const _ChatList({required this.archive, required this.selected});

  final WaArchive archive;
  final String? selected;

  @override
  ConsumerState<_ChatList> createState() => _ChatListState();
}

class _ChatListState extends ConsumerState<_ChatList> {
  String _q = '';

  @override
  Widget build(BuildContext context) {
    final shown = widget.archive.chats
        .where((c) => _q.isEmpty || c.name.toLowerCase().contains(_q))
        .toList();
    return GlassPanel(
      padding: const EdgeInsets.fromLTRB(10, 10, 10, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            onChanged: (v) => setState(() => _q = v.toLowerCase()),
            style: const TextStyle(fontSize: 13),
            decoration: InputDecoration(
              isDense: true,
              hintText: tr('Search chats'),
              prefixIcon: Icon(Icons.search_rounded, size: 16),
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 8),
          Expanded(
            child: ListView.builder(
              itemCount: shown.length,
              itemBuilder: (_, i) {
                final c = shown[i];
                final sel = c.jid == widget.selected;
                return InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: () =>
                      ref.read(waSelectedChatProvider.notifier).set(c.jid),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 9,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(8),
                      color: sel
                          ? HudColors.cyan.withValues(alpha: 0.09)
                          : null,
                    ),
                    child: Row(
                      children: [
                        Icon(
                          c.isGroup
                              ? Icons.groups_rounded
                              : Icons.person_rounded,
                          size: 24,
                          color: HudColors.textMuted,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                c.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w600,
                                  fontSize: 13,
                                ),
                              ),
                              Text(
                                trf('{0} messages', [c.messageCount]),
                                style: HudTheme.telemetry(
                                  size: 11,
                                  color: HudColors.textMuted,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _Thread extends StatelessWidget {
  const _Thread({
    super.key,
    required this.chat,
    required this.messages,
    this.media,
  });

  final WaChat chat;
  final List<WaMessage> messages;

  /// Where the photos / videos are; `null` = show labels only.
  final WaMediaIndex? media;

  String _day(int ms) {
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    String two(int v) => v.toString().padLeft(2, '0');
    return '${d.year}-${two(d.month)}-${two(d.day)}';
  }

  String _time(int ms) {
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(d.hour)}:${two(d.minute)}';
  }

  @override
  Widget build(BuildContext context) {
    String? lastDay;
    return GlassPanel(
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: HudColors.glassBorder)),
            ),
            child: Row(
              children: [
                Text(
                  chat.name,
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 15,
                  ),
                ),
                const SizedBox(width: 8),
                if (chat.isGroup) HudPill(tr('Group'), color: HudColors.purple),
              ],
            ),
          ),
          Expanded(
            child: messages.isEmpty
                ? EmptyState(
                    icon: Icons.inbox_rounded,
                    title: tr('No messages'),
                  )
                : ListView.builder(
                    padding: const EdgeInsets.all(14),
                    itemCount: messages.length,
                    itemBuilder: (_, i) {
                      final m = messages[i];
                      final day = _day(m.timestampMs);
                      final showDay = day != lastDay;
                      lastDay = day;
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (showDay)
                            Center(
                              child: Container(
                                margin: const EdgeInsets.symmetric(vertical: 8),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 3,
                                ),
                                decoration: BoxDecoration(
                                  color: Colors.black.withValues(alpha: 0.3),
                                  borderRadius: BorderRadius.circular(7),
                                ),
                                child: Text(
                                  day,
                                  style: TextStyle(
                                    color: HudColors.textMuted,
                                    fontSize: 11,
                                  ),
                                ),
                              ),
                            ),
                          _Bubble(
                            message: m,
                            isGroup: chat.isGroup,
                            time: _time(m.timestampMs),
                            media: media,
                          ),
                        ],
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

class _Bubble extends StatelessWidget {
  const _Bubble({
    required this.message,
    required this.isGroup,
    required this.time,
    this.media,
  });

  final WaMessage message;
  final bool isGroup;
  final String time;
  final WaMediaIndex? media;

  String get _body {
    final t = message.text;
    if (t != null && t.trim().isNotEmpty) return t;
    final label = switch (message.kind) {
      WaMediaKind.image => tr('📷 Photo'),
      WaMediaKind.video => tr('🎬 Video'),
      WaMediaKind.voice => tr('🎙️ Voice message'),
      WaMediaKind.audio => tr('🎵 Audio'),
      WaMediaKind.document => tr('📄 Document'),
      WaMediaKind.sticker => tr('Sticker'),
      WaMediaKind.gif => tr('GIF'),
      WaMediaKind.contact => tr('👤 Contact'),
      WaMediaKind.location => tr('📍 Location'),
      WaMediaKind.none => tr('(no text)'),
    };
    final name = message.mediaName == null ? '' : '\n${message.mediaName}';
    final size = message.mediaSize == null
        ? ''
        : ' · ${formatBytes(message.mediaSize!, decimals: 1)}';
    return '$label$size$name';
  }

  @override
  Widget build(BuildContext context) {
    final me = message.fromMe;
    return Align(
      alignment: me ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 2),
        constraints: const BoxConstraints(maxWidth: 480),
        padding: const EdgeInsets.fromLTRB(10, 7, 10, 6),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(9),
          color: me
              ? (HudColors.isLight
                    ? const Color(0xFFD9FDD3)
                    : const Color(0xFF075E54).withValues(alpha: 0.55))
              : HudColors.overlay.withValues(alpha: 0.05),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (isGroup && !me && message.sender != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 2),
                child: Text(
                  '+${message.sender!.split('@').first}',
                  style: TextStyle(
                    color: HudColors.cyan,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            if (media != null &&
                waHasPicture(message.kind) &&
                media!.thumbnail(message.mediaPath) != null) ...[
              WaMediaThumb(message: message, index: media!),
              if (message.text != null && message.text!.trim().isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    message.text!,
                    style: const TextStyle(fontSize: 13.5, height: 1.3),
                  ),
                ),
            ] else
              Text(_body, style: const TextStyle(fontSize: 13.5, height: 1.3)),
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                time,
                style: TextStyle(color: HudColors.textMuted, fontSize: 10.5),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
