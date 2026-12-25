import '../models/cycle.dart';
import '../models/scan_result.dart';

/// Formats and prints scan results and detected cycles to text (terminal).
class TextReporter {
  /// Whether to color the output with ANSI escape codes.
  final bool useColor;

  /// Creates a reporter; pass `useColor: false` for plain text.
  const TextReporter({this.useColor = true});

  /// Formats the complete report into a single string.
  ///
  /// With [memberCycleCount] above 0, the "no cycles" line says it is about
  /// files, since loops between workspace members are listed separately.
  String formatReport({
    required ScanResult result,
    required List<Cycle> cycles,
    int memberCycleCount = 0,
  }) {
    final buffer = StringBuffer();

    final reset = useColor ? '\x1B[0m' : '';
    final bold = useColor ? '\x1B[1m' : '';
    final red = useColor ? '\x1B[31m' : '';
    final green = useColor ? '\x1B[32m' : '';
    final cyan = useColor ? '\x1B[36m' : '';
    final dim = useColor ? '\x1B[2m' : '';

    final largestScc = cycles.isEmpty
        ? 0
        : cycles.fold<int>(
            0,
            (max, c) => c.files.length > max ? c.files.length : max,
          );
    final avgSccSize = cycles.isEmpty
        ? 0.0
        : cycles.fold<int>(0, (sum, c) => sum + c.files.length) / cycles.length;

    buffer.writeln('==================================================');
    buffer.writeln('$bold  arch_guard - Scan Summary$reset');
    buffer.writeln('==================================================');
    buffer.writeln('Package Name:  $cyan${result.packageName}$reset');
    if (result.isWorkspace) {
      buffer.writeln('Workspace Pkgs: ${result.workspacePackageCount}');
    }
    buffer.writeln('Files Scanned: ${result.files.length}');
    buffer.writeln('Graph Edges:   ${result.edges.length}');
    buffer.writeln(
      'SCC Cycles:    ${cycles.isEmpty ? "${green}0$reset" : "$red${cycles.length}$reset"}',
    );
    if (cycles.isNotEmpty) {
      buffer.writeln('Largest SCC:   $largestScc files');
      buffer.writeln('Average SCC:   ${avgSccSize.toStringAsFixed(1)} files');
    }
    buffer.writeln('==================================================');
    buffer.writeln();

    if (cycles.isEmpty) {
      buffer.writeln(
        memberCycleCount == 0
            ? '$green✓ No circular dependencies found!$reset'
            : '$green✓ No circular dependencies between files.$reset',
      );
      return buffer.toString();
    }

    buffer.writeln(
      '$red$bold[!] STRONGLY CONNECTED COMPONENTS (SCCs) DETECTED:$reset',
    );
    buffer.writeln();

    for (var i = 0; i < cycles.length; i++) {
      final cycle = cycles[i];
      final number = i + 1;
      final scc = cycle.scc;

      buffer.writeln(
        '  ${bold}Strongly Connected Component #$number (${cycle.files.length} files)$reset',
      );
      if (cycle.isPlatformSpecific) {
        buffer.writeln(
          '    ${cyan}Platform-specific${cycle.platformNote}$reset',
        );
      }

      if (scc != null) {
        buffer.writeln(
          '    $dim[Metrics: ${scc.internalEdgesCount} internal edges | Avg Fan-In: ${scc.averageFanIn} | Avg Fan-Out: ${scc.averageFanOut} | Hub: ${scc.hubFile}]$reset',
        );
      }

      final chain = cycle.exampleChain;
      if (chain.isNotEmpty) {
        buffer.writeln('    ${bold}Representative Cycle Path:$reset');
        buffer.writeln('    $red${chain.first}$reset');
        for (var j = 1; j < chain.length; j++) {
          buffer.writeln('    $red-> ${chain[j]}$reset');
        }
      }

      final extra = cycle.extraMembers;
      if (extra.isNotEmpty) {
        const shown = 10;
        final more = extra.length > shown
            ? ', ... (+${extra.length - shown} more; -f json lists all)'
            : '';
        buffer.writeln(
          '    $dim• Additional Files: ${extra.take(shown).join(", ")}$more$reset',
        );
      }
      final hint = scc?.suggestedBreak;
      if (hint != null) {
        buffer.writeln(
          '    ${green}Suggested fix: remove ${hint.describe()}$reset',
        );
        final others = scc!.suggestedCuts.skip(1).toList();
        if (others.isNotEmpty) {
          const shown = 10;
          buffer.writeln(
            '    ${green}To break the whole cycle, also remove '
            '${others.length} more:$reset',
          );
          for (final cut in others.take(shown)) {
            final left = cut.remainingLargestCycle;
            buffer.writeln(
              '      $green${cut.importText} '
              '(${left == 0 ? 'breaks the cycle' : 'largest cycle left: $left file${left == 1 ? '' : 's'}'})$reset',
            );
          }
          if (others.length > shown) {
            buffer.writeln(
              '      $dim... (+${others.length - shown} more; -f json lists all)$reset',
            );
          }
        }
      }
      buffer.writeln();
    }

    return buffer.toString();
  }
}
