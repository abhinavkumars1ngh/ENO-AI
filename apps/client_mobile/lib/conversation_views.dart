import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'bear.dart';
import 'cloud.dart';
import 'generated_reply.dart';

class VoiceSurface extends StatelessWidget {
  const VoiceSurface({
    super.key,
    required this.heading,
    required this.detail,
    required this.action,
    required this.actionLabel,
    required this.icon,
    required this.onAction,
    required this.active,
    this.subtitleBadge,
    this.completedReply = false,
    this.showReply = false,
    this.replyKey,
    this.preferChart = false,
  });
  final String heading, detail, action, actionLabel;
  final IconData icon;
  final VoidCallback? onAction;
  final bool active, completedReply, showReply, preferChart;
  final Object? replyKey;
  final String? subtitleBadge;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final reading = showReply && detail.isNotEmpty;
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 280);
    return LayoutBuilder(
      builder: (context, bounds) {
        final short = bounds.maxHeight < 210;
        final bearSize = reading || short ? 52.0 : 142.0;
        final title = Text(
          heading,
          maxLines: reading ? 1 : 2,
          overflow: TextOverflow.ellipsis,
          style: reading
              ? theme.textTheme.titleMedium
              : theme.textTheme.headlineSmall,
        );
        final badge = subtitleBadge;
        final label = Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: reading
              ? CrossAxisAlignment.start
              : CrossAxisAlignment.center,
          children: [
            title,
            if (badge != null && badge.isNotEmpty)
              Text(
                badge,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelMedium,
              ),
          ],
        );
        return Column(
          children: [
            Expanded(
              child: Stack(
                children: [
                  if (reading)
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(12, 4, 68, 6),
                          child: label,
                        ),
                        Expanded(
                          child: SingleChildScrollView(
                            key: ValueKey(replyKey),
                            primary: false,
                            padding: const EdgeInsets.fromLTRB(12, 12, 12, 16),
                            child: _FormattedMessageBody(
                              text: detail,
                              complete: completedReply,
                              preferChart: preferChart,
                              style: theme.textTheme.bodyLarge?.copyWith(
                                height: 1.45,
                              ),
                            ),
                          ),
                        ),
                      ],
                    )
                  else
                    Align(alignment: Alignment.bottomCenter, child: label),
                  AnimatedAlign(
                    duration: duration,
                    curve: Curves.easeOutCubic,
                    alignment: reading
                        ? Alignment.topRight
                        : const Alignment(0, -0.42),
                    child: AnimatedContainer(
                      duration: duration,
                      curve: Curves.easeOutCubic,
                      width: bearSize,
                      height: bearSize,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: theme.colorScheme.secondaryContainer,
                        border: active
                            ? Border.all(
                                color: theme.colorScheme.primary,
                                width: 2,
                              )
                            : null,
                      ),
                      padding: EdgeInsets.all(reading ? 3 : 9),
                      child: const FittedBox(
                        child: LivingEnoBear(size: 142),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Tooltip(
                message: actionLabel,
                child: FilledButton.icon(
                  onPressed: onAction,
                  icon: Icon(icon),
                  label: Text(action),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class ConversationThread extends StatelessWidget {
  const ConversationThread({
    super.key,
    required this.history,
    required this.persona,
    required this.controller,
    required this.pending,
    required this.onRead,
    this.onRegenerate,
  });
  final List<ChatLine> history;
  final String persona;
  final String? pending;
  final ScrollController controller;
  final ValueChanged<String>? onRead;
  final VoidCallback? onRegenerate;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (history.isEmpty && pending == null) {
      return Center(
        child: Text('Message $persona', style: theme.textTheme.headlineSmall),
      );
    }
    final lines = [...history, if (pending != null) ChatLine(true, pending!)];
    final lastAssistantIdx = lines.lastIndexWhere((l) => !l.user);

    return ListView.builder(
      controller: controller,
      padding: const EdgeInsets.symmetric(vertical: 14),
      itemCount: lines.length + (pending != null ? 1 : 0),
      itemBuilder: (context, index) {
        if (index == lines.length) {
          return const Text('Thinking…');
        }
        final line = lines[index];
        if (line.user) {
          return Align(
            alignment: Alignment.centerRight,
            child: Container(
              margin: const EdgeInsets.only(left: 36, bottom: 16),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
              decoration: BoxDecoration(
                color: theme.colorScheme.secondaryContainer,
                borderRadius: BorderRadius.circular(22),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (line.imageBytes != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(12),
                        child: Image.memory(
                          line.imageBytes!,
                          width: 180,
                          height: 180,
                          fit: BoxFit.cover,
                        ),
                      ),
                    ),
                  SelectableText(line.text),
                ],
              ),
            ),
          );
        }
        return Padding(
          padding: const EdgeInsets.only(bottom: 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const SizedBox.square(
                    dimension: 30,
                    child: FittedBox(child: EnoBear()),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(persona, style: theme.textTheme.titleSmall),
                        if (line.modelBadge != null)
                          Text(
                            line.modelBadge!,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: theme.colorScheme.outline,
                            ),
                          ),
                      ],
                    ),
                  ),
                  if (index == lastAssistantIdx &&
                      onRegenerate != null &&
                      !line.streaming)
                    IconButton(
                      tooltip: 'Regenerate reply',
                      icon: const Icon(Icons.refresh, size: 18),
                      onPressed: onRegenerate,
                    ),
                  IconButton(
                    tooltip: 'Copy reply',
                    icon: const Icon(Icons.copy_outlined, size: 17),
                    onPressed: line.text.isEmpty
                        ? null
                        : () =>
                              Clipboard.setData(ClipboardData(text: line.text)),
                  ),
                  IconButton(
                    tooltip: 'Read reply aloud',
                    icon: const Icon(Icons.volume_up_outlined, size: 19),
                    onPressed: onRead == null || line.text.isEmpty
                        ? null
                        : () => onRead!(line.text),
                  ),
                ],
              ),
              if (line.imageBytes != null)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(14),
                    child: Image.memory(
                      line.imageBytes!,
                      width: 240,
                      fit: BoxFit.contain,
                    ),
                  ),
                ),
              _FormattedMessageBody(
                preferChart:
                    index > 0 &&
                    lines[index - 1].user &&
                    GeneratedReply.chartRequested(lines[index - 1].text),
                complete: !line.streaming && !line.cancelled,
                text: line.text.isEmpty && line.streaming ? '…' : line.text,
                style: theme.textTheme.bodyLarge?.copyWith(height: 1.45),
              ),
              if (line.metricsBadge != null || line.cancelled)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    [
                      if (line.cancelled) 'Cancelled',
                      if (line.metricsBadge != null) line.metricsBadge!,
                    ].join(' · '),
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.outline,
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

class _FormattedMessageBody extends StatelessWidget {
  const _FormattedMessageBody({
    required this.text,
    required this.complete,
    required this.preferChart,
    this.style,
  });
  final bool complete, preferChart;
  final String text;
  final TextStyle? style;

  static final _codeFence = RegExp(r'```([^\n`]*)\n([\s\S]*?)```');

  @override
  Widget build(BuildContext context) {
    Widget proseBody(String value) => complete
        ? GeneratedReply(value, style: style, preferChart: preferChart)
        : SelectableText(value, style: style);
    final matches = _codeFence.allMatches(text).toList();
    if (matches.isEmpty) {
      return proseBody(text);
    }
    final theme = Theme.of(context);
    final widgets = <Widget>[];
    var cursor = 0;
    for (final m in matches) {
      if (m.start > cursor) {
        final prose = text.substring(cursor, m.start).trim();
        if (prose.isNotEmpty) {
          widgets.add(proseBody(prose));
          widgets.add(const SizedBox(height: 8));
        }
      }
      final lang = (m.group(1) ?? '').trim();
      final code = (m.group(2) ?? '').trimRight();
      if (complete &&
          {'', 'md', 'markdown', 'text'}.contains(lang.toLowerCase()) &&
          GeneratedReply.containsTable(code)) {
        widgets.add(proseBody(code));
        cursor = m.end;
        continue;
      }
      widgets.add(
        Container(
          width: double.infinity,
          margin: const EdgeInsets.only(bottom: 8),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: theme.colorScheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (lang.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Text(lang, style: theme.textTheme.labelSmall),
                ),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: SelectableText(
                  code,
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
                ),
              ),
            ],
          ),
        ),
      );
      cursor = m.end;
    }
    if (cursor < text.length) {
      final tail = text.substring(cursor).trim();
      if (tail.isNotEmpty) {
        widgets.add(proseBody(tail));
      }
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: widgets,
    );
  }
}
