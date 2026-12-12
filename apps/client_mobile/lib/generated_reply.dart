import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:openui_lang/openui_lang.dart' as ui;

// Only the host constructs layout expressions. Model-provided strings remain
// JSON literals. This surface has no tool, network or action callbacks.
final _library = ui.OpenUILibrary(
  root: 'Stack',
  components: ui
      .openUIStandardLibrary()
      .components
      .where(
        (c) => const {
          'Stack',
          'Steps',
          'StepsItem',
          'Table',
          'Col',
          'BarChart',
          'Series',
        }.contains(c.name),
      )
      .toList(),
);

class GeneratedReply extends StatelessWidget {
  const GeneratedReply(
    this.text, {
    super.key,
    this.style,
    this.preferChart = false,
  });

  final bool preferChart;
  final String text;
  final TextStyle? style;

  static bool chartRequested(String question) => RegExp(
    r'\b(?:chart|graph|plot)\b',
    caseSensitive: false,
  ).hasMatch(question);

  static final _numbered = RegExp(r'^(\d+)[.)]\s+(.+)$');
  static final _labelValue = RegExp(
    r'^(?:[-*•] +)?([^:|]{1,64}):\s+([+-]?(?:\d{1,3}(?:,\d{3})+|\d+)(?:\.\d+)?\s*[a-zA-Z%]*)$',
  );
  static final _divider = RegExp(r'^:?-{2,}:?$');
  static final _fenceOpen = RegExp(r'^(`{3,}|~{3,})\s*([a-zA-Z0-9_+-]*)\s*$');

  static List<String> _cells(String line) {
    var body = line.trim();
    if (body.startsWith('|')) body = body.substring(1);
    if (body.endsWith('|')) body = body.substring(0, body.length - 1);
    return body.split('|').map((cell) => cell.trim()).toList();
  }

  static bool _header(List<String> lines, int index) {
    if (index + 2 >= lines.length || !lines[index].contains('|')) return false;
    final header = _cells(lines[index]);
    final divider = _cells(lines[index + 1]);
    return header.length >= 2 &&
        header.length <= 8 &&
        divider.length == header.length &&
        divider.every(_divider.hasMatch);
  }

  static bool containsTable(String text) {
    final lines = text.split('\n');
    return text.length <= 28000 &&
        List.generate(lines.length, (i) => i).any((i) => _header(lines, i));
  }

  @override
  Widget build(BuildContext context) {
    if (text.length > 28000) {
      return SelectableText(text, style: style);
    }

    final lines = text.split('\n');
    final widgets = <Widget>[];
    var plainStart = 0;

    void flush(int end) {
      if (end <= plainStart) return;
      final prose = lines.sublist(plainStart, end).join('\n').trim();
      if (prose.isNotEmpty) {
        widgets.add(SelectableText(prose, style: style));
      }
    }

    for (var i = 0; i < lines.length;) {
      final trimmed = lines[i].trim();
      final fenceMatch = _fenceOpen.firstMatch(trimmed);

      // 1. Fenced code block or Mermaid flowchart
      if (fenceMatch != null) {
        final marker = fenceMatch[1]!;
        final lang = (fenceMatch[2] ?? '').trim().toLowerCase();
        var end = i + 1;
        while (end < lines.length && !lines[end].trim().startsWith(marker)) {
          end++;
        }
        final closed = end < lines.length;
        final codeLines = lines.sublist(i + 1, end);
        final nextIndex = closed ? end + 1 : end;

        // Preserve explicit ```text blocks as plain text without converting
        // inner numbered lines or pipes into structured widgets.
        if (lang == 'text' || lang == 'txt' || lang == 'plain') {
          i = nextIndex;
          continue;
        }

        final codeBody = codeLines.join('\n').trimRight();
        if (codeBody.isNotEmpty) {
          flush(i);
          if (lang == 'mermaid') {
            widgets.add(
              _FlowchartCard(
                source: codeBody,
                key: ValueKey('mermaid-$i-${codeBody.length}'),
              ),
            );
          } else {
            widgets.add(
              _CodeBlockCard(
                language: lang.isEmpty ? 'code' : lang,
                code: codeBody,
                key: ValueKey('code-$i-${codeBody.length}'),
              ),
            );
          }
          plainStart = nextIndex;
        }
        i = nextIndex;
        continue;
      }

      var end = i;

      // 2. Markdown pipe table (with optional reversible bar chart)
      if (_header(lines, i)) {
        while (end < lines.length && lines[end].contains('|')) {
          end++;
        }
        final block = lines.sublist(i, end);
        if (block.length >= 3 &&
            block.length <= 42 &&
            !block.any((s) => s.contains(r'\|'))) {
          final rows = block.map(_cells).toList();
          final width = rows.first.length;
          if (width >= 2 &&
              width <= 8 &&
              rows.every((r) => r.length == width) &&
              rows[1].every(_divider.hasMatch)) {
            flush(i);
            widgets.add(
              _GeneratedTable(
                rows.first,
                rows.sublist(2),
                preferChart: preferChart,
                key: ValueKey(block.join('\n')),
              ),
            );
            plainStart = end;
          }
        }
      }
      // 3. Requested chart from numeric bullet pairs
      else if (preferChart && _labelValue.hasMatch(trimmed)) {
        final rows = <List<String>>[];
        while (end < lines.length) {
          final match = _labelValue.firstMatch(lines[end].trim());
          if (match == null) break;
          rows.add([match[1]!, match[2]!]);
          end++;
        }
        if (rows.length >= 2 && rows.length <= 24) {
          flush(i);
          widgets.add(
            _GeneratedTable(
              const ['Label', 'Value'],
              rows,
              preferChart: true,
              key: ValueKey(lines.sublist(i, end).join('\n')),
            ),
          );
          plainStart = end;
        }
      }
      // 4. Consecutive numbered steps
      else if (_numbered.hasMatch(trimmed)) {
        final steps = <String>[];
        var consecutive = true;
        while (end < lines.length) {
          final match = _numbered.firstMatch(lines[end].trim());
          if (match == null) break;
          consecutive = consecutive && match[1] == '${steps.length + 1}';
          steps.add('StepsItem(${jsonEncode(match[2])}, "")');
          end++;
        }
        if (consecutive && steps.length >= 2 && steps.length <= 16) {
          flush(i);
          widgets.add(_render('Steps([${steps.join(',')}])'));
          plainStart = end;
        }
      }

      i = end > i ? end : i + 1;
    }

    if (widgets.isEmpty) return SelectableText(text, style: style);
    flush(lines.length);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final widget in widgets)
          Padding(padding: const EdgeInsets.only(bottom: 8), child: widget),
      ],
    );
  }
}

Widget _render(String expression) => ui.OpenUIRenderer(
  library: _library,
  response: 'root = Stack([content])\ncontent = $expression',
);

/// Styled code block card with language badge and one-tap clipboard copy.
class _CodeBlockCard extends StatefulWidget {
  const _CodeBlockCard({
    super.key,
    required this.language,
    required this.code,
  });

  final String language;
  final String code;

  @override
  State<_CodeBlockCard> createState() => _CodeBlockCardState();
}

class _CodeBlockCardState extends State<_CodeBlockCard> {
  bool _copied = false;

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: widget.code));
    if (!mounted) return;
    setState(() => _copied = true);
    await Future<void>.delayed(const Duration(seconds: 2));
    if (mounted) setState(() => _copied = false);
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: const Color(0xFF141817),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0x28E8D59E)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: const BoxDecoration(
              color: Color(0xFF1D2321),
              borderRadius: BorderRadius.vertical(top: Radius.circular(13)),
            ),
            child: Row(
              children: [
                const Icon(
                  Icons.code_rounded,
                  size: 14,
                  color: Color(0xFFE8D59E),
                ),
                const SizedBox(width: 6),
                Text(
                  widget.language.toUpperCase(),
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.8,
                    color: Color(0xFFE8D59E),
                  ),
                ),
                const Spacer(),
                InkWell(
                  onTap: _copy,
                  borderRadius: BorderRadius.circular(8),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          _copied ? Icons.check_rounded : Icons.copy_rounded,
                          size: 13,
                          color: _copied
                              ? const Color(0xFF8BE2A8)
                              : Colors.white70,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          _copied ? 'Copied' : 'Copy',
                          style: TextStyle(
                            fontSize: 11,
                            color: _copied
                                ? const Color(0xFF8BE2A8)
                                : Colors.white70,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.all(12),
            child: SelectableText(
              widget.code,
              style: const TextStyle(
                fontFamily: 'monospace',
                fontSize: 12.5,
                height: 1.45,
                color: Color(0xFFEFF3F1),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _FlowEdge {
  const _FlowEdge(this.from, this.to, this.label);
  final String from;
  final String to;
  final String label;
}

class _FlowNode {
  const _FlowNode(this.id, this.label, this.isDecision);
  final String id;
  final String label;
  final bool isDecision;
}

/// Visual native flowchart renderer for Mermaid `flowchart` / `graph` blocks.
class _FlowchartCard extends StatelessWidget {
  const _FlowchartCard({super.key, required this.source});

  final String source;

  static final _edgeRe = RegExp(
    r'^\s*([A-Za-z0-9_]+)(?:\s*(\[[^\]]+\]|\([^)]+\)|\{[^}]+\}))?\s*(?:-->|==>|-\.->)\s*(?:\|([^|]+)\|\s*)?([A-Za-z0-9_]+)(?:\s*(\[[^\]]+\]|\([^)]+\)|\{[^}]+\}))?',
  );
  static final _altLabelEdgeRe = RegExp(
    r'^\s*([A-Za-z0-9_]+)(?:\s*(\[[^\]]+\]|\([^)]+\)|\{[^}]+\}))?\s*--\s*([^->]+?)\s*-->\s*([A-Za-z0-9_]+)(?:\s*(\[[^\]]+\]|\([^)]+\)|\{[^}]+\}))?',
  );

  static String _stripShape(String raw) {
    var s = raw.trim();
    if ((s.startsWith('([') && s.endsWith('])')) ||
        (s.startsWith('((') && s.endsWith('))'))) {
      s = s.substring(2, s.length - 2);
    } else if ((s.startsWith('[') && s.endsWith(']')) ||
        (s.startsWith('(') && s.endsWith(')')) ||
        (s.startsWith('{') && s.endsWith('}'))) {
      s = s.substring(1, s.length - 1);
    }
    if (s.startsWith('"') && s.endsWith('"') && s.length >= 2) {
      s = s.substring(1, s.length - 1);
    }
    return s.trim();
  }

  ({Map<String, _FlowNode> nodes, List<_FlowEdge> edges, bool horizontal})
  _parse() {
    final nodes = <String, _FlowNode>{};
    final edges = <_FlowEdge>[];
    var horizontal = false;

    void registerNode(String id, String? shape) {
      if (shape != null && shape.isNotEmpty) {
        final isDecision = shape.trim().startsWith('{');
        nodes[id] = _FlowNode(id, _stripShape(shape), isDecision);
      } else {
        nodes.putIfAbsent(id, () => _FlowNode(id, id, false));
      }
    }

    for (final rawLine in source.split('\n')) {
      final line = rawLine.trim();
      if (line.isEmpty || line.startsWith('%%')) continue;
      final lower = line.toLowerCase();
      if (lower.startsWith('flowchart lr') || lower.startsWith('graph lr')) {
        horizontal = true;
        continue;
      }
      if (lower.startsWith('flowchart') || lower.startsWith('graph')) {
        continue;
      }

      final m1 = _edgeRe.firstMatch(line);
      if (m1 != null) {
        final fromId = m1[1]!;
        final fromShape = m1[2];
        final edgeLabel = (m1[3] ?? '').trim();
        final toId = m1[4]!;
        final toShape = m1[5];
        registerNode(fromId, fromShape);
        registerNode(toId, toShape);
        edges.add(_FlowEdge(fromId, toId, edgeLabel));
        continue;
      }
      final m2 = _altLabelEdgeRe.firstMatch(line);
      if (m2 != null) {
        final fromId = m2[1]!;
        final fromShape = m2[2];
        final edgeLabel = (m2[3] ?? '').trim();
        final toId = m2[4]!;
        final toShape = m2[5];
        registerNode(fromId, fromShape);
        registerNode(toId, toShape);
        edges.add(_FlowEdge(fromId, toId, edgeLabel));
      }
    }
    return (nodes: nodes, edges: edges, horizontal: horizontal);
  }

  @override
  Widget build(BuildContext context) {
    final parsed = _parse();
    if (parsed.edges.isEmpty) {
      return _CodeBlockCard(language: 'mermaid', code: source);
    }

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFF141817),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0x33E8D59E)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(
                Icons.account_tree_outlined,
                size: 15,
                color: Color(0xFFE8D59E),
              ),
              const SizedBox(width: 6),
              const Text(
                'FLOWCHART',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.8,
                  color: Color(0xFFE8D59E),
                ),
              ),
              const Spacer(),
              InkWell(
                onTap: () => Clipboard.setData(ClipboardData(text: source)),
                borderRadius: BorderRadius.circular(8),
                child: const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  child: Text(
                    'Copy Mermaid',
                    style: TextStyle(fontSize: 11, color: Colors.white70),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final edge in parsed.edges)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _nodeBox(parsed.nodes[edge.from]!),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (edge.label.isNotEmpty)
                                Text(
                                  edge.label,
                                  style: const TextStyle(
                                    fontSize: 10,
                                    color: Color(0xFFE8D59E),
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              const Icon(
                                Icons.arrow_forward_rounded,
                                size: 16,
                                color: Color(0xFFE8D59E),
                              ),
                            ],
                          ),
                        ),
                        _nodeBox(parsed.nodes[edge.to]!),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _nodeBox(_FlowNode node) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: node.isDecision
            ? const Color(0x28E8D59E)
            : const Color(0xFF1F2724),
        borderRadius: BorderRadius.circular(node.isDecision ? 18 : 10),
        border: Border.all(
          color: node.isDecision
              ? const Color(0xFFE8D59E)
              : const Color(0x44B8E4C1),
        ),
      ),
      child: Text(
        node.label,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: node.isDecision ? const Color(0xFFE8D59E) : Colors.white,
        ),
      ),
    );
  }
}

class _GeneratedTable extends StatefulWidget {
  const _GeneratedTable(
    this.headers,
    this.rows, {
    super.key,
    required this.preferChart,
  });

  final bool preferChart;
  final List<String> headers;
  final List<List<String>> rows;

  @override
  State<_GeneratedTable> createState() => _GeneratedTableState();
}

class _GeneratedTableState extends State<_GeneratedTable> {
  late bool chart = widget.preferChart;
  static final _quantity = RegExp(
    r'^([+-]?(?:\d{1,3}(?:,\d{3})+|\d+)(?:\.\d+)?)\s*([a-zA-Z%]*)$',
  );

  @override
  Widget build(BuildContext context) {
    final headers = widget.headers;
    final rows = widget.rows;
    final quantities = rows.map((r) {
      final value = r[1].replaceFirstMapped(
        RegExp(r'^\*\*(.+)\*\*$'),
        (m) => m[1]!,
      );
      return _quantity.firstMatch(value);
    }).toList();
    final units = quantities.map((m) => m?[2]?.toLowerCase()).toSet();
    final values = quantities
        .map((m) => double.tryParse(m?[1]?.replaceAll(',', '') ?? ''))
        .toList();
    final unit = quantities.first?[2] ?? '';
    final seriesTitle = unit.isEmpty ? headers[1] : '${headers[1]} ($unit)';
    final canChart =
        headers.length == 2 &&
        units.length == 1 &&
        rows.length >= 2 &&
        values.every((v) => v != null && v.isFinite && v.abs() <= 1e12) &&
        values.any((v) => v != 0);
    final columns = [
      for (int i = 0; i < headers.length; i++)
        'Col(${jsonEncode(headers[i])}, ${jsonEncode(rows.map((r) => r[i]).toList())})',
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (canChart)
          TextButton.icon(
            icon: Icon(chart ? Icons.table_chart_outlined : Icons.bar_chart),
            label: Text(chart ? 'Show table' : 'Show chart'),
            onPressed: () => setState(() => chart = !chart),
          ),
        if (chart && canChart)
          _render(
            'BarChart(${jsonEncode(rows.map((r) => r.first).toList())}, [Series(${jsonEncode(seriesTitle)}, ${jsonEncode(values)})])',
          )
        else
          _render('Table([${columns.join(',')}])'),
      ],
    );
  }
}
