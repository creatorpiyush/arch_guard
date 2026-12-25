import 'dart:convert';
import '../assets/vis_network_asset.dart';
import '../graph/grouped_graph.dart';
import '../models/cycle.dart';
import '../models/scan_result.dart';

/// Centerpiece interactive HTML visualizer exporter.
class HtmlExporter {
  /// Prevents an embedded `</script>` (or `<!--`) sequence inside inlined JS
  /// from prematurely terminating the surrounding HTML `<script>` block.
  static String _escapeInlineScript(String js) {
    return js.replaceAll('</script', '<\\/script').replaceAll('<!--', '<\\!--');
  }

  /// Generates the single self-contained interactive HTML document.
  ///
  /// With [grouped], the report opens on that graph (one node per group) and
  /// a button switches between it and the file graph.
  ///
  /// [violations] (see `ArchAnalysis.violatingEdges`) are drawn in orange and
  /// listed in the sidebar with the broken rules, also when [scope] is
  /// 'cycles'.
  static String export({
    required ScanResult result,
    required List<Cycle> cycles,
    String scope = 'cycles',
    bool offline = false,
    GroupedGraph? grouped,
    Map<(String, String), List<String>> violations = const {},
  }) {
    final cyclicFiles = cycles.expand((c) => c.files).toSet();

    // Prepare cycle lookup maps
    final cycleMap = <String, int>{}; // nodePath -> cycleIndex (1-indexed)
    final cycleChains = <List<String>>[];

    for (var i = 0; i < cycles.length; i++) {
      final cycleIndex = i + 1;
      cycleChains.add(cycles[i].exampleChain);
      for (final file in cycles[i].files) {
        cycleMap[file] = cycleIndex;
      }
    }

    // Determine nodes to export based on scope
    final Set<String> targetNodes;
    if (scope == 'cycles') {
      if (cyclicFiles.isEmpty && violations.isEmpty) {
        // If nothing is wrong, include top 20 files as context sample
        targetNodes = result.files.keys.take(20).toSet();
      } else {
        // Include cyclic files + 1 hop neighbor context, and violations
        targetNodes = <String>{
          ...cyclicFiles,
          for (final (from, to) in violations.keys) ...[from, to],
        };
        for (final edge in result.edges) {
          if (cyclicFiles.contains(edge.from) ||
              cyclicFiles.contains(edge.to)) {
            targetNodes.add(edge.from);
            targetNodes.add(edge.to);
          }
        }
      }
    } else {
      targetNodes = result.files.keys.toSet();
    }

    // Build JSON nodes data
    final nodesJsonList = result.files.keys
        .where((path) => targetNodes.contains(path))
        .map((nodePath) {
          final inCycle = cycleMap.containsKey(nodePath);
          final cycleIdx = cycleMap[nodePath];
          return {
            'id': nodePath,
            'label': nodePath,
            'group': inCycle ? 'cycle' : 'normal',
            'cycleIndex': cycleIdx,
            'imports': result.files[nodePath]?.imports ?? [],
            'exports': result.files[nodePath]?.exports ?? [],
          };
        })
        .toList();

    // Build JSON edges data
    final edgesJsonList = result.edges
        .where(
          (edge) =>
              targetNodes.contains(edge.from) && targetNodes.contains(edge.to),
        )
        .map((edge) {
          final isCycleEdge =
              cycleMap.containsKey(edge.from) &&
              cycleMap.containsKey(edge.to) &&
              cycleMap[edge.from] == cycleMap[edge.to];
          return {
            'from': edge.from,
            'to': edge.to,
            'type': edge.type,
            'isCycle': isCycleEdge,
            'violations': ?violations[(edge.from, edge.to)],
          };
        })
        .toList();

    final violationCount = edgesJsonList
        .where((e) => e['violations'] != null)
        .length;

    final cyclesJsonList = cycles
        .map(
          (c) => {
            'files': c.files,
            'chain': c.exampleChain,
            'extra': c.extraMembers,
            if (c.scc != null) 'scc': c.scc!.toJson(),
          },
        )
        .toList();

    final payload = {
      'packageName': result.packageName,
      'fileCount': result.files.length,
      'edgeCount': result.edges.length,
      'cycleCount': cycles.length,
      'violationCount': violationCount,
      'workspacePackageCount': result.workspacePackageCount,
      'isWorkspace': result.isWorkspace,
      'scope': scope,
      'nodes': nodesJsonList,
      'edges': edgesJsonList,
      'cycles': cyclesJsonList,
      'grouped': ?grouped?.toJson(),
    };

    // Escape markup characters so file paths can never close the surrounding
    // <script> block; \u003c etc. are still valid JSON.
    final rawJson = jsonEncode(payload)
        .replaceAll('<', r'\u003c')
        .replaceAll('>', r'\u003e')
        .replaceAll('&', r'\u0026');

    final visNetworkTag = offline
        ? '<script>\n${_escapeInlineScript(visNetworkMinJs)}\n</script>'
        : '<script src="https://unpkg.com/vis-network@10.1.0/standalone/umd/vis-network.min.js"></script>';

    final fontsTag = offline
        ? '<!-- --offline: Google Fonts skipped, using system font fallback -->'
        : '<link href="https://fonts.googleapis.com/css2?family=Inter:wght@400;500;600;700&family=Fira+Code:wght@400;500&display=swap" rel="stylesheet">';

    return '''<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="UTF-8">
  <meta name="viewport" content="width=device-width, initial-scale=1.0">
  <title>${_htmlEscape(result.packageName)} - arch_guard</title>
  $visNetworkTag
  $fontsTag
  <style>
    * {
      box-sizing: border-box;
      margin: 0;
      padding: 0;
    }
    body {
      font-family: 'Inter', system-ui, -apple-system, sans-serif;
      background-color: #0f172a;
      color: #f8fafc;
      height: 100vh;
      overflow: hidden;
      display: flex;
      flex-direction: column;
    }
    header {
      background: rgba(30, 41, 59, 0.85);
      backdrop-filter: blur(12px);
      border-bottom: 1px solid rgba(255, 255, 255, 0.1);
      padding: 12px 24px;
      display: flex;
      align-items: center;
      justify-content: space-between;
      z-index: 20;
    }
    .brand {
      display: flex;
      align-items: center;
      gap: 12px;
    }
    .brand h1 {
      font-size: 1.15rem;
      font-weight: 700;
      color: #f8fafc;
      letter-spacing: -0.02em;
    }
    .badge {
      background: #3b82f6;
      color: #ffffff;
      padding: 2px 8px;
      border-radius: 6px;
      font-size: 0.75rem;
      font-weight: 600;
      text-transform: uppercase;
      letter-spacing: 0.05em;
    }
    .stats {
      display: flex;
      gap: 16px;
    }
    .stat-card {
      display: flex;
      align-items: center;
      gap: 8px;
      background: rgba(255, 255, 255, 0.05);
      padding: 4px 12px;
      border-radius: 6px;
      font-size: 0.85rem;
    }
    .stat-value {
      font-weight: 700;
      color: #60a5fa;
    }
    .stat-value.danger {
      color: #f87171;
    }
    .stat-value.warning {
      color: #fbbf24;
    }
    main {
      flex: 1;
      /* Without this, the graph canvas keeps growing the page past the
         viewport, pushing the drawn nodes out of view. */
      min-height: 0;
      display: flex;
      position: relative;
    }
    #sidebar {
      width: 320px;
      background: #1e293b;
      border-right: 1px solid rgba(255, 255, 255, 0.1);
      display: flex;
      flex-direction: column;
      z-index: 10;
    }
    .sidebar-header {
      padding: 16px;
      border-bottom: 1px solid rgba(255, 255, 255, 0.1);
    }
    .search-box {
      width: 100%;
      padding: 8px 12px;
      border-radius: 6px;
      border: 1px solid rgba(255, 255, 255, 0.15);
      background: #0f172a;
      color: #fff;
      font-size: 0.85rem;
      outline: none;
    }
    .search-box:focus {
      border-color: #3b82f6;
    }
    .cycle-list {
      flex: 1;
      overflow-y: auto;
      padding: 12px;
      display: flex;
      flex-direction: column;
      gap: 8px;
    }
    .cycle-card {
      background: rgba(255, 255, 255, 0.03);
      border: 1px solid rgba(255, 255, 255, 0.08);
      border-radius: 8px;
      padding: 12px;
      cursor: pointer;
      transition: all 0.2s ease;
    }
    .cycle-card:hover {
      background: rgba(255, 255, 255, 0.08);
      border-color: rgba(255, 255, 255, 0.2);
    }
    .cycle-card.active {
      border-color: #ef4444;
      background: rgba(239, 68, 68, 0.1);
    }
    .cycle-title {
      font-size: 0.85rem;
      font-weight: 600;
      color: #f87171;
      margin-bottom: 6px;
      display: flex;
      justify-content: space-between;
    }
    .violation-card.active {
      border-color: #f59e0b;
      background: rgba(245, 158, 11, 0.1);
    }
    .violation-card .cycle-title,
    .violation-card .chain-arrow,
    .violation-rule {
      color: #fbbf24;
    }
    .cycle-chain {
      font-family: 'Fira Code', monospace;
      font-size: 0.75rem;
      color: #94a3b8;
      word-break: break-all;
    }
    .chain-node {
      padding: 2px 0;
    }
    .chain-arrow {
      color: #ef4444;
    }
    #mynetwork {
      flex: 1;
      min-width: 0;
      height: 100%;
      background: #0f172a;
    }
    #details-panel {
      position: absolute;
      top: 20px;
      right: 20px;
      width: 340px;
      background: rgba(30, 41, 59, 0.92);
      backdrop-filter: blur(16px);
      border: 1px solid rgba(255, 255, 255, 0.15);
      border-radius: 12px;
      padding: 20px;
      z-index: 30;
      box-shadow: 0 20px 25px -5px rgba(0, 0, 0, 0.5);
      display: none;
    }
    .panel-header {
      display: flex;
      justify-content: space-between;
      align-items: flex-start;
      margin-bottom: 12px;
    }
    .panel-filename {
      font-family: 'Fira Code', monospace;
      font-size: 0.85rem;
      font-weight: 600;
      color: #38bdf8;
      word-break: break-all;
    }
    .panel-close {
      background: none;
      border: none;
      color: #94a3b8;
      font-size: 1.2rem;
      cursor: pointer;
    }
    .panel-close:hover {
      color: #fff;
    }
    .panel-section {
      margin-top: 12px;
    }
    .panel-section-title {
      font-size: 0.75rem;
      font-weight: 600;
      text-transform: uppercase;
      letter-spacing: 0.05em;
      color: #94a3b8;
      margin-bottom: 4px;
    }
    .panel-list {
      font-family: 'Fira Code', monospace;
      font-size: 0.75rem;
      color: #cbd5e1;
      max-height: 120px;
      overflow-y: auto;
    }
    .toolbar {
      position: absolute;
      bottom: 20px;
      left: 340px;
      display: flex;
      gap: 8px;
      z-index: 20;
    }
    .btn {
      background: #1e293b;
      color: #fff;
      border: 1px solid rgba(255, 255, 255, 0.15);
      padding: 8px 14px;
      border-radius: 6px;
      font-size: 0.85rem;
      font-weight: 500;
      cursor: pointer;
      transition: all 0.2s ease;
    }
    .btn:hover {
      background: #334155;
    }
    .btn.active {
      background: #ef4444;
      border-color: #ef4444;
    }
  </style>
</head>
<body>
  <header>
    <div class="brand">
      <h1>arch_guard</h1>
      <span class="badge">${_htmlEscape(result.packageName)}</span>
    </div>
    <div class="stats">
      <div class="stat-card">Files: <span class="stat-value">${result.files.length}</span></div>
      <div class="stat-card">Edges: <span class="stat-value">${result.edges.length}</span></div>
      <div class="stat-card">Cycles: <span class="stat-value ${cycles.isNotEmpty ? 'danger' : ''}">${cycles.length}</span></div>
      ${violationCount == 0 ? '' : '<div class="stat-card">Violating imports: <span class="stat-value warning">$violationCount</span></div>'}
    </div>
  </header>
  <main>
    <div id="sidebar">
      <div class="sidebar-header">
        <input type="text" id="search-input" class="search-box" placeholder="Filter files by path..." />
      </div>
      <div class="cycle-list" id="cycle-list"></div>
    </div>
    <div id="mynetwork"></div>

    <div class="toolbar">
      <button class="btn" id="reset-btn">Reset View</button>
      <button class="btn" id="filter-cycles-btn">Focus Cycles Only</button>
      <button class="btn" id="view-btn" style="display: none;">File view</button>
    </div>

    <div id="details-panel">
      <div class="panel-header">
        <div class="panel-filename" id="panel-filename">lib/main.dart</div>
        <button class="panel-close" id="panel-close">&times;</button>
      </div>
      <div class="panel-section">
        <div class="panel-section-title">Status</div>
        <div id="panel-status">In Cycle #1</div>
      </div>
      <div class="panel-section">
        <div class="panel-section-title">Imports</div>
        <div class="panel-list" id="panel-imports"></div>
      </div>
      <div class="panel-section">
        <div class="panel-section-title">Imported By</div>
        <div class="panel-list" id="panel-importers"></div>
      </div>
      <div class="panel-section" id="panel-files-section" style="display: none;">
        <div class="panel-section-title">Files</div>
        <div class="panel-list" id="panel-files"></div>
      </div>
    </div>
  </main>

  <script id="graph-data" type="application/json">
    $rawJson
  </script>

  <script>
    const graphData = JSON.parse(document.getElementById('graph-data').textContent);

    const container = document.getElementById('mynetwork');
    const searchInput = document.getElementById('search-input');
    const cycleListContainer = document.getElementById('cycle-list');
    const resetBtn = document.getElementById('reset-btn');
    const filterCyclesBtn = document.getElementById('filter-cycles-btn');

    const detailsPanel = document.getElementById('details-panel');
    const panelFilename = document.getElementById('panel-filename');
    const panelStatus = document.getElementById('panel-status');
    const panelImports = document.getElementById('panel-imports');
    const panelImporters = document.getElementById('panel-importers');
    const panelClose = document.getElementById('panel-close');
    const panelFilesSection = document.getElementById('panel-files-section');
    const panelFiles = document.getElementById('panel-files');
    const viewBtn = document.getElementById('view-btn');

    // File paths are user data: escape before inserting into innerHTML.
    function escapeHtml(value) {
      return String(value)
        .replace(/&/g, '&amp;')
        .replace(/</g, '&lt;')
        .replace(/>/g, '&gt;')
        .replace(/"/g, '&quot;')
        .replace(/'/g, '&#39;');
    }

    let selectedCycleIndex = null;
    let showOnlyCycles = false;

    // Convert nodes for vis-network
    const fileNodes = new vis.DataSet(graphData.nodes.map(n => {
      const isCycle = n.group === 'cycle';
      return {
        id: n.id,
        label: n.id.split('/').pop(),
        title: n.id,
        shape: isCycle ? 'dot' : 'dot',
        size: isCycle ? 16 : 8,
        color: isCycle ? {
          background: '#ef4444',
          border: '#b91c1c',
          highlight: { background: '#f87171', border: '#ef4444' }
        } : {
          background: '#38bdf8',
          border: '#0284c7',
          highlight: { background: '#7dd3fc', border: '#38bdf8' }
        },
        font: { color: '#cbd5e1', size: 12 }
      };
    }));

    // Convert edges for vis-network
    // A file can be imported and exported by the same file, so the pair is not
    // a unique id.
    const fileEdges = new vis.DataSet(graphData.edges.map((e, i) => ({
      id: i,
      from: e.from,
      to: e.to,
      arrows: 'to',
      title: e.violations ? e.violations.join('\\n') : undefined,
      color: e.violations
        ? { color: '#f59e0b', highlight: '#fbbf24' }
        : e.isCycle
          ? { color: '#ef4444', highlight: '#f87171' }
          : { color: '#334155', highlight: '#64748b' },
      width: e.violations ? 3 : (e.isCycle ? 2 : 1),
      dashes: e.type === 'export' ? true : (e.type === 'part' ? [2, 4] : false)
    })));

    // One node per layer, module, package or folder (--group-by).
    const grouped = graphData.grouped;
    const groupNodes = new vis.DataSet((grouped ? grouped.groups : []).map(g => ({
      id: g.id,
      label: `\${g.id}\n\${g.files.length} file\${g.files.length === 1 ? '' : 's'}`,
      title: g.id,
      shape: 'box',
      margin: 10,
      color: {
        background: '#1e3a5f',
        border: '#38bdf8',
        highlight: { background: '#24507f', border: '#7dd3fc' }
      },
      font: { color: '#f8fafc', size: 14, multi: false }
    })));
    const groupEdges = new vis.DataSet((grouped ? grouped.edges : []).map(e => ({
      id: `\${e.from}->\${e.to}`,
      from: e.from,
      to: e.to,
      arrows: 'to',
      label: e.violations > 0
        ? `\${e.count}, \${e.violations} violation\${e.violations === 1 ? '' : 's'}`
        : String(e.count),
      font: { color: e.violations > 0 ? '#f87171' : '#94a3b8', strokeWidth: 0, size: 12 },
      color: e.violations > 0 ? { color: '#ef4444', highlight: '#f87171' } : { color: '#475569', highlight: '#94a3b8' },
      width: Math.min(1 + Math.log2(Math.max(e.count, 1)), 6),
      // Curved one way, so A -> B and B -> A don't overlap.
      smooth: { type: 'curvedCW', roundness: 0.2 }
    })));

    let groupView = !!grouped;
    let nodes = groupView ? groupNodes : fileNodes;
    let edges = groupView ? groupEdges : fileEdges;

    const options = {
      nodes: {
        borderWidth: 2,
        shadow: true
      },
      edges: {
        smooth: {
          type: 'continuous',
          roundness: 0.2
        }
      },
      physics: {
        solver: 'forceAtlas2Based',
        forceAtlas2Based: {
          gravitationalConstant: -26,
          centralGravity: 0.005,
          springLength: 100,
          springConstant: 0.18
        },
        maxVelocity: 50,
        minVelocity: 0.75,
        stabilization: {
          enabled: true,
          iterations: 150
        }
      },
      interaction: {
        hover: true,
        tooltipDelay: 200
      }
    };

    const network = new vis.Network(container, { nodes, edges }, options);

    // Freeze physics once the initial layout settles, instead of letting
    // forceAtlas2Based keep recalculating forces every frame indefinitely.
    network.once('stabilizationIterationsDone', () => {
      network.setOptions({ physics: false });
    });

    function setView(toGroups) {
      if (toGroups === groupView) return;
      groupView = toGroups;
      nodes = groupView ? groupNodes : fileNodes;
      edges = groupView ? groupEdges : fileEdges;
      viewBtn.textContent = groupView ? 'File view' : `\${grouped.groupBy} view`;
      detailsPanel.style.display = 'none';
      searchInput.value = '';
      nodes.forEach(n => nodes.update({ id: n.id, hidden: false }));
      network.setOptions({ physics: { enabled: true } });
      network.setData({ nodes, edges });
      network.once('stabilizationIterationsDone', () => {
        network.setOptions({ physics: false });
      });
    }

    if (grouped) {
      viewBtn.style.display = '';
      viewBtn.addEventListener('click', () => setView(!groupView));
    }

    // Render sidebar cycles
    function renderCyclesSidebar() {
      const noCycles = '<div style="color: #4ade80; text-align: center; padding: 20px; font-weight: 500;">✓ No circular dependencies detected!</div>';
      cycleListContainer.innerHTML = (graphData.cycles.length === 0 ? noCycles : '') + graphData.cycles.map((cycle, idx) => {
        const cycleNum = idx + 1;
        const chainHtml = cycle.chain.map((step, i) => {
          if (i === 0) return `<div class="chain-node">\${escapeHtml(step)}</div>`;
          return `<div class="chain-node"><span class="chain-arrow">&rarr;</span> \${escapeHtml(step)}</div>`;
        }).join('');

        return `
          <div class="cycle-card" data-cycle-idx="\${cycleNum}">
            <div class="cycle-title">
              <span>Cycle #\${cycleNum}</span>
              <span>\${cycle.files.length} files</span>
            </div>
            <div class="cycle-chain">\${chainHtml}</div>
          </div>
        `;
      }).join('') + graphData.edges.map((e, i) => !e.violations ? '' : `
          <div class="cycle-card violation-card" data-edge-idx="\${i}">
            <div class="cycle-title"><span>Violation</span></div>
            <div class="cycle-chain">
              <div class="chain-node">\${escapeHtml(e.from)}</div>
              <div class="chain-node"><span class="chain-arrow">&rarr;</span> \${escapeHtml(e.to)}</div>
              \${e.violations.map(r => `<div class="violation-rule">\${escapeHtml(r)}</div>`).join('')}
            </div>
          </div>
        `).join('');

      document.querySelectorAll('.cycle-card').forEach(card => {
        card.addEventListener('click', () => {
          if (card.hasAttribute('data-edge-idx')) {
            focusViolation(card);
          } else {
            focusCycle(parseInt(card.getAttribute('data-cycle-idx'), 10));
          }
        });
      });
    }

    renderCyclesSidebar();

    function focusViolation(card) {
      setView(false);
      selectedCycleIndex = null;
      document.querySelectorAll('.cycle-card').forEach(c => c.classList.toggle('active', c === card));
      const edgeId = parseInt(card.getAttribute('data-edge-idx'), 10);
      const edge = graphData.edges[edgeId];
      // A search or "Focus Cycles Only" may have hidden these.
      nodes.update([{ id: edge.from, hidden: false }, { id: edge.to, hidden: false }]);
      network.setSelection({ nodes: [edge.from, edge.to], edges: [edgeId] }, { highlightEdges: false });
      network.focus(edge.from, {
        scale: 1.1,
        animation: { duration: 800, easingFunction: 'easeInOutQuad' }
      });
      showNodeDetails(edge.from);
    }

    function focusCycle(cycleIdx) {
      setView(false);
      selectedCycleIndex = cycleIdx;

      document.querySelectorAll('.cycle-card').forEach(card => {
        const idx = parseInt(card.getAttribute('data-cycle-idx'), 10);
        if (idx === cycleIdx) {
          card.classList.add('active');
        } else {
          card.classList.remove('active');
        }
      });

      const cycleInfo = graphData.cycles[cycleIdx - 1];
      if (!cycleInfo) return;

      const targetNodes = new Set(cycleInfo.files);

      network.selectNodes(Array.from(targetNodes));
      network.focus(cycleInfo.files[0], {
        scale: 1.1,
        animation: { duration: 800, easingFunction: 'easeInOutQuad' }
      });
    }

    // Search filter logic
    searchInput.addEventListener('input', (e) => {
      const term = e.target.value.toLowerCase().trim();
      if (!term) {
        nodes.forEach(n => nodes.update({ id: n.id, hidden: false }));
        return;
      }
      nodes.forEach(n => {
        const matches = n.id.toLowerCase().includes(term);
        nodes.update({ id: n.id, hidden: !matches });
      });
    });

    resetBtn.addEventListener('click', () => {
      selectedCycleIndex = null;
      showOnlyCycles = false;
      filterCyclesBtn.classList.remove('active');
      searchInput.value = '';
      document.querySelectorAll('.cycle-card').forEach(c => c.classList.remove('active'));
      nodes.forEach(n => nodes.update({ id: n.id, hidden: false }));
      edges.forEach(e => edges.update({ id: e.id, hidden: false }));
      network.fit({ animation: { duration: 500 } });
      detailsPanel.style.display = 'none';
    });

    filterCyclesBtn.addEventListener('click', () => {
      setView(false);
      showOnlyCycles = !showOnlyCycles;
      filterCyclesBtn.classList.toggle('active', showOnlyCycles);

      const cycleFileSet = new Set();
      graphData.cycles.forEach(c => c.files.forEach(f => cycleFileSet.add(f)));

      nodes.forEach(n => {
        if (showOnlyCycles) {
          nodes.update({ id: n.id, hidden: !cycleFileSet.has(n.id) });
        } else {
          nodes.update({ id: n.id, hidden: false });
        }
      });
    });

    // Node details panel on selection
    network.on('click', (params) => {
      if (params.nodes.length > 0) {
        const nodeId = params.nodes[0];
        showNodeDetails(nodeId);
      } else {
        detailsPanel.style.display = 'none';
      }
    });

    panelClose.addEventListener('click', () => {
      detailsPanel.style.display = 'none';
    });

    function showGroupDetails(groupId) {
      const group = grouped.groups.find(g => g.id === groupId);
      if (!group) return;
      panelFilename.textContent = groupId;
      panelStatus.textContent = `\${grouped.groupBy}, \${group.files.length} file\${group.files.length === 1 ? '' : 's'}`;
      const edgeLine = (name, e) => {
        const bad = e.violations > 0
          ? ` <span style="color: #f87171;">(\${e.violations} violation\${e.violations === 1 ? '' : 's'})</span>`
          : '';
        return `<div>\${escapeHtml(name)}: \${e.count}\${bad}</div>`;
      };
      const out = grouped.edges.filter(e => e.from === groupId);
      const inc = grouped.edges.filter(e => e.to === groupId);
      panelImports.innerHTML = out.length > 0 ? out.map(e => edgeLine(e.to, e)).join('') : '<div>None</div>';
      panelImporters.innerHTML = inc.length > 0 ? inc.map(e => edgeLine(e.from, e)).join('') : '<div>None</div>';
      panelFiles.innerHTML = group.files.map(f => `<div>\${escapeHtml(f)}</div>`).join('');
      panelFilesSection.style.display = 'block';
      detailsPanel.style.display = 'block';
    }

    function showNodeDetails(nodeId) {
      if (groupView) return showGroupDetails(nodeId);
      panelFilesSection.style.display = 'none';
      const nodeData = graphData.nodes.find(n => n.id === nodeId);
      if (!nodeData) return;

      panelFilename.textContent = nodeId;

      if (nodeData.group === 'cycle') {
        panelStatus.innerHTML = `<span style="color: #f87171; font-weight: 600;">In Cycle #\${nodeData.cycleIndex}</span>`;
      } else {
        panelStatus.innerHTML = `<span style="color: #4ade80; font-weight: 500;">Normal</span>`;
      }

      // Incoming & Outgoing edges
      const outgoing = graphData.edges.filter(e => e.from === nodeId);
      const incoming = graphData.edges.filter(e => e.to === nodeId);
      const fileLine = (file, e) => `<div>\${escapeHtml(file)}\${(e.violations || [])
        .map(r => `<div class="violation-rule">\${escapeHtml(r)}</div>`).join('')}</div>`;
      const broken = outgoing.filter(e => e.violations).length;
      if (broken > 0) {
        const text = `<span class="violation-rule">\${broken} violating import\${broken === 1 ? '' : 's'}</span>`;
        panelStatus.innerHTML = nodeData.group === 'cycle' ? `\${panelStatus.innerHTML}, \${text}` : text;
      }

      panelImports.innerHTML = outgoing.length > 0
        ? outgoing.map(e => fileLine(e.to, e)).join('')
        : '<div>None</div>';

      panelImporters.innerHTML = incoming.length > 0
        ? incoming.map(e => fileLine(e.from, e)).join('')
        : '<div>None</div>';

      detailsPanel.style.display = 'block';
    }
  </script>
</body>
</html>
''';
  }

  static String _htmlEscape(String str) {
    return str
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;')
        .replaceAll('"', '&quot;');
  }
}
