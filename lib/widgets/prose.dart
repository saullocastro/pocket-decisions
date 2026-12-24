import 'package:material_ui/material_ui.dart';

/// Shows the little markup that questions use: paragraphs, headings,
/// lists, code, bold and italic text. Anything else is shown as it was written.
class Prose extends StatelessWidget {
  const Prose(this.text, {super.key, this.style});

  final String text;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final base = style ?? theme.textTheme.bodyLarge!;
    final children = <Widget>[];
    final lines = text.split('\n');
    var paragraph = <String>[];
    void flush() {
      if (paragraph.isEmpty) return;
      children.add(Text.rich(inline(paragraph.join(' '), base)));
      paragraph = [];
    }

    Widget code(String text) => Container(
          width: double.infinity,
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: theme.colorScheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(8),
          ),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Text(text, style: const TextStyle(fontFamily: 'monospace', fontSize: 13)),
          ),
        );

    for (var i = 0; i < lines.length; i++) {
      final line = lines[i], bare = line.trim();
      final fence = RegExp(r'^(`{3,}|~{3,})').firstMatch(bare)?.group(0);
      final item = RegExp(r'^(\s*)([-*+]|\d+[.)])\s+(.*)$').firstMatch(line);
      if (fence != null) {
        flush();
        final inside = <String>[];
        while (++i < lines.length && !lines[i].trim().startsWith(fence)) {
          inside.add(lines[i]);
        }
        children.add(code(inside.join('\n')));
      } else if (bare.startsWith('|')) {
        flush();
        final table = [bare];
        while (i + 1 < lines.length && lines[i + 1].trim().startsWith('|')) {
          table.add(lines[++i].trim());
        }
        children.add(code(table.join('\n')));
      } else if (bare.isEmpty) {
        flush();
      } else if (RegExp(r'^#{1,6}\s+(.*)$').firstMatch(bare) case final heading?) {
        flush();
        children.add(Text.rich(inline(heading.group(1)!, base.copyWith(fontWeight: FontWeight.bold))));
      } else if (item != null) {
        flush();
        final mark = item.group(2)!;
        final words = [item.group(3)!];
        while (i + 1 < lines.length &&
            lines[i + 1].startsWith('  ') &&
            !RegExp(r'^\s*([-*+]|\d+[.)]|`{3,}|~{3,}|\|)').hasMatch(lines[i + 1]) &&
            lines[i + 1].trim().isNotEmpty) {
          words.add(lines[++i].trim());
        }
        children.add(Padding(
          padding: EdgeInsets.only(left: 8.0 + 8 * item.group(1)!.length.clamp(0, 6)),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('${'-*+'.contains(mark) ? '•' : mark} ', style: base),
              Expanded(child: Text.rich(inline(words.join(' '), base))),
            ],
          ),
        ));
      } else {
        paragraph.add(bare);
      }
    }
    flush();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final (i, c) in children.indexed) Padding(padding: EdgeInsets.only(top: i == 0 ? 0 : 10), child: c),
      ],
    );
  }

  /// The words alone, on one line, to show the beginning of.
  static String plain(String text) => text
      .split('\n')
      .where((l) => !RegExp(r'^\s*(`{3,}|~{3,}|\|?[\s|:-]*$)').hasMatch(l))
      .map((l) => l.trim().replaceFirst(RegExp(r'^#+\s+'), ''))
      .join(' ')
      .replaceAllMapped(_marked, _words);

  /// Bold and italic only where it can't be anything else: names of files, as
  /// in src/**/*.py, and products have asterisks too.
  static final _marked = RegExp(
    '`([^`]+)`'
    r'|(?<!\w)\*\*(?=[^\s*/]|/\w(?:(?!\*\*).)*(?<![\s/])\*\*(?!/))((?:(?!\*\*).)+)(?<!\s)\*\*(?!\w)'
    r'|(?<=^|[\s(\["\u201c\u2018])\*(?=[\p{L}\p{N}("\u201c\u2018])([^*`]+)(?<!\s)\*(?=[)\]"\u201d\u2019.,;:!?\u2026]*(?:\s|$))',
    unicode: true,
  );

  static String _words(Match m) => m[1] ?? (m[2] ?? m[3]!).replaceAllMapped(_marked, _words);

  /// Bold, italic and `code` within a line.
  static TextSpan inline(String text, TextStyle? base) {
    final spans = <TextSpan>[];
    var end = 0;
    for (final m in _marked.allMatches(text)) {
      if (m.start > end) spans.add(TextSpan(text: text.substring(end, m.start)));
      spans.add(m.group(1) != null
          ? TextSpan(text: m.group(1), style: const TextStyle(fontFamily: 'monospace'))
          : m.group(2) != null
          ? TextSpan(text: m.group(2), style: const TextStyle(fontWeight: FontWeight.bold))
          : TextSpan(text: m.group(3), style: const TextStyle(fontStyle: FontStyle.italic)));
      end = m.end;
    }
    if (end < text.length) spans.add(TextSpan(text: text.substring(end)));
    return TextSpan(style: base, children: spans);
  }
}
