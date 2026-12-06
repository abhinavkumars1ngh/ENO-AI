import 'dart:convert';
import 'package:flutter/material.dart';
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
  static bool chartRequested(String question) => RegExp(
    r"\b(?:chart|graph|plot)\b",
    caseSensitive: false,
  ).hasMatch(question);
  final String text;
  final TextStyle? style;

  static final _numbered = RegExp(r'^(\d+)[.)]\s+(.+)$');
  static final _labelValue = RegExp(
    r'^(?:[-*•] +)?([^:|]{1,64}):\s+([+-]?(?:\d{1,3}(?:,\d{3})+|\d+)(?:\.\d+)?\s*[a-zA-Z%]*)$',
  );
  static final _divider = RegExp(r'^:?-{3,}:?$');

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
        header.length <= 6 &&
        divider.length == header.length &&
        divider.every(_divider.hasMatch);
  }

  static bool containsTable(String text) {
    final lines = text.split('\n');
    return text.length <= 12000 &&
        List.generate(lines.length, (i) => i).any((i) => _header(lines, i));
  }

  @override
  Widget build(BuildContext context) {
    if (text.length > 12000 || text.contains('```') || text.contains('~~~')) {
      return SelectableText(text, style: style);
    }
    final lines = text.split('\n');
    final widgets = <Widget>[];
    var plainStart = 0;
    void flush(int end) {
      final prose = lines.sublist(plainStart, end).join('\n').trim();
      if (prose.isNotEmpty) widgets.add(SelectableText(prose, style: style));
    }

    for (var i = 0; i < lines.length;) {
      var end = i;
      if (_header(lines, i)) {
        while (end < lines.length && lines[end].contains('|')) {
          end++;
        }
        final block = lines.sublist(i, end);
        if (block.length >= 3 &&
            block.length <= 26 &&
            !block.any((s) => s.contains(r'\|'))) {
          final rows = block.map(_cells).toList();
          final width = rows.first.length;
          if (width >= 2 &&
              width <= 6 &&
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
      } else if (preferChart && _labelValue.hasMatch(lines[i].trim())) {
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
      } else if (_numbered.hasMatch(lines[i].trim())) {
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
